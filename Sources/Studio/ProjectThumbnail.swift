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
    let picture: PictureSettings
    let media: MediaSource?
    let markPosition: Bool
  }

  let image: CGImage?
  let duration: String
  let kind: Kind
  let sampleArt: Int?
  let sampleFrame: Int?
  let sampleLook: VideoLook
  var hasImage: Bool { image != nil || (sampleArt != nil && sampleFrame != nil) }

  static func load(_ url: URL) async throws -> ProjectThumbnail {
    let input = try await ProjectFile.thumbnailInput(url)
    return try await render(input)
  }

  static func render(_ input: Input, audio: AudioReader = AudioReader()) async throws
    -> ProjectThumbnail
  {
    try Task.checkCancellation()
    var image: CGImage?
    if let source = input.media {
      defer { withExtendedLifetime(source) {} }
      if input.kind == .video {
        let seconds = Double(input.frame) / input.rate.fps
        let grade = input.picture.animated(at: seconds)
        if input.picture.specialist != nil || input.picture.correction != nil
          || (input.look != .original && grade.strength < 1)
        {
          // The gallery, cover picker and recovery browser must respect the
          // same source-time privacy masks and grading as the viewer.
          image = await CreatorPreview.Request(
            source: source, frame: input.frame, rate: input.rate, look: input.look,
            correction: input.picture.correction, strength: grade.strength,
            specialist: input.picture.specialist, seconds: seconds
          ).render()
        } else {
          image = await StillFrames.shared.image(
            source: source, frame: input.frame, quality: .preview, look: input.look,
            rate: input.rate)
        }
      } else {
        image = try? await audio.image(source, input: input)
      }
    }
    try Task.checkCancellation()
    return ProjectThumbnail(
      image: image, duration: durationLabel(input.duration), kind: input.kind,
      sampleArt: input.kind == .sample ? input.art : nil,
      sampleFrame: input.kind == .sample ? input.frame : nil, sampleLook: input.look)
  }

  static func durationLabel(_ duration: Double) -> String {
    let seconds = max(1, Int(duration))
    return seconds >= 3600
      ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
      : String(format: "%02d:%02d", seconds / 60, seconds % 60)
  }

  /// A filmstrip can request different excerpts concurrently. Serialize seeks
  /// to one open file and keep its security scope alive while it is in use.
  actor AudioReader {
    private var current: (source: MediaSource, file: AVAudioFile)?

    func image(_ source: MediaSource, input: Input) throws -> CGImage? {
      try Task.checkCancellation()
      if current?.source !== source {
        let file = try AVAudioFile(
          forReading: source.url, commonFormat: .pcmFormatFloat32, interleaved: true)
        current?.file.close()
        current = (source, file)
      }
      guard let current else { return nil }
      return try waveform(current.file, input: input)
    }
  }

  /// Read at most four seconds inside the chosen trim, even for long recordings.
  /// Use the same peak detector as the timeline without building a full envelope.
  private static func waveform(_ file: AVAudioFile, input: Input) throws -> CGImage? {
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
    let position = sample(input.frame)
    let start = min(upper - length, max(lower, position - length / 2))
    file.framePosition = start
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
    if input.markPosition {
      let fraction = min(1, max(0, CGFloat(position - start) / CGFloat(length)))
      let x = 22 + 516 * fraction
      canvas.setStrokeColor(red: 1, green: 0.41, blue: 0.37, alpha: 1)
      canvas.setLineWidth(3)
      canvas.move(to: CGPoint(x: x, y: 42))
      canvas.addLine(to: CGPoint(x: x, y: 273))
      canvas.strokePath()
    }
    return canvas.makeImage()
  }
}
