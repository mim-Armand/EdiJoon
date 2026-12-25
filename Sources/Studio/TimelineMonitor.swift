import SwiftUI

/// Anchor the hairline to the sampled frame even when the preview is
/// clamped against the left or right edge of the timeline.
struct ReviewBubble: View {
  let d: TimelineDesign
  let f: ReelFrame
  let x: CGFloat
  let width: CGFloat
  let clips: [Clip]
  let skimLayer: Int?
  var kind: TrackKind?
  var lookup: TimelineIndex?

  var body: some View {
    let phone = width < 650
    let boxWidth = min(max(1, width - 6), phone ? 190 : 268)
    let center = max(boxWidth / 2 + 2, min(width - boxWidth / 2 - 2, x))
    ZStack(alignment: .bottomLeading) {
      Rectangle().fill(d.focus).frame(width: 1, height: 15).offset(x: x - 0.5)
      VStack(spacing: 0) {
        HStack(spacing: 2) {
          ForEach(-1...1, id: \.self) { offset in
            let frame =
              offset == 0
              ? f
              : ReelFrame(
                f.time + offset, in: clips, skimLayer: skimLayer, kind: kind, lookup: lookup)
            MediaPicture(frame: frame)
              .opacity(offset == 0 ? 1 : 0.56)
              .overlay(alignment: .bottom) {
                if offset != 0 {
                  Text(offset < 0 ? "−1" : "+1")
                    .font(.system(size: phone ? 11 : 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.black.opacity(0.74), in: .capsule).padding(.bottom, 4)
                }
              }
              .opacity(frame.time == f.time + offset ? 1 : 0)
              .accessibilityHidden(frame.time != f.time + offset)
              .frame(width: max(1, boxWidth - 4) * (offset == 0 ? 0.46 : 0.27))
          }
        }.frame(height: boxWidth * 0.256)
        HStack(spacing: 5) {
          Text(f.name).lineLimit(1).font(.system(size: 12, weight: .medium))
          Spacer()
          Text(f.label).font(.system(size: 12, weight: .semibold, design: .monospaced))
            .foregroundStyle(d.focus)
        }.foregroundStyle(d.ink).padding(.horizontal, 11).frame(height: 28)
      }.frame(width: boxWidth).background(Color(hex: 0x222428))
        .clipShape(.rect(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(d.focus, lineWidth: 1.25))
        .shadow(color: .black.opacity(0.32), radius: 15, y: 6)
        .offset(x: center - boxWidth / 2, y: -14)
    }.frame(width: width, alignment: .bottomLeading).allowsHitTesting(false)
  }
}
