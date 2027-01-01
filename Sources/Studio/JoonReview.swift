import AVKit
import SwiftUI

enum ReviewError: LocalizedError {
  case invalid, target, stale
  case conflict(Int)
  case ambiguous, unsupported
  var errorDescription: String? {
    switch self {
    case .invalid:
      String(localized: "Paste a single proposal or an ordered array of up to 64 edits.")
    case .target: String(localized: "Choose the exact clip for this request.")
    case .stale: String(localized: "The project changed. Prepare a fresh review.")
    case .conflict(let step):
      "Edit \(step) cannot be applied. Check the order, duration, locks and available space."
    case .ambiguous:
      String(localized: "Choose a clip or a single marked range before reviewing this request.")
    case .unsupported:
      String(
        localized:
          "Try “trim 12 frames”, “set volume to 70%”, “split at 2 seconds”, “nudge left” or “delete”."
      )
    }
  }
}

extension Studio {
  func handoff(anonymous: Bool, transcript: Bool) throws -> String {
    guard var value = try JSONSerialization.jsonObject(with: Data(snapshot.utf8)) as? [String: Any],
      var shots = value["clips"] as? [[String: Any]]
    else { throw ReviewError.invalid }
    if anonymous {
      for i in shots.indices { shots[i]["name"] = "Clip \(i+1)" }
      value["clips"] = shots
    }
    if transcript {
      value["transcript"] = overlays.filter { $0.kind == .caption }.map {
        [
          "start": $0.start, "end": $0.end, "text": anonymous ? $0.text : $0.displayText,
        ] as [String: Any]
      }
    }
    return String(
      decoding: try JSONSerialization.data(
        withJSONObject: value, options: [.prettyPrinted, .sortedKeys]), as: UTF8.self)
  }
}

/// Stage edits on a private CutCore instance. Commands in a batch all refer
/// to one published revision. The live timeline gets a single history entry.
struct JoonBatch {
  let project: UUID
  let revision: UInt64
  let steps: [Proposal]
  let draft: Studio
  let details: [String]
  let start: Int

  static func decode(_ text: String) throws -> [Proposal] {
    guard text.utf8.count < 1_000_000 else { throw ReviewError.invalid }
    let bytes = Data(text.utf8)
    let decoder = JSONDecoder()
    if let single = try? decoder.decode(Proposal.self, from: bytes) { return [single] }
    guard let list = try? decoder.decode([Proposal].self, from: bytes),
      (1...64).contains(list.count)
    else { throw ReviewError.invalid }
    return list
  }

