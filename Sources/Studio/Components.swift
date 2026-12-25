import SwiftUI

extension Color {
  init(hex n: Int) {
    self.init(
      .sRGB, red: Double(n >> 16 & 255) / 255, green: Double(n >> 8 & 255) / 255,
      blue: Double(n & 255) / 255)
  }
  static let night = Color(hex: 0x111214)
  static let lime = Color(hex: 0xd1fa73)
  static let ice = Color(hex: 0xb9a5ff)
}

struct Shot: View {
  let art: Int
  init(_ art: Int) { self.art = art }
  #if SWIFT_PACKAGE
    static let bundle = Bundle.module
  #else
    static let bundle = Bundle.main
  #endif
  static let images: [Image] = (0...5).map { n in
    #if os(macOS)
      return Image(
        nsImage: NSImage(contentsOf: bundle.url(forResource: "\(n)", withExtension: "png")!)!)
    #else
      return Image(
        uiImage: UIImage(
          contentsOfFile: bundle.url(forResource: "\(n)", withExtension: "png")!.path)!)
    #endif
  }
  var body: some View {
    GeometryReader { g in
      Self.images[art].resizable().scaledToFill().frame(width: g.size.width, height: g.size.height)
        .clipped()
    }.accessibilityLabel(
      ["Ferry", "Green headland", "Atlantic surf", "Hiker", "Waterfall", "Sunset"][art])
  }
}

struct Waveform: View {
  let seed: Int
  let ink: Color
  var body: some View {
    Canvas { ctx, s in
      let count = max(1, Int(s.width / 2.6))
      let bins = Studio.wave(count, seed: seed)
      var path = Path()
      for (i, v) in bins.enumerated() {
        let x = CGFloat(i) * s.width / CGFloat(count)
        let h = max(1, v * s.height)
        path.move(to: .init(x: x, y: (s.height - h) / 2))
        path.addLine(to: .init(x: x, y: (s.height + h) / 2))
      }
      ctx.stroke(path, with: .color(ink), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
    }.accessibilityHidden(true)
  }
}

struct IconKey: View {
  let icon: String
  let title: String
  var size: CGFloat
  var hit: CGFloat
  let action: () -> Void
  @State private var hover = false
  init(
    _ icon: String, _ title: String, size: CGFloat = 15, hit: CGFloat = 38,
    action: @escaping () -> Void
  ) {
    self.icon = icon
    self.title = title
    self.size = size
    self.hit = hit
    self.action = action
  }
  var body: some View {
    Button(action: action) {
      Image(systemName: icon).font(.system(size: size, weight: .medium))
        .frame(width: hit, height: hit).background(.primary.opacity(hover ? 0.1 : 0), in: .circle)
        .contentShape(.rect)
    }.buttonStyle(.plain).accessibilityLabel(title).help(title).onHover { hover = $0 }
  }
}

struct Pill: View {
  let title: String
  var icon: String?
  var bg: Color
  var ink: Color
  let action: () -> Void
  init(
    _ title: String, _ icon: String? = nil, bg: Color = .lime, ink: Color = .night,
    action: @escaping () -> Void
  ) {
    self.title = title
    self.icon = icon
    self.bg = bg
    self.ink = ink
    self.action = action
  }
  var body: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        if let icon { Image(systemName: icon) }
        Text(title).lineLimit(1)
      }.font(.system(size: 13, weight: .semibold)).foregroundStyle(ink)
        .padding(.horizontal, 15).frame(height: 36).background(bg, in: .capsule)
    }.buttonStyle(.plain).fixedSize()
  }
}

func stamp(_ t: Double) -> String {
  let f = Int((t * Studio.fps).rounded())
  return String(format: "%02d:%02d:%02d", f / 1800, (f / 30) % 60, f % 30)
}
struct PlayBar: View {
  @ObservedObject var studio: Studio
  var accent: Color = .white
  var body: some View {
    HStack(spacing: 2) {
      IconKey("backward.end.fill", "Previous shot", size: 14) {
        studio.select(max(0, studio.selected - 1))
      }
      IconKey(
        studio.playing ? "pause.fill" : "play.fill", studio.playing ? "Pause" : "Play", size: 19,
        hit: 44
      ) { studio.playing.toggle() }
      .foregroundStyle(accent)
      IconKey("forward.end.fill", "Next shot", size: 14) {
        studio.select(min(studio.clips.count - 1, studio.selected + 1))
      }
    }
  }
}

struct Rail: View {
  @ObservedObject var studio: Studio
  var color: Color = .lime
  var round: CGFloat = 7
  var label = false
  var body: some View {
    GeometryReader { geo in
      let width = geo.size.width
      let height = geo.size.height
      ZStack(alignment: .leading) {
        ForEach(Array(studio.clips.enumerated()), id: \.element.id) { i, clip in
          let w = max(1, width * clip.duration / studio.duration - 3)
          Button {
            studio.select(i)
          } label: {
            Shot(clip.art).frame(width: w, height: height)
              .overlay(alignment: .bottomLeading) {
                if label && w > 100 {
                  Text(clip.title).font(.system(size: 11, weight: .medium)).foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 3).background(
                      .black.opacity(0.62), in: .capsule
                    ).padding(6)
                }
              }
              .opacity(i == studio.selected ? 1 : 0.78)
              .clipShape(.rect(cornerRadius: round))
              .overlay(
                RoundedRectangle(cornerRadius: round).strokeBorder(
                  i == studio.selected ? color : .clear, lineWidth: 3))
          }.buttonStyle(.plain).accessibilityLabel("Select \(clip.title)").offset(
            x: width * studio.start(i) / studio.duration)
        }
      }.frame(width: width, height: height, alignment: .leading)
        .simultaneousGesture(
          DragGesture(minimumDistance: 3).onChanged {
            studio.seek($0.location.x / width * studio.duration)
          })
    }.animation(.smooth(duration: 0.22), value: studio.clips)
  }
}
struct SeekLine: View {
  @ObservedObject var studio: Studio
  var color: Color = .white
  var body: some View {
    GeometryReader { geo in
      let w = geo.size.width
      let p = studio.time / studio.duration
      ZStack(alignment: .leading) {
        Capsule().fill(.primary.opacity(0.22)).frame(height: 3)
        Capsule().fill(color).frame(width: w * p, height: 3)
        Circle().fill(color).frame(width: 11, height: 11).offset(x: p * w - 5.5)
      }.frame(height: geo.size.height).contentShape(.rect)
        .gesture(
          DragGesture(minimumDistance: 0).onChanged {
            studio.seek($0.location.x / w * studio.duration)
          }
        )
        .accessibilityElement().accessibilityLabel("Playhead").accessibilityValue(
          stamp(studio.frameTime)
        )
        .accessibilityAdjustableAction {
          studio.seek(studio.time + ($0 == .increment ? 1 : -1) / 30)
        }
    }.frame(height: 30)
  }
}
