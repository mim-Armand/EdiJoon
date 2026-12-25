import AVFoundation
import Testing

@testable import StudioApp

private func excerpt(
  _ source: MediaSource, id: Int, start: Int = 0, frames: Int = 30, at position: Int = 0,
  layer: Int = 0, gain: Double = 1
) -> Clip {
  Clip(
    id: id, art: 6 + id, title: source.name, duration: Double(frames) / Studio.fps,
    gain: gain, sourceStart: Double(start) / Studio.fps, position: position,
    layer: layer, sourceFrames: source.frames, media: source)
}

@Test func portraitPreviewPreservesOrientationAndCentersInMixedAspectTimelines() throws {
  let size = CGSize(width: 3840, height: 2160)
  let rotation = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 2160, ty: 0)
  let portrait = try #require(VideoGeometry(size: size, transform: rotation))
  #expect(portrait.canvas == CGSize(width: 1080, height: 1920))
  let frame = CGRect(origin: .zero, size: size)
  let fitted = frame.applying(portrait.fit(in: CGSize(width: 1920, height: 1080)))
  #expect(fitted.midX == 960 && fitted.midY == 540)
  #expect(fitted.height == 1080 && fitted.width == 607.5)
  #expect(
    frame.applying(portrait.fit(in: portrait.canvas))
      == CGRect(origin: .zero, size: portrait.canvas))
}

@Test func overlayPreservesUnderlyingSourceTimeAndBothSoundtracks() async throws {
  let movie = try await MediaFixtures.movie()
  let sound = try await MediaFixtures.audio()
  let edit = try await MediaComposer().build([
    excerpt(movie, id: 1, start: 5, frames: 45),
    excerpt(movie, id: 2, start: 40, frames: 15, at: 15, layer: 1),
    excerpt(sound, id: 3, at: 30, layer: 1),
  ])

  let duration = try await edit.asset.load(.duration)
  let audio = try await edit.asset.loadTracks(withMediaType: .audio)
  let video = try await edit.asset.loadTracks(withMediaType: .video)
  #expect(duration.seconds == 2)
  #expect(audio.count == 2)
  #expect(video.count == 1)
  let track = try #require(video.first)
  let segments = try await track.load(.segments)
  let visible = segments.filter { !$0.isEmpty }
  let sourceFrames = visible.map {
    Int(($0.timeMapping.source.start.seconds * Studio.fps).rounded())
  }
  #expect(sourceFrames == [5, 40, 35])
  let program = try #require(edit.videoComposition)
  #expect(program.renderSize == CGSize(width: 320, height: 180))
  let blank = try #require(program.instructions.last as? AVVideoCompositionInstruction)
  #expect(blank.layerInstructions.isEmpty)
  #expect(blank.timeRange.start.seconds == 1.5 && blank.timeRange.end.seconds == 2)
  try checkPictureAndBlackTail(edit, tracks: video, tail: blank.timeRange)
  let moviePeak = try await peakAmplitude(edit)
  #expect(moviePeak > 0)
}

private func checkPictureAndBlackTail(
  _ edit: MediaComposition, tracks: [AVAssetTrack], tail: CMTimeRange
) throws {
  let reader = try AVAssetReader(asset: edit.asset)
  let output = AVAssetReaderVideoCompositionOutput(
    videoTracks: tracks,
    videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
  output.videoComposition = edit.videoComposition
  try #require(reader.canAdd(output))
  reader.add(output)
  try #require(reader.startReading())
  var sawPicture = false
  var sawTail = false
  while let sample = output.copyNextSampleBuffer() {
    let image = try #require(sample.imageBuffer)
    let result = CVPixelBufferLockBaseAddress(image, .readOnly)
    try #require(result == kCVReturnSuccess)
    defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
    let base = try #require(CVPixelBufferGetBaseAddress(image))
    let row = CVPixelBufferGetHeight(image) / 2 * CVPixelBufferGetBytesPerRow(image)
    let pixel = base.advanced(by: row + CVPixelBufferGetWidth(image) / 2 * 4)
      .assumingMemoryBound(to: UInt8.self)
    let black = max(pixel[0], pixel[1], pixel[2]) < 8
    if tail.containsTime(sample.presentationTimeStamp) {
      #expect(black)
      sawTail = true
    } else if !black {
      sawPicture = true
    }
  }
  if let error = reader.error { throw error }
  #expect(reader.status == .completed)
  #expect(sawPicture && sawTail)
}

@Test func soundOnlyEditsDecodeMuteAndBoostThroughThePlayerMix() async throws {
  let source = try await MediaFixtures.audio()
  let composer = MediaComposer()
  let edit = try await composer.build([excerpt(source, id: 1)])
  let duration = try await edit.asset.load(.duration)
  #expect(duration.seconds == 1)
  #expect(edit.videoComposition == nil)
  let unity = try await peakAmplitude(edit)
  #expect(unity > 0)
  let muted = try await composer.build([excerpt(source, id: 1, gain: 0)])
  let silence = try await peakAmplitude(muted)
  #expect(silence < 0.0001)
  let boost = try await composer.build([excerpt(source, id: 1, gain: 1.5)])
  let louder = try await peakAmplitude(boost)
  #expect(abs(louder - 1.5 * unity) < 0.01)
  let simultaneous = try await composer.build([
    excerpt(source, id: 1, gain: 0.25), excerpt(source, id: 2, layer: 1, gain: 0.5),
  ])
  let combined = try await peakAmplitude(simultaneous)
  #expect(abs(combined - 0.75 * unity) < 0.01)
}

/// Decode the exact composition and mix given to AVPlayerItem. Track counts
/// alone won't catch a muted source, clamped gain or a broken source URL.
private func peakAmplitude(_ edit: MediaComposition) async throws -> Float {
  let tracks = try await edit.asset.loadTracks(withMediaType: .audio)
  let reader = try AVAssetReader(asset: edit.asset)
  let output = AVAssetReaderAudioMixOutput(
    audioTracks: tracks,
    audioSettings: [
      AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32,
      AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
      AVLinearPCMIsNonInterleaved: false,
    ])
  output.audioMix = edit.audioMix
  try #require(reader.canAdd(output))
  reader.add(output)
  try #require(reader.startReading())
  var peak: Float = 0
  while let sample = output.copyNextSampleBuffer() {
    try sample.withAudioBufferList { buffers, _ in
      for buffer in buffers {
        guard let data = buffer.mData else { continue }
        let values = UnsafeBufferPointer(
          start: data.assumingMemoryBound(to: Float.self),
          count: Int(buffer.mDataByteSize) / MemoryLayout<Float>.stride)
        for value in values { peak = max(peak, abs(value)) }
      }
    }
  }
  if let error = reader.error { throw error }
  #expect(reader.status == .completed)
  return peak
}
