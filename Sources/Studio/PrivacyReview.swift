import SwiftUI
import Vision

struct PrivacyFinding: Identifiable, Sendable {
  var id = UUID()
  var reason: String
  var range: Range<Int>
  var clipID: Int?
  var rect: CGRect?
  var captionText: String?
  static func sensitive(_ text: String, keywords: [String]) -> Bool {
    if keywords.contains(where: { !$0.isEmpty && text.localizedCaseInsensitiveContains($0) }) {
      return true
    }
    return text.range(
      of:
        #"(?i)([\w.+-]+@[\w.-]+\.\w{2,}|(?:\d[ \-().]*){7}|\b(password|passcode|social security|my address|bank account|credit card|contraseña|domicilio)\b|رمز عبور|شماره حساب)"#,
      options: .regularExpression) != nil
  }
  static func scan(
    clip: Clip?, captions: [TextOverlay], keywords: [String], end: Int,
    progress: @escaping @Sendable (Double) async -> Void
  ) async throws -> [Self] {
    var findings = [Self]()
    for cue in captions where cue.kind == .caption && cue.start < end {
      try Task.checkCancellation()
      let text = cue.displayText
      guard sensitive(text, keywords: keywords) else { continue }
      findings.append(
        Self(
          reason: String(localized: "Possible private speech or caption"),
          range: cue.start..<min(end, cue.end), captionText: text))
    }
    guard let clip, clip.hasVideo, let source = clip.media, !source.isOffline else {
      return findings
    }
    let count = source.isStill ? 1 : min(24, max(1, Int(ceil(clip.duration * 2))))
    for n in 0..<count {
      try Task.checkCancellation()
      let low = clip.frames * n / count
      let high = clip.frames * (n + 1) / count
      guard high > low else { continue }
      guard
        let image = await StillFrames.shared.image(
          source: source, frame: clip.sourceOffset + (low + high) / 2, quality: .preview,
          rate: clip.rate)
      else { throw WorkshopError.source }
      let faces = VNDetectFaceRectanglesRequest()
      let text = VNRecognizeTextRequest()
      text.recognitionLevel = .fast
      text.usesLanguageCorrection = false
      try VNImageRequestHandler(cgImage: image).perform([faces, text])
      func add(_ rect: CGRect, _ label: String) {
        let top = CGRect(x: rect.minX, y: 1 - rect.maxY, width: rect.width, height: rect.height)
          .insetBy(dx: -0.035, dy: -0.035).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        if !top.isEmpty {
          findings.append(
            Self(
              reason: label, range: clip.position + low..<clip.position + high, clipID: clip.id,
              rect: top))
        }
      }
      for f in faces.results ?? [] { add(f.boundingBox, String(localized: "Possible face")) }
      for item in text.results ?? []
      where sensitive(item.topCandidates(1).first?.string ?? "", keywords: keywords) {
        add(item.boundingBox, String(localized: "Possible private text"))
      }
      await progress(Double(n + 1) / Double(count))
    }
    return findings
  }
}

