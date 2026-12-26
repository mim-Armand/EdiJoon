import CoreText
import Foundation

/// Both viewers and the render worker draw the same shaped Core Text lines.
/// Cache the tight type plate, never a canvas-sized bitmap for every cue.
struct TextStamp: @unchecked Sendable {
  let image: CGImage
  let rect: CGRect

  init?(_ item: TextOverlay, canvas: CGSize) {
    guard item.isValid, canvas.width > 0, canvas.height > 0,
      canvas.width <= 32768, canvas.height <= 32768
    else { return nil }
    let safe = CGRect(origin: .zero, size: canvas)
      .insetBy(dx: canvas.width * item.margin, dy: canvas.height * item.margin)
    var size = item.size * min(canvas.height, canvas.width)
    let text = item.displayText as NSString
    var alignment: CTTextAlignment =
      switch item.alignment {
      case .center: .center
      case .leading: .left
      case .trailing: .right
      }
    var direction: CTWritingDirection =
      item.rtl.map { $0 ? .rightToLeft : .leftToRight } ?? .natural
    let paragraph = withUnsafePointer(to: &alignment) { pointer in
      withUnsafePointer(to: &direction) { base in
        let settings = [
          CTParagraphStyleSetting(
            spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: pointer),
          CTParagraphStyleSetting(
            spec: .baseWritingDirection, valueSize: MemoryLayout<CTWritingDirection>.size,
            value: base),
        ]
        return CTParagraphStyleCreate(settings, settings.count)
      }
    }
    for _ in 0..<8 {
      let font = CTFontCreateWithName(item.font.name as CFString, max(size, 0.1), nil)
      var attrs: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): item.ink.cg,
        NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraph,
      ]
      if let language = item.language {
        attrs[NSAttributedString.Key(kCTLanguageAttributeName as String)] = language
      }
      let string = NSAttributedString(string: text as String, attributes: attrs)
      let setter = CTFramesetterCreateWithAttributedString(string)
      let pad = min(size * 0.32, safe.width * 0.1, safe.height * 0.1)
      let maximum = CGSize(width: max(1, safe.width - pad * 2), height: 1_000_000)
      let bounds = CTFramesetterSuggestFrameSizeWithConstraints(
        setter, CFRange(location: 0, length: 0), nil, maximum, nil)
      if bounds.height + 2 * pad > safe.height + 1 && size > 0.5 {
        size *= 0.92 * safe.height / (bounds.height + 2 * pad)
        continue
      }
      let width = max(1, Int(min(safe.width, bounds.width + pad * 2 + 2).rounded(.up)))
      let height = max(1, Int(min(safe.height, bounds.height + pad * 2 + 2).rounded(.up)))
      guard width * height <= 33_554_432,
        let context = CGContext(
          data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return nil }
      let box = CGRect(x: 0, y: 0, width: width, height: height)
      if item.backgroundOpacity > 0,
        let background = item.background.cg.copy(alpha: item.backgroundOpacity)
      {
        context.setFillColor(background)
        context.fill(box)
      }
      context.setShadow(
        offset: CGSize(width: 0, height: -size * 0.04), blur: size * 0.11,
        color: CGColor(gray: 0, alpha: 0.62))
      let path = CGPath(rect: box.insetBy(dx: pad, dy: pad), transform: nil)
      let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), path, nil)
      if CTFrameGetVisibleStringRange(frame).length < text.length && size > 0.5 {
        size *= 0.85
        continue
      }
      CTFrameDraw(frame, context)
      guard let result = context.makeImage() else { return nil }
      image = result
      let x: CGFloat =
        switch item.alignment {
        case .leading: safe.minX
        case .trailing: safe.maxX - box.width
        case .center: safe.midX - box.width / 2
        }
      let y = min(safe.maxY - box.height, max(safe.minY, canvas.height * item.y - box.height / 2))
      rect = box.offsetBy(dx: x.rounded(), dy: y.rounded())
      return
    }
    return nil
  }
}
