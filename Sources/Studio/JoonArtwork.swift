import CoreGraphics
import Foundation
import ImageIO

/// The icon catalog generator and the in-app picker use the same artwork and framing.
enum JoonMascot: String, CaseIterable, Sendable {
  case all, chai, tehran76, poet, colorist

  static let key = "EdiJoon.joon"
  static let iconSourcePixels = 1254
  static let portraits: [Self] = [.chai, .tehran76, .poet, .colorist]
  static let launchPortrait = portraits.randomElement() ?? .chai

  var portrait: Self { self == .all ? Self.launchPortrait : self }

  var title: String {
    switch self {
    case .all: "All four"
    case .chai: "Chai"
    case .tehran76: "Tehran ’76"
    case .poet: "The Poet"
    case .colorist: "Colorist"
    }
  }

  var iconName: String? {
    switch self {
    case .all: nil
    case .chai: "JoonChai"
    case .tehran76: "JoonTehran76"
    case .poet: "JoonPoet"
    case .colorist: "JoonColorist"
    }
  }

  var file: String { "joon-" + (self == .tehran76 ? "tehran-76" : rawValue) }

  func image(at url: URL, pixels: Int) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceThumbnailMaxPixelSize: pixels,
      kCGImageSourceShouldCacheImmediately: true,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
  }

  private var tile: (top: Int, bottom: Int, scale: CGFloat, x: CGFloat, y: CGFloat) {
    switch self {
    case .chai: (0x83F9DD, 0x18BDB8, 1.32, -0.14, 0.02)
    case .tehran76: (0xFFE684, 0xF8954A, 1.32, -0.12, 0.005)
    case .poet: (0xFFBC9F, 0xF57569, 1.34, -0.19, 0.012)
    case .colorist: (0xA2DEFF, 0x7A91F6, 1.32, -0.14, -0.025)
    case .all: (0, 0, 1, 0, 0)
    }
  }

  /// iOS supplies its own mask. macOS uses an inset plate with transparent margins.
  func icon(pixels: Int, mac: Bool, image: (Self) -> CGImage?) -> CGImage? {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let alpha: CGImageAlphaInfo = mac ? .premultipliedLast : .noneSkipLast
    guard
      let context = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: alpha.rawValue)
    else { return nil }
    context.interpolationQuality = .high
    context.scaleBy(x: CGFloat(pixels), y: CGFloat(pixels))
    let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
    if mac {
      let inset = pixels <= 32 ? 0.0625 : 0.09765625
      let plate = unit.insetBy(dx: inset, dy: inset)
      let radius = plate.width * 0.225
      let mask = CGPath(
        roundedRect: plate, cornerWidth: radius, cornerHeight: radius, transform: nil)
      context.saveGState()
      context.setShadow(
        offset: CGSize(width: 0, height: -0.016 * CGFloat(pixels)),
        blur: 0.027 * CGFloat(pixels), color: CGColor(gray: 0, alpha: 0.31))
      context.beginTransparencyLayer(auxiliaryInfo: nil)
      context.addPath(mask)
      context.clip()
      context.translateBy(x: inset, y: inset)
      context.scaleBy(x: plate.width, y: plate.height)
    }

    func rgb(_ color: Int) -> CGColor {
      CGColor(
        red: CGFloat(color >> 16) / 255, green: CGFloat(color >> 8 & 255) / 255,
        blue: CGFloat(color & 255) / 255, alpha: 1)
    }
    let group = self == .all
    let side: CGFloat = group ? 0.5 : 1
    do {
      defer {
        if mac {
          context.endTransparencyLayer()
          context.restoreGState()
        }
      }
      for (i, mascot) in (group ? Self.portraits : [self]).enumerated() {
        guard let source = image(mascot) else { return nil }
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: CGFloat(i % 2) * side, y: group && i < 2 ? side : 0)
        context.scaleBy(x: side, y: side)
        context.clip(to: unit)
        let tile = mascot.tile
        guard
          let gradient = CGGradient(
            colorsSpace: space,
            colors: [rgb(tile.top), rgb(tile.bottom)] as CFArray, locations: nil)
        else { return nil }
        context.drawLinearGradient(
          gradient, start: CGPoint(x: 0, y: 1), end: CGPoint(x: 0.4, y: 0),
          options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        context.draw(
          source,
          in: CGRect(x: tile.x, y: 1 - tile.scale - tile.y, width: tile.scale, height: tile.scale))
      }
    }
    return context.makeImage()
  }
}