extension Studio {
  func privacyDraft(_ findings: [PrivacyFinding]) throws -> Studio {
    let draft = try draftCut()
    var state = editing
    let muted = RoughSelect.merged(findings.filter { $0.rect == nil }.map(\.range))
    // The merged intervals have strictly increasing ends. Jump directly
    // to the first possible match for each caption or audio window.
    func firstMatch(_ start: Int) -> Int {
      muted.firstIndexAtOrAbove(start + 1) { $0.upperBound }
    }
    for i in state.overlays.indices where state.overlays[i].kind == .caption {
      let cue = state.overlays[i]
      let l = firstMatch(cue.start)
      if l < muted.count && muted[l].lowerBound < cue.end {
        state.overlays[i].speaker = nil
        state.overlays[i].text = String(localized: "[redacted]")
      }
    }
    for item in findings {
      guard let rect = item.rect else { continue }
      guard let id = item.clipID, let index = lookup.index(of: id) else {
        throw WorkshopError.stale
      }
      let c = clips[index]
      guard c.hasVideo, c.interval.clamped(to: item.range) == item.range else {
        throw WorkshopError.stale
      }
      guard unlocked(c.layer) else { throw WorkshopError.locked }
      let start = c.sourceStart + Double(item.range.lowerBound - c.position) / rate.fps
      let end = c.sourceStart + Double(item.range.upperBound - c.position) / rate.fps
      guard
        state.items[c.id, default: ClipOptions()].picture.addPrivacyBlur(
          rect: rect, start: start, end: end)
      else { throw WorkshopError.invalid }
    }
    if !muted.isEmpty {
      let windows = audibleWindows()
      for c in clips where c.hasAudio {
        guard let frames = windows[c.id] else { continue }
        var spans = [Range<Double>]()
        for range in muted[firstMatch(frames.lowerBound)...] {
          if range.lowerBound >= frames.upperBound { break }
          guard unlocked(c.layer) else { throw WorkshopError.locked }
          let span = range.clamped(to: frames)
          let start =
            c.sourceStart + Double(span.lowerBound - c.position) / rate.fps - c.audio.delaySeconds
          let stop =
            c.sourceStart + Double(span.upperBound - c.position) / rate.fps - c.audio.delaySeconds
          if stop > 0 && start < 86400 { spans.append(start..<stop) }
        }
        guard !spans.isEmpty else { continue }
        guard state.items[c.id, default: ClipOptions()].audio.redact(spans) else {
          throw WorkshopError.invalid
        }
      }
    }
    guard draft.setState(state) else { throw WorkshopError.invalid }
    return draft
  }
}

