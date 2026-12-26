import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// Embed the parsed table in the project. This avoids a security-scoped file
/// dependency and avoids reparsing text for every playback frame.
struct PictureCube: Codable, Hashable, Sendable {
  let name: String
  let dimension: Int
  let samples: Data

  enum Issue: LocalizedError {
    case invalid
    var errorDescription: String? {
      "Choose a 3D .cube file with 2–65 points per axis, a 0–1 domain and at most 16 MB of text."
    }
  }

  private static let limit = 16 * 1024 * 1024

  static func read(_ url: URL) async throws -> Self {
    let file = FileAccess(url)
    let handle = try FileHandle(forReadingFrom: file.url)
    defer {
      try? handle.close()
      withExtendedLifetime(file) {}
    }
    guard let data = try handle.read(upToCount: limit + 1), data.count <= limit,
      let source = String(data: data, encoding: .utf8)
    else { throw Issue.invalid }
    return try Self(
      name: String(url.deletingPathExtension().lastPathComponent.prefix(80)), source: source)
  }

  var isValid: Bool {
    name.utf8.count <= 512 && !name.contains("\0") && (2...65).contains(dimension)
      && samples.count == dimension * dimension * dimension * 16
  }

  init(name: String, source: String) throws {
    guard source.utf8.count <= Self.limit else { throw Issue.invalid }
    var size = 0
    var values = [Float]()
    source.enumerateLines { line, stop in
      if Task.isCancelled {
        stop = true
        return
      }
      let fields = line.prefix { $0 != "#" }.split(whereSeparator: \.isWhitespace)
      guard let first = fields.first else { return }
      switch first {
      case "TITLE": return
      case "DOMAIN_MIN", "DOMAIN_MAX":
        guard values.isEmpty, fields.count == 4,
          fields.dropFirst().allSatisfy({ Float($0) == (first == "DOMAIN_MIN" ? 0 : 1) })
        else {
          size = -1
          stop = true
          return
        }
      case "LUT_3D_SIZE":
        guard size == 0, fields.count == 2, let n = Int(fields[1]), (2...65).contains(n)
        else {
          size = -1
          stop = true
          return
        }
        size = n
        values.reserveCapacity(n * n * n * 4)
      default:
        guard size > 0, fields.count == 3, values.count < size * size * size * 4,
          let r = Float(fields[0]), let g = Float(fields[1]), let b = Float(fields[2]),
          abs(r) <= 65504, abs(g) <= 65504, abs(b) <= 65504
        else {
          size = -1
          stop = true
          return
        }
        values.append(r)
        values.append(g)
        values.append(b)
        values.append(1)
      }
    }
    try Task.checkCancellation()
    self.name = name
    dimension = size
    samples = values.withUnsafeBytes { Data($0) }
    guard isValid else { throw Issue.invalid }
  }

  init(from decoder: Decoder) throws {
    let box = try decoder.container(keyedBy: CodingKeys.self)
    name = try box.decode(String.self, forKey: .name)
    dimension = try box.decode(Int.self, forKey: .dimension)
    samples = try box.decode(Data.self, forKey: .samples)
    guard isValid else { throw Issue.invalid }
    try samples.withUnsafeBytes { raw in
      for i in 0..<(raw.count / 4) {
        let f = raw.loadUnaligned(fromByteOffset: 4 * i, as: Float.self)
        guard abs(f) <= 65504, i % 4 != 3 || f == 1 else { throw Issue.invalid }
      }
    }
  }

  func apply(_ image: CIImage, amount: Double) -> CIImage {
    guard amount > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return image }
    let graded = image.applyingFilter(
      "CIColorCubeWithColorSpace",
      parameters: [
        "inputCubeDimension": dimension, "inputCubeData": samples, "inputColorSpace": space,
      ])
    if amount >= 1 { return graded }
    return image.applyingFilter(
      "CIDissolveTransition",
      parameters: [
        kCIInputTargetImageKey: graded, kCIInputTimeKey: amount,
      ]
    ).cropped(to: image.extent)
  }
}

extension SpecialistPicture.Conversion {
  var profile: CGColorSpace? {
    let name: CFString
    switch self {
    case .automatic: return nil
    case .sRGB: name = CGColorSpace.sRGB
    case .p3: name = CGColorSpace.displayP3
    case .rec709: name = CGColorSpace.itur_709
    case .rec2020: name = CGColorSpace.itur_2020
    case .hlg: name = CGColorSpace.itur_2100_HLG
    case .pq: name = CGColorSpace.itur_2100_PQ
    }
    return CGColorSpace(name: name)
  }
}

private enum Matte {
  // Immutable rasters are safe to share between the player, exporter and inspector.
  static let cache: NSCache<NSString, CIImage> = {
    let result = NSCache<NSString, CIImage>()
    result.totalCostLimit = 8 * 1024 * 1024
    result.countLimit = 8
    return result
  }()

