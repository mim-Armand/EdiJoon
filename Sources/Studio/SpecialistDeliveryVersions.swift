import SwiftUI

enum DeliveryAspect: String, CaseIterable, Sendable {
  case landscape = "16:9"
  case square = "1:1"
  case portrait = "9:16"

  func size(edge: Int) -> CGSize {
    let short = edge * 9 / 16
    switch self {
    case .landscape: return CGSize(width: edge, height: short)
    case .square: return CGSize(width: short, height: short)
    case .portrait: return CGSize(width: short, height: edge)
    }
  }
}

struct DeliveryFraming: Equatable, Sendable {
  var fill: Bool
  var zoom = 1.0
  var x = 0.0
  var y = 0.0
  var subject: SubjectRegion?

  init(_ clip: Clip) {
    fill = clip.layer == 0 || clip.picture.fill
  }

  mutating func setPath(_ keys: [SubjectKey], for clip: Clip) throws {
    guard !keys.isEmpty else { throw EDLError("No subject found. Adjust the box and try again.") }
    // Resuming after an occlusion keeps earlier corrections. The explicit
    // remove action starts a new path from scratch.
    let prefix = (subject?.keys ?? []).prefix { $0.time < keys[0].time - 0.00001 }
    let capacity = 2048 - (clip.picture.keyframes?.count ?? 0) - prefix.count
    guard capacity >= 2 else { throw EDLError("Reduce the clip’s motion keys before tracking.") }
    let path: [SubjectKey]
    if keys.count > capacity {
      // Uniform reduction preserves both endpoints and leaves existing
      // non-position animation untouched.
      path = (0..<capacity).map { keys[$0 * (keys.count - 1) / (capacity - 1)] }
    } else {
      path = keys
    }
    subject = SubjectRegion(
      start: clip.sourceStart, end: clip.sourceStart + clip.duration, keys: Array(prefix) + path)
    fill = true
  }

  func picture(_ clip: Clip, canvas: CGSize) -> PictureSettings {
    var settings = clip.picture
    settings.fill = fill
    settings.scale = min(8, max(0.05, settings.scale * zoom))
    guard let subject, let size = clip.media?.format?.size else {
      settings.x = min(1, max(-1, settings.x + x))
      settings.y = min(1, max(-1, settings.y + y))
      return settings
    }
    settings.x = x
    settings.y = y
    let times = Set((settings.keyframes ?? []).map(\.time) + subject.keys.map(\.time)).sorted()
    let keys: [PictureKeyframe] = times.map { time in
      var key = settings.motion(at: time)
      var p = settings.animated(at: time).settings
      p.x = 0
      p.y = 0
      p = p.stabilized(at: time, input: size, canvas: canvas)
      let rect = subject.rect(at: time)
      let center = CGPoint(x: rect.midX * size.width, y: rect.midY * size.height)
        .applying(p.transform(size, in: canvas))
      let scale = p.magnification(size, in: canvas)
      let crop = p.crop(size)
      func pan(_ center: Double, _ length: Double, _ visible: Double) -> Double {
        let limit = fill ? min(1, max(0, (visible / length - 1) / 2)) : 1
        return min(limit, max(-limit, 0.5 - center / length))
      }
      key.x = pan(center.x, canvas.width, crop.width * scale)
      key.y = pan(center.y, canvas.height, crop.height * scale)
      return key
    }
    settings.keyframes = keys
    return settings
  }
}

struct DeliveryVersion: Equatable, Sendable {
  let aspect: DeliveryAspect
  var enabled = true
  var framing = [Int: DeliveryFraming]()
  var textShift = 0.0
  var textSize = 1.0
  var margin = 0.0

  func snapshot(_ source: ProjectSnapshot, edge: Int) -> ProjectSnapshot {
    let canvas = aspect.size(edge: edge)
    var state = source.editing
    state.customCanvas = true
    var clips = source.clips
    for i in clips.indices where clips[i].hasVideo && !clips[i].trackHidden {
      let clip = clips[i]
      let settings = (framing[clip.id] ?? DeliveryFraming(clip)).picture(clip, canvas: canvas)
      clips[i].picture = settings
      state.items[clip.id, default: ClipOptions()].picture = settings
    }
    for i in state.overlays.indices {
      var overlay = state.overlays[i]
      overlay.y = min(1, max(0, overlay.y + textShift))
      overlay.size = min(0.24, max(0.02, overlay.size * textSize))
      overlay.margin = min(0.25, max(0, overlay.margin + margin))
      state.overlays[i] = overlay
    }
    if !clips.isEmpty { clips[0].overlays = state.overlays }
    return ProjectSnapshot(
      clips: clips,
      format: VideoFormat(rate: source.format?.rate ?? .standard, size: canvas),
      playhead: source.playhead, selected: source.selected, unmuteGains: source.unmuteGains,
      marks: source.marks, thumbnailFrame: source.thumbnailFrame, editing: state,
      library: source.library)
  }

