import SwiftUI

private let amberCut = Color(hex: 0xFF9655)
private let blueCut = Color(hex: 0x56E6DB)

private struct PrecisionMonitor: View {
  let clip: Clip?
  let out: Bool
  let source: Double
  let narrow: Bool

  var body: some View {
    let color = out ? amberCut : blueCut
    ZStack {
      if let clip {
        Shot(clip.art)
        LinearGradient(
          colors: [.black.opacity(0.48), .clear, .clear, .black.opacity(0.68)],
          startPoint: .top, endPoint: .bottom)
      } else {
        Color.white.opacity(0.06)
        Image(systemName: "flag.checkered").font(.title)
      }
      VStack(alignment: .leading, spacing: 5) {
        HStack(spacing: 7) {
          Circle().fill(color).frame(width: 7, height: 7)
          Text(out ? "OUTGOING" : "INCOMING").tracking(1.3)
            .font(.system(size: narrow ? 10 : 11, weight: .bold))
        }
        Spacer()
        let title = Text(clip?.title ?? "End of sequence").font(
          .system(size: narrow ? 16 : 19, weight: .semibold))
        let counter = Text(stamp(max(0, source))).font(
          .system(size: narrow ? 13 : 15, weight: .medium, design: .monospaced))
        if narrow {
          title.lineLimit(1).minimumScaleFactor(0.75)
          if clip != nil { counter }
        } else {
          HStack {
            title
            Spacer()
            if clip != nil { counter }
          }
        }
      }.frame(maxWidth: .infinity, alignment: .leading).padding(narrow ? 12 : 20)
    }
    .overlay(alignment: out ? .trailing : .leading) { Rectangle().fill(color).frame(width: 3) }
    .clipShape(.rect(cornerRadius: 12))
    .accessibilityElement(children: .combine)
  }
}

private struct SeamRuler: View {
  let outgoing: Clip
  let incoming: Clip?
  let narrow: Bool
  let limit: Int
  @Binding var trim: Int
  @State private var anchor: Int?

  private func strip(_ clip: Clip?, _ ink: Color, _ width: CGFloat, _ height: CGFloat) -> some View
  {
    let count = max(1, Int((width / 97).rounded()))
    return VStack(spacing: 0) {
      if let clip {
        HStack(spacing: 1) {
          ForEach(0..<count, id: \.self) { _ in Shot(clip.art) }
        }
        Waveform(seed: clip.art + 3, ink: ink)
          .padding(.vertical, 4).padding(.horizontal, 3)
          .frame(height: height * 0.33).background(ink.opacity(0.13))
      }
    }
    .frame(width: max(1, width), height: height)
    .background(Color.white.opacity(0.035))
    .clipShape(.rect(cornerRadius: 7))
    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(ink.opacity(0.75), lineWidth: 1.5))
  }

  var body: some View {
    GeometryReader { geo in
      let width = geo.size.width
      let height = geo.size.height
      let span = narrow ? 15 : 35
      let step = width / CGFloat(span * 2)
      let x = width * 0.5 - CGFloat(trim) * step
      ZStack(alignment: .topLeading) {
        Canvas { ctx, size in
          for i in (-span + 1)..<span {
            let position = size.width / 2 + CGFloat(i) * step
            let major = i.isMultiple(of: 5)
            var line = Path()
            line.move(to: .init(x: position, y: size.height - (major ? 15 : 7)))
            line.addLine(to: .init(x: position, y: size.height))
            ctx.stroke(line, with: .color(.white.opacity(major ? 0.67 : 0.3)), lineWidth: 1)
            if major {
              let label = i == 0 ? "0" : (i > 0 ? "+\(i)" : "\(i)")
              let text = Text(label).font(.system(size: 11, design: .monospaced))
                .foregroundColor(.white.opacity(0.72))
              ctx.draw(text, at: CGPoint(x: position, y: 9))
            }
          }
        }.frame(height: 38)
        HStack(spacing: 5) {
          strip(outgoing, amberCut, max(1, x - 2.5), height - 53)
          strip(incoming, blueCut, max(1, width - x - 2.5), height - 53)
        }.offset(y: 45)
        Rectangle().fill(.white.opacity(0.54)).frame(width: 1, height: height - 28)
          .offset(x: width * 0.5, y: 26)
        Rectangle().fill(.white).frame(width: 2, height: height - 20).offset(x: x - 1, y: 19)
        RoundedRectangle(cornerRadius: 7).fill(.white)
          .frame(width: 27, height: 42)
          .overlay(
            Image(systemName: "arrow.left.and.right").font(.system(size: 13, weight: .bold))
              .foregroundStyle(.black)
          )
          .position(x: x, y: 45 + (height - 53) / 2)
          .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
      }
      .contentShape(.rect)
      .gesture(
        DragGesture(minimumDistance: 2)
          .onChanged { value in
            if anchor == nil { anchor = trim }
            trim = min(
              limit, max(0, (anchor ?? trim) - Int((value.translation.width / step).rounded())))
          }.onEnded { _ in anchor = nil }
      )
      .accessibilityElement().accessibilityLabel("Outgoing frames to remove")
      .accessibilityValue("\(trim)")
      .accessibilityAdjustableAction { direction in
        trim = min(limit, max(0, trim + (direction == .increment ? 1 : -1)))
      }
    }
  }
}

