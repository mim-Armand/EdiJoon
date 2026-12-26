import Speech
import SwiftUI

enum SpeechCaptioning {
  struct Word {
    let value: String
    let start: Double
    let duration: Double
  }
  enum Failure: LocalizedError {
    case access, language, unavailable, noSpeech, local, changed
    var errorDescription: String? {
      switch self {
      case .access: String(localized: "Allow Speech Recognition for EdiJoon in Privacy & Security.")
      case .language:
        String(localized: "Choose a language supported by speech recognition on this device.")
      case .unavailable:
        String(localized: "Speech recognition is currently unavailable. Try again later.")
      case .noSpeech: String(localized: "No speech detected in this clip.")
      case .local:
        String(
          localized:
            "On-device recognition is unavailable for this language. Choose another language or explicitly allow Apple speech processing."
        )
      case .changed:
        String(localized: "The timeline changed. Start transcription again for this edit.")
      }
    }
  }

  static func cues(
    _ words: [Word], interval: Range<Int>, rate: FrameRate, speaker: String, language: String
  ) -> [TextOverlay] {
    var items = [TextOverlay]()
    var text = ""
    var first = 0.0
    var last = 0.0
    let compact = ["zh", "ja", "th"].contains(
      Locale(identifier: language).language.languageCode?.identifier ?? "")
    func flush() {
      guard !text.isEmpty else { return }
      let start = max(
        items.last?.end ?? interval.lowerBound,
        interval.lowerBound + Int((first * rate.fps).rounded()))
      let end = min(
        interval.upperBound, max(start + 1, interval.lowerBound + Int((last * rate.fps).rounded())))
      guard start < end else {
        text = ""
        return
      }
      var cue = TextOverlay.make(.caption, from: start, to: end, text: text)
      cue.language = language
      cue.speaker = speaker.isEmpty ? nil : speaker
      items.append(cue)
      text = ""
    }
    for word in words {
      guard word.start.isFinite, word.duration.isFinite, word.start >= 0, word.start <= 86400,
        word.duration >= 0, word.duration <= 86400
      else { continue }
      let token = word.value.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !token.isEmpty else { continue }
      if !text.isEmpty
        && (word.start - last >= 0.72 || word.start - first > 4 || text.count + token.count > 70)
      {
        flush()
      }
      if text.isEmpty {
        first = word.start
      } else if !compact && token.first?.isPunctuation != true {
        text += " "
      }
      text += token
      last = word.start + max(0.08, word.duration)
      if let punctuation = token.last, ".?!؟。！".contains(punctuation) { flush() }
    }
    flush()
    return items
  }

  // SFSpeechRecognitionTask documents this exact domain/code for a request
  // that contained no recognizable speech. A silent interval contributes no
  // cues. Transport, authorization and other recognition errors still fail.
  @MainActor
  static func chunk(_ recognize: () async throws -> [Word]) async throws -> [Word] {
    do {
      return try await recognize()
    } catch let error as NSError
      where error.domain == "kAFAssistantErrorDomain" && error.code == 1110
    {
      try Task.checkCancellation()
      return []
    }
  }

