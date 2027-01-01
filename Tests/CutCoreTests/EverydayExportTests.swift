import AVFoundation
import Testing

@testable import StudioApp

private func output(_ ext: String) -> URL {
  let root =
    ProcessInfo.processInfo.environment["EDIJOON_SCRATCH"].map {
      URL(fileURLWithPath: $0, isDirectory: true)
    } ?? FileManager.default.temporaryDirectory
  return root.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
}

@Test func exportSelectionCrossesCutsAtCustomSizeAndCadence() async throws {
  let studio = Studio(independent: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  studio.seek(1)
  studio.split()
  let url = output("mp4")
  defer { try? FileManager.default.removeItem(at: url) }
  let settings = ExportOptions(
    container: .mp4, codec: .h264, size: .hd, cadence: .film, quality: .small)
  try await MediaExport.write(
    studio.clips, format: studio.format, to: url,
    options: settings, range: 7..<38
  ) { _ in }
  let file = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
  let track = try #require(try await file.loadTracks(withMediaType: .video).first)
  let (size, fps, descriptions) = try await track.load(
    .naturalSize, .nominalFrameRate, .formatDescriptions)
  #expect(size == CGSize(width: 1280, height: 720))
  #expect(abs(fps - 24) < 1)
  let duration = try await file.load(.duration)
  #expect(abs(duration.seconds - 31.0 / 30) < 0.001)
  let codec = try #require(descriptions.first)
  #expect(CMFormatDescriptionGetMediaSubType(codec) == kCMVideoCodecType_H264)
}

@Test func markedExportsRejectStaleSceneHandlesOnlyWhereTheyContribute() async throws {
  let studio = Studio(independent: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  studio.seek(1)
  studio.split()
  var clips = studio.clips
  clips[0].staleScene = true
  clips[0].picture.transition = .dissolve
  clips[0].picture.transitionFrames = 12
  clips[0].crossfade = 6
  func check(_ range: Range<Int>, _ type: ExportOptions.Container) async -> Bool {
    let report = await ExportCheck.inspect(
      clips, format: studio.format, options: .init(container: type), range: range)
    return report.issues.contains(WorkshopError.sceneRefresh.localizedDescription)
  }
  #expect(await check(30..<33, .wav))
  #expect(await check(33..<36, .mov))
  let png = await ExportCheck.inspect(
    clips, format: studio.format, options: MasterProfile.png.options, range: 33..<36, master: .png)
  #expect(png.issues.contains(WorkshopError.sceneRefresh.localizedDescription))
  let snapshot = ProjectSnapshot(
    clips: clips, format: studio.format, playhead: 34, selected: 1, unmuteGains: [1, 1])
  for full in [true, false] {
    await #expect(throws: WorkshopError.self) {
      try await CreatorRender.image(snapshot, full: full)
    }
  }
  #expect(await !check(33..<36, .wav))
  #expect(await !check(36..<60, .mov))
  clips[0].staleScene = false
  clips[1].staleScene = true
  #expect(await check(27..<30, .wav))
  #expect(await check(24..<27, .mov))
  #expect(await !check(24..<27, .wav))
  #expect(await !check(0..<24, .mov))
}

@Test func audioOnlyMovieRangeExportsStereoPCMAndRoundTripsPan() async throws {
  let studio = Studio(independent: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  var track = studio.editing.tracks[0]
  track.pan = -0.75
  track.gain = 0.8
  try #require(studio.updateTrack(track))
  try #require(studio.setMasterGain(0.5))
  let url = output("wav")
  defer { try? FileManager.default.removeItem(at: url) }
  try await MediaExport.write(
    studio.clips, format: studio.format, to: url,
    options: ExportOptions(container: .wav, sampleRate: 44_100),
    range: 15..<45
  ) { _ in }
  let file = AVURLAsset(url: url)
  let video = try await file.loadTracks(withMediaType: .video)
  #expect(video.isEmpty)
  let sound = try AVAudioFile(forReading: url)
  #expect(sound.processingFormat.channelCount == 2 && sound.processingFormat.sampleRate == 44_100)
  #expect(abs(sound.length - 44_100) < 4)
  let samples = try #require(
    AVAudioPCMBuffer(pcmFormat: sound.processingFormat, frameCapacity: 4096))
  try sound.read(into: samples)
  let channels = try #require(samples.floatChannelData)
  let peaks = (0..<2).map { channel in
    UnsafeBufferPointer(start: channels[channel], count: Int(samples.frameLength)).reduce(Float(0))
    { max($0, abs($1)) }
  }
  #expect(abs(peaks[0] - 0.10) < 0.005)
  #expect(abs(peaks[1] - 0.025) < 0.005)

  // Read the stereo result back through the stereo balance path.
  let other = Studio(independent: true)
  try other.importMedia([try await MediaSource.open(url)])
  var lane = other.editing.tracks[other.clip.layer]
  lane.pan = 1
  try #require(other.updateTrack(lane))
  let meter = try await MeterReader().read(other.clips, key: other.playbackKey, start: 0)
  let master = try #require(meter.levels(at: 6)[MeterWindow.master])
  #expect(master.left < 0.001 && abs(master.right - 0.025) < 0.005)
}

@Test func metersMeasureParallelTracksAndMixedAmplitudeAtPlayhead() async throws {
  let studio = Studio(independent: true)
  try studio.importMedia([try await MediaFixtures.movie(), try await MediaFixtures.audio()])
  let reader = MeterReader()
  var other = studio.editing.tracks[1]
  other.pan = 0.75
  try #require(studio.updateTrack(other))
  var readings = try await reader.read(studio.clips, key: studio.playbackKey, start: 5)
  let levels = readings.levels(at: 8)
  let full = try #require(levels[MeterWindow.master])
  let main = try #require(levels[0])
  let second = try #require(levels[1])
  #expect(abs(main.left - 0.25) < 0.002 && abs(main.right - 0.25) < 0.002)
  #expect(abs(second.left - 0.0625) < 0.002 && abs(second.right - 0.25) < 0.002)
  #expect(abs(full.left - 0.3125) < 0.002 && abs(full.right - 0.5) < 0.002)
  other.solo = true
  try #require(studio.updateTrack(other))
  readings = try await reader.read(studio.clips, key: studio.playbackKey, start: 0)
  let solo = try #require(readings.levels(at: 8)[MeterWindow.master])
  #expect(abs(solo.left - 0.0625) < 0.002 && abs(solo.right - 0.25) < 0.002)
  #expect(readings.levels(at: 44)[MeterWindow.master]?.louder == 0)
}

@Test func preflightFlagsUnsupportedCombinationsGapsAndMuteAndRejectsInvalidRange() async throws {
  let studio = Studio(independent: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  var clip = studio.clips[0]
  clip.trackMuted = true
  clip.position = 5
  let options = ExportOptions(container: .mov, codec: .h264)
  let canvas = VideoFormat(rate: .standard, size: CGSize(width: 8192, height: 4320))
  let check = await ExportCheck.inspect([clip], format: canvas, options: options, range: nil)
  #expect(!check.issues.isEmpty)
  #expect(check.warnings.count == 2 && check.scratch > check.bytes)
  let url = output("mov")
  defer { try? FileManager.default.removeItem(at: url) }
  await #expect(throws: (any Error).self) {
    try await MediaExport.write(
      [clip], format: studio.format, to: url,
      options: options, range: 6..<89
    ) { _ in }
  }
  #expect(!FileManager.default.fileExists(atPath: url.path))
  let preset = ExportPreset(name: "Screen", options: options)
  let decoded = try JSONDecoder().decode(ExportPreset.self, from: JSONEncoder().encode(preset))
  #expect(decoded.name == "Screen" && decoded.options == options)
}

@Test func exportingAPictureOnlyIntervalOmitsUnrelatedAudio() async throws {
  let studio = Studio(independent: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  try #require(
    studio.placeSource(
      art: studio.clip.art, range: 0..<30, content: .picture, mode: .append, layer: 0))
  let url = output("mov")
  defer { try? FileManager.default.removeItem(at: url) }
  try await MediaExport.write(studio.clips, format: studio.format, to: url, range: 60..<90) { _ in }
  let asset = AVURLAsset(url: url)
  let audio = try await asset.loadTracks(withMediaType: .audio)
  let video = try await asset.loadTracks(withMediaType: .video)
  #expect(audio.isEmpty && video.count == 1)
  let duration = try await asset.load(.duration)
  #expect(abs(duration.seconds - 1) < 0.001)
}
