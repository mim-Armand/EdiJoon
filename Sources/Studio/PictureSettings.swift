import CoreGraphics
import Foundation

enum PictureColor: String, CaseIterable, Codable, Sendable {
  case white, black, cream, gold, coral, mint, blue, navy
  var hex: Int {
    switch self {
    case .white: 0xffffff
    case .black: 0
    case .cream: 0xffedd0
    case .gold: 0xffc14c
    case .coral: 0xfa605e
    case .mint: 0x53e4c9
    case .blue: 0x519cff
    case .navy: 0x101b38
    }
  }
  var cg: CGColor {
    CGColor(
      srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
      blue: CGFloat(hex & 255) / 255, alpha: 1)
  }
}

/// Values are relative to the oriented image and canvas. The persisted decision
/// works unchanged on a phone, a desktop display and the full-size export.
struct PictureSettings: Hashable, Codable, Sendable {
  enum Transition: String, CaseIterable, Codable, Sendable {
    case cut = "Cut"
    case dissolve = "Dissolve"
    case fade = "Fade to color"
  }
  var fill = false
  var scale = 1.0
  var x = 0.0
  var y = 0.0
  var rotation = 0.0
  var flipX = false
  var flipY = false
  var left = 0.0
  var right = 0.0
  var top = 0.0
  var bottom = 0.0
  var opacity = 1.0
  var transition: Transition = .cut
  var transitionFrames = 0
  mutating func resetFraming() {
    self = PictureSettings(
      correction: correction, keyframes: keyframes, stability: stability, specialist: specialist)
  }
  mutating func removeTransition() {
    transition = .cut
    transitionFrames = 0
  }
  var color: PictureColor = .black
  // Optional fields keep projects made before creator tools decodable.
  var correction: PictureCorrection?
  var keyframes: [PictureKeyframe]?
  var stability: PictureStability?
  var specialist: SpecialistPicture?
  var hasSpecialistEdits: Bool { specialist != nil }

  var hasCreatorEdits: Bool {
    correction != nil || keyframes != nil || stability != nil
  }

  var isValid: Bool {
    [left, right, top, bottom].allSatisfy { (0...0.9).contains($0) }
      && left + right <= 0.951 && top + bottom <= 0.951
      && (-1...1).contains(x) && (-1...1).contains(y) && (0.05...8).contains(scale)
      && (-180...180).contains(rotation) && (0...1).contains(opacity)
      && (0...86_400_000).contains(transitionFrames)
      && validCreatorEdits && specialist?.isValid != false
  }

  mutating func rescale(from: FrameRate, to: FrameRate) {
    if transitionFrames > 0 {
      transitionFrames = min(
        to.frameLimit, max(1, Int((Double(transitionFrames) * to.fps / from.fps).rounded())))
    }
  }

  func crop(_ size: CGSize) -> CGRect {
    CGRect(
      x: left * size.width, y: top * size.height,
      width: size.width * (1 - left - right), height: size.height * (1 - top - bottom))
  }

  func magnification(_ input: CGSize, in canvas: CGSize) -> CGFloat {
    let crop = crop(input)
    let w = canvas.width / crop.width
    let h = canvas.height / crop.height
    return (fill ? max(w, h) : min(w, h)) * scale
  }

  /// Top-left coordinates in both spaces. Crop at source resolution before
  /// applying rotation so a rotated cutout has transparent corners.
  func transform(_ input: CGSize, in canvas: CGSize) -> CGAffineTransform {
    let rect = crop(input)
    let s = magnification(input, in: canvas)
    return CGAffineTransform(translationX: (0.5 + x) * canvas.width, y: (0.5 + y) * canvas.height)
      .rotated(by: rotation * .pi / 180)
      .scaledBy(x: flipX ? -s : s, y: flipY ? -s : s)
      .translatedBy(x: -rect.midX, y: -rect.midY)
  }
}

