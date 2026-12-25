import SwiftUI

struct TimelineMonitor: View {
  @ObservedObject var studio: Studio
  let design: TimelineDesign
  let preview: ReelFrame?
  let picture: ReelFrame
  let phone: Bool
  var d: TimelineDesign { design }
  let seekFrame: (Int) -> Void
  var body: some View {
    GeometryReader { g in
      let h = g.size.height
      let w = g.size.width
      Group {
        switch d {
        case .glide:
          monitor(picture).frame(width: min(w, h * 16 / 9), height: min(h, w * 9 / 16))
            .clipShape(.rect(cornerRadius: 10)).overlay(
              RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.06)))
        case .loupe:
          HStack(spacing: phone ? 0 : 37) {
            if !phone {
              VStack(alignment: .leading, spacing: 10) {
                Text(
                  picture.index < 0
                    ? "GAP" : "SHOT   /   " + String(format: "%02d", picture.index + 1)
                ).tracking(1.8)
                  .font(.system(size: 12, weight: .medium, design: .monospaced))
                Text(picture.name).font(.custom("Baskerville", size: 44))
                Divider().frame(width: 164)
                Text(picture.label).font(.system(size: 16, design: .monospaced))
              }.frame(width: 214)
            }
            monitor(picture).frame(
              width: min(w - (phone ? 30 : 265), (h - 28) * 1.6),
              height: min(h - 28, (w - 30) * 0.62)
            )
            .padding(9).background(Color(hex: 0xfffef9)).shadow(
              color: .black.opacity(0.14), radius: 14, y: 9)
          }
        case .match:
          let stack =
            phone ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
          stack {
            matchView(picture, title: "PLAYHEAD", color: d.head)
            if let shot = preview ?? nextShot {
              matchView(shot, title: preview == nil ? "NEXT SHOT" : "SKIM", color: d.focus)
            } else {
              edgePanel("End of sequence")
            }
          }.clipShape(.rect(cornerRadius: 12))
        case .tide:
          let stacked = phone || (w < 900 && h > 325)
          let stack =
            stacked ? AnyLayout(VStackLayout(spacing: 16)) : AnyLayout(HStackLayout(spacing: 44))
          stack {
            if !stacked {
              monitor(picture).clipShape(.rect(cornerRadius: 15)).frame(
                width: min(w * 0.58, h * 1.7), height: h)
            }
            VStack(alignment: .leading, spacing: stacked ? 6 : 18) {
              if !stacked {
                Label(picture.name, systemImage: "waveform").font(
                  .system(size: 17, weight: .medium))
              }
              Text(picture.label).font(
                .system(size: stacked ? 26 : 48, weight: .light, design: .monospaced)
              ).monospacedDigit()
              if studio.hasSelection {
                HStack(spacing: w < 900 ? 6 : 12) {
                  IconKey(
                    studio.clip.gain == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                    "Mute clip",
                    action: studio.toggleMute)
                  if w >= 320 && (w >= 900 || stacked) { Text("Clip gain").font(.system(size: 14)) }
                  ForEach([0.5, 1.0, 1.5], id: \.self) { gain in
                    Button(gain.formatted(.percent)) { studio.volume(gain) }.buttonStyle(.plain)
                      .font(.system(size: 12, weight: .semibold)).lineLimit(1).fixedSize().padding(
                        .horizontal, w < 900 ? 7 : 10
                      ).frame(
                        height: 30
                      )
                      .foregroundStyle(studio.clip.gain == gain ? d.surface : d.ink)
                      .background(
                        studio.clip.gain == gain ? d.focus : d.ink.opacity(0.09), in: .capsule)
                  }
                }
              }
            }.foregroundStyle(d.focus)
            if stacked && h > 140 {
              monitor(picture).clipShape(.rect(cornerRadius: 15)).frame(
                width: w, height: min(w * 0.67, h - 100))
            }
          }
        case .slate:
          let sw = phone ? w : min(w * 0.64, (h - 24) * 1.76)
          HStack(spacing: phone ? 0 : 36) {
            monitor(picture).frame(width: sw, height: min(h - 20, sw * 0.563)).clipShape(
              .rect(cornerRadius: 5)
            )
            .padding(phone ? 0 : 10).background(.white).shadow(
              color: .black.opacity(0.115), radius: 13, y: 6)
            if !phone {
              VStack(alignment: .leading, spacing: 12) {
                if studio.hasSelection {
                  Text(String(format: "%02d", studio.selected + 1)).font(
                    .system(size: min(h * 0.30, 100), weight: .black)
                  ).tracking(-5).foregroundStyle(d.focus)
                  Text(studio.clip.title).font(.system(size: 29, weight: .semibold))
                  Text(
                    String(format: "%.2f s  /  %d frames", studio.clip.duration, studio.clip.frames)
                  ).font(.system(size: 13, design: .monospaced)).foregroundStyle(.secondary)
                  HStack {
                    IconKey("arrow.left", "Move shot earlier") { studio.move(-1) }.disabled(
                      studio.nudgeTarget(index: studio.selected, direction: -1) == nil)
                    IconKey("arrow.right", "Move shot later") { studio.move(1) }.disabled(
                      studio.nudgeTarget(index: studio.selected, direction: 1) == nil)
                  }.background(d.ink.opacity(0.055), in: .capsule)
                } else {
                  Text("Gap").font(.title)
                }
              }.frame(width: 216, alignment: .leading)
            }
          }
        case .navigator:
          monitor(picture).frame(width: min(w, h * 1.98), height: min(w * 0.58, h))
            .overlay(alignment: .topLeading) { tag("PROGRAM", picture.label, color: .white) }
            .clipShape(.rect(cornerRadius: 10))
        case .theatre:
          monitor(picture)
        case .stagger:
          let count = phone ? 1 : 3
          let shots = ShotComparison(
            clips: studio.clips, playhead: picture.time,
            preview: nil, pin: nil, program: studio.program)
          HStack(spacing: 12) {
            ForEach(0..<count, id: \.self) { i in
              let delta = phone ? 0 : i - 1
              let active = delta == 0
              let bw = phone ? w : w * (active ? 0.51 : 0.224)
              if let shot = active ? picture : (delta < 0 ? shots.outgoing : shots.incoming) {
                Button {
                  seekFrame(shot.time)
                } label: {
                  monitor(shot).frame(width: bw, height: min(bw * 0.6, h))
                    .overlay(alignment: .topLeading) {
                      tag(
                        active ? "NOW" : delta < 0 ? "OUT" : "IN", shot.name,
                        color: active ? d.focus : .white)
                    }
                    .clipShape(.rect(cornerRadius: 12)).opacity(active ? 1 : 0.6)
                }.buttonStyle(.plain)
              } else {
                edgePanel(delta < 0 ? "Start of sequence" : "End of sequence")
                  .frame(width: bw, height: min(bw * 0.6, h))
              }
            }
          }
        case .shuttle:
          VStack(spacing: phone ? 16 : 22) {
            HStack(spacing: phone ? 4 : 8) {
              ForEach(-2...2, id: \.self) { delta in
                let active = delta == 0
                let fr = ReelFrame(picture.time + delta, in: studio.clips)
                let cardWidth = (w - (phone ? 16 : 32)) * (active ? 0.38 : 0.155)
                Button {
                  seekFrame(fr.time)
                } label: {
                  VStack(spacing: 10) {
                    monitor(fr).frame(
                      width: cardWidth,
                      height: min(h * (active ? 0.68 : 0.48), cardWidth * (phone ? 1.22 : 0.76))
                    )
                    .clipShape(.rect(cornerRadius: 7))
                    .overlay(
                      RoundedRectangle(cornerRadius: 7).stroke(
                        active ? d.focus : .clear, lineWidth: 2))
                    Text(active ? picture.label : String(format: "%+d f", delta))
                      .foregroundStyle(active ? d.focus : d.ink.opacity(0.68))
                      .font(
                        .system(
                          size: active ? (phone ? 17 : 26) : 12, weight: .medium,
                          design: .monospaced)
                      )
                      .lineLimit(1).minimumScaleFactor(0.65).frame(width: cardWidth)
                  }.opacity(active ? 1 : 0.66)
                }.buttonStyle(.plain)
                  .opacity(fr.time == picture.time + delta ? 1 : 0)
                  .disabled(fr.time != picture.time + delta)
                  .accessibilityHidden(fr.time != picture.time + delta)
              }
            }
          }
        default: monitor(picture)
        }
      }.frame(width: w, height: h).clipped()
    }
  }
  func edgePanel(_ text: String) -> some View {
    RoundedRectangle(cornerRadius: 10).fill(d.ink.opacity(0.04))
      .overlay(Text(text).font(.callout).foregroundStyle(.secondary))
  }
  var nextShot: ReelFrame? {
    studio.program.first { $0.start > picture.time && $0.index != nil }
      .map { ReelFrame($0.start, in: studio.clips) }
  }
  func matchView(_ f: ReelFrame, title: String, color: Color) -> some View {
    monitor(f).overlay(alignment: .topLeading) { tag(title, f.label, color: color) }
      .overlay(alignment: .bottom) { Rectangle().fill(color).frame(height: 3) }
  }
  func monitor(_ f: ReelFrame) -> some View {
    MotionFrame(art: f.art, frame: f.frame)
      .accessibilityLabel("\(f.name), \(f.label)")
  }
  func tag(_ t: String, _ label: String, color: Color) -> some View {
    HStack(spacing: 8) {
      Circle().fill(color).frame(width: 6, height: 6)
      Text(t).font(.system(size: 10, weight: .semibold)).tracking(0.8)
      Text(label).font(.system(size: 11, weight: .medium, design: .monospaced))
    }.foregroundStyle(.white).padding(.horizontal, 10).padding(.vertical, 7).background(
      .black.opacity(0.67), in: .rect(cornerRadius: 6)
    ).padding(12)
  }
}

