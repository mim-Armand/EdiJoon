import AVFoundation
import Testing

@testable import StudioApp

private func renderSamples(_ studio: Studio, master: MasterProfile? = nil) async throws -> [Float] {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString + ".wav")
  defer { try? FileManager.default.removeItem(at: url) }
  try await MediaExport.write(
    studio.clips, format: studio.format, to: url, options: .init(container: .wav), master: master
  ) { _ in }
  let sound = try AVAudioFile(forReading: url)
  let buffer = try #require(
    AVAudioPCMBuffer(
      pcmFormat: sound.processingFormat, frameCapacity: AVAudioFrameCount(sound.length)))
  try sound.read(into: buffer)
  let channel = try #require(buffer.floatChannelData?[0])
  return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
}

@Test func specialistSampleTimingSilencesExactSamplesAndKeepsVideoOnGrid() async throws {
  let studio = Studio(independent: true, empty: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  let original = try await renderSamples(studio)
  let clip = studio.clip
  var mix = clip.audio
  mix.precision = SampleTiming(delay: 7, lower: 11.0 / 48000, upper: 95950.0 / 48000)
  mix.bypass = true
  mix.points = [VolumePoint(second: 0, dB: -50)]
  mix.redact((12010.0 / 48000)..<(12028.0 / 48000))
  try #require(studio.setSound(mix, id: clip.id))
  let result = try await renderSamples(studio)
  try #require(original.count == 96000 && original.count == result.count)
  #expect(studio.clip.frames == 60)
  #expect(studio.clip.sourceOffset == 0)
  #expect(result.prefix(18).allSatisfy { abs($0) < 0.0001 })
  #expect(result.suffix(43).allSatisfy { abs($0) < 0.0001 })
  #expect(result[12017..<12035].allSatisfy { abs($0) < 0.0001 })
  for index in [18, 1001, 12016, 12035, 95881] {
    #expect(abs(result[index] - original[index - 7]) < 0.001)
  }
  mix.precision = SampleTiming(delay: -1)
  mix.clearRedactions()
  try #require(studio.setSound(mix, id: clip.id))
  let early = try await renderSamples(studio)
  #expect(abs(early[1200] - original[1201]) < 0.001)
}

@Test func specialistMasksMergeSurviveEffectsResetAndFollowCompactCopy() throws {
  var mix = CreatorAudioSettings(hum: .sixty)
  mix.precision = SampleTiming(delay: 1, lower: 1.1, upper: 2.5)
  mix.route = SoundRoute(bus: .dialogue, gain: 0.5)
  mix.redact(1.5..<1.75)
  mix.redact(1..<1.5)
  mix.redact(1.25..<1.6)
  mix.redact(2.0..<2.1)
  #expect(mix.redactedRanges == [1..<1.75, 2..<2.1])
  mix = mix.withoutEffects
  #expect(mix.hum == .off && mix.busGain == 0.5)
  #expect(mix.redactedRanges.count == 2)
  mix.offsetSpecialist(by: 1.5)
  #expect(mix.redactedRanges.first == 0..<0.25)
  #expect(mix.precision?.lower == 0 && mix.precision?.upper == 1)
  #expect(mix.isValid && mix.active)
  let encoded = try JSONEncoder().encode(mix)
  #expect(try JSONDecoder().decode(CreatorAudioSettings.self, from: encoded) == mix)
  mix.precision?.rate = 0
  #expect(!mix.isValid)
}

@Test func specialistBusesKeepStemsAlignedAndSeparateOnOneLane() async throws {
  let studio = Studio(independent: true, empty: true)
  try studio.importMedia([try await MediaFixtures.audio(), try await MediaFixtures.audio()])
  try #require(studio.routeSound(id: studio.clips[0].id, to: .dialogue))
  try #require(studio.routeSound(id: studio.clips[1].id, to: .music))
  try #require(studio.adjustBus(SoundRoute(bus: .dialogue, gain: 0.5)))
  let original = studio.clips
  let stems = studio.stemVersions()
  try #require(stems.count == 2)
  for (ticket, project) in stems {
    let copy = Studio(independent: true, empty: true)
    try copy.restore(project)
    try #require(copy.lookup.end == 60 && ticket.master == .pcm24)
    let samples = try await renderSamples(copy, master: ticket.master)
    try #require(samples.count == 96000)
    let first = samples.prefix(48000).map { abs($0) }.max() ?? 0
    let second = samples.suffix(48000).map { abs($0) }.max() ?? 0
    if ticket.title.contains("Dialogue") {
      #expect(abs(first - 0.125) < 0.002)
      #expect(second < 0.0001)
    } else {
      #expect(first < 0.0001)
      #expect(abs(second - 0.25) < 0.002)
    }
  }
  #expect(studio.clips == original)
  var track = studio.editing.tracks[studio.clip.layer]
  track.locked = true
  try #require(studio.updateTrack(track))
  #expect(!studio.adjustBus(SoundRoute(bus: .music, muted: true)))
}

@Test func specialistAngleWaveformsRequireDistinctMatch() {
  var peaks = [Float](repeating: 0, count: 360)
  for i in [31, 67, 93, 114, 165, 229, 265, 272, 312] { peaks[i] = Float(i % 13 + 3) / 18 }
  let left = AudioEnvelope(peaks: peaks, binsPerSecond: 120)
  let delayed = AudioEnvelope(
    peaks: Array(repeating: 0, count: 24) + peaks.map { $0 * 0.55 }, binsPerSecond: 120)
  let silent = AudioEnvelope(peaks: [Float](repeating: 0, count: 360), binsPerSecond: 120)
  #expect(AngleSync.waveform(left, duration: 3, delayed, length: 3.2, rate: .standard) == 6)
  #expect(AngleSync.waveform(delayed, duration: 3.2, left, length: 3, rate: .standard) == -6)
  #expect(AngleSync.waveform(left, duration: 3, silent, length: 3, rate: .standard) == nil)
  #expect(
    AngleSync.offsets(
      [1: "00:03:00:00", 2: "00:03:00:06"], sound: 1, angles: [1, 2], rate: .standard) == [
        1: 0, 2: -6,
      ])
  #expect(AngleSync.offsets([1: "00:03:00:60"], sound: 1, angles: [1, 2], rate: .standard) == nil)
}

