import AVFoundation
import CutCore
import Testing

@testable import StudioApp

private func fadeURL(_ ext: String) -> URL {
  let root =
    ProcessInfo.processInfo.environment["EDIJOON_SCRATCH"]
    .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
  return root.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
}

/// Preserve all 60 picture frames but provide audio only on frames 9..<45.
private func movieWithShortSoundtrack(at url: URL) async throws -> MediaSource {
  let source = try await MediaFixtures.movie()
  let asset = AVMutableComposition()
  for type in [AVMediaType.video, .audio] {
    let tracks = try await source.asset.loadTracks(withMediaType: type)
    let track = try #require(tracks.first)
    let output = try #require(
      asset.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid))
    let frames = type == .audio ? 9..<45 : 0..<60
    let rate = FrameRate.standard
    let range = CMTimeRange(start: rate.time(frames.lowerBound), end: rate.time(frames.upperBound))
    try output.insertTimeRange(range, of: track, at: range.start)
  }
  let writer = try #require(
    AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough))
  try await writer.export(to: url, as: .mov)
  return try await MediaSource.open(url)
}

#if os(macOS)
  @Test func offlineCompactTrimKeepsFadesOnRecordedSound() async throws {
    let original = fadeURL("mov")
    let trimmed = fadeURL("mov")
    defer {
      try? FileManager.default.removeItem(at: original)
      try? FileManager.default.removeItem(at: trimmed)
    }
    let source = try await movieWithShortSoundtrack(at: original)
    try await CompactPlan.trimOnMac(
      source, frames: 3..<54, rate: .standard, to: trimmed, offlineAudio: true)
    let studio = Studio(independent: true, empty: true)
    try studio.importMedia([try await MediaSource.open(trimmed)])
    #expect(studio.clip.frames == 51)
    try #require(studio.clip.audioFrames == 6..<42)
    try #require(studio.setFade(id: studio.clip.id, kind: .fadeIn, frames: 6))
    try #require(studio.setFade(id: studio.clip.id, kind: .fadeOut, frames: 6))
    let cut = try await MediaComposer().build(studio.clips, format: studio.format)
    let edit = try #require(cut.audioPlan?.values.first?.first)
    let rate = FrameRate.standard
    #expect(edit.fadeIn == CMTimeRange(start: rate.time(6), end: rate.time(12)))
    #expect(edit.fadeOut == CMTimeRange(start: rate.time(36), end: rate.time(42)))
  }
#endif

@Test func shortSoundtrackFadesTrackActualAudibleFramesAndClearOnSilentTrims() async throws {
  let url = fadeURL("mov")
  defer { try? FileManager.default.removeItem(at: url) }
  let source = try await movieWithShortSoundtrack(at: url)
  let studio = Studio(independent: true)
  try studio.importMedia([source])
  let id = studio.clip.id
  try #require(studio.clip.audioFrames == 9..<45)
  #expect(PrecisionEdit(.fadeIn, index: 0, in: studio)?.boundary == 9)
  #expect(PrecisionEdit(.fadeOut, index: 0, in: studio)?.boundary == 45)
  #expect(studio.fadeLimit(id: id, kind: .fadeIn) == 36)
  try #require(studio.setFade(id: id, kind: .fadeIn, frames: 12))
  #expect(studio.fadeLimit(id: id, kind: .fadeOut) == 24)
  #expect(!studio.setFade(id: id, kind: .fadeOut, frames: 25))
  try #require(studio.setFade(id: id, kind: .fadeOut, frames: 6))
  let edit = try await MediaComposer().build(studio.clips, format: studio.format)
  let peaks = try await fadePeaks(edit.asset, mix: edit.audioMix)
  try #require(peaks[27] > 0.05)
  #expect(abs(peaks[14] / peaks[27] - 0.5) < 0.12)
  #expect(abs(peaks[42] / peaks[27] - 0.5) < 0.12)
  let trim = try #require(PrecisionEdit(.start, index: 0, in: studio))
  try #require(studio.applyPrecision(trim, value: 45))
  #expect(studio.clip.audioFrames.isEmpty)
  #expect(PrecisionEdit(.fadeIn, index: 0, in: studio) == nil)
  #expect(studio.clip.fadeIn == 0 && studio.clip.fadeOut == 0)
  #expect(!studio.setFade(id: id, kind: .fadeIn, frames: 1))
  studio.undo()
  #expect(studio.clip.fadeIn == 12 && studio.clip.fadeOut == 6)
  try #require(studio.place(id: id, layer: 0, at: 7))
  #expect(studio.clip.audioFrames == 16..<52)
}

