import SwiftUI

struct DuetEditor: View {
  @ObservedObject var studio: Studio
  @State private var kind = Proposal.Action.trim
  @State private var dismissed = false
  let ink = Color(hex: 0x262438)
  let violet = Color(hex: 0x6043c5)
  var body: some View {
    GeometryReader { g in
      let phone = g.size.width < 690
      let layout = phone ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
      layout {
        VStack(spacing: 14) {
          if !phone {
            HStack {
              Text("Rough cut").font(.title2.bold())
              Spacer()
              Text("\(studio.clips.count) shots").foregroundStyle(.secondary)
            }
          }
          Shot(studio.clip.art).frame(height: g.size.height * (phone ? 0.27 : 0.49)).clipShape(
            .rect(cornerRadius: 16))
          HStack {
            Text(stamp(studio.frameTime)).font(.system(size: 13, design: .monospaced))
            Spacer()
            PlayBar(studio: studio, accent: violet)
            Spacer()
            Text(stamp(studio.duration)).font(.system(size: 13, design: .monospaced))
          }
          Rail(studio: studio, color: violet).frame(height: phone ? 40 : 74)
        }.padding(phone ? 14 : 40).frame(width: phone ? g.size.width : g.size.width * 0.61)
        ScrollView {
          VStack(alignment: .leading, spacing: phone ? 12 : 23) {
            HStack {
              Spacer()
              Text(request).fontWeight(.medium).padding(14).background(
                .white, in: .rect(cornerRadius: 20))
            }
            HStack(spacing: 10) {
              Canvas { ctx, size in
                ctx.translateBy(x: size.width / 2, y: size.height / 2)
                for _ in 0..<18 {
                  ctx.rotate(by: .degrees(20))
                  ctx.stroke(
                    Path(ellipseIn: CGRect(x: -7, y: -20, width: 14, height: 26)),
                    with: .color(violet), lineWidth: 1)
                }
              }.frame(width: 40, height: 40)
              Text("Joon").font(.headline)
            }
            if dismissed {
              Text("Choose another edit to preview it.").font(.headline)
            } else {
              let plan = studio.plan(kind)
              Text("\(plan.change) · \(studio.clip.title)").font(
                .system(size: phone ? 18 : 23, weight: .medium))
              if !phone || g.size.height > 700 {
                HStack(spacing: 3) {
                  Shot(studio.clip.art).clipShape(.rect(cornerRadius: 9))
                  if kind == .trim {
                    Shot(studio.clip.art).opacity(0.28).frame(width: 56).clipShape(
                      .rect(cornerRadius: 9))
                  }
                }.frame(height: phone ? 46 : 78)
                Waveform(seed: studio.clip.art, ink: violet).frame(height: 32)
              }
              HStack {
                Pill("Apply", "checkmark", bg: violet, ink: .white) {
                  plan.apply(to: studio)
                  dismissed = true
                }.disabled(!plan.valid(for: studio))
                Pill("Skip", bg: .white.opacity(0.65), ink: ink) { dismissed = true }
              }
            }
            Divider()
            HStack(spacing: 5) {
              ForEach([Proposal.Action.trim, .move, .volume], id: \.self) { command in
                Pill(
                  command == .trim ? "Tighten" : command == .move ? "Reorder" : "Mix", bg: .white,
                  ink: violet
                ) {
                  withAnimation(.smooth) {
                    kind = command
                    dismissed = false
                  }
                }
              }
            }
          }.padding(phone ? 18 : 32).frame(minHeight: phone ? 0 : g.size.height)
        }.background(
          LinearGradient(
            colors: [Color(hex: 0xe6defe), Color(hex: 0xf2f0fc)], startPoint: .topLeading,
            endPoint: .bottomTrailing))
      }.foregroundStyle(ink)
    }.background(Color(hex: 0xf6f6f4))
  }
  var request: String {
    switch kind {
    case .volume: "Balance the sound in this shot."
    case .move: "Try a different order."
    default: "Can we make this shot a little tighter?"
    }
  }
}