  func ticket(_ title: String) -> RenderTicket {
    let name =
      String(title.prefix(34)) + " " + aspect.rawValue.replacingOccurrences(of: ":", with: "x")
    return RenderTicket(title: name, options: .init(container: .mov, quality: .high))
  }
}

struct DeliveryVersionsPanel: View {
  @ObservedObject var studio: Studio
  let skim: Skimmer
  @ObservedObject private var queue = CreatorQueue.shared
  @State private var versions = DeliveryAspect.allCases.map { DeliveryVersion(aspect: $0) }
  @State private var index = 0
  @State private var edge = 1920
  @State private var title = "Edit"
  @State private var frame = 0
  @State private var preview: Studio?
  @State private var working = false
  @State private var issue = ""
  @State private var message = ""
  @State private var tracking = false
  @State private var selectedLayer: Int?

  private struct PreviewKey: Equatable {
    let version: DeliveryVersion
    let edge: Int
    let source: Studio.PlaybackKey
  }

  var body: some View {
    let draft = versions[index]
    let active = versions.filter(\.enabled)
    let size = draft.aspect.size(edge: edge)
    let maxFrame = max(1, studio.lookup.end - 1)
    let visible = studio.editing.tracks.reversed().compactMap { track -> Clip? in
      guard !track.hidden, let i = studio.lookup.hit(frame, in: studio.clips, layer: track.layer),
        studio.clips[i].hasVideo
      else { return nil }
      return studio.clips[i]
    }
    let clip = visible.first { $0.layer == selectedLayer } ?? visible.first
    Form {
      Section {
        Picker("Version", selection: $index) {
          ForEach(versions.indices, id: \.self) { i in Text(versions[i].aspect.rawValue).tag(i) }
        }.pickerStyle(.segmented).disabled(tracking)
        Toggle("Include \(Int(size.width)) × \(Int(size.height))", isOn: $versions[index].enabled)
        Group {
          if let preview {
            CompositePreview(studio: preview, frame: frame, guides: true)
          } else {
            ProgressView()
          }
        }.frame(maxWidth: .infinity).frame(height: 190)
        HStack {
          Slider(
            value: Binding(get: { Double(frame) }, set: { frame = Int($0.rounded()) }),
            in: 0...Double(maxFrame), step: 1
          )
          .accessibilityLabel("Preview frame")
        }.disabled(tracking || studio.lookup.end < 2)
        Stepper("Frame \(frame+1)", value: $frame, in: 0...maxFrame).monospacedDigit()
          .disabled(tracking || studio.lookup.end < 2)
        if visible.count > 1, let clip {
          Picker(
            "Visible tracks", selection: Binding(get: { clip.layer }, set: { selectedLayer = $0 })
          ) {
            ForEach(visible) { shot in
              Text(studio.editing.tracks[shot.layer].name).tag(shot.layer)
            }
          }.disabled(tracking)
        }
      } header: {
        Text("Adjust each version")
      }
      if let clip {
        DeliveryClipPanel(
          clip: clip, frame: frame - clip.position, draft: $versions[index],
          tracking: $tracking, playhead: $frame
        ).id("\(index)-\(clip.id)")
      }
      if studio.overlays.contains(where: \.burn) {
        Section("Titles and captions") {
          DeliverySlider(
            label: "Vertical shift", value: $versions[index].textShift, range: -0.75...0.75)
          DeliverySlider(label: "Side margin", value: $versions[index].margin, range: -0.25...0.25)
          DeliverySlider(label: "Size", value: $versions[index].textSize, range: 0.5...2)
          Button("Reset text placement") {
            versions[index].textShift = 0
            versions[index].textSize = 1
            versions[index].margin = 0
          }
        }
      }
      Section {
        TextField("Output name", text: $title)
        Picker("Resolution", selection: $edge) {
          Text("720p").tag(1280)
          Text("1080p").tag(1920)
          Text("2160p").tag(3840)
        }
        Text(active.map { $0.aspect.rawValue }.joined(separator: "  ·  ")).foregroundStyle(
          .secondary)
        Button("Queue \(active.count) versions", systemImage: "rectangle.stack.badge.plus") {
          submit(active)
        }.disabled(queue.busy || working || tracking || active.isEmpty || preview == nil)
        if !issue.isEmpty { Text(issue).foregroundStyle(.orange) }
        if !message.isEmpty { Label(message, systemImage: "checkmark.circle") }
        NavigationLink("Render queue") { DeliveryPanel(studio: studio, skim: skim) }
      } header: {
        Text("High quality MOV")
      } footer: {
        Text(
          "Each version freezes its own framing and burned text settings. These adjustments stay in this panel and leave your edit unchanged."
        )
      }
    }.formStyle(.grouped).navigationTitle("Delivery versions")
      .onAppear {
        if preview == nil { frame = min(studio.playheadFrame, max(0, studio.lookup.end - 1)) }
      }
      .task { await queue.load() }
      .task(id: PreviewKey(version: draft, edge: edge, source: studio.playbackKey)) {
        do {
          try await Task.sleep(for: .milliseconds(60))
          let input = studio.snapshotForSaving()
          let width = edge
          let snapshot = await Task.detached(priority: .userInitiated) {
            draft.snapshot(input, edge: width)
          }.value
          try Task.checkCancellation()
          let copy = Studio(motion: true, independent: true, empty: true)
          copy.sources = studio.sources
          copy.nextSourceID = studio.nextSourceID
          guard
            copy.publish(
              snapshot.clips, state: snapshot.editing, canvas: snapshot.format,
              opening: true, gains: snapshot.unmuteGains)
          else {
            preview = nil
            issue = "Unable to preview these framing settings."
            return
          }
          preview = copy
        } catch {}
      }
  }

