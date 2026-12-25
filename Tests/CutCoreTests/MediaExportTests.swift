import AVFoundation
import Testing

@testable import StudioApp

private func destination(_ ext: String) -> URL {
  let root =
    ProcessInfo.processInfo.environment["EDIJOON_SCRATCH"]
    .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
  return root.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
}

@Test func previewAndExportUseTheSameProjectCanvasAtDifferentScales() async throws {
  let studio = Studio(motion: true, independent: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  let format = VideoFormat(rate: .standard, size: CGSize(width: 2160, height: 3840))
  let composer = MediaComposer()
  let preview = try await composer.build(studio.clips, format: format)
  let full = try await composer.build(studio.clips, format: format, exporting: true)
  #expect(preview.videoComposition?.renderSize == CGSize(width: 1080, height: 1920))
  #expect(full.videoComposition?.renderSize == format.size)
  #expect(full.videoComposition?.frameDuration == format.rate.frameDuration)
}

@Test func exportedMovieKeepsFractionalFrameClockLookAndEditedMix() async throws {
  let rate = FrameRate(numerator: 30_000, denominator: 1001)
  let size = CGSize(width: 480, height: 270)
  let movie = try await MediaFixtures.movie(rate: rate, size: size)
  let sound = try await MediaFixtures.audio()
  let studio = Studio(motion: true, independent: true)
  try studio.importMedia([movie, sound])
  studio.select(0)
  studio.trim(rate.time(10).seconds)
  studio.volume(0)
  var clips = studio.clips
  clips[0].look = .mono
  let total = clips[0].frames
  try #require(total == 50)
  let url = destination("mov")
  defer { try? FileManager.default.removeItem(at: url) }
  try await MediaExport.write(clips, format: movie.format, to: url) { _ in }

  let file = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
  let video = try await file.loadTracks(withMediaType: .video)
  let track = try #require(video.first)
  let (dimensions, fps) = try await track.load(.naturalSize, .nominalFrameRate)
  #expect(dimensions == size)
  #expect(abs(Double(fps) - rate.fps) < 0.002)
  let reader = try AVAssetReader(asset: file)
  let pictures = AVAssetReaderTrackOutput(
    track: track,
    outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
  reader.add(pictures)
  try #require(reader.startReading())
  var count = 0
  while let frame = pictures.copyNextSampleBuffer() {
    #expect(frame.presentationTimeStamp == rate.time(count))
    if count == 0 {
      let image = try #require(frame.imageBuffer)
      try #require(CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess)
      defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
      let pixels = try #require(CVPixelBufferGetBaseAddress(image))
      let center = pixels.advanced(
        by: CVPixelBufferGetHeight(image) / 2 * CVPixelBufferGetBytesPerRow(image)
          + CVPixelBufferGetWidth(image) / 2 * 4
      ).assumingMemoryBound(to: UInt8.self)
      let rgb = [center[0], center[1], center[2]].map(Int.init)
      #expect(rgb[0] > 10 && rgb[0] < 245)
      #expect(abs(rgb[0] - rgb[1]) < 6 && abs(rgb[0] - rgb[2]) < 6)
    }
    count += 1
  }
  #expect(reader.status == .completed && count == total)
  // Only A2 is audible. The movie contributes silence after the WAV ends.
  let peaks = try await decodedPeaks(file)
  #expect(peaks.early > 0.02)
  #expect(peaks.late < 0.002)
}

@Test func standaloneSoundtrackExportsToAudibleAAC() async throws {
  let studio = Studio(motion: true, independent: true)
  try studio.importMedia([try await MediaFixtures.audio()])
  let url = destination("m4a")
  defer { try? FileManager.default.removeItem(at: url) }
  try await MediaExport.write(studio.clips, format: nil, to: url) { _ in }
  let file = AVURLAsset(url: url)
  let pictures = try await file.loadTracks(withMediaType: .video)
  let peaks = try await decodedPeaks(file)
  #expect(pictures.isEmpty)
  #expect(peaks.early > 0.02)
}

@Test func cancellationAndExistingDestinationsNeverPublishAPartialMovie() async throws {
  let studio = Studio(motion: true, independent: true)
  let source = try await MediaFixtures.movie()
  try studio.importMedia([source])
  let url = destination("mov")
  defer { try? FileManager.default.removeItem(at: url) }
  let clips = studio.clips
  let task = Task {
    try await MediaExport.write(clips, format: source.format, to: url) { _ in
      withUnsafeCurrentTask { $0?.cancel() }
    }
  }
  await #expect(throws: CancellationError.self) { try await task.value }
  #expect(!FileManager.default.fileExists(atPath: url.path))
  let marker = Data([0, 1, 2, 3])
  try marker.write(to: url)
  await #expect(throws: (any Error).self) {
    try await MediaExport.write(clips, format: source.format, to: url) { _ in }
  }
  let contents = try Data(contentsOf: url)
  #expect(contents == marker)
}

private func decodedPeaks(_ asset: AVURLAsset) async throws -> (early: Float, late: Float) {
  let tracks = try await asset.loadTracks(withMediaType: .audio)
  let track = try #require(tracks.first)
  let reader = try AVAssetReader(asset: asset)
  let samples = AVAssetReaderTrackOutput(
    track: track,
    outputSettings: [
      AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32,
      AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
      AVLinearPCMIsNonInterleaved: false,
    ])
  reader.add(samples)
  try #require(reader.startReading())
  var early: Float = 0
  var late: Float = 0
  while let sample = samples.copyNextSampleBuffer() {
    var peak: Float = 0
    try sample.withAudioBufferList { buffers, _ in
      for buffer in buffers {
        guard let bytes = buffer.mData else { continue }
        let values = UnsafeBufferPointer(
          start: bytes.assumingMemoryBound(to: Float.self), count: Int(buffer.mDataByteSize) / 4)
        for value in values { peak = max(peak, abs(value)) }
      }
    }
    if sample.presentationTimeStamp.seconds < 0.7 { early = max(early, peak) }
    if sample.presentationTimeStamp.seconds > 1.2 { late = max(late, peak) }
  }
  #expect(reader.status == .completed)
  return (early, late)
}
