import SwiftUI

/// Six five-second shots drawn directly at the requested source frame.
/// The monitor, lens and filmstrip all use the same source coordinates.
struct MotionFrame: View {
  let art: Int
  let frame: Int
  var body: some View {
    Canvas(opaque: true) { context, size in
      Self.draw(&context, size: size, art: art, frame: frame)
    }
    .accessibilityLabel(
      art < 0
        ? "Gap"
        : ["Red sails", "First light", "Deep blue", "Canyon road", "Pine pass", "Aurora"][
          min(5, max(art, 0))])
  }

  static func draw(_ ctx: inout GraphicsContext, size: CGSize, art: Int, frame: Int) {
    guard size.width > 0, size.height > 0 else { return }
    if art < 0 {
      ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
      return
    }
    var paint = ctx
    paint.clip(to: Path(CGRect(origin: .zero, size: size)))
    let scale = max(size.width / 1024, size.height / 576)
    paint.translateBy(x: size.width / 2 - 512 * scale, y: size.height / 2 - 288 * scale)
    paint.scaleBy(x: scale, y: scale)
    let reel = TravelPrint(
      g: paint, t: Double(min(149, max(0, frame))) / 149,
      detail: size.width >= 220)
    switch art {
    case 0: reel.sails()
    case 1: reel.sunrise()
    case 2: reel.whale()
    case 3: reel.canyon()
    case 4: reel.train()
    default: reel.aurora()
    }
    if reel.detail {
      paint.fill(TravelPrint.paper, with: .color(.white.opacity(0.085)))
    }
  }
}

private typealias XY = (Double, Double)
private func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }

private struct TravelPrint {
  let g: GraphicsContext
  let t: Double
  let detail: Bool

  // Stateless and deterministic, including when scrubbing backwards.
  static func random(_ index: Int) -> Double {
    var x = UInt32(truncatingIfNeeded: index) &* 747_796_405 &+ 2_891_336_453
    x = ((x >> ((x >> 28) + 4)) ^ x) &* 277_803_737
    return Double((x >> 22) ^ x) / 4_294_967_296
  }

  static let paper: Path = {
    var p = Path()
    for i in 0..<4200 {
      p.addRect(
        CGRect(
          x: random(i) * 1024, y: random(i + 9200) * 576,
          width: 0.4 + random(11300 + i) * 1.6, height: 0.7))
    }
    return p
  }()

  func path(_ points: [XY], close: Bool = true) -> Path {
    var p = Path()
    guard let first = points.first else { return p }
    p.move(to: pt(first.0, first.1))
    for point in points.dropFirst() { p.addLine(to: pt(point.0, point.1)) }
    if close { p.closeSubpath() }
    return p
  }

  func fill(_ p: Path, _ color: Int, _ opacity: Double = 1) {
    g.fill(p, with: .color(Color(hex: color).opacity(opacity)))
  }

  func poly(_ points: [XY], _ color: Int, _ opacity: Double = 1) {
    fill(path(points), color, opacity)
  }

  func line(_ points: [XY], _ color: Int, _ width: Double = 1, _ opacity: Double = 1) {
    g.stroke(
      path(points, close: false), with: .color(Color(hex: color).opacity(opacity)),
      style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
  }

  func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ color: Int, _ r: Double = 0) {
    fill(Path(roundedRect: .init(x: x, y: y, width: w, height: h), cornerRadius: r), color)
  }