struct PrecisionEditor: View {
  @ObservedObject var studio: Studio
  @Environment(\.accessibilityReduceMotion) private var reduced
  @State private var frames = 3

  private var next: Clip? {
    let index = studio.selected + 1
    return studio.clips.indices.contains(index) ? studio.clips[index] : nil
  }

  private func controls(_ narrow: Bool, _ limit: Int) -> some View {
    HStack(spacing: narrow ? 3 : 7) {
      ForEach([-5, -1, 0, 1, 5], id: \.self) { delta in
        if delta == 0 {
          Text(frames == 0 ? "0 f" : "−\(frames) f")
            .font(.system(size: narrow ? 18 : 22, weight: .semibold, design: .monospaced))
            .frame(width: narrow ? 76 : 100).foregroundStyle(amberCut)
        } else {
          Button {
            withAnimation(reduced ? nil : .snappy(duration: 0.18)) {
              frames = min(limit, max(0, frames - delta))
            }
          } label: {
            Text(delta < 0 ? "−\(-delta)" : "+\(delta)")
              .font(.system(size: 15, weight: .medium, design: .monospaced))
              .frame(width: narrow ? 45 : 51, height: 38)
              .background(.white.opacity(0.085), in: .rect(cornerRadius: 9))
              .frame(height: 44).contentShape(.rect)
          }
          .buttonStyle(.plain)
          .disabled(!(0...limit).contains(frames - delta))
          .accessibilityLabel((delta < 0 ? "Trim " : "Restore ") + "\(abs(delta)) frames")
        }
      }
    }
  }

  private func trimButton() -> some View {
    Pill("Trim end", "scissors", bg: amberCut, ink: .black) {
      studio.playing = false
      studio.trim(Double(frames) / Studio.fps)
      frames = 0
    }
    .disabled(frames == 0)
  }

  private func navigation(_ narrow: Bool) -> some View {
    HStack(spacing: 4) {
      IconKey("chevron.left", "Previous cut", hit: 44) { studio.select(studio.selected - 1) }
        .disabled(studio.selected == 0)
      Text("Cut \(studio.selected + 1) / \(studio.clips.count)")
        .monospacedDigit().font(.system(size: 14, weight: .medium))
      IconKey("chevron.right", "Next cut", hit: 44) { studio.select(studio.selected + 1) }
        .disabled(next == nil)
      Spacer()
      Text(stamp(studio.start(studio.selected + 1) - Double(frames) / Studio.fps))
        .font(.system(size: narrow ? 14 : 17, weight: .medium, design: .monospaced))
        .foregroundStyle(amberCut)
      if !narrow {
        Spacer()
        Label("Drag to trim", systemImage: "arrow.left.and.right")
          .font(.system(size: 13)).foregroundStyle(.white.opacity(0.72))
          .frame(width: 154, alignment: .trailing)
      }
    }
  }

