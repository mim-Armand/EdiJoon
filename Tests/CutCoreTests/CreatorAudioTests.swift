import AVFoundation
import Testing

@testable import StudioApp

@Test func creatorAudioDuckingMergesBreathsAndKeepsRampsEditable() {
  let points = CreatorAudioSettings.duck([1..<2, 2.15..<3, 4.25..<6], in: 0..<5, by: 12)
  #expect(points.count == 7)
  #expect(points[1] == VolumePoint(second: 1, dB: -12))
  #expect(points[2] == VolumePoint(second: 3, dB: -12))
  var edit = CreatorAudioSettings(points: points)
  edit.put(VolumePoint(second: 1.01, dB: -6), tolerance: 0.02)
  #expect(edit.points[1].dB == -6 && edit.points.count == 7)
  #expect(edit.isValid)
  edit.points.append(VolumePoint(second: .infinity, dB: 0))
  #expect(!edit.isValid)
}

@Test func creatorAudioFiltersRemoveHumAndLimitSamples() {
  var settings = CreatorAudioSettings()
  settings.hum = .sixty
  settings.limit = true
  var filter = VoiceProcessor(settings, rate: 48000)
  var peak = 0.0
  for i in 0..<48000 {
    let x = sin(Double(i) * 2 * .pi * 60 / 48000)
    let y = filter.process(x, gain: 1)
    if i >= 36000 { peak = max(peak, abs(y)) }
  }
  #expect(peak < 0.001)
  #expect(abs(filter.process(3, gain: 1)) <= 0.892)
}

@Test func creatorAudioCurveChangesRealSamplesAndBypassRestoresOriginal() async throws {
  let studio = Studio(independent: true, empty: true)
  try studio.importMedia([try await MediaFixtures.audio()])
  let reader = MeterReader()
  func peak(_ bin: Int) async throws -> Float {
    let window = try await reader.read(studio.clips, key: studio.playbackKey, start: 0)
    return window.levels(at: bin)[MeterWindow.master]?.louder ?? -1
  }
  let original = try await peak(15)
  try #require(original > 0.05)
  var settings = CreatorAudioSettings(points: [
    .init(second: 0, dB: 0), .init(second: 0.1, dB: -12), .init(second: 0.8, dB: -12),
  ])
  let id = studio.clip.id
  try #require(studio.setSound(settings, id: id))
  let processed = try await peak(15)
  #expect(abs(processed / original - 0.251) < 0.02)
  settings.bypass = true
  try #require(studio.setSound(settings, id: id))
  let bypass = try await peak(15)
  #expect(abs(bypass - original) < 0.01)
  studio.undo()
  #expect(studio.clip.audio.active)
}

@Test func creatorAudioVoiceoverPublishesOneUndoAndMeasuresAudio() async throws {
  let studio = Studio(independent: true, empty: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  let audio = try await MediaFixtures.audio()
  let before = studio.clips
  let lanes = studio.editing.tracks
  try #require(studio.placeVoiceover(audio, at: 10))
  #expect(studio.clips.last?.position == 10)
  #expect(studio.editing.tracks.last?.content == .sound)
  studio.undo()
  #expect(studio.clips == before)
  #expect(studio.editing.tracks == lanes)
  studio.redo()
  #expect(studio.clips.count == before.count + 1)
  let measurement = try await MixAnalyzer().analyze(studio.clips)
  let value = try #require(measurement.loudness)
  let gain = try #require(measurement.suggestedGain(value - 6, current: 1))
  #expect(abs(gain - 0.501) < 0.01)
  #expect(!measurement.voice.isEmpty)
}

@Test func creatorAudioSpeechCueAndLanguageTracks() throws {
  let cues = SpeechCaptioning.cues(
    [
      .init(value: "سلام", start: 0, duration: 0.9),
      .init(value: "دنیا!", start: 1, duration: 0.2),
      .init(value: "خوش آمدید", start: 1.5, duration: 1),
      .init(value: "unusable", start: .nan, duration: 1),
    ], interval: 100..<160, rate: .standard, speaker: "مهسا", language: "fa")
  try #require(cues.count == 2)
  #expect(cues[0].start == 100 && cues[0].end == 136 && cues[1].end == 160)
  #expect(cues[0].text == "سلام دنیا!")
  var first = cues[0]
  first.rtl = true
  #expect(TextStamp(first, canvas: CGSize(width: 640, height: 360)) != nil)
  #expect(CaptionFile.encode(cues, format: .vtt, rate: .standard).contains("مهسا"))
  var other = cues[1]
  other.language = "en"
  #expect(CaptionFile.merge(first, other) == nil)
}

@Test @MainActor func creatorAudioSilentSpeechChunksPreserveWordsAndReportFailures() async throws {
  let domain = "kAFAssistantErrorDomain"
  var words = [SpeechCaptioning.Word(value: "Before.", start: 0, duration: 1)]
  words += try await SpeechCaptioning.chunk { throw NSError(domain: domain, code: 1110) }
  words += try await SpeechCaptioning.chunk { [.init(value: "After.", start: 100, duration: 1)] }
  let cues = SpeechCaptioning.cues(
    words, interval: 0..<3100, rate: .standard, speaker: "", language: "en")
  #expect(cues.map(\.displayText) == ["Before.", "After."])
  #expect(cues.last?.start == 3000)
  #expect(cues.first?.speaker == nil)
  for failure in [
    NSError(domain: domain, code: 1101), NSError(domain: domain, code: 1700),
    NSError(domain: NSURLErrorDomain, code: 1110),
  ] {
    do {
      _ = try await SpeechCaptioning.chunk { throw failure }
      Issue.record("Speech failure was incorrectly treated as silence")
    } catch {
      #expect((error as NSError) == failure)
    }
  }
}

@Test func creatorAudioCaptionFilesExportOnlySelectedTrack() {
  var english = TextOverlay.make(.caption, from: 0, to: 30, text: "Hello")
  english.language = "en"
  english.burn = false
  var spanish = TextOverlay.make(.caption, from: 0, to: 30, text: "Hola")
  spanish.language = "es"
  let untagged = TextOverlay.make(.caption, from: 0, to: 30, text: "Bonjour")
  let items = [
    english, spanish, untagged, TextOverlay.make(.title, from: 0, to: 30, text: "Title"),
  ]
  #expect(CaptionFile.track(items, language: "") == [untagged])
  for format in CaptionFile.Format.allCases {
    let file = CaptionFile.encode(
      CaptionFile.track(items, language: "en"), format: format, rate: .standard)
    #expect(file.contains("Hello"))
    #expect(!file.contains("Hola") && !file.contains("Bonjour") && !file.contains("Title"))
  }
}

@Test func creatorAudioTrimmedClipKeepsVolumeCurveAtSourceTime() async throws {
  let studio = Studio(independent: true, empty: true)
  try studio.importMedia([try await MediaFixtures.audio()])
  var c = studio.clip
  c.sourceStart = 0.25
  c.position = Int((0.1 * c.rate.fps).rounded())
  c.duration = 0.45
  let original = try await MixAnalyzer().analyze([c])
  c.audio.points = [
    .init(second: 0, dB: 0), .init(second: 0.2, dB: -12), .init(second: 0.8, dB: -12),
  ]
  let changed = try await MixAnalyzer().analyze([c])
  #expect(original.peak > 0.05)
  #expect(abs(changed.peak / original.peak - 0.251) < 0.02)
  c.gain = 1.5
  let boosted = try await MixAnalyzer().analyze([c])
  #expect(abs(boosted.peak / changed.peak - 1.5) < 0.02)
}