@Test func specialistAnglesUseSharedIntervalAndContinuousSoundUndo() async throws {
  let studio = Studio(independent: true, empty: true)
  try studio.addMedia(
    [
      try await MediaFixtures.movie(), try await MediaFixtures.movie(),
      try await MediaFixtures.audio(),
    ], toLibraryOnly: true)
  let ids = studio.library.keys.sorted()
  let cut = try #require(
    AngleAssembly(
      studio: studio, angles: [ids[0], ids[1]], sound: ids[2], offsets: [ids[0]: -3, ids[1]: 2]))
  #expect(cut.interval == 3..<30)
  #expect(!cut.apply([0: ids[0], 27: ids[1]], to: studio))
  try #require(cut.apply([0: ids[0], 12: ids[1]], to: studio))
  let video = studio.clips.filter(\.hasVideo)
  let audio = studio.clips.filter(\.hasAudio)
  #expect(video.map(\.sourceOffset) == [0, 17])
  #expect(video.map(\.frames) == [12, 15])
  #expect(audio.count == 1 && audio.first?.art == ids[2])
  #expect(audio.first?.sourceOffset == 3 && audio.first?.frames == 27)
  let composition = try await MediaComposer().build(studio.clips, format: studio.format)
  let sound = try await composition.asset.loadTracks(withMediaType: .audio)
  #expect(sound.count == 1)
  studio.undo()
  #expect(studio.clips.isEmpty && studio.library.count == 3)
}

