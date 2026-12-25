import SwiftUI

struct CutlineEditor: View {
  @ObservedObject var studio: Studio
  @State private var audio = false
  @State private var title = true
  @State private var full = false
  @State private var previewGain: Double?
  @State private var gainTarget: Int?
  var body: some View {
    GeometryReader { g in
      let phone = g.size.width < 690
      let h = max(110, g.size.height - (phone ? 304 : 270))
      VStack(spacing: 0) {
        ZStack {
          Shot(studio.clip.art)
            .overlay(.black.opacity(0.12))
            .overlay {
              if title {
                VStack(spacing: 12) {
                  Text("NORTHBOUND").tracking(phone ? 5 : 10)
                    .font(.system(size: phone ? 26 : 48, weight: .semibold, design: .serif))
                  Text("I C E L A N D     /     6 6 °  N").font(
                    .system(size: phone ? 9 : 12, weight: .medium))
                }.foregroundStyle(.white).shadow(color: .black.opacity(0.5), radius: 8)
              }
            }
            .frame(
              width: phone
                ? g.size.width - 24
                : min(g.size.width - 54, (full ? g.size.height - 74 : h) * 1.84),
              height: full ? g.size.height - 74 : h
            )
            .clipShape(.rect(cornerRadius: 12))
            .onTapGesture { studio.playing.toggle() }
        }.frame(maxWidth: .infinity)
        HStack(spacing: 4) {
          Text(stamp(studio.frameTime)).monospacedDigit().foregroundStyle(Color.lime)
          if !phone { Text(" /  \(stamp(studio.duration))").foregroundStyle(.secondary) }
          Spacer()
          IconKey(title ? "textformat" : "textformat.alt", "Toggle title") {
            withAnimation { title.toggle() }
          }
          IconKey(
            full ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
            "Toggle viewer"
          ) { withAnimation(.smooth) { full.toggle() } }
        }.font(.system(size: phone ? 12 : 14, design: .monospaced)).padding(
          .horizontal, phone ? 16 : 32
        )
        .frame(height: 60).overlay { PlayBar(studio: studio) }
        if !full {
          VStack(spacing: 8) {
            HStack(spacing: 12) {
              if !phone {
                Text(studio.clip.title).fontWeight(.medium)
                Divider().frame(height: 14)
              }
              IconKey("scissors", "Split at playhead", action: studio.split)
              IconKey("timeline.selection", "Shorten by half a second") { studio.trim(0.5) }
              IconKey("speaker.wave.2", "Adjust volume") {
                withAnimation(.snappy) { audio.toggle() }
              }
              .foregroundStyle(audio ? Color.lime : .white)
              IconKey("trash", "Remove shot", action: studio.remove)
              Spacer()
              if audio {
                Slider(
                  value: Binding(
                    get: { previewGain ?? studio.clip.gain },
                    set: { newGain in
                      if gainTarget != nil {
                        previewGain = newGain
                      } else {
                        studio.playing = false
                        studio.volume(newGain)
                      }
                    }), in: 0...2,
                  step: 0.05
                ) { editing in
                  if editing {
                    studio.playing = false
                    gainTarget = studio.clip.id
                  } else {
                    if gainTarget == studio.clip.id, let gain = previewGain { studio.volume(gain) }
                    previewGain = nil
                    gainTarget = nil
                  }
                }.tint(.lime).frame(maxWidth: 160).accessibilityLabel("Shot gain")
                Text((previewGain ?? studio.clip.gain).formatted(.percent)).monospacedDigit()
              } else {
                Pill(
                  phone ? "Tighten" : "Tighten this shot", "sparkles", bg: Color.ice.opacity(0.15),
                  ink: .ice, action: studio.agent)
              }
            }.frame(height: 39)
            ZStack(alignment: .leading) {
              VStack(spacing: 6) {
                ruler
                Rail(studio: studio, label: !phone).frame(height: phone ? 77 : 67)
                Waveform(seed: 34, ink: Color(hex: 0x8be5e2)).frame(height: phone ? 48 : 32)
                  .padding(.vertical, 6).background(
                    Color(hex: 0x164144), in: .rect(cornerRadius: 6)
                  )
                  .onTapGesture { withAnimation { audio.toggle() } }
              }
              GeometryReader { r in
                Rectangle().fill(.white).frame(width: 2)
                  .overlay(alignment: .top) {
                    RoundedRectangle(cornerRadius: 3).fill(.white).frame(width: 12, height: 10)
                  }
                  .shadow(radius: 2).offset(x: r.size.width * studio.time / studio.duration - 1)
              }.allowsHitTesting(false)
            }.frame(height: phone ? 174 : 148)
          }.padding(.horizontal, phone ? 15 : 32).padding(.bottom, 12).frame(maxHeight: .infinity)
            .background(Color(hex: 0x1b1c20), in: .rect(cornerRadius: 18))
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }.background(Color.night)
  }
  var ruler: some View {
    GeometryReader { g in
      Canvas { ctx, s in
        for i in 0...60 {
          let x = s.width * CGFloat(i) / 60
          let large = i % (s.width < 650 ? 20 : 10) == 0
          let path = Path(CGRect(x: x, y: large ? 15 : 19, width: 1, height: large ? 8 : 4))
          ctx.fill(path, with: .color(.white.opacity(large ? 0.55 : 0.25)))
          if large {
            let seconds = Int(studio.duration * Double(i) / 60)
            let label = Text(String(format: "%02d:%02d", seconds / 60, seconds % 60))
              .font(.system(size: 10, design: .monospaced)).foregroundColor(.white.opacity(0.65))
            ctx.draw(
              label, at: .init(x: x, y: 6),
              anchor: i == 0 ? .leading : i == 60 ? .trailing : .center)
          }
        }
      }.contentShape(.rect).gesture(
        DragGesture(minimumDistance: 0).onChanged {
          studio.seek($0.location.x / g.size.width * studio.duration)
        })
    }.frame(height: 23)
  }
}

struct OrbitEditor: View {
  @ObservedObject var studio: Studio
  @State private var expanded = true
  var body: some View {
    GeometryReader { g in
      let narrow = g.size.width < 690
      ZStack {
        Shot(studio.clip.art)
        LinearGradient(
          colors: [.black.opacity(0.22), .clear, .black.opacity(0.73)], startPoint: .top,
          endPoint: .bottom)
        VStack(alignment: .leading) {
          HStack {
            Text(studio.clip.title).font(
              .system(size: narrow ? 22 : 31, weight: .medium, design: .serif))
            Spacer()
            Text(stamp(studio.frameTime)).font(.system(size: 14, design: .monospaced))
          }
          Spacer()
          HStack {
            Button {
              studio.playing.toggle()
            } label: {
              Image(systemName: studio.playing ? "pause.fill" : "play.fill").font(.title2)
                .frame(width: 58, height: 58).background(.ultraThinMaterial, in: .circle)
            }.buttonStyle(.plain).accessibilityLabel(studio.playing ? "Pause" : "Play")
            SeekLine(studio: studio).padding(.horizontal, 15)
            Text(stamp(studio.duration)).font(.system(size: 13, design: .monospaced))
          }.padding(.bottom, 12)
          Rail(studio: studio, color: .white, round: 8).frame(height: narrow ? 50 : 70)
        }.padding(narrow ? 18 : 36)
        wheel.position(
          x: g.size.width * (narrow ? 0.58 : 0.78), y: g.size.height * (narrow ? 0.37 : 0.44))
      }.clipShape(.rect(cornerRadius: 18)).foregroundStyle(.white)
    }.padding([.horizontal, .bottom], 10)
  }
  var wheel: some View {
    let commands = [
      "scissors", "speaker.wave.2.fill", "arrow.right", "trash", "arrow.left", "sparkles",
    ]
    let labels = ["Split", "Mute", "Later", "Remove", "Earlier", "Joon"]
    return ZStack {
      if expanded {
        Circle().fill(.ultraThinMaterial).overlay(Circle().stroke(.white.opacity(0.28)))
        Circle().stroke(.white.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [2, 5]))
          .padding(46)
        ForEach(0..<6, id: \.self) { i in
          let a = Double(i) * Double.pi / 3
          Button {
            switch i {
            case 0: studio.split()
            case 1: studio.toggleMute()
            case 2: studio.move(1)
            case 3: studio.remove()
            case 4: studio.move(-1)
            default: studio.agent()
            }
          } label: {
            VStack(spacing: 4) {
              Image(systemName: commands[i]).font(.system(size: 18, weight: .medium))
              Text(i == 1 && studio.clip.gain == 0 ? "Unmute" : labels[i]).font(
                .system(size: 11, weight: .medium))
            }.frame(width: 57, height: 47)
          }.buttonStyle(.plain).offset(x: sin(a) * 79, y: -cos(a) * 79)
        }
      }
      IconKey(expanded ? "xmark" : "plus", "Toggle edit wheel", size: 20, hit: 61) {
        withAnimation(.spring(duration: 0.36)) { expanded.toggle() }
      }
      .background(Color.lime, in: .circle).foregroundStyle(Color.night)
    }.frame(width: 224, height: 224).shadow(color: .black.opacity(0.18), radius: 11)
  }
}

struct PulseEditor: View {
  @ObservedObject var studio: Studio
  @State private var interval = 2.5
  @State private var markers: Set<Int> = [1, 3, 4, 7, 9]
  let peach = Color(hex: 0xff976f)
  var body: some View {
    GeometryReader { g in
      let phone = g.size.width < 690
      VStack(spacing: phone ? 20 : 23) {
        HStack {
          VStack(alignment: .leading, spacing: 5) {
            Text("Cue points").font(.system(size: phone ? 24 : 33, weight: .semibold))
            Text(
              "\(markers.filter { $0 <= Int(studio.duration / interval) }.count) marked  •  \(studio.clips.count) shots"
            ).foregroundStyle(
              .secondary)
          }
          Spacer()
          Menu {
            ForEach([1.0, 1.5, 2.0, 2.5, 3.0], id: \.self) { x in
              Button("\(x.formatted()) s") {
                interval = x
                markers.removeAll()
              }
            }
          } label: {
            Text("Grid  \(interval.formatted()) s")
          }.fixedSize()
        }
        HStack(spacing: 12) {
          ForEach(-1...1, id: \.self) { offset in
            let i = max(0, min(studio.selected + offset, studio.clips.count - 1))
            Button {
              studio.select(i)
            } label: {
              Shot(studio.clips[i].art)
                .frame(
                  width: (g.size.width - (phone ? 60 : 128)) * (offset == 0 ? 0.50 : 0.25),
                  height: min(242, g.size.height * (offset == 0 ? 0.31 : 0.19))
                )
                .clipShape(.rect(cornerRadius: 12)).opacity(offset == 0 ? 1 : 0.44)
            }.buttonStyle(.plain)
          }
        }
        Text(stamp(studio.frameTime)).font(
          .system(size: phone ? 30 : 38, weight: .medium, design: .monospaced)
        ).foregroundStyle(peach)
        GeometryReader { r in
          let w = r.size.width
          ZStack(alignment: .leading) {
            Waveform(seed: 47, ink: Color(hex: 0xd4a4f8))
            Waveform(seed: 47, ink: peach).mask(alignment: .leading) {
              Rectangle().frame(width: w * studio.time / studio.duration)
            }
            ForEach(0...Int(studio.duration / interval), id: \.self) { i in
              let isCue = markers.contains(i)
              Rectangle().fill(isCue ? peach : .white.opacity(0.22)).frame(width: 1)
                .overlay(alignment: .top) {
                  if isCue {
                    Image(systemName: "diamond.fill").font(.system(size: 10)).foregroundStyle(peach)
                  }
                }.offset(x: w * Double(i) * interval / studio.duration)
            }
            Rectangle().fill(.white).frame(width: 2).offset(x: w * studio.time / studio.duration)
          }.contentShape(.rect).gesture(
            DragGesture(minimumDistance: 0).onChanged {
              studio.seek(
                ($0.location.x / w * studio.duration / interval).rounded(.toNearestOrAwayFromZero)
                  * interval)
            })
        }.frame(minHeight: 64, maxHeight: 156)
        HStack(spacing: 12) {
          if !phone {
            Pill("Mark cue", "bookmark", bg: .white.opacity(0.12), ink: .white, action: mark)
            Spacer()
          }
          PlayBar(studio: studio, accent: peach)
          Spacer()
          if phone { IconKey("bookmark", "Mark cue", action: mark) }
          Pill(phone ? "Split" : "Split on cue", "scissors", bg: peach) {
            if studio.frameTime == studio.start(studio.selected) || studio.time == studio.duration {
              studio.announce("There’s already a cut here")
            } else {
              studio.split()
            }
          }
        }
      }.padding(.horizontal, phone ? 18 : 52).padding(.vertical, phone ? 12 : 26)
        .frame(width: g.size.width, height: g.size.height)
    }.background(
      RadialGradient(
        colors: [Color(hex: 0x402643), Color(hex: 0x16111c)], center: .center, startRadius: 20,
        endRadius: 650))
  }
  func mark() {
    let i = min(Int(studio.duration / interval), Int((studio.time / interval).rounded()))
    studio.seek(Double(i) * interval)
    if markers.contains(i) { markers.remove(i) } else { markers.insert(i) }
  }
}