struct CanvasEditor: View {
  @ObservedObject var studio: Studio
  @State private var offsets: [Int: CGSize] = [:]
  @State private var origin: CGSize?
  let mint = Color(hex: 0x88f2c6)
  var body: some View {
    GeometryReader { g in
      let phone = g.size.width < 690
      let cols = phone ? 2 : 3
      let cw = g.size.width / CGFloat(cols)
      let ch = min((g.size.height - 96) / (phone ? 3 : 2), cw * 1.12)
      let w = min(cw * 0.74, ch * 1.38)
      let h = max(g.size.height - 94, CGFloat((studio.clips.count + cols - 1) / cols) * ch)
      ScrollView {
        ZStack(alignment: .topLeading) {
          Canvas { ctx, size in
            for x in stride(from: 10, to: size.width, by: 22) {
              for y in stride(from: 9, to: size.height, by: 22) {
                ctx.fill(
                  Path(ellipseIn: CGRect(x: x, y: y, width: 1.5, height: 1.5)),
                  with: .color(.white.opacity(0.18)))
              }
            }
            for i in 1..<studio.clips.count {
              let a = point(i - 1, cols, cw, ch)
              let b = point(i, cols, cw, ch)
              var path = Path()
              path.move(to: a)
              let mid = (a.x + b.x) / 2
              path.addCurve(to: b, control1: .init(x: mid, y: a.y), control2: .init(x: mid, y: b.y))
              ctx.stroke(
                path, with: .color(i <= studio.selected ? mint : .white.opacity(0.38)),
                style: StrokeStyle(lineWidth: 1.8, dash: [5, 3]))
            }
          }
          ForEach(Array(studio.clips.enumerated()), id: \.element.id) { i, c in
            let active = studio.selected == i
            Button {
              withAnimation(.smooth) { studio.select(i) }
            } label: {
              VStack(spacing: 0) {
                Shot(c.art).frame(height: w * (phone ? 0.82 : 0.54)).overlay(alignment: .topLeading)
                {
                  Text(String(format: "%02d", i + 1)).font(.caption.monospacedDigit()).padding(6)
                    .background(.black.opacity(0.6), in: .circle).padding(8)
                }
                HStack {
                  Text(c.title).fontWeight(.semibold)
                  Spacer()
                  if !phone {
                    Waveform(seed: c.art, ink: active ? mint : .gray).frame(width: 66, height: 22)
                  }
                  Text(String(format: "%.1fs", c.duration)).opacity(0.68)
                }.font(.system(size: phone ? 11 : 14)).padding(.horizontal, phone ? 9 : 16).frame(
                  height: phone ? 34 : 48)
              }.frame(width: w).background(Color(hex: 0x292d31))
                .clipShape(.rect(cornerRadius: 14))
                .overlay(
                  RoundedRectangle(cornerRadius: 14).stroke(
                    active ? mint : .white.opacity(0.12), lineWidth: active ? 2 : 1)
                )
                .scaleEffect(active ? 1.07 : 1).shadow(
                  color: .black.opacity(0.34), radius: 14, y: 7)
            }.buttonStyle(.plain)
              .simultaneousGesture(
                DragGesture(minimumDistance: 6).onChanged { drag in
                  let o = origin ?? offsets[c.id] ?? .zero
                  origin = o
                  offsets[c.id] = .init(
                    width: max(-cw * 0.12, min(cw * 0.12, o.width + drag.translation.width)),
                    height: max(-ch * 0.13, min(ch * 0.13, o.height + drag.translation.height)))
                }.onEnded { _ in origin = nil }
              )
              .position(point(i, cols, cw, ch))
          }
        }.frame(width: g.size.width, height: h)
      }.frame(height: g.size.height - 84)
      VStack {
        Spacer()
        HStack(spacing: 6) {
          IconKey("arrow.left", "Move earlier") { studio.move(-1) }
          IconKey("arrow.right", "Move later") { studio.move(1) }
          IconKey("rectangle.3.group", "Arrange") { withAnimation(.spring) { offsets.removeAll() } }
          Divider().frame(height: 21)
          IconKey(studio.playing ? "pause.fill" : "play.fill", "Toggle playback") {
            studio.playing.toggle()
          }
          Pill("Joon", "sparkles", bg: mint, action: studio.agent)
        }.padding(8).background(Color(hex: 0x303437), in: .capsule).padding(.bottom, 18)
      }.frame(maxWidth: .infinity)
    }.background(Color(hex: 0x15191b))
  }
  func point(_ i: Int, _ cols: Int, _ cw: CGFloat, _ ch: CGFloat) -> CGPoint {
    let row = i / cols
    let col = row % 2 == 0 ? i % cols : cols - 1 - i % cols
    let o = offsets[studio.clips[i].id] ?? .zero
    return .init(
      x: (CGFloat(col) + 0.5) * cw + o.width,
      y: (CGFloat(row) + 0.5 + (col % 2 == 1 ? 0.07 : -0.04)) * ch + o.height)
  }
}

