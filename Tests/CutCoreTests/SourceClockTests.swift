import AVFoundation
import Testing

@testable import StudioApp

@Test(arguments: [
  FrameRate(numerator: 24, denominator: 1),
  FrameRate(numerator: 25, denominator: 1),
  FrameRate(numerator: 50, denominator: 1),
  FrameRate(numerator: 60, denominator: 1),
  FrameRate(numerator: 120, denominator: 1),
  FrameRate(numerator: 24_000, denominator: 1001),
  FrameRate(numerator: 30_000, denominator: 1001),
  FrameRate(numerator: 60_000, denominator: 1001),
  FrameRate(numerator: 120_000, denominator: 1001),
])
func sourceClockRemainsExactThroughTheLastFrameOfALongEdit(rate: FrameRate) throws {
  let shortest = CMTime(value: 2 * Int64(rate.denominator), timescale: 2 * rate.numerator)
  let detected = try FrameRate.detected(nominal: Float(rate.fps), shortest: shortest)
  #expect(detected == rate)
  let fallback = try FrameRate.detected(nominal: Float(rate.fps), shortest: .invalid)
  #expect(fallback == rate)
  for frame in [0, 1, 1001, rate.frameLimit - 1] {
    let time = detected.time(frame)
    #expect(time.value == Int64(frame) * Int64(rate.denominator))
    #expect(time.timescale == rate.numerator)
    #expect(detected.frame(at: time) == frame)
    #expect(detected.time(frame + 1) - time == shortest)
  }
}

@Test func firstVideoRegridsEditedAudioAndUndoRestoresItsOriginalClock() async throws {
  let studio = Studio(motion: true, independent: true)
  let audio = try await MediaFixtures.audio()
  try studio.importMedia([audio])
  studio.seek(0.5)
  studio.split()
  studio.volume(0.25)
  let audioEdit = studio.clips
  let revision = studio.revision
  #expect(studio.format == nil && studio.rate == .standard)
  #expect(audioEdit.map(\.frames) == [15, 15])

  let rate = FrameRate(numerator: 24_000, denominator: 1001)
  let movie = try await MediaFixtures.movie(rate: rate, size: CGSize(width: 320, height: 180))
  try studio.importMedia([movie])
  let combined = studio.clips
  #expect(studio.revision == revision + 1)
  #expect(studio.rate == rate)
  #expect(combined.allSatisfy { $0.rate == rate })
  #expect(combined.map(\.frames) == [12, 12, 60])
  #expect(combined.map(\.position) == [0, 12, 0])
  #expect(combined.map(\.sourceOffset) == [0, 12, 0])
  #expect(combined.map(\.sourceFrames) == [24, 24, 60])
  #expect(combined.map(\.gain) == [1, 0.25, 1])
  studio.undo()
  #expect(studio.format == nil && studio.clips == audioEdit)
  studio.redo()
  #expect(studio.format == movie.format && studio.clips == combined)
}

@Test func slowerFirstVideoKeepsOneFrameAudioEditsAndContiguousSamples() async throws {
  let studio = Studio(motion: true, independent: true)
  try studio.importMedia([try await MediaFixtures.audio()])
  // Both 2 and 3 round to frame 2 at 24 fps. At the other end the
  // final three edits must have one frame each before the recording ends.
  for frame in [2, 3, 27, 28, 29] {
    studio.seek(Double(frame) / studio.rate.fps)
    studio.split()
  }
  let original = studio.clips
  try #require(original.map(\.frames) == [2, 1, 24, 1, 1, 1])
  let rate = FrameRate(numerator: 24, denominator: 1)
  let movie = try await MediaFixtures.movie(rate: rate, size: CGSize(width: 320, height: 180))
  try studio.importMedia([movie])
  let audio = studio.clips.dropLast()
  #expect(audio.map(\.id) == original.map(\.id))
  #expect(audio.map(\.position) == [0, 2, 3, 21, 22, 23])
  #expect(audio.map(\.sourceOffset) == audio.map(\.position))
  #expect(audio.map(\.frames) == [2, 1, 18, 1, 1, 1])
  studio.undo()
  #expect(studio.clips == original)
}