  static func request(_ text: String, clipID: Int?, in studio: Studio) throws -> [Proposal] {
    guard let id = clipID, var c = studio.clips.first(where: { $0.id == id }) else {
      throw ReviewError.target
    }
    guard text.utf8.count <= 4096, !text.contains("-"), !text.contains("−") else {
      throw ReviewError.unsupported
    }
    let lines = text.lowercased().replacingOccurrences(of: " and then ", with: "\n")
      .replacingOccurrences(of: " then ", with: "\n")
      .replacingOccurrences(of: ";", with: "\n").split(separator: "\n")
    guard (1...64).contains(lines.count) else { throw ReviewError.unsupported }
    return try lines.map { line in
      let words = line.split { !$0.isLetter && !$0.isNumber && $0 != "." }.map(String.init)
      let terms = Set(words)
      if !terms.isDisjoint(with: [
        "not", "never", "don't", "don", "except", "all", "every", "first", "last", "from", "range",
        "between",
      ]) {
        throw ReviewError.ambiguous
      }
      let numbers = words.compactMap(Double.init)
      let actions: [Set<String>] = [
        ["trim", "shorten"], ["split", "cut"], ["mute", "unmute", "volume", "gain"],
        ["nudge", "move"], ["remove", "delete"],
      ]
      let matches = actions.indices.filter { !actions[$0].isDisjoint(with: terms) }
      guard matches.count == 1, numbers.count <= 1 else { throw ReviewError.unsupported }
      let allowed: Set<String> = [
        "a", "the", "this", "selected", "clip", "shot", "it", "by", "at", "in", "to", "frame",
        "frames", "please", "my", "of", "end", "off", "seconds", "second", "sec", "s", "playhead",
        "set", "half", "percent", "earlier", "later", "right", "left",
      ]
      guard
        words.allSatisfy({
          allowed.contains($0) || actions[matches[0]].contains($0) || Double($0)?.isFinite == true
        }),
        terms.intersection(actions[matches[0]]).count == 1
      else { throw ReviewError.ambiguous }
      let simpleTarget: Set<String> = [
        "a", "the", "this", "selected", "clip", "shot", "it", "please", "my",
      ]
      if !terms.isDisjoint(with: ["remove", "delete", "mute", "unmute"]),
        !terms.subtracting(actions[matches[0]]).isSubset(of: simpleTarget)
      {
        throw ReviewError.ambiguous
      }
      var value = numbers.first ?? 0
      let action: Proposal.Action
      var layer: Int?
      switch matches[0] {
      case 0, 1:
        action = matches[0] == 0 ? .trim : .split
        if !terms.isDisjoint(with: ["second", "seconds", "s", "sec"]) {
          value = (value * studio.rate.fps).rounded()
        }
        if terms.contains("half") && action == .split { value = Double(c.frames / 2) }
        if terms.contains("playhead") && action == .split {
          value = Double(studio.playheadFrame - c.position)
        }
        guard value > 0 else { throw ReviewError.unsupported }
      case 2:
        action = .volume
        if !numbers.isEmpty && !terms.isDisjoint(with: ["mute", "unmute"]) {
          throw ReviewError.ambiguous
        }
        if terms.contains("unmute") {
          value = c.mutedGain ?? 1
        } else if terms.contains("mute") {
          value = 0
        } else if let n = numbers.first, terms.contains("to") || line.contains("%") {
          value = line.contains("%") || terms.contains("percent") ? n / 100 : n
        } else {
          throw ReviewError.unsupported
        }
      case 3:
        action = .move
        guard terms.intersection(["left", "earlier", "right", "later"]).count == 1,
          terms.isDisjoint(with: ["seconds", "second", "sec", "s"])
        else { throw ReviewError.unsupported }
        let direction = terms.isDisjoint(with: ["left", "earlier"]) ? 1 : -1
        if let n = numbers.first {
          guard n > 0 else { throw ReviewError.unsupported }
          layer = c.layer
          value = Double(c.position) + Double(direction) * n
        } else {
          value = Double(direction)
        }
      default:
        guard numbers.isEmpty else { throw ReviewError.ambiguous }
        action = .remove
        value = 0
      }
      // Later relative requests refer to the result of the preceding edit.
      if let n = Int(exactly: value) {
        if action == .move, n >= -1, n <= studio.rate.frameLimit {
          c.position = layer == nil ? c.position + n : n
        }
        if action == .trim || action == .split, n > 0, n < c.frames {
          c.duration = Double(action == .trim ? c.frames - n : n) / studio.rate.fps
        }
      }
      return Proposal(
        projectID: studio.projectID, revision: studio.revision, clipID: id, action: action,
        value: value, layer: layer)
    }
  }