  func disk(_ x: Double, _ y: Double, _ r: Double, _ color: Int, _ opacity: Double = 1) {
    fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), color, opacity)
  }

  func gradient(_ colors: [Int], _ from: Double = 0, _ to: Double = 576) {
    let rect = Path(CGRect(x: 0, y: from, width: 1024, height: to - from))
    g.fill(
      rect,
      with: .linearGradient(
        Gradient(colors: colors.map { Color(hex: $0) }),
        startPoint: pt(0, from), endPoint: pt(0, to)))
  }

  func sun(_ x: Double, _ y: Double, _ radius: Double, _ color: Int) {
    let stops = Gradient(colors: [Color(hex: color).opacity(0.75), Color(hex: color).opacity(0)])
    g.fill(
      Path(CGRect(x: 0, y: 0, width: 1024, height: 576)),
      with: .radialGradient(stops, center: pt(x, y), startRadius: radius, endRadius: radius * 3.6))
    disk(x, y, radius, color)
  }

  func clouds(_ color: Int, _ opacity: Double, speed: Double = 75) {
    for i in 0..<15 {
      let x = Self.random(i + 1210) * 1250 - 210 + t * speed
      let y = Self.random(i + 2523) * 204 + 17
      let w = Self.random(i + 115) * 140 + 55
      let h = 1 + Self.random(i + 918) * 6
      var p = Path()
      p.move(to: pt(x - w, y + h))
      p.addCurve(
        to: pt(x, y - h), control1: pt(x - w * 0.38, y + h * 0.68),
        control2: pt(x - w * 0.2, y - h * 1.6))
      p.addCurve(
        to: pt(x + w, y - h * 1.9), control1: pt(x + 0.45 * w, y - h * 0.36),
        control2: pt(x + 0.67 * w, y - h * 1.62))
      p.addLine(to: pt(x + 0.3 * w, y + h * 0.4))
      p.closeSubpath()
      fill(p, color, opacity * (0.4 + 0.6 * Self.random(i + 76)))
    }
  }

  func flock(_ x: Double, _ y: Double, _ ink: Int, _ count: Int = 5) {
    var p = Path()
    for i in 0..<count {
      let xx = x + Double(i) * 28 + Self.random(i + 1) * 20
      let yy = y + Self.random(i + 40) * 52 + 5 * sin(9 * t + Double(i))
      let s = 5 + Self.random(i + 3) * 6
      let lift = s * (0.24 + 0.42 * cos(t * 14 + Double(i) * 2.2))
      p.move(to: pt(xx - s, yy - lift))
      p.addQuadCurve(to: pt(xx, yy), control: pt(xx - s * 0.3, yy - lift - 2))
      p.addQuadCurve(to: pt(xx + s, yy - lift * 1.4), control: pt(xx + s * 0.24, yy - lift - 2))
    }
    g.stroke(p, with: .color(Color(hex: ink)), style: StrokeStyle(lineWidth: 1.7, lineCap: .round))
  }

  /// Wind-scoured skyline. Close ranges drift faster than distant peaks.
  func ridge(
    _ points: [XY], _ color: Int, shift: Double = 0, rough: Double = 5,
    pines: Double = 0, seed: Int = 1
  ) {
    let pitch = detail ? 5.0 : 15.0
    var p = Path()
    p.move(to: pt(-200, 660))
    for i in 1..<points.count {
      let a = points[i - 1]
      let b = points[i]
      let count = max(1, Int((b.0 - a.0) / pitch))
      for k in 0..<count {
        let f = Double(k) / Double(count)
        let index = seed * 3307 + i * 475 + k
        let x = a.0 + f * (b.0 - a.0) - shift * t
        let y = a.1 + f * (b.1 - a.1) + rough * (Self.random(index) - 0.5)
        p.addLine(to: pt(x, y))
        if pines > 0 {
          let h = pines * (0.18 + 0.82 * Self.random(index + 1620))
          p.addLine(to: pt(x + 2, y - h * 0.35))
          p.addLine(to: pt(x + 1, y - h * 0.3))
          p.addLine(to: pt(x + 3, y - h))
          p.addLine(to: pt(x + 5, y - h * 0.42))
          p.addLine(to: pt(x + 4, y - h * 0.47))
          p.addLine(to: pt(x + 6, y))
        }
      }
    }
    p.addLine(to: pt(1230, 660))
    p.closeSubpath()
    fill(p, color)
  }

  func pine(_ x: Double, _ y: Double, _ h: Double, _ ink: Int) {
    if !detail {
      poly([(x - h * 0.14, y), (x, y - h), (x + h * 0.14, y)], ink)
      return
    }
    var p = Path()
    p.move(to: pt(x, y - h))
    for sign in [-1.0, 1.0] {
      p.move(to: pt(x, y - h))
      for k in 1...14 {
        let u = Double(k) / 15
        let w = sign * h * u * (0.12 + Self.random(k + (sign > 0 ? 17 : 31)) * 0.07)
        let yy = y - h * (1 - u)
        p.addLine(to: pt(x + w, yy))
        p.addLine(to: pt(x + w * 0.68, yy - h * 0.028))
        p.addLine(to: pt(x + w * 0.81, yy))
        p.addLine(to: pt(x + w * 0.42, yy - h * 0.03))
      }
      p.addLine(to: pt(x + sign * h * 0.012, y))
      p.addLine(to: pt(x, y))
      p.closeSubpath()
    }
    fill(p, ink)
  }

  func ripples(_ horizon: Double, _ color: Int, _ count: Int = 160) {
    var p = Path()
    for i in 0..<(detail ? count : count / 4) {
      let depth = Self.random(i + 615)
      let wave = sin(t * 10 + Double(i))
      let x = Self.random(i + 511) * 1080 - 24 + wave * 8
      let y = horizon + depth * (576 - horizon) + wave * 1.5
      let w = (4 + depth * 98) * Self.random(i + 1122)
      p.move(to: pt(x, y))
      p.addLine(to: pt(x + w * 0.6, y - 0.4 - depth * 2.7))
      p.addLine(to: pt(x + w, y))
      p.closeSubpath()
    }
    fill(p, color, 0.41)
  }

  func sails() {
    gradient([0x447cb7, 0x91d5e8, 0xffeed4], 0, 343)
    sun(315, 171, 46, 0xfff9df)
    clouds(0xfff9ed, 0.58)
    ridge(
      [
        (-40, 241), (74, 185), (154, 221), (259, 167), (311, 199), (414, 224), (528, 175),
        (608, 202), (760, 103), (815, 144), (870, 117), (1100, 249),
      ], 0x7fa2be, shift: 8, rough: 10)
    let drift = t * 8
    poly(
      [
        (641 - drift, 180), (760 - drift, 103), (815 - drift, 144), (787 - drift, 136),
        (808 - drift, 168),
        (751 - drift, 120), (720 - drift, 157), (736 - drift, 132),
      ], 0xecf4f1)
    ridge(
      [
        (-50, 145), (126, 237), (227, 251), (422, 316), (586, 289), (666, 255), (727, 261),
        (862, 194), (1100, 172),
      ], 0x45739a, shift: 18, rough: 8)
    ridge(
      [
        (-50, 239), (119, 288), (174, 302), (346, 328), (549, 351), (803, 286), (915, 257),
        (1100, 217),
      ], 0x245671, shift: 29, pines: 20)
    ridge(
      [
        (-20, 275), (139, 321), (325, 346), (529, 395), (817, 326), (976, 289),
        (1120, 301),
      ], 0x123953, shift: 48, pines: 27)
    gradient([0x95d9e1, 0x2188a8, 0x0e3d68], 343)
    ripples(343, 0xc3eef0)
    let x = 262 + 482 * t
    let y = 422 + sin(10 * t) * 3
    for i in 0..<16 {
      let d = Double(i)
      let xx = x + sin(t * 6 + d) * 10
      let w = (71 - d * 2.6) * Self.random(8 + i)
      poly(
        [
          (xx - w, y + d * 10), (xx + w, y + d * 10), (xx + w * 0.4, y + d * 10 + 5),
          (xx - w * 0.95, y + d * 10 + 2),
        ],
        0xed482e, 0.72 - d * 0.035)
    }
    poly(
      [
        (x - 340, y + 7), (x - 70, y - 6), (x + 92, y), (x - 3, y + 5), (x - 175, y + 17),
        (x - 87, y + 6),
      ], 0xdffbfd)
    poly(
      [(x - 100, y - 27), (x + 106, y - 30), (x + 66, y - 3), (x + 43, y + 1), (x - 79, y)],
      0x152436)
    poly([(x - 100, y - 27), (x + 106, y - 30), (x + 95, y - 23), (x - 95, y - 22)], 0xffedcf)
    let top = y - 239
    line([(x - 1, y - 25), (x - 1, top)], 0x272834, 3.3)
    line([(x - 97, y - 27), (x - 2, top + 3), (x + 95, y - 30)], 0x263244, 1.2)
    var p = Path()
    p.move(to: pt(x - 5, top + 12))
    p.addQuadCurve(to: pt(x - 112, y - 46), control: pt(x - 68 + sin(9 * t) * 6, top + 126))
    p.addLine(to: pt(x - 7, y - 39))
    p.closeSubpath()
    fill(p, 0xef3720)
    poly([(x - 6, top + 27), (x - 24, y - 45), (x - 6, y - 39)], 0xbb2020)
    poly([(x - 50, y - 142), (x - 6, y - 131), (x - 6, y - 126), (x - 53, y - 137)], 0xffb687)
    p = Path()
    p.move(to: pt(x + 5, top + 18))
    p.addQuadCurve(to: pt(x + 83, y - 56), control: pt(x + 56 + cos(t * 8) * 6, top + 124))
    p.addLine(to: pt(x + 6, y - 40))
    p.closeSubpath()
    fill(p, 0xfff2dc)
    poly([(x + 5, top + 20), (x + 13, y - 62), (x + 81, y - 56), (x + 6, y - 40)], 0xf8c687)
    poly([(x - 1, top), (x - 52, top + 6 + 4 * sin(t * 9)), (x - 1, top + 13)], 0xea341e)
    flock(89 + 160 * t, 60, 0x1c4560)
    ridge(
      [(-40, 478), (79, 522), (231, 579), (560, 610), (872, 583), (1100, 522)], 0x0d2a3c, shift: 62,
      pines: 12)
  }

  func balloon(_ x: Double, _ y: Double, _ r: Double, _ colors: [Int], far: Bool = false) {
    // The curved gores meet at the crown and taper into the burner skirt.
    var local = g
    local.translateBy(x: x, y: y)
    local.scaleBy(x: r, y: r)
    func meridian(_ p: inout Path, _ f: Double, reverse: Bool) {
      let a = pt(f * 1.03, -0.99)
      let b = pt(f * 1.20, -0.19)
      let c = pt(f * 0.90, 0.45)
      let d = pt(f * 0.75, 0.76)
      let e = pt(f * 0.31, 1.01)
      if reverse {
        p.addCurve(to: c, control1: e, control2: d)
        p.addCurve(to: pt(0, -1), control1: b, control2: a)
      } else {
        p.addCurve(to: c, control1: a, control2: b)
        p.addCurve(to: pt(f * 0.21, 1.27), control1: d, control2: e)
      }
    }
    let n = far ? 5 : 11
    for i in 0..<n {
      let a = -cos(Double(i) * Double.pi / Double(n))
      let b = -cos(Double(i + 1) * Double.pi / Double(n))
      var p = Path()
      p.move(to: pt(0, -1))
      meridian(&p, a, reverse: false)
      p.addLine(to: pt(b * 0.21, 1.27))
      meridian(&p, b, reverse: true)
      p.closeSubpath()
      let ink = Color(hex: colors[i % colors.count])
      local.fill(p, with: .color(ink))
      local.stroke(p, with: .color(ink), lineWidth: 0.007)
      let shade = max(0, 0.22 - 0.34 * b)
      if !far { local.fill(p, with: .color(Color(hex: 0x370e2a).opacity(shade))) }
    }
    let black = Color(hex: 0x301927)
    var strings = Path()
    for f in [-1.0, -0.4, 0.4, 1.0] {
      strings.move(to: pt(f * 0.20, 1.23))
      strings.addLine(to: pt(f * 0.11, 1.51))
    }
    local.stroke(strings, with: .color(black), lineWidth: far ? 0.042 : 0.013)
    local.fill(Path(CGRect(x: -0.205, y: 1.20, width: 0.41, height: 0.075)), with: .color(black))
    local.fill(
      Path(roundedRect: .init(x: -0.132, y: 1.48, width: 0.264, height: 0.188), cornerRadius: 0.03),
      with: .color(black))
    if !far {
      local.fill(
        Path(CGRect(x: 0.03, y: 1.50, width: 0.09, height: 0.14)),
        with: .color(Color(hex: 0xbd5e2d)))
      local.fill(
        Path(ellipseIn: .init(x: -0.03, y: 1.29, width: 0.06, height: 0.13)),
        with: .color(Color(hex: 0xffdb63)))
    }
  }

  func sunrise() {
    gradient([0xd85a56, 0xff9f64, 0xffdb94, 0xffedac], 0, 367)
    sun(713 - 12 * t, 215 - 26 * t, 71, 0xfff9cf)
    clouds(0xffe6a4, 0.56, speed: 56)
    ridge(
      [
        (-40, 250), (70, 195), (152, 215), (296, 176), (412, 238), (528, 225), (652, 271),
        (794, 230), (930, 174), (1080, 242),
      ],
      0xee9c6c, shift: 7, rough: 12)
    ridge(
      [
        (-40, 150), (73, 225), (129, 204), (183, 241), (283, 224), (344, 293), (404, 272),
        (541, 324),
        (671, 280), (715, 309), (825, 234), (882, 259), (994, 185), (1080, 204),
      ], 0xd47556, shift: 15, rough: 8)
    ridge(
      [
        (-60, 197), (121, 282), (210, 257), (290, 301), (394, 316), (497, 376), (626, 315),
        (696, 333),
        (813, 289), (862, 298), (1024, 226), (1100, 293),
      ], 0xa35353, shift: 21, rough: 8)
    // A ribbon of sunlit haze winds through the mountain pass.
    poly([(301, 313), (687, 360), (827, 410), (404, 366)], 0xf9ae73, 0.42)
    ridge(
      [
        (-50, 275), (63, 242), (174, 334), (237, 331), (365, 386), (551, 394), (731, 360),
        (925, 342),
        (1110, 277),
      ], 0x713e50, shift: 35, pines: 8)
    ridge(
      [(-85, 213), (75, 313), (252, 367), (324, 362), (677, 477), (895, 355), (1110, 342)],
      0x412d42, shift: 51, rough: 7, pines: 16)
    ridge(
      [
        (-10, 456), (169, 471), (254, 443), (406, 487), (558, 424), (724, 393), (803, 351),
        (1130, 298),
      ],
      0x24293a, shift: 66, pines: 21)
    ridge(
      [
        (-50, 323), (51, 395), (160, 422), (322, 454), (384, 481), (595, 516), (766, 486),
        (979, 438), (1180, 347),
      ], 0x151f2e, shift: 103, pines: 32)
    for i in 0..<16 {
      let u = Double(i)
      let x = 20 + u * 19 - t * 106
      pine(x, 468 + u * 5, 195 - 10 * u + 60 * Self.random(i + 277), 0x151f2e)
      pine(885 + u * 20 - t * 123, 521 - u * 5, 68 + u * 5 + 70 * Self.random(i + 276), 0x111927)
    }
    balloon(183 + 61 * t, 182 - 43 * t, 19, [0x934650, 0xe69b65], far: true)
    balloon(823 + 65 * t, 249 - 34 * t, 15, [0xd3614b, 0x733344], far: true)
    flock(614 + 135 * t, 66 + 9 * sin(3 * t), 0x713240, 4)
    balloon(
      327 + 321 * t, 233 - 118 * t + sin(t * 7) * 9, 85 + 9 * sin(t * 3.0),
      [0x233044, 0xe93b25, 0xffb446, 0xfef0b8, 0xef4e27, 0xb92125])
  }

  func whale() {
    gradient([0x1b9ba6, 0x74d7c0, 0xffeec1], 0, 309)
    sun(254 + 7 * t, 129, 57, 0xfff5d1)
    clouds(0xeaf6db, 0.7)
    flock(734 - 173 * t, 58 + 14 * t, 0x075161)
    ridge(
      [
        (-30, 266), (58, 226), (122, 232), (133, 256), (278, 288), (371, 314), (716, 309),
        (754, 278), (831, 244), (865, 241), (899, 179), (928, 178), (1005, 224), (1090, 214),
      ], 0x398884, shift: 18)
    gradient([0x25899c, 0x174869], 286)
    ripples(287, 0xbeffec, 70)
    func swell(_ level: Double, _ height: Double, _ ink: Int, _ speed: Double) {
      var p = Path()
      p.move(to: pt(-10, 580))
      for i in 0...96 {
        let x = 11 * Double(i)
        let a = x * 0.014 + speed * t
        let y = level + height * (sin(a) + 0.32 * sin(2.12 * a + 1.7) + 0.15 * cos(3 * a - 1.2))
        p.addLine(to: pt(x, y))
      }
      p.addLine(to: pt(1056, 580))
      p.closeSubpath()
      fill(p, ink)
    }
    swell(325, 17, 0x146479, 4.4)
    let x = 337 + t * 349
    let y = 356 - 138 * (4 * t * (1 - t))
    var animal = g
    animal.translateBy(x: x, y: y)
    animal.rotate(by: .degrees(-31 + 53 * t))
    let body = Path { p in
      p.move(to: pt(-140, 28))
      p.addCurve(to: pt(103, -67), control1: pt(-60, -31), control2: pt(-7, -84))
      p.addCurve(to: pt(155, -23), control1: pt(159, -59), control2: pt(177, -44))
      p.addCurve(to: pt(-50, 50), control1: pt(133, 28), control2: pt(51, 53))
      p.addCurve(to: pt(-142, 78), control1: pt(-92, 46), control2: pt(-120, 68))
      p.addCurve(to: pt(-197, 123), control1: pt(-162, 88), control2: pt(-183, 111))
      p.addCurve(to: pt(-140, 28), control1: pt(-199, 76), control2: pt(-167, 43))
      p.closeSubpath()
    }
    animal.fill(body, with: .color(Color(hex: 0x0e3445)))
    let tail = Path { p in
      p.move(to: pt(-180, 103))
      p.addQuadCurve(to: pt(-263, 84), control: pt(-228, 65))
      p.addQuadCurve(to: pt(-201, 132), control: pt(-229, 92))
      p.addQuadCurve(to: pt(-177, 183), control: pt(-190, 165))
      p.addQuadCurve(to: pt(-180, 103), control: pt(-157, 139))
      p.closeSubpath()
    }
    animal.fill(tail, with: .color(Color(hex: 0x0e3445)))
    let jaw = Path { p in
      p.move(to: pt(-63, 51))
      p.addCurve(to: pt(155, -24), control1: pt(11, 25), control2: pt(105, 12))
      p.addCurve(to: pt(-63, 51), control1: pt(142, 12), control2: pt(69, 58))
      p.closeSubpath()
    }
    animal.fill(jaw, with: .color(Color(hex: 0xafd9cd)))
    for i in 0..<4 {
      let d = Double(i)
      let p = Path { l in
        l.move(to: pt(-24, 47))
        l.addQuadCurve(to: pt(150, -16), control: pt(61 + d * 7, 35 + d * 6))
      }
      animal.stroke(p, with: .color(Color(hex: 0x396873)), lineWidth: 1.2)
    }
    let fin = Path { p in
      p.move(to: pt(24, 11))
      p.addQuadCurve(to: pt(-136, 90), control: pt(-10, 81))
      p.addQuadCurve(to: pt(-21, 8), control: pt(-80, 66))
      p.closeSubpath()
    }
    animal.fill(fin, with: .color(Color(hex: 0x092536)))
    animal.fill(path([(-49, -33), (-105, -38), (-81, -5)]), with: .color(Color(hex: 0x0e3445)))
    animal.fill(
      Path(ellipseIn: .init(x: 73, y: -11, width: 6, height: 6)), with: .color(Color(hex: 0xc1f5eb))
    )
    swell(372, 23, 0x43c6b9, 6.1)
    var spray = Path()
    for i in 0..<(detail ? 190 : 38) {
      let age = (Self.random(i + 102) + t * 1.65).truncatingRemainder(dividingBy: 1)
      let base = x - 53 * cos(t * Double.pi) - 69
      let xx = base + age * (Self.random(i + 701) - 0.5) * 400
      let yy = 379 - age * (1 - age) * 610 * Self.random(i + 212)
      let size = 2 + 10 * Self.random(i + 228) * (1 - age)
      spray.addEllipse(in: .init(x: xx, y: yy, width: size, height: size))
    }
    fill(spray, 0xe8fff0, 0.91)
    swell(391, 22, 0xe6ffe6, 6.8)
    swell(403, 21, 0x1a9a9f, 6.8)
    swell(438, 27, 0x006988, 5.6)
    swell(504, 29, 0x39b8ae, 8.1)
    swell(516, 31, 0x124263, 8.1)
    ripples(396, 0xbaf1dd, 110)
  }

  func canyon() {
    gradient([0x42779a, 0x90bec3, 0xf8e0ac], 0, 369)
    sun(769, 103, 43, 0xfff3c5)
    clouds(0xffebbb, 0.65)
    ridge(
      [
        (-30, 242), (87, 251), (160, 295), (196, 294), (241, 257), (248, 168), (343, 164),
        (367, 198), (401, 269), (518, 307), (564, 237), (599, 223), (621, 150), (720, 151),
        (735, 254), (795, 268), (854, 183), (954, 167), (994, 278), (1210, 289),
      ], 0xc5735a, shift: 75)
    func mesa(_ x: Double, _ y: Double, _ w: Double, _ h: Double) {
      var local = g
      local.translateBy(x: x, y: y)
      local.scaleBy(x: w / 200, y: h / 320)
      let outline: [XY] = [
        (-194, 332), (-98, 239), (-82, 206), (-79, 143), (-62, 96), (-49, 31), (-32, 23), (-30, 4),
        (3, 0), (31, 7), (37, 16), (48, 18), (68, 136), (81, 138), (89, 206), (122, 271),
        (197, 320),
      ]
      let base = path(outline)
      local.fill(base, with: .color(Color(hex: 0x983d33)))
      local.clip(to: base)
      local.fill(
        path([
          (-179, 0), (11, 0), (0, 36), (-9, 39), (-7, 101), (-24, 169), (-25, 233), (-95, 320),
          (-196, 340),
        ]),
        with: .color(Color(hex: 0xf38643)))
      local.fill(
        path([(36, 0), (63, 184), (39, 205), (111, 320), (197, 320), (120, 0)]),
        with: .color(Color(hex: 0x6b3032)))
      for i in 0..<19 {
        let b = Self.random(i + 431) * 236
        let opacity = 0.10 + 0.25 * Self.random(i + 2464)
        local.fill(
          path([(-157, b), (151, b + 3), (79, b + 5), (-161, b + 6)]),
          with: .color(Color(hex: 0xffbe70).opacity(opacity)))
      }
    }
    mesa(199 - t * 121, 75, 182, 319)
    mesa(413 - t * 121, 191, 94, 169)
    mesa(970 - t * 121, 48, 197, 314)
    ridge(
      [
        (-30, 256), (23, 248), (140, 322), (418, 347), (652, 326), (811, 281), (917, 290),
        (1160, 248),
      ], 0xb44b34, shift: 103, rough: 6)
    gradient([0xef8545, 0xea6a31, 0x9e352b], 350)
    ripples(346, 0xffb65f, 74)
    box(0, 409, 1024, 83, 0x472837)
    box(0, 421, 1024, 4, 0xffd790)
    for i in 0..<8 {
      box(Double(i) * 176 - 160 * t, 467, 87, 4, 0xf2ad61)
    }
    let x = 276 + t * 439
    let y = 432 + cos(t * 29) * 1.4
    let ink = 0x252333
    fill(Path(ellipseIn: .init(x: x - 130, y: y - 9, width: 251, height: 15)), ink, 0.7)
    box(x - 111, y - 119, 160, 12, ink, 4)
    box(x - 91, y - 135, 87, 17, 0xb74c32, 5)
    box(x + 5, y - 129, 24, 11, 0xebac58, 3)
    box(x - 114, y - 112, 202, 95, 0xffd895, 10)
    poly(
      [
        (x + 70, y - 110), (x + 90, y - 105), (x + 117, y - 49), (x + 114, y - 19),
        (x + 79, y - 17),
      ], 0xffe6ac)
    box(x - 114, y - 63, 229, 45, 0xcd4234, 4)
    box(x - 114, y - 29, 230, 12, 0x842f32, 3)
    for i in 0..<3 {
      box(x - 104 + Double(i) * 43, y - 99, 38, 32, ink, 4)
      box(x - 101 + Double(i) * 43, y - 97, 32, 10, 0x426274, 2)
    }
    poly([(x + 32, y - 100), (x + 79, y - 100), (x + 94, y - 67), (x + 32, y - 67)], ink)
    poly([(x + 86, y - 101), (x + 91, y - 100), (x + 107, y - 68), (x + 100, y - 67)], 0x43505b)
    line([(x + 21, y - 101), (x + 21, y - 26)], 0xa66849, 1.8)
    box(x + 29, y - 58, 14, 4, ink, 2)
    box(x + 104, y - 52, 12, 12, 0xffeb8e, 3)
    box(x + 92, y - 23, 32, 7, 0xffdfa2, 3)
    for d in [-68.0, 67.0] {
      disk(x + d, y - 10, 20, ink)
      disk(x + d, y - 10, 10, 0xc1a194)
      disk(x + d, y - 10, 5, 0xffdb8e)
      let angle = t * 25
      line([(x + d, y - 10), (x + d + 10 * cos(angle), y - 10 + 10 * sin(angle))], ink, 2)
    }
    for i in 0..<12 {
      let xx = Double(i) * 153 - t * 411
      let yy = 542 + Self.random(i + 8) * 31
      let s = 32 + Self.random(i + 131) * 58
      line([(xx, yy), (xx, yy - s)], 0x542633, 9)
      line(
        [
          (xx - 14, yy - s * 0.74), (xx - 14, yy - s * 0.47), (xx, yy - s * 0.47),
          (xx + 17, yy - s * 0.52), (xx + 17, yy - s * 0.88),
        ], 0x542633, 7)
    }
    ridge(
      [
        (-40, 533), (78, 523), (230, 554), (361, 529), (530, 557), (873, 531), (1024, 551),
        (1510, 523),
      ],
      0x462237, shift: 408, rough: 8)
  }

  func train() {
    gradient([0x6ba597, 0xe4d694, 0xffdf9f], 0, 280)
    clouds(0xfff8c6, 0.48)
    ridge(
      [
        (-80, 64), (40, 139), (128, 91), (252, 187), (357, 154), (430, 183), (565, 88), (652, 139),
        (737, 73), (801, 116), (843, 78), (1110, 195),
      ], 0x70998a, shift: 19, rough: 13)
    ridge(
      [
        (-70, 62), (35, 85), (243, 223), (361, 198), (500, 259), (608, 193), (716, 192), (905, 94),
        (1130, 88),
      ], 0x3e776b, shift: 37, pines: 25)
    ridge(
      [(-18, 109), (168, 209), (363, 294), (578, 351), (829, 188), (1110, 170)], 0x275852,
      shift: 59, pines: 33)
    ridge(
      [(-55, 172), (147, 290), (290, 318), (512, 407), (742, 371), (1140, 167)], 0x123e3d,
      shift: 79, pines: 46)
    // Masonry viaduct with open arches above the gorge.
    for i in 0..<9 {
      let x = Double(i) * 151 - t * 104
      var p = Path()
      p.move(to: pt(x, 330))
      p.addLine(to: pt(x, 576))
      p.addLine(to: pt(x + 15, 576))
      p.addLine(to: pt(x + 15, 456))
      p.addCurve(to: pt(x + 138, 456), control1: pt(x + 15, 337), control2: pt(x + 138, 337))
      p.addLine(to: pt(x + 138, 576))
      p.addLine(to: pt(x + 152, 576))
      p.addLine(to: pt(x + 152, 330))
      p.closeSubpath()
      fill(p, 0xa97150)
      box(x + 3, 353, 8, 223, 0xeab361)
      box(x - 4, 334, 158, 7, 0xeec475)
    }
    box(0, 323, 1024, 9, 0x1e282c)
    let x = 273 + t * 579
    let steam = 0xffedbf
    for i in 0..<29 {
      let a = (Double(i) / 29 + t * 1.1).truncatingRemainder(dividingBy: 1)
      let xx = x + 44 - a * 427
      let yy = 234 - a * 112 + sin(a * 11 + t * 7) * 7
      disk(xx, yy, 10 + a * 32, steam, min(1, (1 - a) * 1.9))
    }
    for i in 1...6 {
      let car = x - Double(i) * 176 - 59
      box(car, 294, 190, 12, 0x151f25)
      box(car, 258, 170, 50, 0xc83f23, 3)
      box(car, 278, 167, 7, 0xffae4c)
      box(car - 1, 248, 174, 12, 0x1c2727, 5)
      for j in 0..<8 { box(car + 10 + Double(j) * 20, 264, 14, 21, 0xffdf7b, 2) }
      for d in [18, 39, 130, 151] { disk(car + Double(d), 312, 11, 0x161c23) }
    }
    let black = 0x172325
    box(x - 65, 262, 140, 50, black, 12)
    box(x - 65, 241, 48, 69, 0xc53f23)
    box(x - 72, 235, 61, 8, black)
    box(x - 58, 248, 26, 24, 0xffdb73, 3)
    box(x + 32, 236, 20, 36, black)
    box(x + 27, 233, 30, 10, black, 2)
    box(x - 70, 297, 152, 8, 0xd44326)
    disk(x + 72, 276, 9, 0xffec94)
    for d in [-40.0, -1, 38] {
      disk(x + d, 306, 18, 0x172125)
      disk(x + d, 306, 12, 0xab4d2f)
    }
    let ry = 306 + sin(t * 39) * 7
    line([(x - 40, ry), (x + 38, ry)], 0xffbe6a, 4)
    ridge(
      [
        (-60, 331), (139, 423), (302, 477), (495, 571), (631, 480), (794, 438), (885, 452),
        (1240, 286),
      ], 0x0c3434, shift: 138, rough: 8, pines: 43)
    for i in 0..<19 {
      let xx = Double(i) * 81 - t * 348
      let h = 35 + Self.random(i + 3) * 145 + pow(abs(xx - 500) / 500, 3) * 153
      pine(xx, 600, h, 0x082627)
    }
  }

  func aurora() {
    gradient([0x0a1136, 0x261852, 0x6e5594, 0xf5a889], 0, 420)
    var stars = Path()
    for i in 0..<(detail ? 364 : 70) {
      let x = Self.random(i + 123) * 1100 - 23 * t
      let y = Self.random(i + 937) * 344
      let r = Self.random(i + 643) * 2.3
      stars.addEllipse(in: CGRect(x: x, y: y, width: r, height: r))
    }
    fill(stars, 0xfff8ff, 0.78)
    for i in 0..<3 {
      let n = Double(i)
      var p = Path()
      for j in 0...94 {
        let x = Double(j) * 11
        let angle = x / 171 + 5 * t + n * 0.73
        let y = 139 + n * 34 + 59 * sin(angle) + 26 * sin(2.8 * angle + t * 2)
        p.move(to: pt(x + 18 * cos(angle), y - 167))
        p.addLine(to: pt(x + 45, y - 143))
        p.addLine(to: pt(x + 13, y + 8))
        p.addLine(to: pt(x, y))
        p.closeSubpath()
      }
      let glow = Color(hex: [0x8979fd, 0x3fddff, 0x44ffd6][i])
      let shades = Gradient(colors: [glow.opacity(0), glow.opacity(0.45), glow.opacity(0.08)])
      g.fill(
        p,
        with: .linearGradient(
          shades, startPoint: pt(684, -55 + n * 18), endPoint: pt(634, 262 + n * 27)))
    }
    let x = 198 + t * 601
    let y = 229 - t * 158
    let streak = path([(x - 132, y + 37), (x, y - 2), (x + 3, y + 1)])
    g.fill(
      streak,
      with: .linearGradient(
        Gradient(colors: [.clear, .white]), startPoint: pt(x - 125, y + 36), endPoint: pt(x, y)))
    disk(x, y, 2, 0xfffaff)
    ridge(
      [
        (-70, 247), (74, 281), (127, 233), (236, 346), (332, 275), (393, 320), (524, 215),
        (589, 272), (641, 235), (754, 307), (883, 175), (1050, 301),
      ], 0xaea7cb, rough: 12)
    ridge(
      [
        (-30, 156), (95, 286), (145, 273), (248, 388), (336, 329), (451, 273), (473, 303),
        (591, 147), (647, 236), (668, 224), (767, 338), (887, 282), (1071, 188),
      ], 0x212352, rough: 12)
    poly(
      [
        (413, 366), (591, 147), (647, 236), (603, 194), (615, 238), (581, 185), (569, 251),
        (555, 227), (504, 320), (510, 279),
      ], 0xe8d7ee)
    poly([(557, 314), (591, 176), (685, 358), (566, 251), (536, 385), (487, 397)], 0x3e3c76)
    poly(
      [(204, 414), (451, 273), (473, 303), (431, 297), (396, 345), (370, 333), (271, 402)],
      0xa3a5d1)
    ridge(
      [
        (-45, 252), (99, 352), (253, 407), (432, 444), (631, 392), (727, 332), (846, 338),
        (1090, 252),
      ], 0x151637, shift: 34, pines: 14)
    gradient([0x7291be, 0x283166, 0x11102e], 429)
    ripples(429, 0x82dfeb, 86)
    ridge(
      [(-20, 411), (147, 486), (304, 570), (589, 621), (824, 478), (1110, 407)], 0x0c1128,
      shift: 66, pines: 22)
    for i in 0..<7 {
      let xx = Double(i) * 48 - 81 * t
      pine(xx, 580, 228 - 20 * Double(i), 0x0a0e27)
      pine(823 + xx, 556, 86 + 22 * Double(i), 0x090f28)
    }
  }
}
