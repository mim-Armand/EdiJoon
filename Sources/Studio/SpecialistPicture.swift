import AVFoundation
import Vision

/// Picture coordinates are fractions of the oriented source, before motion or cropping.
/// Time is absolute to the source, so a split, slip or trim needs no key rewrite.
struct SubjectKey: Hashable, Codable, Sendable {
  var time: Double
  var rect: CGRect

  static func contains(_ box: CGRect) -> Bool {
    box.size.width > 0 && box.size.height > 0 && box.minX >= 0 && box.minY >= 0
      && box.maxX <= 1.000001 && box.maxY <= 1.000001
  }
}

struct SubjectRegion: Identifiable, Hashable, Codable, Sendable {
  var id = UUID()
  var start: Double
  var end: Double
  var keys: [SubjectKey]

  func contains(_ time: Double) -> Bool {
    start <= time + 1e-8 && time + 1e-8 < end
  }

  var isValid: Bool {
    guard (-86400...86400).contains(start), start < end, end <= 172800,
      (1...8192).contains(keys.count)
    else { return false }
    var previous = -Double.infinity
    for key in keys {
      guard key.time > previous, key.time >= start, key.time <= end, SubjectKey.contains(key.rect)
      else { return false }
      previous = key.time
    }
    return true
  }

  func rect(at time: Double) -> CGRect {
    guard let first = keys.first, let last = keys.last else { return .zero }
    if time <= first.time { return first.rect }
    if time >= last.time { return last.rect }
    var lo = 0
    var hi = keys.count - 1
    while hi > lo + 1 {
      let i = (lo + hi) / 2
      if keys[i].time <= time { lo = i } else { hi = i }
    }
    let a = keys[lo]
    let b = keys[hi]
    let t = (time - a.time) / (b.time - a.time)
    func between(_ key: KeyPath<CGRect, CGFloat>) -> CGFloat {
      let x = a.rect[keyPath: key]
      return x + t * (b.rect[keyPath: key] - x)
    }
    return CGRect(
      x: between(\.minX), y: between(\.minY), width: between(\.width), height: between(\.height))
  }

  mutating func correct(_ key: SubjectKey) {
    keys.removeAll { abs($0.time - key.time) < 0.00001 }
    keys.insert(key, at: keys.firstIndex { $0.time > key.time } ?? keys.count)
  }
}

struct SpecialistPicture: Hashable, Codable, Sendable {
  enum Conversion: String, Codable, CaseIterable, Sendable {
    case automatic = "Use embedded profile"
    case sRGB = "sRGB"
    case p3 = "Display P3"
    case rec709 = "Rec. 709"
    case rec2020 = "Rec. 2020"
    case hlg = "Rec. 2100 HLG"
    case pq = "Rec. 2100 PQ"
  }

  var mask: [CGPoint] = []
  var inverted = false
  var feather = 0.015
  var keyGreen = false
  var threshold = 0.15
  var softness = 0.12
  var regions: [SubjectRegion] = []
  var blur = 0.045
  // Only meaningful while packing an archive. All live settings hold a resolved cube.
  var lutIndex: Int?
  var lut: PictureCube?
  var strength = 1.0
  var input: Conversion = .automatic
  var headroom = 1.0

  // Use the nearest in-cut tracking result for dissolve handles.
  static func regionTime(frame: Int, start: Int, end: Int, source: Double, rate: FrameRate)
    -> Double
  {
    source + Double(max(0, min(frame, end - 1) - start)) / rate.fps
  }

  var active: Bool {
    !mask.isEmpty || keyGreen || !regions.isEmpty || lut != nil || input != .automatic
      || headroom > 1
  }

  var isValid: Bool {
    (mask.isEmpty || (3...128).contains(mask.count))
      && mask.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) }
      && (0...0.2).contains(feather) && (0...1).contains(threshold) && (0.01...1).contains(softness)
      && regions.count <= 32 && Set(regions.map(\.id)).count == regions.count
      && regions.allSatisfy(\.isValid) && (0.005...0.15).contains(blur)
      && (0...1).contains(strength) && (1...16).contains(headroom) && lutIndex == nil
      && lut?.isValid != false
  }
}

extension PictureSettings {
  @discardableResult
  mutating func addPrivacyBlur(rect: CGRect, start: Double, end: Double) -> Bool {
    var value = specialist ?? SpecialistPicture()
    let region = SubjectRegion(start: start, end: end, keys: [SubjectKey(time: start, rect: rect)])
    guard region.isValid, value.regions.count < 32 else { return false }
    value.regions.append(region)
    specialist = value
    return true
  }

  mutating func offsetSpecialist(by shift: Double) {
    guard var value = specialist else { return }
    for i in value.regions.indices {
      value.regions[i].start += shift
      value.regions[i].end += shift
      for j in value.regions[i].keys.indices { value.regions[i].keys[j].time += shift }
    }
    specialist = value
  }