  init(_ proposals: [Proposal], studio: Studio, interval: Range<Int>? = nil) throws {
    guard (1...64).contains(proposals.count), studio.independent else { throw ReviewError.invalid }
    let copy = Studio(motion: studio.motion, independent: true, empty: true)
    copy.sources = studio.sources
    copy.nextSourceID = studio.nextSourceID
    guard
      copy.publish(
        studio.clips, state: studio.editing, canvas: studio.format, opening: true,
        gains: studio.clips.indices.map { studio.unmuteGain(at: $0) })
    else { throw ReviewError.invalid }
    var rows = [String]()
    var earliest = studio.lookup.end
    for (i, p) in proposals.enumerated() {
      guard p.projectID == studio.projectID, p.revision == studio.revision else {
        throw ReviewError.stale
      }
      let local = Proposal(
        projectID: copy.projectID, revision: copy.revision, clipID: p.clipID, action: p.action,
        value: p.value, layer: p.layer)
      if let interval {
        guard proposals.count == 1, studio.editing.selection == interval,
          let index = copy.clips.firstIndex(where: { $0.id == p.clipID })
        else { throw ReviewError.ambiguous }
        let c = copy.clips[index]
        let action: RangeEdit
        switch p.action {
        case .volume:
          guard local.valid(for: copy) else { throw ReviewError.conflict(1) }
          action = .gain(p.value)
        case .remove: action = .delete
        default: throw ReviewError.ambiguous
        }
        guard
          let range = ClipRange(
            index: index, frames: interval,
            kind: p.action == .volume || !c.hasVideo ? .audio : .video, studio: copy),
          copy.editRange(action, range)
        else { throw ReviewError.ambiguous }
        earliest = interval.lowerBound
        let summary =
          p.action == .remove
          ? String(localized: "Remove only the marked frames")
          : local.description(independent: true, video: c.hasVideo)
        rows.append(
          "\(c.title) · \(c.track)\n\(summary)\n\(interval.lowerBound)–\(interval.upperBound-1)f"
        )
        continue
      }
      guard local.valid(for: copy), let original = copy.clips.first(where: { $0.id == p.clipID })
      else { throw ReviewError.conflict(i + 1) }
      earliest = min(earliest, original.position)
      local.apply(to: copy)
      guard copy.revision != local.revision else { throw ReviewError.conflict(i + 1) }
      let now = copy.clips.first { $0.id == p.clipID }
      earliest = min(earliest, now?.position ?? earliest)
      let after = now.map { "\($0.position)–\($0.end-1)f" } ?? "Removed"
      rows.append(
        "\(original.title) · \(original.track)\n\(local.description(independent:true,video:original.hasVideo))\n\(original.position)–\(original.end-1)f → \(after)"
      )
    }
    project = studio.projectID
    revision = studio.revision
    steps = proposals
    draft = copy
    details = rows
    start = earliest
  }

  func commit(to studio: Studio) -> Bool {
    guard studio.projectID == project, studio.revision == revision else { return false }
    return studio.publish(
      draft.clips, state: draft.editing, canvas: draft.format,
      gains: draft.clips.indices.map { draft.unmuteGain(at: $0) })
  }
}

struct AgentReview: View {
  @ObservedObject var studio: Studio
  @Environment(\.dismiss) private var dismiss
  @State private var tab = 0
  var body: some View {
    VStack(spacing: 0) {
      HStack {
        JoonImage().frame(width: 34, height: 34)
        Text("Joon").font(.title2.bold())
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
      }.padding()
      Picker("Joon", selection: $tab) {
        Text("Review").tag(0)
        Text("Quick edit").tag(1)
        Text("Sharing").tag(2)
        Text("Assist").tag(3)
      }.pickerStyle(.segmented).padding(.horizontal)
      switch tab {
      case 1: QuickProposal(studio: studio)
      case 2: SharingPanel(studio: studio)
      case 3:
        NavigationStack {
          List {
            NavigationLink {
              RoughCutPanel(studio: studio)
            } label: {
              Label("Suggested rough cut", systemImage: "sparkles")
            }
            NavigationLink {
              PrivacyPanel(studio: studio)
            } label: {
              Label("Privacy review", systemImage: "eye.slash")
            }.disabled(studio.clips.isEmpty)
          }
        }
      default: BatchReview(studio: studio, close: { dismiss() })
      }
    }.preferredColorScheme(.dark).tint(Color.ice)
      #if os(macOS)
        .frame(minWidth: 540, idealWidth: 620, minHeight: 530, idealHeight: 715)
      #endif
  }
}