struct TextOverlay: Identifiable, Hashable, Codable, Sendable {
  enum Kind: String, CaseIterable, Codable, Sendable {
    case title = "Title"
    case lowerThird = "Lower third"
    case credits = "Credits"
    case caption = "Caption"
  }
  enum Typeface: String, CaseIterable, Codable, Sendable {
    case modern = "Modern"
    case classic = "Classic"
    case bold = "Bold"
    case mono = "Mono"
    var name: String {
      switch self {
      case .modern: "HelveticaNeue-Medium"
      case .classic: "Georgia"
      case .bold: "HelveticaNeue-Bold"
      case .mono: "Menlo-Regular"
      }
    }
  }
  enum Alignment: String, CaseIterable, Codable, Sendable {
    case leading = "Left"
    case center = "Center"
    case trailing = "Right"
  }
  var id = UUID()
  var kind: Kind = .title
  var start = 0
  var end = 90
  var text = ""
  var font: Typeface = .bold
  var size = 0.088
  var alignment: Alignment = .center
  var ink: PictureColor = .white
  var background: PictureColor = .black
  var backgroundOpacity = 0.0
  var margin = 0.065
  var y = 0.5
  var burn = true
  var speaker: String?
  var language: String?
  var rtl: Bool?
  var displayText: String {
    guard let name = speaker?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
      return text
    }
    return "\(name) — \(text)"
  }
  var isValid: Bool {
    start >= 0 && end > start && end <= 86_400_000
      && (speaker.map {
        $0.utf8.count <= 256 && !$0.contains("\0") && !$0.contains(where: \.isNewline)
      } ?? true)
      && (language.map { !$0.isEmpty && $0.utf8.count <= 64 && !$0.contains("\0") } ?? true)
      && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && text.utf8.count <= 8192 && !text.contains("\0")
      && (0.02...0.24).contains(size) && (0...1).contains(backgroundOpacity)
      && (0...0.25).contains(margin) && (0...1).contains(y)
  }

  static func make(_ kind: Kind, from start: Int, to end: Int, text: String = "") -> Self {
    var item = TextOverlay(kind: kind, start: start, end: end, text: text)
    switch kind {
    case .caption:
      item.size = 0.056
      item.backgroundOpacity = 0.74
      item.font = .modern
      item.y = 0.94
    case .lowerThird:
      item.size = 0.063
      item.backgroundOpacity = 0.87
      item.background = .navy
      item.alignment = .leading
      item.y = 0.88
    case .credits:
      item.font = .classic
      item.size = 0.058
    case .title: break
    }
    return item
  }

  mutating func rescale(from: FrameRate, to: FrameRate) {
    start = min(to.frameLimit - 1, Int((Double(start) * to.fps / from.fps).rounded()))
    end = min(to.frameLimit, max(start + 1, Int((Double(end) * to.fps / from.fps).rounded())))
  }
}

struct PictureTransition: Hashable, Sendable {
  let frames: Range<Int>
  let style: PictureSettings.Transition
  let color: PictureColor

  static func limit(_ a: Clip, _ b: Clip?, style: PictureSettings.Transition) -> Int {
    guard style != .cut, a.hasVideo else { return 0 }
    if style == .fade {
      return min(max(1, a.frames / 2), b.map { max(1, $0.frames / 2) } ?? a.frames)
    }
    guard let b, b.hasVideo, a.end == b.position, a.layer == b.layer else { return 0 }
    let extra =
      (a.media?.isStill == true ? a.frames : Int(a.sourceFrames) - a.sourceOffset - a.frames)
      + (b.media?.isStill == true ? b.frames : b.sourceOffset)
    // Reserving half of either clip prevents neighboring dissolves from
    // colliding inside a short middle shot.
    return max(0, min(a.frames / 2, b.frames / 2, extra))
  }

  init?(_ a: Clip, _ b: Clip?) {
    let p = a.picture
    let n = min(p.transitionFrames, Self.limit(a, b, style: p.transition))
    guard n > 0 else { return nil }
    style = p.transition
    color = p.color
    if style == .dissolve, let b {
      let tail = a.media?.isStill == true ? n : Int(a.sourceFrames) - a.sourceOffset - a.frames
      let lead = b.media?.isStill == true ? n : b.sourceOffset
      let before = min(lead, max(n / 2, n - tail))
      frames = (a.end - before)..<(a.end - before + n)
    } else {
      frames = (a.end - n)..<(a.end + (b == nil ? 0 : n))
    }
  }

  func progress(_ frame: Int) -> Double {
    min(1, max(0, (Double(frame - frames.lowerBound) + 0.5) / Double(frames.count)))
  }
}