struct ReviewBubble: View {
  let d: TimelineDesign
  let f: ReelFrame
  let x: CGFloat
  let width: CGFloat
  let clips: [Clip]
  let skimLayer: Int?
  let clearance: CGFloat
  var phone: Bool { width < 650 }
  var boxWidth: CGFloat {
    if d.isPaired { return min(width - 6, phone ? 190 : 268) }
    return switch d {
    case .loupe: phone ? 156 : 212
    case .match: phone ? 200 : 264
    case .shuttle: phone ? 274 : 370
    case .theatre: phone ? 172 : 232
    default: phone ? 156 : 210
    }
  }
  var body: some View {
    let center = max(boxWidth / 2 + 2, min(width - boxWidth / 2 - 2, x))
    let radius: CGFloat = d == .slate ? 4 : 11
    ZStack(alignment: .bottomLeading) {
      Rectangle().fill(d.focus).frame(width: 1, height: 15 + clearance).offset(x: x - 0.5)
      VStack(spacing: 0) {
        if d == .loupe {
          ZStack {
            MotionFrame(art: f.art, frame: f.frame).clipShape(.circle)
            Circle().strokeBorder(Color.white, lineWidth: 5)
            Circle().strokeBorder(.black.opacity(0.72), lineWidth: 1).padding(5)
            VStack {
              Spacer()
              Text(f.label).font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white).padding(6).background(.black.opacity(0.68), in: .capsule)
                .padding(.bottom, 19)
            }
          }.frame(width: boxWidth, height: boxWidth)
        } else {
          let sides = d == .shuttle ? 2 : (d == .match || d.isPaired) ? 1 : 0
          VStack(spacing: 0) {
            HStack(spacing: 2) {
              ForEach(-sides...sides, id: \.self) { offset in
                let frame = ReelFrame(f.time + offset, in: clips, skimLayer: skimLayer)
                MotionFrame(art: frame.art, frame: frame.frame)
                  .opacity(offset == 0 ? 1 : 0.56)
                  .overlay(alignment: .bottom) {
                    if offset != 0 && d.isPaired {
                      Text(offset < 0 ? "−1" : "+1")
                        .font(.system(size: phone ? 11 : 12, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.black.opacity(0.74), in: .capsule).padding(.bottom, 4)
                    } else if offset != 0 {
                      Text(String(format: "%+d", offset)).font(.caption.bold()).foregroundStyle(
                        .white
                      ).shadow(radius: 1).padding(5)
                    }
                  }
                  .opacity(frame.time == f.time + offset ? 1 : 0)
                  .accessibilityHidden(frame.time != f.time + offset)
                  .frame(
                    width: sides == 0
                      ? boxWidth
                      : (boxWidth - CGFloat(sides * 4))
                        * (offset == 0 ? 0.46 : 0.54 / CGFloat(2 * sides)))
              }
            }.frame(height: boxWidth * (sides > 0 ? 0.256 : 0.5625))
            HStack(spacing: 5) {
              if !phone || sides > 0 {
                Text(f.name).lineLimit(1).font(.system(size: 12, weight: .medium))
                Spacer()
              }
              Text(f.label).font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(d.focus)
            }.foregroundStyle(d.ink).padding(.horizontal, 11).frame(height: 28)
          }.frame(width: boxWidth).background(d.light ? Color.white : Color(hex: 0x222428))
            .clipShape(.rect(cornerRadius: radius))
            .overlay(
              RoundedRectangle(cornerRadius: radius).stroke(
                d == .slate ? Color.white : d.focus, lineWidth: d == .slate ? 4 : 1.25))
        }
      }.shadow(color: .black.opacity(0.32), radius: 15, y: 6).offset(
        x: center - boxWidth / 2, y: -14 - clearance)
    }.frame(width: width, alignment: .bottomLeading).allowsHitTesting(false)
  }
}