struct PrivacyPanel: View {
  @ObservedObject var studio: Studio
  @State private var restore = false
  @State private var keywords = ""
  @State private var findings = [PrivacyFinding]()
  @State private var selected = Set<UUID>()
  @State private var message = ""
  @State private var stamp: EditStamp?
  @State private var job: Task<Void, Never>?
  @State private var progress = 0.0
  @State private var draft: Studio?
  @State private var start = 0
  private func scan() {
    let check = EditStamp(studio)
    let terms = keywords.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    message = ""
    progress = 0
    draft = nil
    selected = []
    findings = []
    job = Task { @MainActor in
      defer { job = nil }
      do {
        let hits = try await PrivacyFinding.scan(
          clip: studio.selectedClip, captions: studio.overlays, keywords: terms,
          end: studio.lookup.end
        ) { p in await MainActor.run { progress = p } }
        try Task.checkCancellation()
        guard check == EditStamp(studio) else { throw WorkshopError.stale }
        stamp = check
        findings = hits
        message =
          hits.isEmpty
          ? String(
            localized: "No suggestions from these samples. Check the entire cut before sharing.")
          : ""
      } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }
  }
  private func manual(_ sound: Bool) {
    guard let range = studio.editing.selection else { return }
    stamp = EditStamp(studio)
    var item = PrivacyFinding(reason: String(localized: "Mute all tracks"), range: range)
    if !sound, let c = studio.selectedClip {
      guard c.hasVideo, range.overlaps(c.interval) else {
        message = WorkshopError.interval.localizedDescription
        return
      }
      item = PrivacyFinding(
        reason: String(localized: "Blur full frame"), range: range.clamped(to: c.interval),
        clipID: c.id, rect: CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    findings.insert(item, at: 0)
    selected.insert(item.id)
    draft = nil
  }
  var body: some View {
    Form {
      Section {
        if let clip = studio.selectedClip { Text(clip.title).lineLimit(1) }
        TextField("Optional private words, comma separated", text: $keywords)
        if job == nil {
          Button("Scan on this device", systemImage: "viewfinder", action: scan)
          if studio.editing.selection != nil {
            Button("Mute and redact marked range") { manual(true) }
            Button("Blur marked range in selected shot") { manual(false) }.disabled(
              studio.selectedClip?.hasVideo != true)
          }
        } else {
          ProgressView(value: progress)
          Button("Cancel", role: .cancel) { job?.cancel() }
        }
      } footer: {
        Text(
          "Checks up to 24 frames in one shot and searches all captions. Speech needs a transcript. Faces and words can be missed. Use tracking for movement and verify the finished export. Project copies still contain the original media."
        )
      }
      if let c = studio.selectedClip, !c.audio.redactedRanges.isEmpty {
        Section {
          Button("Restore muted audio in this shot…", role: .destructive) { restore = true }
            .disabled(!studio.unlocked(c.layer) || job != nil)
            .confirmationDialog(
              "Remove all audio redactions in this shot?", isPresented: $restore,
              titleVisibility: .visible
            ) {
              Button("Restore audio", role: .destructive) {
                var mix = c.audio
                mix.clearRedactions()
                if !studio.setSound(mix, id: c.id) {
                  message = WorkshopError.invalid.localizedDescription
                }
              }
            }
        } footer: {
          Text(
            "Restores the original speech. Use Undo or edit the caption to restore replaced text.")
        }
      }
      if !message.isEmpty { Text(message) }
      if !selected.isEmpty {
        Section {
          if let draft {
            ReviewPlayer(studio: draft, start: start).id(ObjectIdentifier(draft))
            Button("Apply selected redactions") {
              guard stamp == EditStamp(studio), studio.setState(draft.editing) else {
                message = WorkshopError.stale.localizedDescription
                return
              }
              message = String(
                localized: "Redactions applied. Undo restores all affected clips and captions.")
            }
          } else {
            Button("Preview selected changes") {
              do {
                guard stamp == EditStamp(studio) else { throw WorkshopError.stale }
                let hits = findings.filter { selected.contains($0.id) }
                start = hits.map(\.range.lowerBound).min() ?? 0
                draft = try studio.privacyDraft(hits)
                message = ""
              } catch { message = error.localizedDescription }
            }
          }
        } footer: {
          Text(
            "Mutes replace overlapping captions in every language and silence all audio tracks in this cut. Other cuts keep their original content. Picture suggestions blur only the indicated interval. Up to 32 regions per shot."
          )
        }
      }
      ForEach(findings) { item in
        Toggle(
          isOn: Binding(
            get: { selected.contains(item.id) },
            set: { value in
              if value { selected.insert(item.id) } else { selected.remove(item.id) }
              draft = nil
            })
        ) {
          VStack(alignment: .leading) {
            Text(item.reason).font(.headline)
            Text(
              CreatorClock.display(item.range.lowerBound, rate: studio.rate) + " – "
                + CreatorClock.display(item.range.upperBound, rate: studio.rate)
            ).font(.caption.monospacedDigit())
            if let text = item.captionText { Text(text).lineLimit(3) }
            if let rect = item.rect, let c = studio.selectedClip, let source = c.media {
              PrivacyThumbnail(
                source: source, rate: c.rate,
                frame: c.sourceOffset + item.range.lowerBound - c.position + item.range.count / 2,
                rect: rect
              ).frame(maxHeight: 112)
            }
          }
        }
      }
    }.formStyle(.grouped).navigationTitle("Privacy review").onDisappear { job?.cancel() }
      .onChange(of: studio.playbackKey) {
        job?.cancel()
        findings = []
        selected = []
        draft = nil
      }
  }
}

private struct PrivacyThumbnail: View {
  let source: MediaSource, rate: FrameRate, frame: Int, rect: CGRect
  @State private var still: CGImage?
  var body: some View {
    Group {
      if let still {
        Image(decorative: still, scale: 1).resizable().scaledToFit().overlay {
          GeometryReader { g in
            Rectangle().stroke(.yellow, lineWidth: 2).frame(
              width: g.size.width * rect.width, height: g.size.height * rect.height
            )
            .position(x: rect.midX * g.size.width, y: rect.midY * g.size.height)
          }
        }.environment(\.layoutDirection, .leftToRight)
      } else {
        ProgressView()
      }
    }.task {
      still = await StillFrames.shared.image(
        source: source, frame: frame, quality: .preview, rate: rate)
    }
  }
}