  var body: some View {
    GeometryReader { geo in
      let narrow = geo.size.width < 720
      let limit = min(
        narrow ? 12 : 30, max(0, Int((studio.clip.duration * Studio.fps).rounded()) - 1))
      let visible = min(frames, limit)
      let height = max(geo.size.height, narrow ? 598 : 536)
      let ruler: CGFloat = narrow ? 145 : 164
      ScrollView(.vertical) {
        VStack(spacing: narrow ? 12 : 14) {
          HStack(spacing: narrow ? 5 : 9) {
            PrecisionMonitor(
              clip: studio.clip, out: true,
              source: studio.clip.sourceStart + studio.clip.duration - Double(visible + 1)
                / Studio.fps,
              narrow: narrow)
            PrecisionMonitor(clip: next, out: false, source: next?.sourceStart ?? 0, narrow: narrow)
          }
          .frame(height: max(164, height - (narrow ? 394 : 335)))
          navigation(narrow)
          SeamRuler(
            outgoing: studio.clip, incoming: next, narrow: narrow, limit: limit, trim: $frames
          )
          .frame(height: ruler)
          if narrow { controls(true, limit) }
          ZStack {
            HStack {
              Button("Reset preview") { frames = 0 }.buttonStyle(.plain)
                .font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.78))
                .frame(height: 44).disabled(frames == 0)
              Spacer()
              trimButton()
            }
            if !narrow { controls(false, limit) }
          }
        }
        .padding(.horizontal, narrow ? 15 : 34).padding(.vertical, narrow ? 22 : 20)
        .frame(minHeight: height)
      }.scrollBounceBehavior(.basedOnSize)
        .onChange(of: limit, initial: true) { frames = min(frames, limit) }
        .onChange(of: studio.clip.id) { frames = 0 }
        .onChange(of: studio.revision) { frames = 0 }
    }
    .foregroundStyle(.white).background(Color(hex: 0x111315))
  }
}

// The three samples in each channel's lookup table correspond to black,
// middle gray and white. Interpolate on the GPU by combining the two linear
// segments with lighten for convex curves and darken for concave curves.
private struct GradeLook: Equatable {
  let name: String
  var wheels: [CGPoint]

  static let looks: [GradeLook] = [
    GradeLook(name: "Original", wheels: [.zero, .zero, .zero]),
    GradeLook(
      name: "Fjord",
      wheels: [.init(x: -0.54, y: -0.18), .init(x: -0.19, y: -0.14), .init(x: 0.5, y: 0.44)]),
    GradeLook(
      name: "Ember",
      wheels: [.init(x: 0.24, y: -0.29), .init(x: 0.37, y: 0.27), .init(x: 0.34, y: 0.59)]),
    GradeLook(
      name: "Violet",
      wheels: [.init(x: 0.09, y: -0.66), .init(x: 0.12, y: -0.31), .init(x: -0.34, y: -0.21)]),
  ]

  private func tint(_ i: Int) -> SIMD3<Float> {
    let x = Float(wheels[i].x)
    let y = Float(wheels[i].y)
    return SIMD3(x, -0.5 * x + 0.866 * y, -0.5 * x - 0.866 * y)
  }