@Test func specialistTranscriptPreviewAndCommitKeepAllLayersAndAnchors() async throws {
  let studio = Studio(independent: true, empty: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  try #require(studio.placeVoiceover(try await MediaFixtures.audio(), at: 10))
  var state = studio.editing
  let captions = [
    TextOverlay.make(.caption, from: 0, to: 10, text: "A"),
    TextOverlay.make(.caption, from: 10, to: 20, text: "B"),
    TextOverlay.make(.caption, from: 30, to: 40, text: "C"),
    TextOverlay.make(.title, from: 5, to: 25, text: "Lower third"),
    TextOverlay.make(.credits, from: 0, to: 60, text: "Full length"),
  ]
  state.overlays = captions
  state.notes = [
    EditNote(
      kind: .clip, title: "B", detail: "", frame: 17, clipID: studio.clips[0].id, sourceFrame: 17)
  ]
  try #require(studio.setState(state))
  let original = studio.clips
  let order = try #require(TranscriptMap.moving(10..<20, before: 40, end: 60))
  let moved = try #require(studio.transcriptDraft(keeping: order))
  #expect(moved.lookup.end == 60)
  #expect(moved.overlays.first { $0.text == "B" }?.start == 30)
  #expect(moved.overlays.first { $0.text == "C" }?.start == 20)
  let titles = moved.overlays.filter { $0.kind == .title }
  #expect(titles.map { $0.start..<$0.end } == [5..<15, 30..<40])
  #expect(titles.first?.id == captions[3].id)
  #expect(moved.overlays.filter { $0.kind == .credits } == [captions[4]])
  #expect(moved.overlays.last == captions[4])
  let note = try #require(moved.editing.notes?.first)
  #expect(note.at(moved.clips) == 37)
  #expect(moved.clips.contains { $0.position == 30 && $0.sourceOffset == 10 && $0.hasVideo })
  #expect(moved.clips.contains { $0.position == 30 && $0.sourceOffset == 0 && !$0.hasVideo })
  let removed = try #require(studio.transcriptDraft(keeping: [0..<10, 20..<60]))
  #expect(removed.lookup.end == 50)
  #expect(removed.overlays.first { $0.text == "C" }?.start == 20)
  #expect(removed.editing.notes == nil)
  #expect(studio.clips == original)
  try #require(studio.applyScene(removed.clips, state: removed.editing))
  studio.undo()
  #expect(studio.clips == original)
  var track = studio.editing.tracks[0]
  track.locked = true
  try #require(studio.updateTrack(track))
  #expect(studio.transcriptDraft(keeping: [0..<10, 20..<60]) == nil)
}

@Test func specialistTranscriptRoomToneUsesSeparateTrackAndPreservesMusic() async throws {
  let studio = Studio(independent: true, empty: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  try #require(studio.placeVoiceover(try await MediaFixtures.audio(), at: 0))
  let id = studio.clips[0].id
  try #require(studio.routeSound(id: studio.clips[1].id, to: .music))
  try #require(studio.setOverlays([.make(.caption, from: 10, to: 20, text: "Replace")]))
  #expect(studio.roomToneDraft(replacing: 10..<20, with: id, sample: 8..<12) == nil)
  let preview = try #require(studio.roomToneDraft(replacing: 10..<20, with: id, sample: 0..<5))
  #expect(preview.lookup.end == 60)
  #expect(preview.overlays.isEmpty)
  #expect(preview.clips[0].audio.redactedRanges == [1.0 / 3.0..<2.0 / 3.0])
  #expect(preview.clips[1].audio.redactedRanges.isEmpty)
  #expect(preview.clips.filter { $0.audio.bus == .effects }.map(\.position) == [10, 15])
  #expect(studio.clips[0].audio.redactedRanges.isEmpty)
}

@Test func specialistReversePreservesPrivateRangesAndChangesDelayDirection() throws {
  let clip = Clip(id: 1, art: 0, title: "A", duration: 2, gain: 1, sourceStart: 4)
  var mix = CreatorAudioSettings()
  mix.precision = SampleTiming(delay: 8, lower: 4.25, upper: 5.5)
  mix.redact(3..<4.25)
  mix.redact(5..<5.5)
  mix.redact(7..<8)
  mix.retimeSpecialist(for: clip, duration: 1, reverse: true, ramp: nil)
  #expect(mix.redactedRanges == [0.25..<0.5, 0.875..<1.0])
  #expect(mix.precision == SampleTiming(delay: -4, lower: 0.25, upper: 0.875))
  #expect(mix.isValid)
}

@Test func specialistPrivacyWindowsIncludeBothSidesOfCrossfade() async throws {
  let studio = Studio(independent: true, empty: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  let original = studio.clip
  var left = original.portion(0..<30, id: original.id)
  let right = original.portion(30..<60, id: studio.nextClipID)
  left.crossfade = 8
  try #require(studio.applyScene([left, right], state: studio.editing, joins: [left.id: right.id]))
  let windows = studio.audibleWindows()
  #expect(windows[left.id] == 0..<34)
  #expect(windows[right.id] == 26..<60)
}

@Test func privacyBatchSilencesShiftedCrossfadeHandlesAndPreservesOtherSamples() async throws {
  let studio = Studio(independent: true, empty: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  studio.seek(1)
  studio.split()
  let first = studio.clips[0].id
  try #require(studio.setFade(id: first, kind: .crossfade, frames: 12))
  var mix = studio.clips[0].audio
  mix.precision = SampleTiming(delay: 4800, lower: 0, upper: 1)
  mix.redact(0.1..<0.2)
  try #require(studio.setSound(mix, id: first))
  // Overlapping captions across languages and duplicate review findings
  // must yield one mute on each side of the join, including both handles.
  let spans = [21..<24, 23..<27, 27..<31, 31..<33]
  let findings = (0..<10_000).map { i in
    PrivacyFinding(reason: "Private", range: spans[i % spans.count])
  }
  let draft = try studio.privacyDraft(findings)
  #expect(draft.clips[0].audio.redactedRanges.count == 2)
  #expect(draft.clips[1].audio.redactedRanges.count == 1)
  let samples = try await renderSamples(draft)
  try #require(samples.count == 96000)
  #expect(samples[(21 * 1600)..<(33 * 1600)].allSatisfy { abs($0) < 0.0001 })
  #expect(samples[(20 * 1600)..<(21 * 1600)].contains { abs($0) > 0.05 })
  #expect(samples[(33 * 1600)..<(34 * 1600)].contains { abs($0) > 0.05 })
  #expect(studio.clips[0].audio.redactedRanges == [0.1..<0.2])
  let missing = PrivacyFinding(
    reason: "Face", range: 0..<10, clipID: studio.nextClipID,
    rect: CGRect(x: 0, y: 0, width: 1, height: 1))
  #expect(throws: WorkshopError.self) { try studio.privacyDraft([missing]) }
}

@Test func specialistTranscriptSelectionSurvivesAChangedCueListWithoutRetargeting() async throws {
  let studio = Studio(independent: true, empty: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  let cues = [
    TextOverlay.make(.caption, from: 0, to: 10, text: "A"),
    TextOverlay.make(.caption, from: 10, to: 20, text: "B"),
    TextOverlay.make(.caption, from: 20, to: 30, text: "C"),
  ]
  try #require(studio.setOverlays(cues))
  #expect(TranscriptPassage(cues: [], index: 0, studio: studio) == nil)
  #expect(TranscriptPassage(cues: cues, index: 3, studio: studio) == nil)
  let passage = try #require(TranscriptPassage(cues: cues, index: 1, studio: studio))
  #expect(passage.isCurrent(in: studio))
  #expect(passage.lastIndex(through: -1) == 1)
  #expect(passage.lastIndex(through: 10_000) == 2)
  try #require(studio.setOverlays([cues[2]]))
  #expect(!passage.isCurrent(in: studio))
  #expect(passage.cues[passage.index].id == cues[1].id)
}

@Test func specialistTranscriptFlagsMovedAndRemovedFootageWithoutChangingPins() async throws {
  let studio = Studio(independent: true, empty: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  for frame in [4, 12, 25] {
    try #require(studio.comment("Check this", by: "Editor", version: "A", ink: [], at: frame))
  }
  let pins = studio.editing.workshop.feedback
  let kept = [0..<10, 20..<60]
  let map = try #require(TranscriptMap(keeping: kept, end: studio.lookup.end))
  let changes = map.affectedPins(in: studio)
  try #require(changes.count == 2)
  #expect(changes[0].original == 12)
  #expect(changes[0].revised == nil)
  #expect(changes[1].original == 25)
  #expect(changes[1].revised == 15)
  let draft = try #require(studio.transcriptDraft(keeping: kept))
  #expect(draft.editing.workshop.feedback == pins)
  #expect(studio.editing.workshop.feedback == pins)
}