  mutating func retimeRegions(for clip: Clip, plan: PictureRetime) {
    guard var value = specialist, !value.regions.isEmpty else { return }
    let first = clip.sourceStart
    let duration = Double(plan.outputFrames(for: clip)) / clip.rate.fps
    func mapped(_ time: Double) -> Double {
      let f = max(0, min(1, (time - first) / clip.duration))
      let scaled = plan.ramp?.outputFraction(f) ?? f
      return max(0, min(duration, (plan.reverse ? 1 - scaled : scaled) * duration))
    }
    value.regions = value.regions.compactMap { region in
      var next = region
      if let hold = plan.hold {
        let t = first + Double(hold) / clip.rate.fps
        guard region.start <= t, t < region.end else { return nil }
        next.start = 0
        next.end = duration
        next.keys = [SubjectKey(time: 0, rect: region.rect(at: t))]
      } else {
        let a = max(first, region.start)
        let b = min(first + clip.duration, region.end)
        guard b > a else { return nil }
        // Cover one extra source frame at a cut when neighboring samples are blended.
        let pad = plan.blend ? 1 / clip.rate.fps : 0
        next.start = mapped(plan.reverse ? b + pad : a - pad)
        next.end = mapped(plan.reverse ? a - pad : b + pad)
        let times = [a] + region.keys.lazy.map(\.time).filter { $0 > a && $0 < b } + [b]
        next.keys = times.map { time in
          let sample = plan.reverse ? time + 1 / clip.rate.fps : time
          return SubjectKey(
            time: min(next.end, max(next.start, mapped(sample))), rect: region.rect(at: time))
        }.sorted { $0.time < $1.time }
        var previous = -Double.infinity
        next.keys = next.keys.filter { key in
          guard key.time > previous else { return false }
          previous = key.time
          return true
        }
      }
      return next
    }
    specialist = value.active ? value : nil
  }
}

enum SubjectTracker {
  /// Vision's tracker uses lower-left coordinates. Decode at analysis resolution
  /// in presentation order and stop at the first unreliable observation.
  static func track(
    _ clip: Clip, from frame: Int, rect: CGRect,
    progress: @escaping @Sendable (Double) async -> Void
  ) async throws -> [SubjectKey] {
    guard let media = clip.media, !media.isOffline, clip.hasVideo, !media.isStill,
      (0..<clip.frames).contains(frame), SubjectKey.contains(rect)
    else { throw CreatorPictureError.missing }
    let generator = AVAssetImageGenerator(asset: media.asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: 512, height: 512)
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    let handler = VNSequenceRequestHandler()
    func flip(_ box: CGRect) -> CGRect {
      CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
    }
    let bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
    let seed = VNDetectedObjectObservation(boundingBox: flip(rect).intersection(bounds))
    let request = VNTrackObjectRequest(detectedObjectObservation: seed)
    request.trackingLevel = .accurate
    let count = clip.frames - frame
    let step = max(1, Int((clip.rate.fps / 15).rounded()), Int(ceil(Double(count) / 4094)))
    var keys = [SubjectKey]()
    defer { withExtendedLifetime(media) {} }
    var frames = Array(stride(from: frame, to: clip.frames, by: step))
    if frames.last != clip.frames - 1 { frames.append(clip.frames - 1) }
    try await withTaskCancellationHandler {
      // Decode in small batches. AVFoundation can deliver callbacks in
      // arbitrary order, while Vision must see strictly increasing times.
      for start in stride(from: 0, to: frames.count, by: 8) {
        try Task.checkCancellation()
        let group = frames[start..<min(start + 8, frames.count)]
        var images: [Int: CGImage] = [:]
        let times = group.map { clip.rate.time(clip.sourceOffset + $0) }
        for await result in generator.images(for: times) {
          try Task.checkCancellation()
          images[clip.rate.frame(at: result.requestedTime) - clip.sourceOffset] = try? result.image
        }
        for pos in group {
          try Task.checkCancellation()
          guard let image = images[pos] else { return }
          let observation: VNDetectedObjectObservation? = try autoreleasepool {
            try handler.perform([request], on: image)
            return request.results?.first as? VNDetectedObjectObservation
          }
          guard let observation, observation.confidence >= 0.5 else { return }
          let box = pos == frame ? rect : flip(observation.boundingBox).intersection(bounds)
          guard SubjectKey.contains(box) else { return }
          keys.append(SubjectKey(time: clip.sourceStart + Double(pos) / clip.rate.fps, rect: box))
          request.inputObservation = observation
        }
        await progress(Double(keys.count) / Double(frames.count))
      }
    } onCancel: {
      generator.cancelAllCGImageGeneration()
    }
    guard keys.count > 1 else { throw CreatorPictureError.analysis }
    return keys
  }
}
