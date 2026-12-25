import AVFoundation
import CutCore

/// Frames per second as an exact fraction. A frame at 29.97 lasts 1001
/// ticks of a 30000 Hz clock, including at the end of a long project.
struct FrameRate: Hashable, Codable, Sendable {
  let numerator: Int32
  let denominator: Int32
  static let standard = FrameRate(numerator: 30, denominator: 1)

  var fps: Double { Double(numerator) / Double(denominator) }
  var isValid: Bool {
    numerator > 0 && denominator > 0 && (0.01...1000).contains(fps)
  }
  var frameLimit: Int { Int(ceil(86400 * fps)) }
  var frameDuration: CMTime { time(1) }
  var label: String { fps.formatted(.number.precision(.fractionLength(0...3))) + " fps" }

  func time(_ frame: Int) -> CMTime {
    CMTime(value: Int64(frame) * Int64(denominator), timescale: numerator)
  }
  func frame(at time: CMTime) -> Int {
    Int(time.convertScale(numerator, method: .roundTowardZero).value / Int64(denominator))
  }

  static func detected(nominal: Float, shortest: CMTime) throws -> FrameRate {
    let nominal = Double(nominal)
    let hasNominal = nominal.isFinite && nominal > 0
    if shortest.isNumeric, shortest.value > 0, shortest.value <= Int32.max {
      let actual = 1 / shortest.seconds
      if !hasNominal || abs(actual - nominal) < 0.0001 * nominal {
        return try reduced(shortest.timescale, Int32(shortest.value))
      }
    }
    guard hasNominal, nominal <= 1000 else { throw ImportError.unsupported }
    // A variable-rate phone recording can have a much shorter minimum
    // interval than its nominal cadence. Use its nominal delivery rate.
    for n: Int32 in [24000, 30000, 48000, 60000, 120000, 240000] {
      if abs(nominal - Double(n) / 1001) < 0.001 {
        return FrameRate(numerator: n, denominator: 1001)
      }
    }
    return try reduced(Int32((nominal * 1000).rounded()), 1000)
  }

  private static func reduced(_ n: Int32, _ d: Int32) throws -> FrameRate {
    var a = n
    var b = d
    while b > 0 { (a, b) = (b, a % b) }
    let result = FrameRate(numerator: n / a, denominator: d / a)
    guard result.isValid else { throw ImportError.unsupported }
    return result
  }
}

struct VideoFormat: Hashable, Codable, Sendable {
  let rate: FrameRate
  let size: CGSize
  var isValid: Bool {
    rate.isValid
      && [size.width, size.height].allSatisfy {
        $0.isFinite && (1...32768).contains($0) && $0.rounded() == $0
      }
  }
  var label: String { "\(Int(size.width)) × \(Int(size.height))  ·  \(rate.label)" }
  var core: EJFormat {
    EJFormat(
      numerator: rate.numerator, denominator: rate.denominator, width: Int32(size.width),
      height: Int32(size.height))
  }
  static func read(_ cut: OpaquePointer) -> VideoFormat? {
    let data = EJCutFormat(cut)
    guard data.width > 0 else { return nil }
    return VideoFormat(
      rate: FrameRate(numerator: data.numerator, denominator: data.denominator),
      size: CGSize(width: Int(data.width), height: Int(data.height)))
  }
  static func load(_ track: AVAssetTrack) async throws -> VideoFormat {
    let (natural, transform, nominal, shortest) = try await track.load(
      .naturalSize, .preferredTransform, .nominalFrameRate, .minFrameDuration)
    let oriented = CGRect(origin: .zero, size: natural).applying(transform).standardized.size
    let format = VideoFormat(
      rate: try FrameRate.detected(nominal: nominal, shortest: shortest),
      size: CGSize(width: oriented.width.rounded(), height: oriented.height.rounded()))
    guard format.isValid else { throw ImportError.unsupported }
    return format
  }
}