@Test func rollAndRestoreConstrainCrossfadesInTheCurrentUndoStep() async throws {
  let url = fadeURL("mov")
  defer { try? FileManager.default.removeItem(at: url) }
  let source = try await movieWithShortSoundtrack(at: url)
  let studio = Studio(independent: true)
  try studio.importMedia([source])
  studio.seek(1)
  studio.split()
  let left = studio.clips[0].id
  let right = studio.clips[1].id
  try #require(studio.setFade(id: left, kind: .fadeIn, frames: 9))
  try #require(studio.setFade(id: right, kind: .fadeOut, frames: 3))
  #expect(studio.fadeLimit(id: left, kind: .crossfade) == 12)
  try #require(studio.setFade(id: left, kind: .crossfade, frames: 12))
  let roll = try #require(PrecisionEdit(.rollOut, index: 0, in: studio))
  try #require(studio.applyPrecision(roll, value: 40))
  #expect(studio.revision == roll.revision + 1)
  #expect(studio.clips[1].audioFrames == 40..<45)
  #expect(studio.clips[0].crossfade == 2)
  #expect(EJCutFades(studio.timeline, 0).crossfade == 2)
  studio.undo()
  #expect(studio.clips[0].crossfade == 12)
  studio.redo()
  #expect(studio.snapshotForSaving().clips[0].crossfade == 2)

  // A compatible replacement can keep the original picture length but
  // have less sound than the archived transition requested.
  let saved = studio.snapshotForSaving()
  var clips = saved.clips
  clips[0].crossfade = 12
  try studio.restore(
    ProjectSnapshot(
      clips: clips, format: saved.format, playhead: saved.playhead, selected: saved.selected,
      unmuteGains: saved.unmuteGains))
  #expect(!studio.canUndo && studio.clips[0].crossfade == 2)
  #expect(EJCutFades(studio.timeline, 0).crossfade == 2)
  let next = try #require(PrecisionEdit(.rollOut, index: 0, in: studio))
  try #require(studio.applyPrecision(next, value: 48))
  #expect(studio.clips[0].crossfade == 0 && studio.clips[1].fadeOut == 0)
  #expect(studio.clips[1].audioFrames.isEmpty)
  studio.undo()
  #expect(studio.clips[0].crossfade == 2 && studio.clips[1].fadeOut == 3)
}

@Test func fadeLimitsFollowOneSidedHandlesAndReplaceConflictingEdgesInOneUndo() async throws {
  let sound = try await MediaFixtures.audio()
  let studio = Studio(independent: true)
  try studio.importMedia([sound, sound])
  let left = studio.clips[0].id
  let right = studio.clips[1].id
  #expect(studio.fadeLimit(id: left, kind: .crossfade) == 0)
  #expect(!studio.setFade(id: left, kind: .crossfade, frames: 1))
  studio.select(0)
  studio.trim(10 / Studio.fps)
  #expect(studio.fadeLimit(id: left, kind: .crossfade) == 0)
  try #require(studio.place(id: right, layer: 1, at: 20))
  #expect(studio.fadeLimit(id: left, kind: .crossfade) == 10)
  #expect(studio.clips[0].crossfadeLead(into: studio.clips[1], frames: 10) == 0)
  try #require(studio.setFade(id: left, kind: .fadeOut, frames: 8))
  try #require(studio.setFade(id: right, kind: .fadeIn, frames: 6))
  let before = studio.clips
  try #require(studio.setFade(id: left, kind: .crossfade, frames: 10))
  #expect(studio.clips[0].fadeOut == 0 && studio.clips[1].fadeIn == 0)
  #expect(studio.fadeLimit(id: left, kind: .fadeIn) == 10)
  #expect(studio.fadeLimit(id: right, kind: .fadeOut) == 20)
  #expect(!studio.setFade(id: right, kind: .fadeOut, frames: 21))
  #expect(!studio.setFade(id: left, kind: .crossfade, frames: -1))
  studio.undo()
  #expect(studio.clips == before)
  studio.redo()
  #expect(studio.clips[0].crossfade == 10)
  try #require(studio.setFade(id: right, kind: .fadeIn, frames: 1))
  #expect(studio.clips[0].crossfade == 0)
}