private func shortenedAudio(samples: AVAudioFrameCount) async throws -> MediaSource {
  let sound = try await MediaFixtures.audio()
  let url = sound.url.deletingLastPathComponent().appendingPathComponent("\(UUID()).wav")
  let input = try AVAudioFile(forReading: sound.url)
  let buffer = try #require(
    AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: samples))
  try input.read(into: buffer)
  let output = try AVAudioFile(forWriting: url, settings: input.fileFormat.settings)
  try output.write(from: buffer)
  output.close()
  return try await MediaSource.open(url)
}

@Test func slowerFirstVideoPreservesPartialLastAudioFrameAcrossAdjacentFiles() async throws {
  // At 48 kHz, 44,800 samples are exactly 28 frames at 30 fps but 22.4
  // frames at 24 fps. Rounding down would discard the last 800 samples.
  let audio = try await shortenedAudio(samples: 44_800)
  defer { try? FileManager.default.removeItem(at: audio.url) }
  let rate = FrameRate(numerator: 24, denominator: 1)
  let movie = try await MediaFixtures.movie(rate: rate, size: CGSize(width: 320, height: 180))
  let studio = Studio(motion: true, independent: true)
  try studio.importMedia([audio, audio])
  try #require(studio.clips.map(\.frames) == [28, 28])
  try studio.importMedia([movie])
  #expect(studio.clips.map(\.frames) == [23, 23, 60])
  #expect(studio.clips.map(\.position) == [0, 23, 0])
  let cut = try await MediaComposer().build(studio.clips, format: studio.format, exporting: true)
  let tracks = try await cut.asset.loadTracks(withMediaType: .audio)
  let track = try #require(tracks.last)
  let segments = try await track.load(.segments)
  let durations = segments.filter { !$0.isEmpty }.map { $0.timeMapping.source.duration }
  #expect(durations == Array(repeating: CMTime(value: 44_800, timescale: 48_000), count: 2))
}

@Test func regriddingAudioDropsOnlyThePaddingBeyondTheLastSample() async throws {
  // At 48 kHz, 47,000 samples fill 30 frames at 30 fps but only 59 at
  // 59.94 fps. Scaling the padded 30-frame extent would request 60.
  let audio = try await shortenedAudio(samples: 47_000)
  defer { try? FileManager.default.removeItem(at: audio.url) }
  let rate = FrameRate(numerator: 60_000, denominator: 1001)
  let movie = try await MediaFixtures.movie(rate: rate, size: CGSize(width: 320, height: 180))
  let studio = Studio(motion: true, independent: true)
  try studio.importMedia([audio])
  try #require(studio.clip.frames == 30 && audio.frameCount(at: rate) == 59)
  try studio.importMedia([movie])
  #expect(studio.clips.map(\.frames) == [59, 60])
  studio.undo()
  studio.seek(0.5)
  studio.split()
  try studio.importMedia([movie])
  #expect(studio.clips.map(\.sourceOffset) == [0, 30, 0])
  #expect(studio.clips.map(\.frames) == [30, 29, 60])
}

@Test func stepSplitAndTrimRespectFractionalSixtyFrameFootage() async throws {
  let rate = FrameRate(numerator: 60_000, denominator: 1001)
  let movie = try await MediaFixtures.movie(rate: rate, size: CGSize(width: 320, height: 180))
  let studio = Studio(motion: true, independent: true)
  try studio.importMedia([movie])
  try #require(studio.rate == rate && studio.lookup.end == 60)
  studio.seek(rate.time(36).seconds)
  studio.stepFrame(1)
  #expect(studio.playheadFrame == 37)
  #expect(abs(studio.frameTime - rate.time(37).seconds) < 1e-10)
  studio.stepFrame(-1)
  studio.split()
  #expect(studio.clips.map(\.frames) == [36, 24])
  #expect(studio.clip.sourceOffset == 36 && studio.clip.position == 36)
  studio.trim(rate.time(9).seconds)
  #expect(studio.clips.map(\.frames) == [36, 15])
  #expect(studio.clip.sourceOffset == 36)
  #expect(abs(studio.duration - rate.time(51).seconds) < 1e-10)
  studio.seek(studio.duration)
  #expect(studio.playheadFrame == 50)
}