private struct BatchReview: View {
  @ObservedObject var studio: Studio
  let close: () -> Void
  @State private var input = ""
  @State private var chosen: Int?
  @State private var review: JoonBatch?
  @State private var issue = ""
  @State private var after = true
  @State private var useMarked = false
  var body: some View {
    Form {
      if let review {
        Section("Compare versions") {
          Picker("Version", selection: $after) {
            Text("Before").tag(false)
            Text("After").tag(true)
          }.pickerStyle(.segmented)
          ReviewPlayer(studio: after ? review.draft : studio, start: review.start).id(after)
          Text("Timeline · \(studio.lookup.end) → \(review.draft.lookup.end) frames")
            .monospacedDigit()
        }
        Section("Proposed order") {
          ForEach(review.details.indices, id: \.self) { i in Text("\(i+1). " + review.details[i]) }
          Button("Apply \(review.steps.count) edits") {
            if review.commit(to: studio) {
              close()
            } else {
              issue = ReviewError.stale.localizedDescription
            }
          }.disabled(studio.revision != review.revision)
          Button("Discard", role: .cancel) {
            self.review = nil
            issue = ""
          }
        }
      } else {
        Section {
          Picker("Target clip", selection: $chosen) {
            Text("Choose a clip").tag(Int?.none)
            ForEach(studio.clips) { c in
              Text("\(c.title) · \(c.track) · \(c.position)f").tag(Optional(c.id))
            }
          }
          if let range = studio.editing.selection {
            Toggle("Only frames \(range.lowerBound)–\(range.upperBound-1)", isOn: $useMarked)
            if useMarked {
              Text(
                "Choose one clip containing this interval and request a volume change or removal."
              ).font(.footnote)
            }
          }
          TextField("Describe an edit", text: $input, axis: .vertical).lineLimit(2...6)
          Button("Review request") {
            stage(marked: useMarked) { try JoonBatch.request(input, clipID: chosen, in: studio) }
          }
          Menu("Try an example") {
            ForEach(
              ["Trim 6 frames then mute", "Split in half", "Set volume to 75%", "Nudge left"],
              id: \.self
            ) { example in
              Button(example) { input = example }
            }
          }
          PasteButton(payloadType: String.self) { values in
            if !useMarked, let text = values.first { stage { try JoonBatch.decode(text) } }
          }.disabled(useMarked)
        } header: {
          Text("Local editing requests")
        } footer: {
          Text(
            "Choose the exact clip. Describe a trim, split, volume change, nudge or removal. Use “then” for a series, or paste an ordered array of proposals from a collaborator. Nothing is sent."
          )
        }
      }
      if !issue.isEmpty { Text(issue).foregroundStyle(.orange) }
    }.formStyle(.grouped).onAppear {
      if studio.clips.count == 1 { chosen = studio.clips.first?.id }
    }
  }
  private func stage(marked: Bool = false, _ build: () throws -> [Proposal]) {
    do {
      if marked && studio.editing.selection == nil { throw ReviewError.ambiguous }
      review = try JoonBatch(
        build(), studio: studio, interval: marked ? studio.editing.selection : nil)
      issue = ""
      after = true
    } catch { issue = error.localizedDescription }
  }
}

struct ReviewPlayer: View {
  let studio: Studio
  let start: Int
  @State private var player: AVPlayer?
  @State private var issue = ""
  @State private var frame = 0
  @State private var running = false
  @State private var playRequested = false
  var body: some View {
    Group {
      if studio.clips.isEmpty {
        Text("Empty timeline")
      } else if !issue.isEmpty {
        Text(issue)
      } else if let player {
        VideoPlayer(player: player)
      } else if studio.imported {
        #if os(macOS)
          if playRequested {
            ProgressView()
          } else {
            ZStack {
              if studio.needsCompositing {
                CompositePreview(studio: studio, frame: frame)
              } else {
                MediaPicture(frame: ReelFrame(frame, in: studio.clips, lookup: studio.lookup))
              }
              Button("Play", systemImage: "play.fill") { playRequested = true }
                .buttonStyle(.borderedProminent)
            }
          }
        #else
          ProgressView()
        #endif
      } else {
        VStack {
          MediaPicture(frame: ReelFrame(frame, in: studio.clips, lookup: studio.lookup))
          Button(running ? "Pause" : "Play sample") { running.toggle() }
        }
      }
    }.frame(height: 185).background(.black)
      .task(id: playRequested) {
        frame = min(start, max(0, studio.lookup.end - 1))
        guard studio.imported, !studio.clips.isEmpty else { return }
        #if os(macOS)
          guard playRequested else { return }
        #endif
        do {
          let item = try await CreatorRender.item(for: studio.clips, format: studio.format)
          try Task.checkCancellation()
          let p = try PreviewOutput.player(for: item)
          await p.seek(to: studio.rate.time(frame), toleranceBefore: .zero, toleranceAfter: .zero)
          guard !Task.isCancelled else { return }
          player = p
          if playRequested { p.play() }
        } catch { if !Task.isCancelled { issue = error.localizedDescription } }
      }
      .task(id: running) {
        while running {
          do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
          frame = (frame + 1) % max(1, studio.lookup.end)
        }
      }.onDisappear {
        player?.pause()
        player = nil
        playRequested = false
        running = false
      }
  }
}

