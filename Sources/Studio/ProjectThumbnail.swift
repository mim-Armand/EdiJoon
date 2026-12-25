import AVFoundation
import CoreGraphics
import CutCore

/// A card owns just its pixels and labels. Never retain a bookmark grant,
/// package, or an open movie after the thumbnail finishes rendering.
struct ProjectThumbnail: Sendable {
  enum Kind: Sendable { case video, audio, sample }

  struct Input: Sendable {
    let kind: Kind
    let duration: Double
    let art: Int
    let frame: Int
    let range: Range<Int>
    let rate: FrameRate
    let look: VideoLook
    let media: MediaSource?
  }

  let image: CGImage?
  let duration: String
  let kind: Kind
  let sampleArt: Int?
  let sampleFrame: Int?
  let sampleLook: VideoLook

  static func load(_ url: URL) async throws -> ProjectThumbnail {
    let input = try await ProjectFile.thumbnailInput(url)
    try Task.checkCancellation()
    var image: CGImage?
    if let source = input.media {
      defer { withExtendedLifetime(source) {} }
      if input.kind == .video {
        image = await StillFrames.shared.image(
          source: source, frame: input.frame, quality: .preview, look: input.look, rate: input.rate)
      } else {
        image = try? waveform(source.url, input: input)
      }
    }
    try Task.checkCancellation()
    let seconds = max(1, Int(input.duration))
    let label =
      seconds >= 3600
      ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
      : String(format: "%02d:%02d", seconds / 60, seconds % 60)
    return ProjectThumbnail(
      image: image, duration: label, kind: input.kind,
      sampleArt: input.kind == .sample ? input.art : nil,
      sampleFrame: input.kind == .sample ? input.frame : nil, sampleLook: input.look)
  }

  /// Read at most four seconds inside the chosen trim, even for long recordings.
  /// Use the same peak detector as the timeline without building a full envelope.
  private static func waveform(_ url: URL, input: Input) throws -> CGImage? {
    let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: true)
    defer { file.close() }
    let format = file.processingFormat
    let rate = format.sampleRate
    let channels = Int(format.channelCount)
    guard (1...768_000).contains(rate), (1...32).contains(channels),
      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)
    else { return nil }

    func sample(_ frame: Int) -> Int64 { Int64(Double(frame) / input.rate.fps * rate) }
    let lower = sample(input.range.lowerBound)
    let upper = min(file.length, sample(input.range.upperBound))
    guard upper > lower else { return nil }
    let length = min(upper - lower, Int64(4 * rate), 192_000)
    file.framePosition = min(upper - length, max(lower, sample(input.frame) - length / 2))
    let count = 87
    var peaks = [Float](repeating: 0, count: count)
    var read: Int64 = 0
    while read < length {
      try Task.checkCancellation()
      let requested = min(Int64(buffer.frameCapacity), length - read)
      try file.read(into: buffer, frameCount: AVAudioFrameCount(requested))
      guard buffer.frameLength > 0, let samples = buffer.floatChannelData?[0] else { break }
      EJAccumulateAudioPeaks(
        samples, Int(buffer.frameLength), channels, Double(read) / rate, rate,
        Double(count) * rate / Double(length), &peaks, count)
      read += Int64(buffer.frameLength)
    }
    guard read > 0,
      let canvas = CGContext(
        data: nil, width: 560, height: 315, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    canvas.setFillColor(red: 0.035, green: 0.14, blue: 0.16, alpha: 1)
    canvas.fill(CGRect(x: 0, y: 0, width: 560, height: 315))
    canvas.setLineCap(.round)
    canvas.setLineWidth(3.5)
    canvas.setStrokeColor(red: 0.39, green: 0.91, blue: 0.81, alpha: 1)
    let ceiling = max(0.05, peaks.max() ?? 0)
    for (i, peak) in peaks.enumerated() {
      let x = CGFloat(22 + 6 * i)
      let height = max(1, CGFloat(peak / ceiling) * 94)
      canvas.move(to: CGPoint(x: x, y: 157.5 - height))
      canvas.addLine(to: CGPoint(x: x, y: 157.5 + height))
    }
    canvas.strokePath()
    return canvas.makeImage()
  }
}
