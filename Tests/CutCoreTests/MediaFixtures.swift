import AVFoundation
import Foundation

@testable import StudioApp

/// Generate each file once per test process. Reopen it for each test so
/// asynchronous waveform work and view caches never leak between tests.
enum MediaFixtures {
  private enum Failure: Error {
    case audioBuffer, videoWriter, writerTimeout, pixelBuffer, missingTrack, export
  }

  private static let directory: URL = {
    let root =
      ProcessInfo.processInfo.environment["EDIJOON_SCRATCH"]
      .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
    return root.appendingPathComponent("MediaFixtures-\(UUID().uuidString)", isDirectory: true)
  }()

  private static let audioFile = Task<URL, Error> { try tone(seconds: 1) }
  private static let movieFile = Task<URL, Error> {
    let audio = try tone(seconds: 2)
    let video = directory.appendingPathComponent("colors.mov")
    try await writeVideo(to: video)

    let composition = AVMutableComposition()
    let range = CMTimeRange(start: .zero, duration: CMTime(value: 60, timescale: 30))
    for (url, type) in [(video, AVMediaType.video), (audio, AVMediaType.audio)] {
      let asset = AVURLAsset(url: url)
      guard let track = try await asset.loadTracks(withMediaType: type).first,
        let destination = composition.addMutableTrack(
          withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)
      else { throw Failure.missingTrack }
      try destination.insertTimeRange(range, of: track, at: .zero)
    }
    let output = directory.appendingPathComponent("movie.mov")
    guard
      let session = AVAssetExportSession(
        asset: composition, presetName: AVAssetExportPresetPassthrough)
    else { throw Failure.export }
    try await session.export(to: output, as: .mov)
    return output
  }

  static func movie() async throws -> MediaSource {
    try await MediaSource.open(movieFile.value)
  }

  static func audio() async throws -> MediaSource {
    try await MediaSource.open(audioFile.value)
  }

  private static func tone(seconds: Int) throws -> URL {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("tone-\(seconds).wav")
    let rate = 48_000
    let file = try AVAudioFile(
      forWriting: url,
      settings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
      ])
    defer { file.close() }
    guard
      let samples = AVAudioPCMBuffer(
        pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(seconds * rate)),
      let channel = samples.floatChannelData?[0]
    else { throw Failure.audioBuffer }
    samples.frameLength = samples.frameCapacity
    for i in 0..<(seconds * rate) {
      channel[i] = Float(0.25 * sin(2 * Double.pi * 440 * Double(i) / Double(rate)))
    }
    try file.write(from: samples)
    return url
  }

  private static func writeVideo(to url: URL) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180,
        AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false],
      ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: input,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180,
      ])
    guard writer.canAdd(input) else { throw Failure.videoWriter }
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? Failure.videoWriter }
    defer { if writer.status == .writing { writer.cancelWriting() } }
    writer.startSession(atSourceTime: .zero)
    guard let pool = adaptor.pixelBufferPool else { throw Failure.pixelBuffer }
    let deadline = ContinuousClock.now + .seconds(15)
    for i in 0..<60 {
      while !input.isReadyForMoreMediaData {
        guard writer.status == .writing else { throw writer.error ?? Failure.videoWriter }
        guard ContinuousClock.now < deadline else { throw Failure.writerTimeout }
        try await Task.sleep(for: .milliseconds(2))
      }
      let buffer = try colorFrame(i, pool: pool)
      let time = CMTime(value: Int64(i), timescale: 30)
      guard adaptor.append(buffer, withPresentationTime: time) else {
        throw writer.error ?? Failure.videoWriter
      }
    }
    writer.endSession(atSourceTime: CMTime(value: 60, timescale: 30))
    input.markAsFinished()
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? Failure.videoWriter }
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