@Test @MainActor func clipboardCopiesEdgeFadesWithoutTransplantingTheJoin() async throws {
  let studio = Studio(independent: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  studio.seek(1)
  studio.split()
  let id = studio.clips[0].id
  try #require(studio.setFade(id: id, kind: .fadeIn, frames: 4))
  try #require(studio.setFade(id: id, kind: .crossfade, frames: 12))
  let layout = RailLayout(design: .tandem, width: 600, height: 180, independent: true)
  let map = Skimmer().map(studio, .tandem, width: layout.width)
  let first = CGPoint(x: map.x(0.5), y: layout.rect(.audio, 0).midY)
  var range = try #require(ClipRange(point: first, layout: layout, map: map, studio: studio))
  range.adjust(.end, to: 29)
  try #require(studio.editRange(.copy, range))
  try #require(studio.paste(layer: 1, at: 0))
  #expect(studio.clip.fadeIn == 4)
  #expect(studio.clip.crossfade == 0)
  #expect(studio.clips[0].crossfade == 12)
  studio.undo()
  #expect(studio.clips.count == 2)
}

@Test func fadedProjectsUpgradeOnlyWhenNeededAndValidateJoinsBeforeOpening() async throws {
  let linked = fadeURL("edijoon")
  let portable = fadeURL("edijoonbundle")
  defer {
    try? FileManager.default.removeItem(at: linked)
    try? FileManager.default.removeItem(at: portable)
  }
  let studio = Studio(independent: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  studio.seek(1)
  studio.split()
  let original = studio.snapshotForSaving()
  func version(_ data: Data) throws -> Int? {
    (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["version"] as? Int
  }
  let v1 = try await ProjectFile.encode(original)
  let v2 = try await ProjectFile.savePortable(original, to: portable, updating: false)
  #expect(try version(v1) == 1)
  #expect(try version(v2) == 2)
  try v1.write(to: linked)
  for url in [linked, portable] {
    try studio.restore(try await ProjectFile.read(url))
    #expect(studio.clips.allSatisfy { $0.fadeIn == 0 && $0.fadeOut == 0 && $0.crossfade == 0 })
  }
  try #require(studio.setFade(id: studio.clips[0].id, kind: .fadeIn, frames: 3))
  try #require(studio.setFade(id: studio.clips[0].id, kind: .crossfade, frames: 9))
  try #require(studio.setFade(id: studio.clips[1].id, kind: .fadeOut, frames: 4))
  let faded = studio.snapshotForSaving()
  let v3 = try await ProjectFile.encode(faded)
  let v4 = try await ProjectFile.savePortable(
    faded, to: portable, updating: true, expectedManifest: v2)
  #expect(try version(v3) == 3)
  #expect(try version(v4) == 4)
  try v3.write(to: linked, options: .atomic)
  for url in [linked, portable] {
    try studio.restore(try await ProjectFile.read(url))
    #expect(studio.clips.map(\.fadeIn) == [3, 0])
    #expect(studio.clips.map(\.fadeOut) == [0, 4])
    #expect(studio.clips.map(\.crossfade) == [9, 0])
  }
  let json = try #require(JSONSerialization.jsonObject(with: v3) as? [String: Any])
  for invalid in [["fadeIn": -1], ["fadeOut": 1], ["crossfade": Int.max], ["frames": 29]] {
    var broken = json
    var edits = try #require(json["clips"] as? [[String: Any]])
    edits[0].merge(invalid) { _, new in new }
    broken["clips"] = edits
    let data = try JSONSerialization.data(withJSONObject: broken)
    #expect(throws: (any Error).self) { try ProjectFile.validateManifest(data, portable: false) }
  }
}

/// Peak per 30 fps bin, decoding both the preview mix and final AAC output.
private func fadePeaks(_ asset: AVAsset, mix: AVAudioMix? = nil) async throws -> [Float] {
  let tracks = try await asset.loadTracks(withMediaType: .audio)
  let reader = try AVAssetReader(asset: asset)
  let output = AVAssetReaderAudioMixOutput(
    audioTracks: tracks,
    audioSettings: [
      AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
      AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
      AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
    ])
  output.audioMix = mix
  try #require(reader.canAdd(output))
  reader.add(output)
  try #require(reader.startReading())
  var peaks = [Float](repeating: 0, count: 60)
  while let sample = output.copyNextSampleBuffer() {
    let start = Int((sample.presentationTimeStamp.seconds * 48_000).rounded())
    try sample.withAudioBufferList { buffers, _ in
      for buffer in buffers {
        guard let bytes = buffer.mData else { continue }
        let samples = bytes.assumingMemoryBound(to: Float.self)
        for i in 0..<(Int(buffer.mDataByteSize) / 8) {
          let frame = (start + i) / 1_600
          if peaks.indices.contains(frame) { peaks[frame] = max(peaks[frame], abs(samples[i * 2])) }
        }
      }
    }
  }
  try #require(reader.status == .completed)
  return peaks
}

@Test func boostedAudioRampsReachUnityAndFadeOutInPreviewAndExport() async throws {
  let studio = Studio(independent: true)
  try studio.importMedia([try await MediaFixtures.audio()])
  let unity = try await MediaComposer().build(studio.clips)
  let normal = try await fadePeaks(unity.asset, mix: unity.audioMix)
  studio.volume(1.5)
  try #require(studio.setFade(id: studio.clip.id, kind: .fadeIn, frames: 10))
  try #require(studio.setFade(id: studio.clip.id, kind: .fadeOut, frames: 10))
  let preview = try await MediaComposer().build(studio.clips)
  let url = fadeURL("m4a")
  defer { try? FileManager.default.removeItem(at: url) }
  try await MediaExport.write(studio.clips, format: nil, to: url) { _ in }
  let live = try await fadePeaks(preview.asset, mix: preview.audioMix)
  let encoded = try await fadePeaks(AVURLAsset(url: url))
  #expect(abs(live[15] - normal[15] * 1.5) < 0.02)
  for peaks in [live, encoded] {
    try #require(peaks[15] > 0.05)
    #expect(peaks[1] < peaks[15] * 0.3)
    #expect(peaks[28] < peaks[15] * 0.3)
    #expect(abs(peaks[4] / peaks[15] - 0.5) < 0.12)
    #expect(abs(peaks[25] / peaks[15] - 0.5) < 0.12)
  }
}

@Test func trueCrossfadeOverlapsSoundAcrossTheUnchangedPictureCut() async throws {
  let studio = Studio(independent: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  studio.seek(1)
  studio.split()
  let before = studio.program
  let first = studio.clips[0].id
  try #require(studio.setFade(id: first, kind: .crossfade, frames: 12))
  #expect(studio.program == before)
  #expect(studio.clips.map(\.frames) == [30, 30])
  let composer = MediaComposer()
  let joined = try await composer.build(studio.clips, format: studio.format)
  let combined = try await fadePeaks(joined.asset, mix: joined.audioMix)
  try #require(combined[10] > 0.05)
  for frame in 24..<36 {
    let ratio = combined[frame] / combined[10]
    #expect(
      abs(ratio - 1) < 0.1, "Frame \(frame), relative level \(ratio), peaks \(combined[22...37])")
  }
  // Mute the incoming clip. The outgoing audio must remain audible past
  // the picture cut, then fade to silence at the end of its handle.
  studio.select(1)
  studio.volume(0)
  let left = try await composer.build(studio.clips, format: studio.format)
  let url = fadeURL("mov")
  defer { try? FileManager.default.removeItem(at: url) }
  try await MediaExport.write(studio.clips, format: studio.format, to: url) { _ in }
  let movie = AVURLAsset(url: url)
  let duration = try await movie.load(.duration)
  #expect(abs(duration.seconds - 2) < 0.01)
  let live = try await fadePeaks(left.asset, mix: left.audioMix)
  let encoded = try await fadePeaks(movie)
  for peaks in [live, encoded] {
    try #require(peaks[10] > 0.05)
    #expect(abs(peaks[30] / peaks[10] - 0.5) < 0.12)
    #expect(abs(peaks[33] / peaks[10] - 0.25) < 0.12)
    #expect(peaks[40] < 0.001)
  }
}

@Test func sampleTimingMovesBothFadeEdgesWithSoundInPreviewAndExport() async throws {
  let studio = Studio(independent: true, empty: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  let id = studio.clip.id
  try #require(studio.setFade(id: id, kind: .fadeIn, frames: 10))
  try #require(studio.setFade(id: id, kind: .fadeOut, frames: 10))
  // Retain frames 12..<48 of the recording, then delay its sound by six frames.
  var mix = studio.clip.audio
  mix.precision = SampleTiming(delay: 9600, lower: 0.4, upper: 1.6)
  try #require(studio.setSound(mix, id: id))
  #expect(studio.clip.audioFrames == 18..<54)
  #expect(PrecisionEdit(.fadeIn, index: 0, in: studio)?.boundary == 18)
  #expect(PrecisionEdit(.fadeOut, index: 0, in: studio)?.boundary == 54)
  #expect(studio.fadeLimit(id: id, kind: .fadeOut) == 26)
  let preview = try await MediaComposer().build(studio.clips, format: studio.format)
  let live = try await fadePeaks(preview.asset, mix: preview.audioMix)
  let url = fadeURL("wav")
  defer { try? FileManager.default.removeItem(at: url) }
  try await MediaExport.write(
    studio.clips, format: studio.format, to: url, options: .init(container: .wav)
  ) { _ in }
  let encoded = try await fadePeaks(AVURLAsset(url: url))
  for peaks in [live, encoded] {
    try #require(peaks[35] > 0.05)
    #expect(peaks[16] < 0.001 && peaks[55] < 0.001)
    #expect(abs(peaks[22] / peaks[35] - 0.5) < 0.12)
    #expect(abs(peaks[49] / peaks[35] - 0.5) < 0.12)
  }
  mix.precision = SampleTiming(delay: -9600, lower: 0.4, upper: 0.9)
  try #require(studio.setSound(mix, id: id))
  #expect(studio.clip.audioFrames == 6..<21)
  #expect(studio.clip.fadeIn == 10 && studio.clip.fadeOut == 5)
  #expect(EJCutFades(studio.timeline, 0).fadeOut == 5)
  studio.undo()
  #expect(studio.clip.fadeOut == 10 && studio.clip.audioFrames == 18..<54)
}

@Test func syncAndSampleTrimsLimitBothCrossfadeHandlesWithoutChangingTheCut() async throws {
  let studio = Studio(independent: true, empty: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  studio.seek(1)
  studio.split()
  let first = studio.clips[0].id
  let second = studio.clips[1].id
  try #require(studio.setFade(id: first, kind: .crossfade, frames: 12))
  // Only three frames of the first recording remain after the join.
  var mix = studio.clips[0].audio
  mix.precision = SampleTiming(delay: 4800, lower: 0, upper: 1)
  try #require(studio.setSound(mix, id: first))
  #expect(studio.clips[0].crossfade == 12)
  #expect(studio.audibleWindows()[first] == 0..<33)
  #expect(studio.audibleWindows()[second] == 21..<60)
  // The second recording has two complete frames before the join.
  mix.precision = SampleTiming(delay: -3201, lower: 1, upper: 2)
  try #require(studio.setSound(mix, id: second))
  #expect(studio.fadeLimit(id: first, kind: .crossfade) == 5)
  #expect(studio.clips[0].crossfade == 5)
  #expect(studio.audibleWindows()[second] == 28..<60)
  #expect(studio.clips.map(\.frames) == [30, 30])
  studio.undo()
  #expect(studio.clips[0].crossfade == 12)
}

@Test func adjacentFadeInsAndRepeatedCrossfadesAvoidVolumeSpikes() async throws {
  let studio = Studio(independent: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  for boundary in [12, 27, 42] {
    studio.seek(Double(boundary) / Studio.fps)
    studio.split()
  }
  let composer = MediaComposer()
  try #require(studio.setFade(id: studio.clips[1].id, kind: .fadeIn, frames: 8))
  let faded = try await composer.build(studio.clips, format: studio.format)
  let peaks = try await fadePeaks(faded.asset, mix: faded.audioMix)
  try #require(peaks[10] > 0.05, "Levels \(peaks[0...20])")
  #expect(peaks[12] < peaks[10] * 0.2, "Levels \(peaks[0...20])")
  #expect(peaks[19] > peaks[10] * 0.9)
  for clip in studio.clips.dropLast() {
    try #require(studio.setFade(id: clip.id, kind: .crossfade, frames: 6))
  }
  let edit = try await composer.build(studio.clips, format: studio.format)
  let tracks = try await edit.asset.loadTracks(withMediaType: .audio)
  #expect(tracks.count == 2)
  let combined = try await fadePeaks(edit.asset, mix: edit.audioMix)
  for frame in 0..<60 {
    let ratio = combined[frame] / peaks[10]
    #expect(abs(ratio - 1) < 0.1, "Frame \(frame), relative level \(ratio)")
  }
}
