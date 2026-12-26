import AVFoundation
import CoreGraphics

enum CreatorPictureError: LocalizedError {
  case missing, analysis, noSpace, changed, incompatible, timing
  var errorDescription: String? {
    switch self {
    case .missing: "Choose a video with its original recording available."
    case .analysis:
      "Couldn’t track motion in this shot. Try a shorter selection with visible detail."
    case .noSpace:
      "The new duration overlaps another clip or exceeds the project limit. Make room on this track first."
    case .changed: "The timeline changed. Select the clip and try again."
    case .incompatible: "Couldn’t create a movie at this source size or frame rate."
    case .timing: "The retimed recording didn’t match the requested duration."
    }
  }
}

/// Estimate camera translation from a luma thumbnail. A trimmed mean at a
/// sparse grid rejects moving objects and reduces work for large originals.
struct PictureProbe: Sendable {
  static let width = 96, height = 72
  let bytes: [UInt8]

  init?(_ image: CGImage) {
    var array = [UInt8](repeating: 0, count: Self.width * Self.height)
    let ok = array.withUnsafeMutableBytes { storage in
      guard
        let context = CGContext(
          data: storage.baseAddress, width: Self.width, height: Self.height,
          bitsPerComponent: 8, bytesPerRow: Self.width, space: CGColorSpaceCreateDeviceGray(),
          bitmapInfo: CGImageAlphaInfo.none.rawValue)
      else { return false }
      context.interpolationQuality = .medium
      context.draw(image, in: CGRect(x: 0, y: 0, width: Self.width, height: Self.height))
      return true
    }
    guard ok else { return nil }
    bytes = array
  }

  init(bytes: [UInt8]) {
    precondition(bytes.count == Self.width * Self.height)
    self.bytes = bytes
  }

  /// Translation of content from the previous frame to this one, expressed
  /// in oriented picture coordinates with +y pointing down the image.
  func translation(from previous: Self) -> CGPoint? {
    let width = Self.width
    func cost(_ dx: Int, _ dy: Int) -> Int {
      let delta = dy * width + dx
      var total = 0
      for y in stride(from: 10, to: 62, by: 3) {
        let row = y * width
        for x in stride(from: 10, to: 86, by: 3) {
          let i = row + x
          total += min(36, abs(Int(previous.bytes[i]) - Int(bytes[i + delta])))
        }
      }
      return total
    }
    var dx = 0
    var dy = 0
    let zero = cost(0, 0)
    if zero < 200 { return .zero }
    var best = zero
    for y in -5...5 {
      for x in -7...7 {
        let value = cost(x, y)
        if value < best {
          best = value
          dx = x
          dy = y
        }
      }
    }
    guard best < 9600 else { return nil }
    if best * 100 > zero * 97 { return .zero }
    func refine(_ before: Int, _ after: Int) -> Double {
      let d = before + after - best * 2
      return d > 0 ? max(-0.5, min(0.5, Double(before - after) / (2 * Double(d)))) : 0
    }
    let x = Double(dx) + refine(cost(dx - 1, dy), cost(dx + 1, dy))
    let y = Double(dy) + refine(cost(dx, dy - 1), cost(dx, dy + 1))
    return CGPoint(x: x / Double(Self.width), y: y / Double(Self.height))
  }
}

extension PictureStability {
  /// Smooth the path around each sample, preserving deliberate pans. A cut
  /// resets the path, so an unrelated shot cannot pull the current one.
  static func solve(_ samples: [(Double, CGPoint?)], radius: Int) -> PictureStability {
    var result = PictureStability()
    var start = 0
    var path = [CGPoint](repeating: .zero, count: samples.count)
    while start < samples.count {
      var end = start + 1
      while end < samples.count, let shift = samples[end].1 {
        path[end] = CGPoint(x: path[end - 1].x + shift.x, y: path[end - 1].y + shift.y)
        end += 1
      }
      for i in start..<end {
        let left = max(start, i - radius)
        let right = min(i + radius, end - 1)
        var weight = 0.0
        var smooth = CGPoint.zero
        for j in left...right {
          let w = Double(1 + radius - abs(i - j))
          weight += w
          smooth.x += w * path[j].x
          smooth.y += w * path[j].y
        }
        let x = max(-0.1, min(0.1, smooth.x / weight - path[i].x))
        let y = max(-0.1, min(0.1, smooth.y / weight - path[i].y))
        result.margin = max(result.margin, abs(x), abs(y))
        result.offsets.append(Offset(time: samples[i].0, x: x, y: y))
      }
      start = end
    }
    return result
  }

  static func analyze(clip: Clip, progress: @Sendable (Double) async -> Void) async throws -> Self {
    guard let source = clip.media, !source.isOffline, clip.hasVideo, !source.isStill,
      clip.frames > 1
    else { throw CreatorPictureError.missing }
    defer { withExtendedLifetime(source) {} }
    let generator = AVAssetImageGenerator(asset: source.asset)
    generator.appliesPreferredTrackTransform = true
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    generator.maximumSize = CGSize(width: 320, height: 320)
    let step = max(1, Int((clip.rate.fps / 30).rounded()), (clip.frames + 8190) / 8191)
    var probes = [(Double, CGPoint?)]()
    let first = clip.sourceOffset
    let end = first + clip.frames
    var previous: PictureProbe?
    var start = first
    try await withTaskCancellationHandler {
      while start < end {
        try Task.checkCancellation()
        // Bound the decoder backlog even on a long source. AVFoundation may
        // return frames out of order, so index the small batch by request.
        let span = stride(from: start, to: min(start + 16 * step, end), by: step)
        let times = span.map { clip.rate.time($0) }
        var batch = [Int: PictureProbe]()
        for await value in generator.images(for: times) {
          try Task.checkCancellation()
          if let image = try? value.image, let current = PictureProbe(image) {
            batch[clip.rate.frame(at: value.requestedTime)] = current
          }
        }
        for frame in span {
          let current = batch[frame]
          let delta = previous.flatMap { current?.translation(from: $0) }
          probes.append((Double(frame) / clip.rate.fps, delta))
          previous = current
        }
        start += step * 16
        await progress(min(1, Double(start - first) / Double(clip.frames)))
      }
    } onCancel: {
      generator.cancelAllCGImageGeneration()
    }
    guard probes.contains(where: { $0.1 != nil }) else { throw CreatorPictureError.analysis }
    let radius = max(1, Int((clip.rate.fps * 0.24 / Double(step)).rounded()))
    return solve(probes, radius: radius)
  }
}
