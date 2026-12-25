import AVFoundation
import Testing

@testable import StudioApp

@Test func orderedBatchSkipsBadFilesAndUndoRestoresTheIllustratedReel() async throws {
  let movie = try await MediaFixtures.movie()
  let audio = try await MediaFixtures.audio()
  let urls = [
    movie.url, audio.url, URL(string: "https://example.invalid/sample.mp4")!, movie.url,
    movie.url.deletingLastPathComponent().appendingPathComponent("missing-file.mov"),
  ]
  let result = try await ImportBatch.read(urls) { _ in }
  #expect(result.sources.map(\.url) == [movie.url, audio.url, movie.url])
  #expect(result.failures.count == 2)
  let studio = Studio(motion: true, independent: true)
  let demo = studio.clips
  try studio.importMedia(result.sources)
  #expect(studio.revision == 1)
  #expect(studio.clips.map(\.position) == [0, 0, 60])
  #expect(studio.clips.map(\.layer) == [0, 1, 0])
  #expect(studio.program.compactMap(\.index) == [0, 2])
  #expect(studio.duration == 4)
  #expect(studio.snapshot.contains("hasAudio") && !studio.snapshot.contains(movie.url.path))
  let cut = studio.clips
  for frame in 0..<120 {
    #expect(studio.lookup.shot(frame, in: cut) == cut.shot(at: frame))
  }
  #expect(TrackRow(kind: .video, layer: 1).target(at: 1, in: cut) == nil)
  #expect(TrackRow(kind: .audio, layer: nil).target(at: 1, in: cut) == 1)
  studio.undo()
  #expect(studio.clips == demo && !studio.imported)
  studio.redo()
  #expect(studio.clips == cut)
  try studio.importMedia([audio])
  #expect(studio.clips.last?.position == 30)
  #expect(studio.playheadFrame == 30)
  #expect(studio.clip.media == audio)
  let revision = studio.revision
  #expect(throws: ImportError.self) { try studio.importMedia(Array(repeating: audio, count: 4096)) }
  #expect(studio.revision == revision && studio.clips.count == 4)
}

private func rangeIn(_ studio: Studio, _ frames: Range<Int>, kind: TrackKind) throws -> ClipRange {
  let layout = RailLayout(design: .tandem, width: 600, height: 220, independent: true)
  let map = TimelineMap(
    viewport: TimeViewport(),
    lens: TimeLens(width: layout.width, focus: nil, strength: 0, profile: 0),
    frames: studio.lookup.end)
  let point = CGPoint(
    x: map.x(Double(frames.lowerBound) + 0.5), y: layout.rect(kind, studio.clip.layer).midY)
  var range = try #require(ClipRange(point: point, layout: layout, map: map, studio: studio))
  range.tip = frames.upperBound - 1
  return range
}

@Test @MainActor func mediaClockPlaysOnlyTheRequestedRangeThenRewindsAndPauses() async throws {
  let player = MediaPlayback()
  defer { player.reset() }
  #expect(!player.player.isMuted && player.player.volume == 1)
  player.player.isMuted = true  // Keep automated tests silent.
  let studio = Studio(motion: true, independent: true)
  try studio.importMedia([try await MediaFixtures.audio()])
  #expect(studio.program.first?.index == nil && studio.clip.hasAudio && !studio.clip.hasVideo)
  let selection = try rangeIn(studio, 5..<20, kind: .audio)
  studio.playing = true
  await player.prepare(studio) { selection }
  try #require(player.active)
  #expect(player.player.currentItem?.forwardPlaybackEndTime == CMTime(value: 20, timescale: 30))
  let deadline = ContinuousClock.now + .seconds(7)
  var progressed = false
  while studio.playing && ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(15))
    if (6..<19).contains(studio.playheadFrame) { progressed = true }
  }
  #expect(player.problem == nil)
  #expect(progressed)
  #expect(!studio.playing && !player.active && studio.playheadFrame == 19)
  studio.seek(studio.duration)
  studio.playing = true
  player.play(studio, selection: nil)
  #expect(studio.playheadFrame == 0)
  studio.playing = false
  player.pause()
  studio.seek(0.3)
  try await Task.sleep(for: .milliseconds(100))
  #expect(studio.playheadFrame == 9 && player.player.rate == 0)
}

@Test func colorEffectRendersOnlyOnTheSelectedVideoFrames() async throws {
  let studio = Studio(motion: true, independent: true)
  let movie = try await MediaFixtures.movie()
  try studio.importMedia([movie])
  let range = try rangeIn(studio, 10..<20, kind: .video)
  try #require(studio.editRange(.look(.mono), range))
  let timeline = try await MediaComposer().build(studio.clips)
  let reader = try AVAssetReader(asset: timeline.asset)
  let tracks = try await timeline.asset.loadTracks(withMediaType: .video)
  let output = AVAssetReaderVideoCompositionOutput(
    videoTracks: tracks,
    videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
  output.videoComposition = timeline.videoComposition
  reader.add(output)
  try #require(reader.startReading())
  var grays: [Int] = []
  var total = 0
  while let sample = output.copyNextSampleBuffer() {
    let pixel = try #require(sample.imageBuffer)
    try #require(CVPixelBufferLockBaseAddress(pixel, .readOnly) == kCVReturnSuccess)
    defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
    let base = try #require(CVPixelBufferGetBaseAddress(pixel))
    let p = base.advanced(by: 90 * CVPixelBufferGetBytesPerRow(pixel) + 160 * 4)
      .assumingMemoryBound(to: UInt8.self)
    if max(p[0], p[1], p[2]) - min(p[0], p[1], p[2]) < 5 { grays.append(total) }
    total += 1
  }
  #expect(reader.status == .completed)
  #expect(total == 60 && grays == Array(10..<20))
}
