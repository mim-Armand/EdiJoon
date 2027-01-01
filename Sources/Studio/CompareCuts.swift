import AVFoundation
import SwiftUI

struct CutComparison {
  let left, right: Studio
  let shift: Double  // right clock in seconds relative to left
  let changes: [Range<Int>]
  let start, end: Int
  func otherFrame(_ frame: Int) -> Int {
    max(
      0,
      min(
        right.lookup.end - 1,
        Int(((Double(frame) / left.rate.fps + shift) * right.rate.fps).rounded())))
  }
  static func sourceAlignment(_ a: Studio, _ b: Studio) -> Double? {
    guard
      let i = a.clips.shot(at: a.playheadFrame, kind: .video) ?? a.clips.shot(at: a.playheadFrame)
    else { return nil }
    let shot = a.clips[i]
    let time = Double(shot.sourceOffset + a.playheadFrame - shot.position) / a.rate.fps
    let matches = b.clips.filter {
      $0.art == shot.art && $0.sourceStart <= time + 0.00001
        && $0.sourceStart + $0.duration > time + 0.00001
    }
    return matches.map {
      Double($0.position) / b.rate.fps + time - $0.sourceStart - Double(a.playheadFrame)
        / a.rate.fps
    }.min { abs($0) < abs($1) }
  }
  init(_ a: Studio, _ b: Studio, shift: Double = 0) {
    self.left = a
    self.right = b
    self.shift = shift
    let fps = a.rate.fps
    let first = max(0, Int((-shift * fps).rounded(.up)))
    let last = min(a.lookup.end, Int(((Double(b.lookup.end) / b.rate.fps - shift) * fps).rounded()))
    start = first
    end = last
    // Bucket events once. Independent identifiers and source table order are irrelevant.
    struct Shot: Hashable {
      var art, layer, origin, fadeIn, fadeOut, cross: Int
      var gain, pan: Double
      var picture: PictureSettings
      var audio: CreatorAudioSettings
      var look: VideoLook
      var visible: Bool
      var inEdge, outEdge: Int?
    }
    struct Event { let side: Int, add: Bool, shot: Shot?, text: TextOverlay? }
    var events = [Int: [Event]]()
    for (side, cut) in [a, b].enumerated() {
      func convert(_ n: Int) -> Int { Int((Double(n) * fps / cut.rate.fps).rounded()) }
      func aligned(_ n: Int) -> Int { convert(n) - (side == 0 ? 0 : Int((shift * fps).rounded())) }
      for c in cut.clips {
        let lo = aligned(c.position)
        let hi = aligned(c.end)
        guard lo < hi else { continue }
        let key = Shot(
          art: c.art, layer: c.layer, origin: convert(c.sourceOffset) - lo,
          fadeIn: convert(c.fadeIn), fadeOut: convert(c.fadeOut), cross: convert(c.crossfade),
          gain: c.mixGain, pan: c.pan, picture: c.picture, audio: c.audio, look: c.look,
          visible: c.hasVideo && !c.trackHidden, inEdge: c.fadeIn > 0 ? lo : nil,
          outEdge: c.fadeOut + c.crossfade + c.picture.transitionFrames > 0 ? hi : nil)
        events[lo, default: []].append(Event(side: side, add: true, shot: key, text: nil))
        events[hi, default: []].append(Event(side: side, add: false, shot: key, text: nil))
      }
      for var t in cut.overlays {
        let lo = aligned(t.start)
        let hi = aligned(t.end)
        guard lo < hi else { continue }
        t.id = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        t.start = lo
        t.end = hi
        events[lo, default: []].append(Event(side: side, add: true, shot: nil, text: t))
        events[hi, default: []].append(Event(side: side, add: false, shot: nil, text: t))
      }
    }
    var diff = [Range<Int>]()
    var shots = [Shot: Int]()
    var titles = [TextOverlay: Int]()
    let boundaries = Set(events.keys).union([first, last]).sorted()
    for (lo, hi) in zip(boundaries, boundaries.dropFirst()) {
      for e in events[lo] ?? [] {
        let sign = (e.side == 0) == e.add ? 1 : -1
        if let k = e.shot {
          shots[k, default: 0] += sign
          if shots[k] == 0 { shots[k] = nil }
        }
        if let k = e.text {
          titles[k, default: 0] += sign
          if titles[k] == 0 { titles[k] = nil }
        }
      }
      guard lo >= first, hi <= last,
        !shots.isEmpty || !titles.isEmpty || a.pictureCanvas != b.pictureCanvas
      else { continue }
      if diff.last?.upperBound == lo, let old = diff.popLast() {
        diff.append(old.lowerBound..<hi)
      } else {
        diff.append(lo..<hi)
      }
    }
    changes = diff
  }
}