  private func submit(_ active: [DeliveryVersion]) {
    working = true
    issue = ""
    message = ""
    let input = studio.snapshotForSaving(marks: skim.marks(for: studio))
    let width = edge
    let name = title
    Task {
      let list = await Task.detached(priority: .userInitiated) {
        active.map { ($0.ticket(name), $0.snapshot(input, edge: width)) }
      }.value
      if await queue.enqueueVersions(list) {
        message = "Added to the render queue"
      } else {
        issue = queue.issue
      }
      working = false
    }
  }
}

private struct DeliverySlider: View {
  let label: LocalizedStringKey
  @Binding var value: Double
  let range: ClosedRange<Double>
  var body: some View {
    VStack(spacing: 4) {
      HStack {
        Text(label)
        Spacer()
        Text(value, format: .percent.precision(.fractionLength(0))).monospacedDigit()
      }.font(.caption)
      Slider(value: $value, in: range, step: 0.01).accessibilityLabel(Text(label))
    }
  }
}

private struct DeliveryClipPanel: View {
  let clip: Clip
  let frame: Int
  @Binding var draft: DeliveryVersion
  @Binding var tracking: Bool
  @Binding var playhead: Int
  @State private var box = CGRect(x: 0.35, y: 0.35, width: 0.30, height: 0.30)
  @State private var job: Task<Void, Never>?
  @State private var progress = 0.0
  @State private var notice = ""

  private var settings: Binding<DeliveryFraming> {
    Binding(
      get: { draft.framing[clip.id] ?? DeliveryFraming(clip) },
      set: { draft.framing[clip.id] = $0 })
  }
  private var time: Double { clip.sourceStart + Double(frame) / clip.rate.fps }

