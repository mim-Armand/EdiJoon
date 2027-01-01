@preconcurrency import AVFoundation
import Foundation

@testable import StudioApp

/// Share the default files but reopen them for each test so asynchronous
/// waveform work and view caches never leak between tests.
enum MediaFixtures {
  private enum Failure: Error {
    case audioBuffer, videoWriter, writerTimeout, pixelBuffer, missingTrack
  }

  private static let directory: URL = {
    let root =
      ProcessInfo.processInfo.environment["EDIJOON_SCRATCH"]
      .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
    return root.appendingPathComponent("MediaFixtures-\(UUID().uuidString)", isDirectory: true)
  }()

  private static let audioFile = Task<URL, Error> {
    try tone(duration: CMTime(value: 1, timescale: 1))
  }
  private static let movieFile = Task<URL, Error> {
    try await writeMovie(rate: .standard, size: CGSize(width: 320, height: 180))
  }

  static func movie() async throws -> MediaSource {
    try await MediaSource.open(movieFile.value)
  }

  static func movie(rate: FrameRate, size: CGSize) async throws -> MediaSource {
    try await MediaSource.open(writeMovie(rate: rate, size: size))
  }

  static func audio() async throws -> MediaSource {
    try await MediaSource.open(audioFile.value)
  }

  private static func tone(duration: CMTime) throws -> URL {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("\(UUID()).wav")
    let rate = 48_000
    let frames = Int(duration.convertScale(CMTimeScale(rate), method: .roundAwayFromZero).value)
    let file = try AVAudioFile(
      forWriting: url,
      settings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
      ])
    defer { file.close() }
    guard
      let samples = AVAudioPCMBuffer(
        pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames)),
      let channel = samples.floatChannelData?[0]
    else { throw Failure.audioBuffer }
    samples.frameLength = samples.frameCapacity
    for i in 0..<frames {
      channel[i] = Float(0.25 * sin(2 * Double.pi * 440 * Double(i) / Double(rate)))
    }
    try file.write(from: samples)
    return url
  }

  // Read each short test tone before opening the video encoder. Waiting
  // synchronously on many AVAssetReaders can exhaust the cooperative pool.
  // Each immutable source track belongs to a single reader on this queue.
  private static let toneQueue = DispatchQueue(label: "EdiJoon.tests.tone")

  static func tonePackets(duration: CMTime) async throws -> (
    CMFormatDescription, ArraySlice<CMSampleBuffer>
  ) {
    let sound = AVURLAsset(url: try tone(duration: duration))
    guard let track = try await sound.loadTracks(withMediaType: .audio).first,
      let format = try await track.load(.formatDescriptions).first
    else { throw Failure.missingTrack }
    let packets: ArraySlice<CMSampleBuffer> = try await withCheckedThrowingContinuation { reply in
      toneQueue.async {
        reply.resume(
          with: Result {
            let reader = try AVAssetReader(asset: sound)
            let samples = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            guard reader.canAdd(samples) else { throw Failure.audioBuffer }
            reader.add(samples)
            guard reader.startReading() else { throw reader.error ?? Failure.audioBuffer }
            var values = ArraySlice<CMSampleBuffer>()
            while let sample = samples.copyNextSampleBuffer() { values.append(sample) }
            guard reader.status == .completed else { throw reader.error ?? Failure.audioBuffer }
            return values
          })
      }
    }
    return (format, packets)
  }

  /// Mux PCM and H.264 directly. A second export pass can round the movie
  /// duration to a 600 Hz timescale, losing the final fractional frame.
  private static func writeMovie(rate: FrameRate, size: CGSize) async throws -> URL {
    let duration = rate.time(60)
    let (format, packets) = try await tonePackets(duration: duration)
    var samples = packets
    let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: format)
    let url = directory.appendingPathComponent("\(UUID()).mov")
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    writer.movieTimeScale = rate.numerator
    let width = Int(size.width)
    let height = Int(size.height)
    let input = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false],
      ])
    input.mediaTimeScale = rate.numerator
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: input,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
      ])
    guard writer.canAdd(input) else { throw Failure.videoWriter }
    writer.add(input)
    guard writer.canAdd(audio) else { throw Failure.audioBuffer }
    writer.add(audio)
    guard writer.startWriting() else { throw writer.error ?? Failure.videoWriter }
    defer { if writer.status == .writing { writer.cancelWriting() } }
    writer.startSession(atSourceTime: .zero)
    guard let pool = adaptor.pixelBufferPool else { throw Failure.pixelBuffer }
    let deadline = ContinuousClock.now + .seconds(15)
    var frame = 0
    var audioDone = false
    while frame < 60 || !audioDone {
      try Task.checkCancellation()
      guard writer.status == .writing else { throw writer.error ?? Failure.videoWriter }
      guard ContinuousClock.now < deadline else { throw Failure.writerTimeout }
      var advanced = false
      if !audioDone && audio.isReadyForMoreMediaData {
        if let sample = samples.popFirst() {
          guard audio.append(sample) else { throw writer.error ?? Failure.audioBuffer }
        } else {
          audio.markAsFinished()
          audioDone = true
        }
        advanced = true
      }
      if frame < 60 && input.isReadyForMoreMediaData {
        let buffer = try colorFrame(frame, pool: pool)
        guard adaptor.append(buffer, withPresentationTime: rate.time(frame)) else {
          throw writer.error ?? Failure.videoWriter
        }
        frame += 1
        if frame == 60 { input.markAsFinished() }
        advanced = true
      }
      if !advanced { try await Task.sleep(for: .milliseconds(2)) }
    }
    writer.endSession(atSourceTime: duration)
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? Failure.videoWriter }
    return url
  }

  private static func colorFrame(_ i: Int, pool: CVPixelBufferPool) throws -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
      let buffer, CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess
    else { throw Failure.pixelBuffer }
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard let pixels = CVPixelBufferGetBaseAddress(buffer) else { throw Failure.pixelBuffer }
    // Blue to red, keeping alpha opaque and respecting the pool's row stride.
    let red = UInt32(i * 4)
    let bgra = 0xff00_4000 | (red << 16) | (255 - red)
    let bytes = CVPixelBufferGetBytesPerRow(buffer) * CVPixelBufferGetHeight(buffer)
    pixels.initializeMemory(as: UInt32.self, repeating: bgra, count: bytes / 4)
    return buffer
  }
}