  func matrices() -> [ColorMatrix] {
    let start = tint(0) * Float(0.28)
    let middle = SIMD3<Float>(repeating: 0.5) + tint(1) * Float(0.32)
    let end = SIMD3<Float>(repeating: 1) + tint(2) * Float(0.28)
    let left = (middle - start) * Float(2)
    let right = (end - middle) * Float(2)

    func line(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> ColorMatrix {
      var matrix = ColorMatrix()
      matrix.r1 = a.x
      matrix.g2 = a.y
      matrix.b3 = a.z
      matrix.r5 = b.x
      matrix.g5 = b.y
      matrix.b5 = b.z
      return matrix
    }
    var up = SIMD3<Float>(repeating: 0)
    var upOffset = up
    var down = up
    var downOffset = SIMD3<Float>(repeating: 1)
    for c in 0..<3 {
      if right[c] > left[c] {
        up[c] = right[c]
        upOffset[c] = end[c] - right[c]
      } else {
        down[c] = right[c]
        downOffset[c] = end[c] - right[c]
      }
    }
    return [line(left, start), line(up, upOffset), line(down, downOffset)]
  }
}

private struct GradedShot: View {
  let art: Int
  let look: GradeLook

  var body: some View {
    let filters = look.matrices()
    let image = Shot.images[art]
    Canvas(opaque: true, colorMode: .nonLinear) { context, size in
      let picture = context.resolve(image)
      let scale = max(
        size.width / max(1, picture.size.width), size.height / max(1, picture.size.height))
      let width = picture.size.width * scale
      let height = picture.size.height * scale
      let rect = CGRect(
        x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
      for i in filters.indices {
        var layer = context
        layer.blendMode = i == 0 ? .normal : (i == 1 ? .lighten : .darken)
        layer.addFilter(.colorMatrix(filters[i]))
        layer.draw(picture, in: rect)
      }
    }
  }
}

private struct ColorPuck: View {
  let label: String
  let side: CGFloat
  @Binding var point: CGPoint

  private func adjust(_ p: CGPoint) {
    let length = max(1, hypot(p.x, p.y))
    point = CGPoint(x: p.x / length, y: p.y / length)
  }

  var body: some View {
    let radius = side * 0.426
    let colors = (0...12).map { Color(hue: Double($0) / 12, saturation: 0.82, brightness: 1) }
    ZStack {
      Circle().fill(AngularGradient(colors: colors, center: .center))
      Circle().fill(
        RadialGradient(
          colors: [Color(hex: 0x34363D), .black.opacity(0.56), .black.opacity(0.31)],
          center: .center, startRadius: 0, endRadius: side * 0.5)
      )
      .padding(3)
      Canvas { ctx, size in
        let mid = size.width / 2
        var marks = Path()
        for i in 0..<48 {
          let theta = Double(i) * Double.pi / 24
          let inner = mid - (i.isMultiple(of: 4) ? 11 : 7)
          marks.move(to: CGPoint(x: mid + cos(theta) * inner, y: mid + sin(theta) * inner))
          marks.addLine(
            to: CGPoint(x: mid + cos(theta) * (mid - 4), y: mid + sin(theta) * (mid - 4)))
        }
        marks.move(to: CGPoint(x: mid - 5, y: mid))
        marks.addLine(to: CGPoint(x: mid + 5, y: mid))
        marks.move(to: CGPoint(x: mid, y: mid - 5))
        marks.addLine(to: CGPoint(x: mid, y: mid + 5))
        ctx.stroke(marks, with: .color(.white.opacity(0.6)), lineWidth: 1)
      }
      Circle().strokeBorder(.white, lineWidth: 2.2).frame(width: 14, height: 14)
        .background(.black.opacity(0.12), in: .circle)
        .shadow(color: .black.opacity(0.7), radius: 2)
        .offset(x: point.x * radius, y: point.y * radius)
    }
    .frame(width: side, height: side).contentShape(.circle)
    .gesture(
      DragGesture(minimumDistance: 0).onChanged { drag in
        adjust(
          CGPoint(
            x: (drag.location.x - side / 2) / radius, y: (drag.location.y - side / 2) / radius))
      }
    )
    .accessibilityElement().accessibilityLabel(label + " tint")
    .accessibilityValue("Horizontal \(Int(point.x * 100)), vertical \(Int(point.y * 100))")
    .accessibilityAdjustableAction { direction in
      adjust(CGPoint(x: point.x + (direction == .increment ? 0.1 : -0.1), y: point.y))
    }
    .accessibilityAction(named: "Move up") { adjust(.init(x: point.x, y: point.y - 0.1)) }
    .accessibilityAction(named: "Move down") { adjust(.init(x: point.x, y: point.y + 0.1)) }
    .accessibilityAction(named: "Reset tint") { point = .zero }
  }
}

struct GradeEditor: View {
  @ObservedObject var studio: Studio
  @Environment(\.accessibilityReduceMotion) private var reduced
  @State private var choices: [Int: GradeLook] = [:]
  @State private var compare = true
  @State private var boundary: CGFloat = 0.31
  @State private var origin: CGFloat?
  private var look: GradeLook { choices[studio.clip.id] ?? GradeLook.looks[1] }