struct PosterEditor: View {
  @ObservedObject var studio: Studio
  @State private var text = "NORTH\nBOUND"
  @State private var style = 0
  @State private var tint = 0
  @State private var position: CGFloat = 0.27
  let palette: [Color] = [Color(hex: 0xfaff82), .white, Color(hex: 0xff885c), .black]
  var body: some View {
    GeometryReader { g in
      let phone = g.size.width < 690
      let available = max(1, g.size.width - (phone ? 24 : 551))
      let h = min(available * 16 / 9, max(180, g.size.height - (phone ? 214 : 62)))
      let w = h * 9 / 16
      let layout =
        phone ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 0))
      layout {
        if !phone {
          VStack(alignment: .leading, spacing: 20) {
            Text("Shots").font(.headline)
            ScrollView {
              VStack(spacing: 10) {
                ForEach(Array(studio.clips.enumerated()), id: \.element.id) { i, c in
                  Button {
                    studio.select(i)
                  } label: {
                    Shot(c.art).frame(height: 74).clipShape(.rect(cornerRadius: 10))
                      .overlay(
                        RoundedRectangle(cornerRadius: 10).strokeBorder(
                          i == studio.selected ? .black : .clear, lineWidth: 3))
                  }.buttonStyle(.plain).accessibilityLabel(c.title)
                }
              }
            }
          }.padding(24).frame(width: 215).background(.white.opacity(0.7))
        }
        ZStack {
          Shot(studio.clip.art)
          Text(text).font(
            .system(
              size: w * 0.184, weight: style == 1 ? .medium : .black,
              design: [Font.Design.default, .serif, .rounded][style])
          )
          .tracking(-w * 0.008).multilineTextAlignment(.center).lineSpacing(-6)
          .foregroundStyle(palette[tint]).lineLimit(4).minimumScaleFactor(0.35)
          .frame(width: w * 0.91).position(x: w / 2, y: h * position).shadow(
            color: .black.opacity(0.12), radius: 5)
          VStack {
            Spacer()
            HStack {
              IconKey(studio.playing ? "pause.fill" : "play.fill", "Toggle playback") {
                studio.playing.toggle()
              }
              SeekLine(studio: studio)
            }.foregroundStyle(.white).padding(12).background(
              LinearGradient(
                colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom))
          }
        }.frame(width: w, height: h).clipShape(.rect(cornerRadius: 19))
          .shadow(color: .black.opacity(0.2), radius: 20, y: 10)
          .simultaneousGesture(
            DragGesture(minimumDistance: 6).onChanged {
              guard $0.startLocation.y < h - 64 else { return }
              position = min(0.8, max(0.16, $0.location.y / h))
            }
          )
          .frame(maxWidth: .infinity)
        VStack(alignment: .leading, spacing: phone ? 9 : 26) {
          if !phone {
            Text("Title").font(.system(size: 26, weight: .semibold))
            Text("Vertical   /   9:16").foregroundStyle(.secondary)
          }
          TextField("Add a title", text: $text, axis: .vertical).textFieldStyle(.plain).lineLimit(
            2...3
          )
          .font(.system(size: phone ? 14 : 19, weight: .semibold)).padding(10)
          .background(.black.opacity(0.055), in: .rect(cornerRadius: 10))
          HStack {
            ForEach(0..<3, id: \.self) { i in
              Button {
                style = i
              } label: {
                Text("Aa").font(
                  .system(
                    size: 22, weight: i == 1 ? .regular : .heavy,
                    design: [Font.Design.default, .serif, .rounded][i])
                )
                .frame(width: 54, height: 40).background(
                  .black.opacity(i == style ? 0.09 : 0), in: .rect(cornerRadius: 9))
              }.buttonStyle(.plain).accessibilityLabel(["Bold", "Serif", "Rounded"][i])
            }
            if phone {
              Spacer()
              IconKey("backward.end", "Previous shot") {
                studio.select(max(studio.selected - 1, 0))
              }
              IconKey("forward.end", "Next shot") {
                studio.select(min(studio.selected + 1, studio.clips.count - 1))
              }
            }
          }
          HStack(spacing: 16) {
            ForEach(0..<4, id: \.self) { i in
              Button {
                tint = i
              } label: {
                Circle().fill(palette[i]).frame(width: 27, height: 27).overlay(
                  Circle().stroke(.gray.opacity(0.4))
                ).padding(3).overlay(Circle().stroke(i == tint ? .black : .clear, lineWidth: 1.5))
              }
              .buttonStyle(.plain).accessibilityLabel(["Lemon", "White", "Orange", "Black"][i])
            }
          }
          if !phone {
            Slider(value: $position, in: 0.16...0.8) { Text("Height") }.tint(.black)
            Divider()
            Pill("Use shot name", "sparkles", bg: .night, ink: .white) {
              text = studio.clip.title.uppercased()
            }
          }
        }.padding(phone ? 10 : 30).frame(width: phone ? g.size.width : 304).frame(
          maxHeight: phone ? nil : .infinity
        )
        .background(.white.opacity(0.85))
      }.frame(width: g.size.width, height: g.size.height)
    }.background(Color(hex: 0xe9e8e5))
  }
}
