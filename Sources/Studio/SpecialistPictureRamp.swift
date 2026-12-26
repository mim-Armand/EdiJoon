import AVFoundation

/// x is a fraction of the original shot, speed is the instantaneous rate.
/// Integrate 1/speed, not speed, to find how long each segment takes.
/// The inverse uses the same integral as the audio and automation clocks.
struct SpeedRamp: Equatable, Sendable {
  struct Point: Equatable, Sendable {
    var x: Double
    var speed: Double
  }

  var points = [Point(x: 0, speed: 1), Point(x: 0.5, speed: 0.5), Point(x: 1, speed: 1)]

  var isValid: Bool {
    guard (2...16).contains(points.count), points.first?.x == 0, points.last?.x == 1 else {
      return false
    }
    var previous = -1.0
    for point in points {
      guard point.x - previous >= 0.001, (0.25...4).contains(point.speed) else { return false }
      previous = point.x
    }
    return true
  }

  private func elapsed(_ a: Point, _ b: Point, through x: Double) -> Double {
    let slope = (b.speed - a.speed) / (b.x - a.x)
    let delta = x - a.x
    if abs(slope) < 1e-8 { return delta / a.speed }
    return log1p(slope * delta / a.speed) / slope
  }

  private func elapsed(through x: Double) -> Double {
    var total = 0.0
    for (a, b) in zip(points, points.dropFirst()) {
      total += elapsed(a, b, through: min(b.x, x))
      if x <= b.x { break }
    }
    if let last = points.last, x > 1 { total += (x - 1) / last.speed }
    return total
  }

  var durationFactor: Double { elapsed(through: 1) }

  func outputFraction(_ fraction: Double) -> Double {
    elapsed(through: fraction) / durationFactor
  }

  func sourceFraction(_ fraction: Double) -> Double {
    if fraction <= 0 { return 0 }
    if fraction >= 1 { return 1 }
    var remaining = fraction * durationFactor
    for (a, b) in zip(points, points.dropFirst()) {
      let span = elapsed(a, b, through: b.x)
      if remaining <= span {
        let slope = (b.speed - a.speed) / (b.x - a.x)
        if abs(slope) < 1e-8 { return a.x + a.speed * remaining }
        return a.x + a.speed * expm1(slope * remaining) / slope
      }
      remaining -= span
    }
    return 1
  }

  /// Subdivide the curved clock down to a millisecond of deviation for
  /// audio. Scale from the end so each remaining cut still uses source time.
  func sections(duration: Double) throws -> [Range<Double>] {
    var spans = [Range<Double>]()
    func section(_ a: Double, _ b: Double, depth: Int) throws {
      try Task.checkCancellation()
      let middle = (a + b) / 2
      let start = outputFraction(a)
      let end = outputFraction(b)
      let deviation = abs(outputFraction(middle) - (start + end) / 2) * duration
      if deviation > 0.0008 {
        guard depth < 20 else { throw CreatorPictureError.timing }
        try section(middle, b, depth: depth + 1)
        try section(a, middle, depth: depth + 1)
        return
      }
      guard spans.count < 8192 else { throw CreatorPictureError.timing }
      spans.append(a..<b)
    }
    for i in (1..<points.count).reversed() {
      try section(points[i - 1].x, points[i].x, depth: 0)
    }
    return spans
  }
  func scaleAudio(_ track: AVMutableCompositionTrack, from input: CMTime, to output: CMTime) throws
  {
    for range in try sections(duration: output.seconds) {
      try Task.checkCancellation()
      let a = range.lowerBound
      let b = range.upperBound
      let start = outputFraction(a)
      let end = outputFraction(b)
      func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 48000)
      }
      let span = CMTimeRange(start: time(input.seconds * a), end: time(input.seconds * b))
      let duration = time(output.seconds * end) - time(output.seconds * start)
      guard span.duration > .zero, duration > .zero else { throw CreatorPictureError.timing }
      track.scaleTimeRange(span, toDuration: duration)
    }
  }
}