  @MainActor
  private static func recognize(_ url: URL, with recognizer: SFSpeechRecognizer, local: Bool)
    async throws -> [Word]
  {
    if local && !recognizer.supportsOnDeviceRecognition { throw Failure.local }
    let request = SFSpeechURLRecognitionRequest(url: url)
    request.requiresOnDeviceRecognition = local
    request.shouldReportPartialResults = false
    request.addsPunctuation = true
    let results = AsyncThrowingStream<[Word], Error> { continuation in
      let task = recognizer.recognitionTask(with: request) { result, error in
        if let error {
          continuation.finish(throwing: error)
        } else if let result, result.isFinal {
          let words = result.bestTranscription.segments.map {
            Word(value: $0.substring, start: $0.timestamp, duration: $0.duration)
          }
          continuation.yield(words)
          continuation.finish()
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
    for try await value in results { return value }
    throw CancellationError()
  }

  @MainActor static func make(
    clip: Clip, language: String, speaker: String, local: Bool,
    update: (Double) -> Void
  ) async throws -> [TextOverlay] {
    guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language)) else {
      throw Failure.language
    }
    guard !local || recognizer.supportsOnDeviceRecognition else { throw Failure.local }
    let allowed = await withCheckedContinuation { continuation in
      SFSpeechRecognizer.requestAuthorization { status in
        continuation.resume(returning: status == .authorized)
      }
    }
    try Task.checkCancellation()
    guard allowed else { throw Failure.access }
    guard recognizer.isAvailable else { throw Failure.unavailable }
    // Only the selected clip's used interval is rendered. No unrelated tracks,
    // handles, video, project paths or project metadata enter the speech request.
    var solo = clip
    solo.position = 0
    solo.trackMuted = false
    solo.mixScale = 1
    solo.gain = 1
    solo.pan = 0
    solo.fadeIn = 0
    solo.fadeOut = 0
    solo.crossfade = 0
    solo.audio = clip.audio.withoutEffects
    let clock = clip.rate
    let block = max(1, Int(50 * clock.fps))
    var result = [TextOverlay]()
    let sound = solo.timedAudioFrames
    for offset in stride(from: sound.lowerBound, to: sound.upperBound, by: block) {
      try Task.checkCancellation()
      let end = min(sound.upperBound, offset + block)
      let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        .appendingPathExtension("wav")
      defer { try? FileManager.default.removeItem(at: temp) }
      try await MediaExport.write(
        [solo], format: VideoFormat(rate: clock, size: CGSize(width: 1280, height: 720)),
        to: temp, options: ExportOptions(container: .wav), range: offset..<end
      ) { _ in }
      try Task.checkCancellation()
      let words = try await chunk {
        try await recognize(temp, with: recognizer, local: local)
      }
      let items = cues(
        words, interval: (clip.position + offset)..<(clip.position + end), rate: clock,
        speaker: speaker, language: language)
      result += items
      guard result.count <= 10000 else { throw CaptionError.count }
      update(Double(end) / Double(max(1, sound.upperBound)))
    }
    guard !result.isEmpty else { throw Failure.noSpeech }
    return result
  }
}

struct SubtitleLanguage: View {
  @Binding var choice: String
  var speech = false
  private static let all = Locale.availableIdentifiers.filter {
    let language = Locale(identifier: $0).language
    return language.languageCode != nil && language.region == nil
  }.sorted { label($0).localizedCaseInsensitiveCompare(label($1)) == .orderedAscending }
  private static let recognition = SFSpeechRecognizer.supportedLocales().map(\.identifier).sorted {
    label($0).localizedCaseInsensitiveCompare(label($1)) == .orderedAscending
  }
  static func label(_ key: String) -> String {
    key.isEmpty
      ? String(localized: "Unspecified") : Locale.current.localizedString(forIdentifier: key) ?? key
  }
  var body: some View {
    let ids = speech ? Self.recognition : Self.all
    Picker("Language", selection: $choice) {
      if !speech { Text("Unspecified").tag("") }
      if !choice.isEmpty && !ids.contains(choice) { Text(Self.label(choice)).tag(choice) }
      ForEach(ids, id: \.self) { key in Text(Self.label(key)).tag(key) }
    }
  }
}

struct SpeechCaptionPanel: View {
  @ObservedObject var studio: Studio
  let inserted: (String) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var id: Int?
  @State private var language = Locale.current.identifier
  @State private var speaker = ""
  @State private var network = false
  @State private var confirm = false
  @State private var progress = 0.0
  @State private var work: Task<Void, Never>?
  @State private var error: String?
  private var clips: [Clip] {
    studio.clips.filter {
      $0.hasAudio && $0.media?.isOffline == false && !$0.timedAudioFrames.isEmpty
    }
  }
  private var selected: Clip? { clips.first { $0.id == id } }
  private var device: Bool {
    SFSpeechRecognizer(locale: Locale(identifier: language))?.supportsOnDeviceRecognition == true
  }
  var body: some View {
    Form {
      if clips.isEmpty {
        Text("Import a recording with speech to generate editable captions.")
      } else {
        Section("Source") {
          Picker("Recording", selection: $id) {
            ForEach(clips) { clip in
              Text("\(clip.title) · \(stamp(Double(clip.position)/clip.rate.fps,rate:clip.rate))")
                .tag(Optional(clip.id))
            }
          }
          SubtitleLanguage(choice: $language, speech: true)
          TextField("Speaker name", text: $speaker)
          if speaker.utf8.count > 256 {
            Text("Use a shorter speaker name.").foregroundStyle(.orange)
          }
          Text(
            "Each cue starts with this speaker. Edit words and speaker names in Titles and captions."
          )
          .foregroundStyle(.secondary).font(.footnote)
        }.disabled(work != nil)
        Section {
          if device {
            Label("On-device transcription", systemImage: "lock.fill")
          } else {
            Toggle("Allow Apple speech processing for this take", isOn: $network)
          }
        } footer: {
          Text(
            device
              ? "This recording stays on your device."
              : "On-device recognition is unavailable for this language. Apple speech processing may send audio from the chosen clip to Apple."
          )
        }.disabled(work != nil)
        if let error { Text(error).foregroundStyle(.orange) }
        if work == nil {
          Button("Generate captions", systemImage: "captions.bubble") {
            if device { transcribe(local: true) } else { confirm = true }
          }.disabled(selected == nil || (!device && !network) || speaker.utf8.count > 256)
        } else {
          ProgressView("Transcribing", value: progress)
          Button("Cancel") {
            work?.cancel()
            work = nil
          }
        }
      }
    }.formStyle(.grouped).navigationTitle("Transcribe speech")
      .onAppear {
        id = clips.first { $0.id == studio.selectedClip?.id }?.id ?? clips.first?.id
        if let locale = SFSpeechRecognizer(locale: Locale.current)?.locale {
          language = locale.identifier
        }
      }
      .onChange(of: language) { network = false }
      .onChange(of: id) {
        network = false
        speaker = ""
      }
      .confirmationDialog("Allow Apple to process this clip’s audio?", isPresented: $confirm) {
        Button("Allow for this clip") { transcribe(local: false) }
      } message: {
        Text(
          "Audio from \(selected?.title ?? "the selected clip") may be sent to Apple for speech recognition."
        )
      }
      .onDisappear { work?.cancel() }
  }

  private func transcribe(local: Bool) {
    guard let clip = selected, local || network else { return }
    network = false
    progress = 0
    error = nil
    let project = studio.projectID
    let version = studio.revision
    let locale = language
    let name = speaker.trimmingCharacters(in: .whitespacesAndNewlines)
    work = Task {
      defer { if !Task.isCancelled { work = nil } }
      do {
        var values = try await SpeechCaptioning.make(
          clip: clip, language: locale, speaker: name, local: local
        ) { progress = $0 }
        try Task.checkCancellation()
        guard studio.projectID == project, studio.revision == version else {
          throw SpeechCaptioning.Failure.changed
        }
        guard studio.overlays.count + values.count <= 10000 else { throw CaptionError.count }
        if studio.overlays.contains(where: {
          $0.kind == .caption && $0.burn && $0.language != locale
        }) {
          for i in values.indices { values[i].burn = false }
        }
        guard studio.setOverlays(studio.overlays + values) else { throw CaptionError.timing }
        inserted(locale)
        dismiss()
      } catch is CancellationError {} catch {
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }
}