@Test func removingTheFirstMovieKeepsMixedMediaTimingAndCanvas() async throws {
  let rate = FrameRate(numerator: 24, denominator: 1)
  let size = CGSize(width: 480, height: 270)
  let original = try await MediaFixtures.movie(rate: rate, size: size)
  let other = try await MediaFixtures.movie()
  let studio = Studio(motion: true, independent: true)
  try studio.importMedia([original, other])
  #expect(studio.clips.map(\.frames) == [60, 48])
  #expect(studio.clips.map(\.position) == [0, 60])
  studio.select(0)
  studio.remove()
  try #require(studio.clips.count == 1)
  #expect(studio.format == VideoFormat(rate: rate, size: size))
  #expect(studio.clips[0].media == other && studio.clips[0].position == 60)
  let cut = try await MediaComposer().build(studio.clips, format: studio.format, exporting: true)
  #expect(cut.videoComposition?.renderSize == size)
  #expect(cut.videoComposition?.frameDuration == rate.frameDuration)
  let tracks = try await cut.asset.loadTracks(withMediaType: .video)
  let track = try #require(tracks.first)
  let segments = try await track.load(.segments)
  let visible = try #require(segments.first { !$0.isEmpty })
  #expect(visible.timeMapping.target.start == rate.time(60))
  #expect(visible.timeMapping.source.duration == CMTime(value: 2, timescale: 1))
  #expect(visible.timeMapping.target.duration == visible.timeMapping.source.duration)
}

@Test func nativeExportExceedsPreviewResolutionAndRetainsTheSoundTrack() async throws {
  let size = CGSize(width: 2048, height: 1152)
  let rate = FrameRate(numerator: 25, denominator: 1)
  let source = try await MediaFixtures.movie(rate: rate, size: size)
  let studio = Studio(motion: true, independent: true)
  try studio.importMedia([source])
  studio.trim(rate.time(57).seconds)
  try #require(studio.lookup.end == 3)
  let preview = try await MediaComposer().build(studio.clips, format: studio.format)
  #expect(preview.videoComposition?.renderSize == CGSize(width: 1920, height: 1080))

  let url = source.url.deletingLastPathComponent().appendingPathComponent("\(UUID()).mov")
  defer { try? FileManager.default.removeItem(at: url) }
  try await MediaExport.write(studio.clips, format: studio.format, to: url) { _ in }
  let output = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
  let pictures = try await output.loadTracks(withMediaType: .video)
  let sound = try await output.loadTracks(withMediaType: .audio)
  let track = try #require(pictures.first)
  let format = try await VideoFormat.load(track)
  let range = try await track.load(.timeRange)
  #expect(format == VideoFormat(rate: rate, size: size))
  #expect(range.duration == rate.time(3))
  #expect(!sound.isEmpty)
}

@Test func unrepresentableCutsCannotBringTrimmedAudioBack() async throws {
  let studio = Studio(motion: true, independent: true)
  let audio = try await MediaFixtures.audio()
  try studio.importMedia([audio])
  for boundary in 10...20 {
    studio.seek(Double(boundary) / studio.rate.fps)
    studio.split()
  }
  studio.select(studio.clips.count - 1)
  studio.remove()
  studio.select(0)
  studio.remove()
  let original = studio.clips
  try #require(original.map(\.sourceOffset) == Array(10..<20))
  let frame = studio.playheadFrame
  let revision = studio.revision
  let movie = try await MediaFixtures.movie(
    rate: FrameRate(numerator: 24, denominator: 1), size: CGSize(width: 320, height: 180))
  #expect(throws: ImportError.changedRate) { try studio.importMedia([movie]) }
  #expect(studio.revision == revision && studio.playheadFrame == frame)
  #expect(studio.clips == original && studio.format == nil)
}