  private func mark(_ title: String) -> some View {
    Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1)
      .padding(.horizontal, 10).padding(.vertical, 6)
      .background(.black.opacity(0.53), in: .capsule)
  }

  private func preview(_ narrow: Bool) -> some View {
    GeometryReader { g in
      let width = g.size.width
      let x = boundary * width
      ZStack(alignment: .topLeading) {
        GradedShot(art: studio.clip.art, look: look)
        if compare {
          Shot(studio.clip.art).mask(alignment: .leading) { Rectangle().frame(width: x) }
          Rectangle().fill(.white.opacity(0.88)).frame(width: 1.5).offset(x: x)
          Image(systemName: "arrow.left.and.right").font(.system(size: 12, weight: .bold))
            .frame(width: 31, height: 31).foregroundStyle(.black).background(.white, in: .circle)
            .shadow(color: .black.opacity(0.2), radius: 5).position(x: x, y: g.size.height / 2)
          HStack {
            if x > 78 { mark("Before") }
            Spacer()
            if width - x > 78 { mark("After") }
          }.padding(narrow ? 12 : 17)
        }
      }
      .frame(width: width, height: g.size.height)
      .clipShape(.rect(cornerRadius: 13)).contentShape(.rect)
      .gesture(
        DragGesture(minimumDistance: 1).onChanged { value in
          if origin == nil { origin = boundary }
          boundary = min(
            0.94, max(0.06, (origin ?? boundary) + value.translation.width / max(1, width)))
        }.onEnded { _ in origin = nil }, isEnabled: compare
      )
      .accessibilityElement().accessibilityLabel(studio.clip.title + " preview")
      .accessibilityValue(compare ? "\(Int(boundary * 100)) percent original" : look.name)
      .accessibilityAdjustableAction { direction in
        boundary = min(0.94, max(0.06, boundary + (direction == .increment ? 0.05 : -0.05)))
      }
    }
  }

  private func presets(_ horizontal: Bool) -> some View {
    let layout =
      horizontal ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(spacing: 12))
    return layout {
      ForEach(GradeLook.looks, id: \.name) { preset in
        let current = preset.wheels == look.wheels
        Button {
          choices[studio.clip.id] = preset
        } label: {
          ZStack(alignment: .bottomLeading) {
            GradedShot(art: studio.clip.art, look: preset)
            LinearGradient(
              colors: [.clear, .black.opacity(0.77)], startPoint: .center, endPoint: .bottom)
            Text(preset.name).font(.system(size: horizontal ? 12 : 14, weight: .semibold))
              .lineLimit(1).minimumScaleFactor(0.75).padding(horizontal ? 8 : 12)
          }
          .clipShape(.rect(cornerRadius: 9))
          .overlay(
            RoundedRectangle(cornerRadius: 9).strokeBorder(
              current ? .white : .white.opacity(0.12), lineWidth: current ? 2 : 1)
          )
          .overlay(alignment: .topTrailing) {
            if current {
              Image(systemName: "checkmark.circle.fill").font(.system(size: 16))
                .shadow(color: .black.opacity(0.7), radius: 3).padding(7)
            }
          }
        }.buttonStyle(.plain).accessibilityLabel(preset.name + " LUT")
          .accessibilityAddTraits(current ? .isSelected : [])
      }
    }
  }

