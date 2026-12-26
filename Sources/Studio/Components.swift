import SwiftUI

extension EnvironmentValues {
  @Entry var largerEditorControls = false
}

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

struct IconKey: View {
  @Environment(\.largerEditorControls) private var large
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
      Image(systemName: icon).font(.system(size: large ? max(18, size) : size, weight: .medium))
        .frame(width: large ? max(40, hit) : hit, height: large ? max(42, hit) : hit).background(
          .primary.opacity(hover ? 0.1 : 0), in: .circle
        )
        .contentShape(.rect)
    }.buttonStyle(.plain).accessibilityLabel(LocalizedStringKey(title)).help(
      LocalizedStringKey(title)
    ).onHover { hover = $0 }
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
        Text(LocalizedStringKey(title)).lineLimit(1)
      }.font(.system(size: 13, weight: .semibold)).foregroundStyle(ink)
        .padding(.horizontal, 15).frame(height: 36).background(bg, in: .capsule)
    }.buttonStyle(.plain).fixedSize()
  }
}

func stamp(_ t: Double, rate: FrameRate = .standard) -> String {
  let f = Int((t * rate.fps).rounded())
  let seconds = Int(floor(Double(f) / rate.fps + 1e-8))
  let subframe = f - Int(ceil(Double(seconds) * rate.fps - 1e-8))
  return String(format: "%02d:%02d:%02d", seconds / 60, seconds % 60, subframe)
}
