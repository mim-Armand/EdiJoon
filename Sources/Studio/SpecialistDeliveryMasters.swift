import AVFoundation
import CoreImage
import VideoToolbox

/// Kept separate from share presets so an unsupported encoder can never
/// fall through to H.264 or silently replace lossless audio with AAC.
enum MasterProfile: String, Codable, CaseIterable, Sendable {
  case standard = "ProRes 422"
  case hq = "ProRes 422 HQ"
  case lt = "ProRes 422 LT"
  case proxy = "ProRes 422 Proxy"
  case alpha = "ProRes 4444 + alpha"
  case png = "PNG sequence + alpha"
  case hlg = "HDR · HEVC Main 10 HLG"
  case pcm24 = "24-bit WAV"

  var options: ExportOptions { .init(container: self == .pcm24 ? .wav : .mov) }
  var transparent: Bool { self == .alpha || self == .png }

  private var fourCC: String? {
    switch self {
    case .standard: "apcn"
    case .hq: "apch"
    case .lt: "apcs"
    case .proxy: "apco"
    case .alpha: "ap4h"
    case .hlg: "hvc1"
    case .png, .pcm24: nil
    }
  }
  var codec: AVVideoCodecType? { fourCC.map { AVVideoCodecType(rawValue: $0) } }
  var subtype: FourCharCode? {
    fourCC.map { $0.utf8.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } }
  }

  static func supported() async -> [Self] {
    var list: CFArray?
    VTCopyVideoEncoderList(nil, &list)
    let encoders = (list as? [[String: Any]]) ?? []
    let codes = Set(
      encoders.compactMap {
        ($0[kVTVideoEncoderList_CodecType as String] as? NSNumber)?.uint32Value
      })
    return allCases.filter { $0.subtype.map(codes.contains) ?? true }
  }

  func bitsPerSecond(_ size: CGSize, fps: Double) -> Int {
    // Approximate video data rate at 1080p30, scaled to this canvas.
    let megabits: Double
    switch self {
    case .standard: megabits = 147
    case .hq: megabits = 220
    case .lt: megabits = 102
    case .proxy: megabits = 45
    case .alpha: megabits = 430
    case .png: megabits = 1000
    case .hlg: megabits = 35
    case .pcm24: return 0
    }
    return Int(megabits * 1_000_000 * fps / 30 * size.width / 1920 * size.height / 1080)
  }
}

enum PNGSequence {
  /// Render and release one frame at a time. The coordinator archives the
  /// directory on disk so iOS can share a single file with all frame names.
  static func write(
    _ cut: MediaComposition, to url: URL, times: CMTimeRange?,
    progress: @escaping @Sendable (Double) async -> Void
  ) async throws {
    guard let video = cut.videoComposition, let space = CGColorSpace(name: CGColorSpace.sRGB) else {
      throw ExportFailure.format
    }
    let full = try await cut.asset.load(.duration)
    let interval = times ?? CMTimeRange(start: .zero, duration: full)
    let expected = Int((interval.duration.seconds / video.frameDuration.seconds).rounded())
    guard expected > 0 else { throw ExportFailure.format }
    let temporary = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let folder = temporary.appendingPathComponent("Frames", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let reader = try AVAssetReader(asset: cut.asset)
    reader.timeRange = interval
    let tracks = try await cut.asset.loadTracks(withMediaType: .video)
    let output = AVAssetReaderVideoCompositionOutput(
      videoTracks: tracks,
      videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    output.videoComposition = video
    output.alwaysCopiesSampleData = false
    guard reader.canAdd(output) else { throw ExportFailure.format }
    reader.add(output)
    guard reader.startReading() else { throw reader.error ?? ExportFailure.encoding }
    defer { if reader.status == .reading { reader.cancelReading() } }
    let context = CIContext(options: [.cacheIntermediates: false])
    var last = ContinuousClock.now
    var count = 0
    while true {
      try Task.checkCancellation()
      let wrote = try autoreleasepool {
        guard let sample = output.copyNextSampleBuffer() else { return false }
        guard let buffer = sample.imageBuffer,
          abs(
            (sample.presentationTimeStamp - interval.start).seconds
              - Double(count) * video.frameDuration.seconds) < video.frameDuration.seconds / 2
        else { throw ExportFailure.verification }
        count += 1
        let name = String(format: "Frame-%08d.png", count)
        try context.writePNGRepresentation(
          of: CIImage(cvPixelBuffer: buffer),
          to: folder.appendingPathComponent(name), format: .RGBA8, colorSpace: space)
        return true
      }
      if !wrote { break }
      if last.duration(to: .now) >= .milliseconds(120) {
        await progress(min(0.93, 0.93 * Double(count) / Double(expected)))
        last = .now
      }
    }
    guard reader.status == .completed, count == expected else {
      throw reader.error ?? ExportFailure.verification
    }
    try Task.checkCancellation()
    await progress(0.94)
    try archive(folder, to: url)
  }

  private static func archive(_ folder: URL, to url: URL) throws {
    var coordinationError: NSError?
    var copyError: Error?
    NSFileCoordinator().coordinate(
      readingItemAt: folder, options: .forUploading,
      error: &coordinationError
    ) { archive in
      do {
        try Task.checkCancellation()
        let handle = try FileHandle(forReadingFrom: archive)
        defer { try? handle.close() }
        guard try handle.read(upToCount: 4) == Data([0x50, 0x4b, 3, 4]) else {
          throw ExportFailure.verification
        }
        try FileManager.default.copyItem(at: archive, to: url)
      } catch { copyError = error }
    }
    if let error = coordinationError ?? copyError { throw error }
  }
}