private struct SharingPanel: View {
  @ObservedObject var studio: Studio
  @State private var anonymous = true
  @State private var transcript = false
  @State private var media = false
  @State private var busy = false
  @State private var file: URL?
  @State private var excerptHasAudio = true
  @State private var preview: AVPlayer?
  @State private var issue = ""
  @State private var text = ""
  @State private var task: Task<Void, Never>?
  var body: some View {
    Form {
      Section("What the collaborator receives") {
        Toggle("Anonymous clip names", isOn: $anonymous)
        Toggle("Include caption text", isOn: $transcript)
        Text(
          "Preview the exact JSON below. Spoken words can identify people even with anonymous names."
        ).foregroundStyle(.secondary)
        ScrollView {
          Text(verbatim: text).textSelection(.enabled).font(.caption.monospaced()).frame(
            maxWidth: .infinity, alignment: .leading)
        }.frame(height: 184)
        ShareLink(item: text) { Label("Share timeline", systemImage: "square.and.arrow.up") }
          .disabled(text.isEmpty)
      }
      if studio.imported {
        Section("Separate media excerpt") {
          Toggle("Prepare a media excerpt", isOn: $media).disabled(studio.editing.selection == nil)
          if let selection = studio.editing.selection {
            if media {
              Text(
                "This renders frames \(selection.lowerBound)–\(selection.upperBound-1), including the visible picture, audio mix and burned text. Clip anonymization does not obscure that content."
              )
              if busy {
                ProgressView()
              } else if let file {
                if let preview {
                  VideoPlayer(player: preview).frame(height: 168)
                } else {
                  Button("Play excerpt", systemImage: "play.fill") {
                    do {
                      let player = try PreviewOutput.player(
                        for: AVPlayerItem(url: file), hasAudio: excerptHasAudio)
                      issue = ""
                      preview = player
                      player.play()
                    } catch { issue = error.localizedDescription }
                  }
                }
                ShareLink(item: file) { Label("Share this excerpt", systemImage: "film") }
              } else {
                Button("Render for preview") { render(selection) }
              }
            }
          } else {
            Text("Mark an interval in Scene & range first.")
          }
        }
      }
      if !issue.isEmpty { Text(issue) }
    }.formStyle(.grouped)
      .task(id: "\(anonymous)-\(transcript)-\(studio.revision)") {
        text = ""
        do { text = try studio.handoff(anonymous: anonymous, transcript: transcript) } catch {
          issue = error.localizedDescription
        }
      }.onChange(of: media) { if !media { reset() } }
      .onChange(of: studio.playbackKey) { reset() }
      .onChange(of: studio.editing.selection) { reset() }
      .onDisappear(perform: reset)
  }
  private func reset() {
    task?.cancel()
    preview?.pause()
    preview = nil
    if let file { try? FileManager.default.removeItem(at: file) }
    file = nil
    busy = false
  }
  private func render(_ range: Range<Int>) {
    busy = true
    issue = ""
    let clips = studio.clips
    let format = studio.format
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      "Excerpt-\(UUID())." + ExportOptions.defaults(clips).container.rawValue)
    task = Task { @MainActor in
      do {
        try await MediaExport.write(clips, format: format, to: url, range: range) { _ in }
        #if os(macOS)
          let audio = try? await AVURLAsset(url: url).loadTracks(withMediaType: .audio)
        #endif
        if Task.isCancelled {
          try? FileManager.default.removeItem(at: url)
          return
        }
        file = url
        #if os(macOS)
          excerptHasAudio = audio?.isEmpty != true
        #else
          preview = try PreviewOutput.player(for: AVPlayerItem(url: url))
        #endif
      } catch { if !Task.isCancelled { issue = error.localizedDescription } }
      if !Task.isCancelled { busy = false }
    }
  }
}