  private func wheels(_ side: CGFloat, narrow: Bool) -> some View {
    let titles = ["Shadows", "Midtones", "Highlights"]
    return HStack(spacing: 0) {
      ForEach(0..<3, id: \.self) { index in
        let binding = Binding<CGPoint>(
          get: { look.wheels[index] },
          set: { point in
            var updated = look
            updated.wheels[index] = point
            choices[studio.clip.id] =
              GradeLook.looks.first(where: { $0.wheels == updated.wheels })
              ?? GradeLook(name: "Custom", wheels: updated.wheels)
          })
        VStack(spacing: 11) {
          ColorPuck(label: titles[index], side: side, point: binding)
          Button {
            withAnimation(reduced ? nil : .snappy(duration: 0.23)) { binding.wrappedValue = .zero }
          } label: {
            HStack(spacing: 5) {
              Text(titles[index]).font(.system(size: narrow ? 12 : 14, weight: .medium))
              Image(systemName: "arrow.counterclockwise").font(.system(size: 10)).foregroundStyle(
                .secondary)
            }.frame(height: 30).contentShape(.rect)
          }.accessibilityLabel("Reset " + titles[index]).buttonStyle(.plain)
        }.frame(maxWidth: .infinity)
        if !narrow && index != 2 { Divider().frame(height: side * 0.78) }
      }
    }
  }

  private func tools(_ narrow: Bool) -> some View {
    HStack(spacing: 2) {
      HStack(spacing: 0) {
        IconKey("chevron.left", "Previous clip", hit: 36) { studio.select(studio.selected - 1) }
          .disabled(studio.selected == 0)
        Text(studio.clip.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
          .minimumScaleFactor(0.7)
        IconKey("chevron.right", "Next clip", hit: 36) { studio.select(studio.selected + 1) }
          .disabled(studio.selected + 1 == studio.clips.count)
      }
      Spacer()
      if !narrow {
        Text("LUT").tracking(1.5).font(.system(size: 11, weight: .semibold)).foregroundStyle(
          .secondary)
        Text(look.name).font(.system(size: 14, weight: .medium)).padding(.horizontal, 8)
        Spacer()
      }
      Button {
        withAnimation(reduced ? nil : .snappy(duration: 0.22)) { compare.toggle() }
      } label: {
        Label("Compare", systemImage: "rectangle.lefthalf.inset.filled")
          .font(.system(size: 13, weight: .medium)).labelStyle(.titleAndIcon)
          .frame(height: 33).padding(.horizontal, 12)
          .background(.white.opacity(compare ? 0.15 : 0.03), in: .capsule)
      }.buttonStyle(.plain).accessibilityAddTraits(compare ? .isSelected : [])
      IconKey("arrow.counterclockwise", "Reset color grade", hit: 40) {
        choices[studio.clip.id] = GradeLook.looks[0]
      }
    }
  }

  var body: some View {
    GeometryReader { geo in
      let narrow = geo.size.width < 720
      let height = max(geo.size.height, narrow ? 540 : 505)
      let wheel = narrow ? min(121, (geo.size.width - 55) / 3) : min(164, height * 0.20)
      ScrollView(.vertical) {
        VStack(spacing: narrow ? 15 : 12) {
          if narrow {
            preview(true).frame(height: max(186, height - wheel - 278))
            tools(true)
            presets(true).frame(height: 79)
          } else {
            HStack(spacing: 18) {
              preview(false)
              presets(false).frame(width: min(228, geo.size.width * 0.18))
            }.frame(height: height - wheel - 149)
            tools(false)
          }
          Divider()
          wheels(wheel, narrow: narrow)
        }
        .padding(.horizontal, narrow ? 15 : 33)
        .padding(.vertical, narrow ? 15 : 16)
        .frame(minHeight: height)
      }.scrollBounceBehavior(.basedOnSize)
    }.foregroundStyle(.white).background(Color(hex: 0x131417))
  }
}
