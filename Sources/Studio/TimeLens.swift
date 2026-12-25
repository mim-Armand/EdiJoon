import CoreGraphics
import CutCore

/// Keep the stored preference separate from the temporary hover animation.
/// Switching off the lens preserves the chosen intensity for next time.
enum LensSettings {
  static let enabledKey = "timeline.fisheye.enabled"
  static let strengthKey = "timeline.fisheye.strength"
  static let range = 0.1...2.0

  static func scale(enabled: Bool, strength: Double) -> Double {
    guard enabled else { return 0 }
    guard strength.isFinite else { return 1 }
    return min(range.upperBound, max(range.lowerBound, strength))
  }
}

/// The same mapping drives filmstrips, ticks, waveforms and pointer hit testing.
struct TimeLens: Equatable {
  let width: CGFloat
  let focus: CGFloat?
  let strength: Double
  let profile: Int

  func warp(_ x: CGFloat) -> CGFloat {
    guard let focus else { return x }
    return EJTimeMap(x, width, focus, strength, profile, false)
  }

  func unwarp(_ x: CGFloat) -> CGFloat {
    guard let focus else { return x }
    return EJTimeMap(x, width, focus, strength, profile, true)
  }

  /// Relative frame numbers in chronological order. Keys are consumed in the supplied order.
  static func samples(
    frames: Int, width: CGFloat, minimum: CGFloat, current: Int, keys: [Int] = []
  ) -> [Int] {
    let count = EJTimeSampleCount(frames, width, minimum)
    guard count > 0 else { return [] }
    return keys.withUnsafeBufferPointer { keys in
      [Int](unsafeUninitializedCapacity: count) { result, initialized in
        EJTimeSamples(frames, current, keys.baseAddress, keys.count, result.baseAddress!, count)
        initialized = count
      }
    }
  }
}

struct TimeViewport: Equatable {
  var zoom: Double = 1
  /// Left edge as a fraction of the entire project.
  var offset: Double = 0

  /// Scale around a position in the visible window, from 0 (left) to 1 (right).
  mutating func magnify(_ factor: Double, at anchor: Double) {
    let result = EJTimeMagnify(EJTimeWindow(zoom: zoom, offset: offset), factor, anchor)
    zoom = result.zoom
    offset = result.offset
  }

  /// Drag in viewport widths. Positive drag moves the content right.
  mutating func pan(_ fraction: Double) {
    let result = EJTimePan(EJTimeWindow(zoom: zoom, offset: offset), fraction)
    zoom = result.zoom
    offset = result.offset
  }
}
