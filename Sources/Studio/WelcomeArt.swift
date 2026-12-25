import SwiftUI

/// An adaptive title frame. Keep the sun, reflections and boat in shot as
/// the window narrows, leaving the left of the frame clear for the controls.
struct WelcomeArt: View {
  let compact: Bool

  var body: some View {
    Canvas(opaque: true) { context, size in
      let w = size.width
      let h = size.height
      guard w > 0, h > 0 else { return }
      let x = w * (compact ? 0.735 : 0.747)
      let y = h * (compact ? 0.445 : 0.4)
      let horizon = h * (compact ? 0.61 : 0.68)
      let bounds = Path(CGRect(origin: .zero, size: size))
      let sun = CGPoint(x: x, y: y)
      let radius = min(h * 0.117, w * 0.061)
      let spread = min(w * 0.64, h * 1.68)
      let surface = TimelineDesign.tandem.surface

      // Stable detail on resize and redraw.
      var seed: UInt64 = 4421
      func unit() -> CGFloat {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1
        return CGFloat(seed >> 40) / 16_777_216
      }
      func gradient(_ colors: [Int]) -> Gradient { Gradient(colors: colors.map(Color.init(hex:))) }
      context.fill(
        bounds,
        with: .radialGradient(
          gradient([0xffca8a, 0xf79781, 0x9b7693, 0x395878, 0x142942, 0x101623]),
          center: sun, startRadius: radius, endRadius: spread))
      context.fill(
        bounds,
        with: .linearGradient(
          Gradient(colors: [Color(hex: 0x132745).opacity(0.72), .clear]),
          startPoint: .zero, endPoint: .init(x: 0, y: y)))
      for _ in 0..<Int(w / 10) {
        let px = unit() * w
        let py = unit() * y
        let r = unit() * 1.4 + 0.4
        let opacity = 0.5 * unit()
        if abs(px - x) > spread * 0.31 {
          context.fill(
            Path(ellipseIn: CGRect(x: px, y: py, width: r, height: r)),
            with: .color(.white.opacity(opacity)))
        }
      }
      context.fill(
        Path(
          ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)),
        with: .linearGradient(
          gradient([0xfffbd2, 0xffdc95]), startPoint: .init(x: x, y: y - radius),
          endPoint: .init(x: x, y: y + radius)))
      seed = 103
      for _ in 0..<34 {
        let px = x + (unit() - 0.55) * spread * 1.4
        let py = h * (0.25 + unit() * 0.23)
        let width = spread * unit() * 0.22
        context.fill(
          Path(ellipseIn: CGRect(x: px, y: py, width: width, height: unit() * 2.8)),
          with: .color(Color(hex: 0xffdeb4).opacity(unit() * 0.38)))
      }

      // Layered headlands, with a bright pass through the centre.
      func ridge(_ index: Int, _ top: Int, _ base: Int) {
        seed = UInt64(240 + index)
        var path = Path()
        path.move(to: CGPoint(x: 0, y: horizon))
        let phase = CGFloat(index) * 4.6
        for i in 0...Int(ceil(w / 2)) {
          let px = CGFloat(i) * 2
          let t = (px - x) / spread
          let height = min(abs(t + sin(phase) * 0.06) * 1.2, 0.48)
          let scale = 0.21 + height
          let waves =
            0.11 * sin(21 * t + phase) + 0.053 * sin(48 * t - phase)
            + 0.025 * sin(108 * t + phase) + 0.015 * sin(210 * t)
          let up = height * 0.64 + scale * (waves + unit() * 0.024) + 0.145 - CGFloat(index) * 0.092
          let py = horizon - max(0, up) * h
          path.addLine(to: .init(x: px, y: py))
          let tree = h * (0.005 + unit() * min(up, 0.18) * 0.24)
          if index == 3 && up > 0.01 {
            path.addLine(to: .init(x: px + 1, y: py - tree))
            path.addLine(to: .init(x: px + 2, y: py))
          }
        }
        path.addLine(to: .init(x: w, y: horizon))
        context.fill(
          path,
          with: .linearGradient(
            gradient([top, base]),
            startPoint: .init(x: 0, y: horizon - h * 0.23), endPoint: .init(x: 0, y: horizon)))
      }
      ridge(0, 0x936980, 0xffae91)
      ridge(1, 0x474c73, 0xbd8293)
      ridge(2, 0x253959, 0x5e6883)
      ridge(3, 0x112742, 0x254364)

      let lake = Path(CGRect(x: 0, y: horizon, width: w, height: h - horizon))
      context.fill(
        lake,
        with: .radialGradient(
          gradient([0xffbf8a, 0xcd7b82, 0x5a617d, 0x1f4962, 0x0a243b]),
          center: .init(x: x, y: horizon), startRadius: 0, endRadius: spread * 0.65))
      seed = 8261
      for _ in 0..<Int(w * 0.42) {
        let py = horizon + unit() * (h - horizon)
        let px = unit() * w
        context.fill(
          Path(CGRect(x: px, y: py, width: unit() * w * 0.05, height: unit() + 0.3)),
          with: .color((unit() < 0.45 ? Color.white : Color.black).opacity(unit() * 0.3)))
      }
      seed = 6705
      for _ in 0..<105 {
        let depth = unit()
        let px = x + (unit() + unit() - 1) * radius * (1 + depth)
        let length = radius * (0.06 + unit() * 0.74)
        let py = horizon + depth * (h - horizon)
        context.fill(
          Path(ellipseIn: CGRect(x: px - length / 2, y: py, width: length, height: 1.6)),
          with: .color(Color(hex: 0xffebac).opacity(0.9 - unit() * 0.55)))
      }

      var boat = context
      boat.translateBy(x: x - spread * 0.132, y: horizon + 0.07 * h)
      let scale = radius / 38
      boat.scaleBy(x: scale, y: scale)
      func sail(_ points: [CGPoint], _ color: Int) {
        var path = Path()
        path.addLines(points)
        boat.fill(path, with: .color(Color(hex: color)))
        var reflection = boat
        reflection.scaleBy(x: 1, y: -0.65)
        reflection.fill(path, with: .color(Color(hex: color).opacity(0.3)))
      }
      sail(
        [.init(x: -19, y: -5), .init(x: 16, y: -5), .init(x: 11, y: 0), .init(x: -12, y: 0)],
        0x172538)
      sail([.init(x: 2, y: -44), .init(x: 2, y: -8), .init(x: -16, y: -8)], 0xffefcb)
      sail([.init(x: 4, y: -35), .init(x: 4, y: -8), .init(x: 15, y: -8)], 0xff7056)
      for i in 0..<5 {
        let px = x - spread * 0.18 - CGFloat(i) * radius * 0.6
        let py = y - radius * (0.6 + unit())
        let r = 2 + unit() * 4
        var bird = Path()
        bird.move(to: .init(x: px - r, y: py - r / 2))
        bird.addQuadCurve(to: .init(x: px, y: py), control: .init(x: px - 1, y: py - r / 2))
        bird.addQuadCurve(
          to: .init(x: px + r, y: py - r * 0.68), control: .init(x: px + 1, y: py - r / 2))
        context.stroke(bird, with: .color(Color(hex: 0x252339)), lineWidth: 1.2)
      }

      var forest = Path()
      forest.move(to: .init(x: w, y: h))
      // The waterline broadens toward the viewer.
      for step in 0..<58 {
        let t = CGFloat(step) / 58
        let px = w - min(w * 0.18, spread * 0.42) * t
        let py = h - (h - horizon - h * 0.12) * sqrt(t)
        forest.addLine(to: .init(x: px + unit() * 9, y: py))
      }
      for i in 0...90 {
        let t = CGFloat(i) / 90
        let px = w - (1 - t) * min(w * 0.18, spread * 0.42)
        let py = horizon + h * (0.12 - 0.26 * t * t - unit() * 0.022)
        let height = h * (0.05 + unit() * 0.38) * t * t
        forest.addLine(to: .init(x: px, y: py))
        for side: CGFloat in [-1, 1] {
          for j in 0...8 {
            let f = side < 0 ? CGFloat(j) / 9 : 1 - CGFloat(j) / 9
            forest.addLine(to: .init(x: px + side * height * 0.14 * (1 - f), y: py - height * f))
            forest.addLine(to: .init(x: px + side * height * 0.04 * (1 - f), y: py - height * f))
          }
        }
      }
      forest.addLine(to: .init(x: w, y: h))
      context.fill(forest, with: .color(Color(hex: 0x0c1a2a)))
      context.fill(
        bounds,
        with: .linearGradient(
          Gradient(colors: [surface.opacity(0.96), surface.opacity(0.82), .clear]),
          startPoint: .zero, endPoint: .init(x: x - radius, y: 0)))
      context.fill(
        bounds,
        with: .linearGradient(
          Gradient(colors: [.clear, surface]),
          startPoint: .init(x: 0, y: horizon), endPoint: .init(x: 0, y: h - 1)))
    }
    .accessibilityHidden(true).allowsHitTesting(false)
  }
}