  static func polygon(_ points: [CGPoint], in extent: CGRect) -> CIImage? {
    let scale = min(1, 2048 / max(extent.width, extent.height))
    let w = max(1, Int(ceil(extent.width * scale)))
    let h = max(1, Int(ceil(extent.height * scale)))
    let key = "\(w)x\(h):\(points)" as NSString
    let raster: CIImage
    if let cached = cache.object(forKey: key) {
      raster = cached
    } else {
      guard
        let context = CGContext(
          data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        )
      else { return nil }
      context.setFillColor(gray: 0, alpha: 1)
      context.fill(CGRect(x: 0, y: 0, width: w, height: h))
      context.setFillColor(gray: 1, alpha: 1)
      context.addLines(
        between: points.map { point in
          CGPoint(x: point.x * CGFloat(w), y: (1 - point.y) * CGFloat(h))
        })
      context.closePath()
      context.fillPath(using: .evenOdd)
      guard let image = context.makeImage() else { return nil }
      raster = CIImage(cgImage: image, options: [.colorSpace: NSNull()])
      cache.setObject(raster, forKey: key, cost: context.bytesPerRow * h)
    }
    return raster.transformed(
      by: CGAffineTransform(translationX: extent.minX, y: extent.minY)
        .scaledBy(x: extent.width / CGFloat(w), y: extent.height / CGFloat(h)))
  }
}

extension SpecialistPicture {
  /// ColorSync interprets untagged or mis-tagged values in the chosen source
  /// profile and returns linear working-space values for the grade and compositor.
  func converted(_ source: CIImage) -> CIImage {
    var image = source
    if let profile = input.profile,
      let original = source.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
      let pixels = source.matchedFromWorkingSpace(to: original),
      let corrected = pixels.matchedToWorkingSpace(from: profile)
    {
      image = corrected
    }
    if headroom > 1 {
      let filter = CIFilter.toneMapHeadroom()
      filter.inputImage = image
      filter.sourceHeadroom = Float(headroom)
      filter.targetHeadroom = 1
      image = filter.outputImage ?? image
    }
    return image
  }

  func apply(_ source: CIImage, at time: Double, grade: (CIImage) -> CIImage = { $0 }) -> CIImage {
    let extent = source.extent
    let shortest = min(extent.width, extent.height)
    let converted = converted(source)
    var result = grade(converted)
    if let lut { result = lut.apply(result, amount: strength) }
    let clear = CIImage(color: .clear).cropped(to: extent)
    func blend(_ a: CIImage, over b: CIImage, mask: CIImage) -> CIImage {
      a.applyingFilter(
        "CIBlendWithMask",
        parameters: [
          kCIInputMaskImageKey: mask, kCIInputBackgroundImageKey: b,
        ]
      ).cropped(to: extent)
    }
    // Build the key before the look changes the screen color. The smaller
    // of green-minus-red and green-minus-blue rejects yellow and cyan.
    if keyGreen {
      let gain = 1 / softness
      let bias = -threshold * gain
      func matte(_ v: CIVector) -> CIImage {
        converted.applyingFilter(
          "CIColorMatrix",
          parameters: [
            "inputRVector": v, "inputGVector": v, "inputBVector": v,
            "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0),
          ]
        ).applyingFilter("CIColorClamp")
      }
      let red = matte(CIVector(x: -gain, y: gain, z: 0, w: 0))
      let blue = matte(CIVector(x: 0, y: gain, z: -gain, w: 0))
      let key = red.applyingFilter(
        "CIMinimumCompositing", parameters: [kCIInputBackgroundImageKey: blue])
      result = blend(clear, over: result, mask: key)
    }
    if mask.count >= 3 {
      guard var matte = Matte.polygon(mask, in: extent) else { return clear }
      if feather > 0 {
        matte = matte.clampedToExtent().applyingGaussianBlur(sigma: feather * shortest).cropped(
          to: extent)
      }
      result =
        inverted ? blend(clear, over: result, mask: matte) : blend(result, over: clear, mask: matte)
    }
    var regionMask: CIImage?
    for region in regions where region.start <= time + 1e-8 && time + 1e-8 < region.end {
      let box = region.rect(at: time)
      let area = CGRect(
        x: extent.minX + box.minX * extent.width, y: extent.minY + (1 - box.maxY) * extent.height,
        width: box.width * extent.width, height: box.height * extent.height)
      let radius = max(1, 0.005 * shortest)
      let white = CIImage(color: .white).cropped(to: area.insetBy(dx: -3 * radius, dy: -3 * radius))
      regionMask = white.composited(over: regionMask ?? CIImage(color: .black))
    }
    if let regionMask {
      let softened = regionMask.applyingGaussianBlur(sigma: max(1, 0.005 * shortest)).cropped(
        to: extent)
      let blurred = result.clampedToExtent().applyingGaussianBlur(sigma: max(1, shortest * blur))
        .cropped(to: extent)
      result = blend(blurred, over: result, mask: softened)
    }
    return result
  }
}