  var body: some View {
    Section {
      Text(clip.title).lineLimit(1).font(.headline)
      Toggle("Fill canvas", isOn: settings.fill)
      DeliverySlider(label: "Zoom", value: settings.zoom, range: 0.5...4)
      DeliverySlider(label: "Horizontal shift", value: settings.x, range: -1...1)
      DeliverySlider(label: "Vertical shift", value: settings.y, range: -1...1)
      Button("Reset framing and path") {
        draft.framing[clip.id] = nil
        notice = ""
      }.disabled(tracking)
    } header: {
      Text("Shot framing")
    }
    if let media = clip.media, let size = media.format?.size, !media.isStill, !media.isOffline {
      Section {
        DisclosureGroup("Follow a subject") {
          Text(
            "Position the box on the source. Tracking replaces position keys for this version and holds the first and last centers beyond the tracked path."
          )
          .font(.footnote).foregroundStyle(.secondary)
          source(media, size: size)
            .disabled(tracking)
          if tracking {
            ProgressView(value: progress)
            Button("Cancel tracking", role: .cancel) { job?.cancel() }
          } else {
            Button("Track forward from this frame", systemImage: "scope") { track() }
            if let subject = settings.wrappedValue.subject {
              Text("\(subject.keys.count) position keys").font(.caption)
              pathControls(subject)
              Button("Correct position at this frame", systemImage: "plus.diamond") {
                var edited = subject
                edited.correct(SubjectKey(time: time, rect: box))
                if edited.keys.count + (clip.picture.keyframes?.count ?? 0) <= 2048 {
                  settings.wrappedValue.subject = edited
                  notice = "Updated the path at this frame."
                } else {
                  notice = "The path is full. Adjust a frame that already has a key."
                }
              }
              Button("Remove tracking") {
                settings.wrappedValue.subject = nil
                notice = ""
              }
            }
          }
          if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(.secondary) }
        }
      }
      .onChange(of: frame, initial: true) { _, _ in
        if let path = settings.wrappedValue.subject { box = path.rect(at: time) }
      }
      .onDisappear { job?.cancel() }
    }
  }

  private func pathControls(_ subject: SubjectRegion) -> some View {
    let previous = subject.keys.last { $0.time < time - 0.00001 }
    let next = subject.keys.first { $0.time > time + 0.00001 }
    func seek(_ key: SubjectKey?) {
      guard let key else { return }
      let pos = Int(((key.time - clip.sourceStart) * clip.rate.fps).rounded())
      playhead = clip.position + max(0, min(clip.frames - 1, pos))
    }
    return HStack {
      Button("Previous key", systemImage: "backward.end") { seek(previous) }
        .disabled(previous == nil)
      Spacer()
      Button("Next key", systemImage: "forward.end") { seek(next) }
        .disabled(next == nil)
    }.buttonStyle(.borderless)
  }

  private func source(_ media: MediaSource, size: CGSize) -> some View {
    VStack {
      MediaStill(
        source: media, frame: clip.sourceOffset + frame, quality: .preview, rate: clip.rate,
        trackingEdge: true
      )
      .overlay {
        GeometryReader { geo in
          let w = max(1, geo.size.width)
          let h = max(1, geo.size.height)
          ZStack(alignment: .topLeading) {
            Color.clear
            Rectangle().strokeBorder(.yellow, lineWidth: 2)
              .frame(width: w * box.width, height: h * box.height)
              .offset(x: w * box.minX, y: h * box.minY)
          }.contentShape(Rectangle())
            .gesture(
              DragGesture(minimumDistance: 0).onChanged { drag in
                place(x: drag.location.x / w, y: drag.location.y / h)
              })
        }
      }.aspectRatio(size, contentMode: .fit).frame(maxHeight: 175)
      .accessibilityLabel("Subject on the original frame")
      DeliverySlider(
        label: "Subject width", value: Binding(get: { box.width }, set: { place(width: $0) }),
        range: 0.03...1)
      DeliverySlider(
        label: "Subject height", value: Binding(get: { box.height }, set: { place(height: $0) }),
        range: 0.03...1)
      DisclosureGroup("Precise position") {
        DeliverySlider(
          label: "Horizontal center", value: Binding(get: { box.midX }, set: { place(x: $0) }),
          range: 0...1)
        DeliverySlider(
          label: "Vertical center", value: Binding(get: { box.midY }, set: { place(y: $0) }),
          range: 0...1)
      }
    }.environment(\.layoutDirection, .leftToRight)
  }

  private func place(
    x: Double? = nil, y: Double? = nil, width: Double? = nil, height: Double? = nil
  ) {
    let w = width ?? box.width
    let h = height ?? box.height
    box = CGRect(
      x: max(0, min(1 - w, (x ?? box.midX) - w / 2)),
      y: max(0, min(1 - h, (y ?? box.midY) - h / 2)), width: w, height: h)
  }

  private func track() {
    progress = 0
    tracking = true
    notice = ""
    let seed = box
    job = Task {
      defer { tracking = false }
      do {
        let keys = try await SubjectTracker.track(clip, from: frame, rect: seed) { p in
          await MainActor.run { progress = p }
        }
        try Task.checkCancellation()
        var update = settings.wrappedValue
        try update.setPath(keys, for: clip)
        settings.wrappedValue = update
        let end = Int(((keys.last?.time ?? time) - clip.sourceStart) * clip.rate.fps + 0.5)
        notice =
          "Tracked through frame \(clip.position+end+1). Scrub to review, reposition the box and correct individual frames."
      } catch {
        if !Task.isCancelled { notice = error.localizedDescription }
      }
    }
  }
}