struct ComparePanel: View {
  @ObservedObject var studio: Studio
  @State private var choice: UUID?
  @State private var version: Studio?
  @State private var matches = [EditNote]()
  @State private var byName = [String: EditNote]()
  @State private var comparison: CutComparison?
  @State private var cursor = 0
  @State private var alignment = "Start"
  @State private var errorText = ""
  @State private var transport: Task<Void, Never>?
  @State private var running = false
  @State private var first = AVPlayer()
  @State private var second = AVPlayer()
  private func stop() {
    transport?.cancel()
    transport = nil
    running = false
    first.pause()
    second.pause()
  }
  private func align(_ delta: Double, _ title: String) {
    stop()
    guard let version else { return }
    let pair = CutComparison(studio, version, shift: delta)
    alignment = title
    comparison = pair.start < pair.end ? pair : nil
    errorText =
      comparison == nil
      ? String(localized: "No shared playback time. Align to the start of both cuts.") : ""
    cursor = max(pair.start, min(studio.playheadFrame, pair.end - 1))
  }
  private func open() {
    stop()
    first.replaceCurrentItem(with: nil)
    second.replaceCurrentItem(with: nil)
    comparison = nil
    version = nil
    guard let id = choice else { return }
    do {
      version = try studio.draftCut(id)
      byName = Dictionary(
        (version?.orderedNotes ?? []).map { ($0.title, $0) }, uniquingKeysWith: { a, _ in a })
      matches = studio.orderedNotes.filter { byName[$0.title] != nil }
      align(0, String(localized: "Start"))
    } catch { errorText = error.localizedDescription }
  }
  private func play(_ pair: CutComparison) {
    if transport != nil {
      stop()
      return
    }
    errorText = ""
    if cursor >= pair.end - 1 { cursor = pair.start }
    transport = Task { @MainActor in
      defer { if !Task.isCancelled { stop() } }
      do {
        if first.currentItem == nil || second.currentItem == nil {
          let a = try await CreatorRender.item(for: studio.clips, format: studio.format)
          let b = try await CreatorRender.item(for: pair.right.clips, format: pair.right.format)
          try Task.checkCancellation()
          second.isMuted = true
          try PreviewOutput.attach(a, to: first)
          try PreviewOutput.attach(b, to: second)
          first.automaticallyWaitsToMinimizeStalling = false
          second.automaticallyWaitsToMinimizeStalling = false
        }
        for _ in 0..<200 {
          if first.currentItem?.status == .readyToPlay && second.currentItem?.status == .readyToPlay
          {
            break
          }
          if first.currentItem?.status == .failed || second.currentItem?.status == .failed {
            throw WorkshopError.source
          }
          try await Task.sleep(for: .milliseconds(50))
        }
        guard first.currentItem?.status == .readyToPlay, second.currentItem?.status == .readyToPlay
        else { throw WorkshopError.source }
        #if os(iOS)
          try AVAudioSession.sharedInstance().prepareEditorPlayback()
        #endif
        let host =
          CMClockGetTime(CMClockGetHostTimeClock()) + CMTime(seconds: 0.18, preferredTimescale: 600)
        running = true
        first.setRate(1, time: studio.rate.time(cursor), atHostTime: host)
        second.setRate(1, time: pair.right.rate.time(pair.otherFrame(cursor)), atHostTime: host)
        try await Task.sleep(for: .milliseconds(200))
        while !Task.isCancelled {
          let seconds = first.currentTime().seconds
          guard seconds.isFinite else { break }
          cursor = min(pair.end - 1, max(pair.start, Int(seconds * studio.rate.fps)))
          if cursor >= pair.end - 1 || first.rate == 0 || second.rate == 0 { break }
          try await Task.sleep(for: .milliseconds(50))
        }
      } catch { if !Task.isCancelled { errorText = error.localizedDescription } }
    }
  }
  private func frame(_ cut: Studio, _ n: Int, _ player: AVPlayer) -> some View {
    VStack {
      Group {
        if running {
          PlaybackSurface(player: player)
        } else {
          CompositePreview(studio: cut, frame: n)
        }
      }
      .aspectRatio(cut.pictureCanvas, contentMode: .fit).background(.black)
      Text("\(cut.editing.sequenceName ?? "Main") · \(n)").lineLimit(1).monospacedDigit().font(
        .caption)
    }.frame(maxWidth: .infinity)
  }
  var body: some View {
    Form {
      Section {
        Picker("Compare with", selection: $choice) {
          Text("Choose a cut").tag(UUID?.none)
          ForEach(studio.editing.sequences ?? []) { cut in
            Text(cut.name).tag(Optional(cut.id)).disabled(cut.clips.isEmpty)
          }
        }
        if let version {
          Menu {
            Button("Sequence starts") { align(0, String(localized: "Start")) }
            Button("Source at playhead") {
              if let shift = CutComparison.sourceAlignment(studio, version) {
                align(shift, String(localized: "Source frame"))
              } else {
                errorText = String(
                  localized: "The source frame at the playhead is missing in this cut.")
              }
            }
            ForEach(matches) { note in
              if let match = byName[note.title] {
                Button(note.title) {
                  align(
                    Double(match.at(version.clips)) / version.rate.fps - Double(
                      note.at(studio.clips)) / studio.rate.fps, note.title)
                }
              }
            }
          } label: {
            Label("Align · \(alignment)", systemImage: "align.horizontal.left")
          }
        }
      } footer: {
        Text(
          "Duplicate a version in Sequences first. Use the same marker name in both cuts to align by marker."
        )
      }
      if !errorText.isEmpty { Text(errorText) }
      if let pair = comparison {
        Section {
          HStack(alignment: .center) {
            frame(studio, cursor, first)
            frame(pair.right, pair.otherFrame(cursor), second)
          }
          Slider(
            value: Binding(
              get: { Double(cursor) },
              set: {
                stop()
                cursor = Int($0)
              }), in: Double(pair.start)...Double(max(pair.start + 1, pair.end - 1)), step: 1
          ).disabled(pair.end - pair.start < 2).accessibilityLabel("Compare frame")
          HStack {
            Button("Back one frame", systemImage: "backward.frame.fill") {
              stop()
              cursor = max(pair.start, cursor - 1)
            }
            Spacer()
            Button(
              transport == nil ? "Play both" : "Stop",
              systemImage: transport == nil ? "play.fill" : "pause.fill"
            ) { play(pair) }
            Spacer()
            Button("Forward one frame", systemImage: "forward.frame.fill") {
              stop()
              cursor = min(pair.end - 1, cursor + 1)
            }
          }.buttonStyle(.bordered).labelStyle(.iconOnly).controlSize(.large)
        } footer: {
          Text("Audio from the current cut. Playback covers the overlap of both versions.")
        }
        Section {
          HStack {
            Button("Previous change") {
              stop()
              cursor = pair.changes.last(where: { $0.lowerBound < cursor })?.lowerBound ?? cursor
            }
            Spacer()
            Button("Next change") {
              stop()
              cursor = pair.changes.first(where: { $0.lowerBound > cursor })?.lowerBound ?? cursor
            }
          }.buttonStyle(.borderless)
          ForEach(pair.changes, id: \.self) { r in
            Button {
              stop()
              cursor = r.lowerBound
            } label: {
              Label(
                "\(r.lowerBound) – \(r.upperBound-1)",
                systemImage: r.contains(cursor) ? "play.circle.fill" : "circle")
            }
          }
        } header: {
          Text("\(pair.changes.count) changed sections")
        }
      }
    }.formStyle(.grouped).navigationTitle("Compare cuts").onAppear {
      choice = studio.editing.sequences?.first(where: { !$0.clips.isEmpty })?.id
      open()
    }
    .onChange(of: choice) { open() }.onChange(of: studio.playbackKey) { open() }.onDisappear {
      stop()
    }
  }
}
