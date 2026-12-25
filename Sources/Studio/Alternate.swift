import SwiftUI

private struct AltPress: ButtonStyle {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.74 : 1)
      .scaleEffect(reduceMotion || !configuration.isPressed ? 1 : 0.96)
      .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: configuration.isPressed)
  }
}

private struct AltAction: View {
  let name: String
  let icon: String
  let ink: Color
  let fill: Color
  let action: () -> Void

  init(_ name: String, _ icon: String, ink: Color, fill: Color, action: @escaping () -> Void) {
    self.name = name
    self.icon = icon
    self.ink = ink
    self.fill = fill
    self.action = action
  }

  var body: some View {
    Button(action: action) {
      HStack(spacing: 7) {
        Image(systemName: icon)
        Text(name).fixedSize()
      }
      .font(.system(size: 13, weight: .semibold))
      .padding(.horizontal, 15).frame(height: 36)
      .foregroundStyle(ink).background(fill, in: .capsule)
      .frame(minHeight: 44).contentShape(.rect)
    }.buttonStyle(AltPress())
  }
}

private struct AltIcon: View {
  let name: String
  let icon: String
  let action: () -> Void

  init(_ name: String, _ icon: String, action: @escaping () -> Void) {
    self.name = name
    self.icon = icon
    self.action = action
  }

  var body: some View {
    Button(action: action) {
      Image(systemName: icon).font(.system(size: 15, weight: .medium))
        .frame(width: 40, height: 44).contentShape(.rect)
    }.buttonStyle(AltPress()).accessibilityLabel(name).help(name)
  }
}

private struct AltLabel: View {
  let name: String
  init(_ name: String) { self.name = name }
  var body: some View {
    Text(name.uppercased()).font(.system(size: 11, weight: .semibold))
      .tracking(1.4)
  }
}

private func altTime(_ seconds: Double) -> String {
  let value = max(0, Int(seconds))
  return String(format: "%02d:%02d", value / 60, value % 60)
}

private struct AltTransport: View {
  @ObservedObject var studio: Studio
  let accent: Color
  let onAccent: Color

  var body: some View {
    HStack(spacing: 0) {
      AltIcon("Jump to previous shot", "backward.end.fill") {
        studio.seek(studio.start(max(0, studio.selected - 1)))
      }.disabled(studio.selected <= 0 && studio.time == 0)
      Button {
        studio.playing.toggle()
      } label: {
        Image(systemName: studio.playing ? "pause.fill" : "play.fill")
          .font(.system(size: 16, weight: .bold))
          .foregroundStyle(onAccent)
          .frame(width: 42, height: 42)
          .background(accent, in: .circle)
      }.buttonStyle(AltPress()).accessibilityLabel(studio.playing ? "Pause" : "Play")
      AltIcon("Jump to next shot", "forward.end.fill") {
        studio.seek(studio.start(min(studio.clips.count - 1, studio.selected + 1)))
      }.disabled(studio.selected + 1 >= studio.clips.count)
    }
  }
}

private struct AltPlayhead: View {
  @ObservedObject var studio: Studio
  let ink: Color
  var selectLane: ((CGFloat) -> Void)? = nil

  var body: some View {
    GeometryReader { geo in
      let position = studio.time / max(0.01, studio.duration) * geo.size.width
      ZStack(alignment: .topLeading) {
        Color.clear
        Rectangle().fill(ink).frame(width: 1.5).offset(x: position - 0.75)
        Circle().fill(ink).frame(width: 9, height: 9).offset(x: position - 4.5, y: -3)
      }
      .contentShape(.rect)
      .gesture(
        DragGesture(minimumDistance: 0).onChanged { value in
          selectLane?(value.startLocation.y)
          studio.seek(max(0, min(1, value.location.x / max(1, geo.size.width))) * studio.duration)
        }
      )
      .accessibilityElement()
      .accessibilityLabel("Playhead")
      .accessibilityValue(altTime(studio.frameTime))
      .accessibilityAdjustableAction { direction in
        studio.seek(studio.time + (direction == .increment ? 1 : -1))
      }
    }
  }
}

private struct WordFlow: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 360
    return CGSize(width: width, height: measure(width, subviews, nil))
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    _ = measure(bounds.width, subviews, bounds.origin)
  }

  private func measure(_ width: CGFloat, _ subviews: Subviews, _ origin: CGPoint?) -> CGFloat {
    var x: CGFloat = 0
    var y: CGFloat = 0
    var height: CGFloat = 0
    for subview in subviews {
      let size = subview.sizeThatFits(.unspecified)
      if x > 0 && x + size.width > width {
        x = 0
        y += height + 2
        height = 0
      }
      if let origin {
        subview.place(at: CGPoint(x: origin.x + x, y: origin.y + y), proposal: .unspecified)
      }
      x += size.width
      height = max(height, size.height)
    }
    return y + height
  }
}

struct ScriptEditor: View {
  @ObservedObject var studio: Studio
  @State private var follow = true
  @Environment(\.accessibilityReduceMotion) private var reduced
  private let paper = Color(hex: 0xf6f6f4)
  private let ink = Color(hex: 0x1e2926)
  private let muted = Color(hex: 0x68716f)
  private let teal = Color(hex: 0x086557)
  private let wash = Color(hex: 0xd8eee6)
  private let lines = [
    "We crossed before the fog lifted.",
    "A little red roof pointed the way north.",
    "For a while, we let the current take us.",
    "The road bent back toward the mountains.",
    "We heard the falls before we saw them.",
    "Then the sun slipped behind the ridge.",
  ]

  var body: some View {
    GeometryReader { geo in
      let compact = geo.size.width < 730
      if compact {
        VStack(spacing: 0) {
          monitor(compact: true, width: max(1, geo.size.width - 32))
            .padding(.horizontal, 16).padding(.bottom, 4)
          transcript(compact: true)
        }
      } else {
        HStack(spacing: 0) {
          monitor(compact: false, width: max(1, geo.size.width * 0.51 - 72))
            .frame(width: geo.size.width * 0.51)
          Divider()
          transcript(compact: false)
        }
      }
    }.foregroundStyle(ink).background(paper)
  }

  private func monitor(compact: Bool, width: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: compact ? 10 : 21) {
      if !compact {
        HStack(spacing: 9) {
          Image(systemName: "film").foregroundStyle(teal)
          Text(studio.clip.title).font(.system(size: 16, weight: .semibold))
          Spacer()
          Text("Shot \(studio.selected + 1) of \(studio.clips.count)")
            .font(.system(size: 13)).foregroundStyle(muted)
        }
      }
      Shot(studio.clip.art)
        .frame(width: width, height: width * (compact ? 0.47 : 0.58))
        .clipShape(.rect(cornerRadius: 12))
      GeometryReader { geo in
        ZStack(alignment: .leading) {
          let unit = geo.size.width / max(0.01, studio.duration)
          Waveform(seed: 8, ink: muted.opacity(0.44))
          Waveform(seed: 8, ink: teal)
            .mask(alignment: .leading) {
              Rectangle().frame(width: studio.clip.duration * unit)
                .offset(x: studio.start(studio.selected) * unit)
            }
          AltPlayhead(studio: studio, ink: teal)
        }
      }.frame(height: compact ? 31 : 58)
      HStack {
        Text(altTime(studio.frameTime)).foregroundStyle(teal)
        Spacer()
        AltTransport(studio: studio, accent: teal, onAccent: .white)
        Spacer()
        Text(altTime(studio.duration)).foregroundStyle(muted)
      }.font(.system(size: 14, weight: .medium, design: .monospaced))
    }
    .frame(width: width).frame(maxHeight: compact ? nil : .infinity)
  }

  private func transcript(compact: Bool) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("Transcript").font(.system(size: compact ? 20 : 27, weight: .semibold))
        Spacer()
        AltAction(
          follow ? "Following" : "Follow", "text.line.first.and.arrowtriangle.forward",
          ink: follow ? teal : muted, fill: follow ? wash : paper
        ) {
          follow.toggle()
        }.accessibilityLabel("Follow playhead").accessibilityValue(follow ? "On" : "Off")
      }
      .padding(.horizontal, compact ? 16 : 32).padding(.vertical, compact ? 5 : 20)
      ScrollViewReader { proxy in
        ScrollView {
          VStack(alignment: .leading, spacing: compact ? 3 : 8) {
            ForEach(Array(studio.clips.enumerated()), id: \.element.id) { index, clip in
              phrase(clip, at: index, compact: compact).id(clip.id)
            }
          }.padding(.horizontal, compact ? 10 : 19).padding(.bottom, 13)
        }
        .onAppear { proxy.scrollTo(studio.clip.id, anchor: .center) }
        .onChange(of: follow) { if follow { proxy.scrollTo(studio.clip.id, anchor: .center) } }
        .onChange(of: studio.selected) {
          guard follow else { return }
          withAnimation(reduced ? nil : .smooth(duration: 0.2)) {
            proxy.scrollTo(studio.clip.id, anchor: .center)
          }
        }
      }
      Divider()
      HStack(spacing: 12) {
        Text(
          altTime(studio.start(studio.selected)) + " – "
            + altTime(studio.start(studio.selected) + studio.clip.duration)
        )
        .font(.system(size: 13, weight: .medium, design: .monospaced)).foregroundStyle(teal)
        Spacer()
        AltAction("Cut phrase", "scissors", ink: .white, fill: teal, action: studio.remove)
          .disabled(studio.clips.count < 2)
      }
      .padding(.horizontal, compact ? 16 : 32).padding(.vertical, compact ? 6 : 15)
    }.background(.white)
  }

  private func phrase(_ clip: Clip, at index: Int, compact: Bool) -> some View {
    let allWords = lines[clip.art % lines.count].split(separator: " ").map(String.init)
    let visibleWords = allWords.indices.filter { i in
      let center = (Double(i) + 0.5) * 5 / Double(allWords.count)
      return center >= clip.sourceStart && center < clip.sourceStart + clip.duration
    }
    let words = visibleWords.isEmpty ? ["…"] : visibleWords.map { allWords[$0] }
    let step = clip.duration / Double(words.count)
    let start = studio.start(index)
    let active = studio.selected == index
    let word = min(words.count - 1, Int((studio.time - start) / max(step, 0.001)))
    return HStack(alignment: .top, spacing: compact ? 11 : 23) {
      Button {
        studio.select(index)
      } label: {
        Text(altTime(start)).font(.system(size: 12, weight: .medium, design: .monospaced))
          .foregroundStyle(active ? teal : muted).frame(height: compact ? 24 : 29)
      }.buttonStyle(AltPress()).accessibilityLabel("Select phrase at \(altTime(start))")
      WordFlow {
        ForEach(words.indices, id: \.self) { i in
          let current = active && i == word
          Button {
            studio.seek(start + (Double(i) + 0.5) * step)
          } label: {
            Text(words[i]).font(
              .system(size: compact ? 16 : 19, weight: active ? .medium : .regular)
            )
            .foregroundStyle(current ? .white : active ? teal : ink)
            .padding(.horizontal, compact ? 2 : 2.5).frame(height: compact ? 24 : 29)
            .background(current ? teal : .clear, in: .rect(cornerRadius: 5))
          }.buttonStyle(AltPress()).accessibilityHint("Seek to this word")
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, compact ? 10 : 15).padding(.vertical, compact ? 9 : 14)
    .background(active ? wash : .clear, in: .rect(cornerRadius: 11))
    .accessibilityAddTraits(active ? .isSelected : [])
  }
}

// The first lane reflects actual clip gains. The two supporting stems are
// independent visual mix controls in this design study.
struct MixerEditor: View {
  @ObservedObject var studio: Studio
  @State private var stems = [0.0, 0.48, 0.72]
  @State private var solo: Int?
  @State private var selectedLane = 0
  @State private var previous = [1.0, 0.48, 0.72]
  @State private var previewGain: Double?
  @State private var dragLane: Int?
  private let canvas = Color(hex: 0x111214)
  private let pane = Color(hex: 0x1c1e21)
  private let muted = Color(hex: 0xb0b4ba)
  private let tracks = ["Dialogue", "Ambience", "Foley"]
  private let symbols = ["mic.fill", "wind", "waveform"]
  private let inks = [Color(hex: 0x79eec8), Color(hex: 0xb7a0ff), Color(hex: 0xffad77)]

  private func gain(_ lane: Int) -> Double {
    if lane == selectedLane, let previewGain { return previewGain }
    return lane == 0 ? studio.clip.gain : stems[lane]
  }

  private func adjust(_ lane: Int, value: Double) {
    if value > 0 { previous[lane] = value }
    if lane == 0 { studio.volume(value) } else { stems[lane] = value }
  }

  private func decibels(_ lane: Int) -> String {
    let value = gain(lane)
    return value == 0 ? "−∞ dB" : String(format: "%+.1f dB", 20 * log10(value))
  }

  var body: some View {
    GeometryReader { geo in
      let compact = geo.size.width < 730
      let pad: CGFloat = compact ? 14 : 32
      let height = geo.size.height
      let rowHeight = min(131, max(compact ? 72 : 82, (height - (compact ? 320 : 350)) / 3))
      ScrollView {
        VStack(spacing: compact ? 15 : 20) {
          transport(compact: compact)
          stack(compact: compact, rowHeight: rowHeight)
          inspector(compact: compact)
        }
        .padding(.horizontal, pad).padding(.top, compact ? 5 : 18).padding(.bottom, 12)
      }
    }
    .foregroundStyle(Color(hex: 0xf2f2f3)).background(canvas)
    .onChange(of: studio.selected) { previewGain = nil }
  }

  private func transport(compact: Bool) -> some View {
    HStack(spacing: compact ? 16 : 25) {
      Shot(studio.clip.art)
        .frame(width: compact ? 126 : 224, height: compact ? 91 : 128)
        .clipShape(.rect(cornerRadius: 10))
      VStack(alignment: .leading, spacing: compact ? 5 : 12) {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
          let frames = studio.playheadFrame % 30
          Text(altTime(studio.frameTime) + String(format: ":%02d", frames))
            .font(.system(size: compact ? 25 : 36, weight: .medium, design: .monospaced))
          if !compact {
            Text("/ " + altTime(studio.duration))
              .font(.system(size: 15, design: .monospaced)).foregroundStyle(muted)
          }
        }
        HStack(spacing: 6) {
          AltTransport(studio: studio, accent: .white, onAccent: canvas)
          if !compact {
            Divider().frame(height: 22)
            Text(studio.clip.title).font(.system(size: 14, weight: .medium)).foregroundStyle(muted)
          }
        }
      }
      Spacer(minLength: 0)
      if !compact { recommendation }
    }
  }

  private var recommendation: some View {
    let boosted = studio.clip.gain > 1.2
    return HStack(spacing: 13) {
      VStack(alignment: .leading, spacing: 7) {
        Label("Joon", systemImage: "sparkles")
          .font(.system(size: 13, weight: .semibold)).foregroundStyle(inks[0])
        Text(
          boosted
            ? "Voice lifted in " + studio.clip.title : "Lift the voice in " + studio.clip.title
        )
        .font(.system(size: 14, weight: .medium)).lineLimit(2)
      }
      Spacer(minLength: 0)
      AltAction(
        boosted ? "Reset" : "+3 dB", boosted ? "arrow.counterclockwise" : "waveform", ink: canvas,
        fill: inks[0]
      ) {
        selectedLane = 0
        adjust(0, value: boosted ? 1 : pow(10, 3.0 / 20))
      }
    }.padding(.horizontal, 17).padding(.vertical, 13)
      .frame(maxWidth: 365).background(inks[0].opacity(0.09), in: .rect(cornerRadius: 15))
  }

  private func stack(compact: Bool, rowHeight: CGFloat) -> some View {
    let controlWidth: CGFloat = compact ? 108 : 195
    return HStack(alignment: .top, spacing: compact ? 8 : 13) {
      VStack(spacing: 8) {
        AltLabel("Tracks").foregroundStyle(muted).frame(
          maxWidth: .infinity, minHeight: 29, alignment: .leading)
        ForEach(tracks.indices, id: \.self) { lane in
          controls(lane, compact: compact).frame(height: rowHeight)
        }
      }.frame(width: controlWidth)
      VStack(spacing: 8) {
        GeometryReader { geo in
          ForEach(0..<(compact ? 3 : 6), id: \.self) { tick in
            let f = Double(tick) / (compact ? 3.0 : 6.0)
            Text(altTime(f * studio.duration)).font(.system(size: 11, design: .monospaced))
              .foregroundStyle(muted).offset(x: f * geo.size.width, y: 6)
          }
        }.frame(height: 29)
        ForEach(tracks.indices, id: \.self) { lane in
          waveRow(lane, compact: compact).frame(height: rowHeight)
        }
      }.overlay {
        AltPlayhead(
          studio: studio, ink: .white,
          selectLane: { y in
            selectedLane = min(2, max(0, Int(y / (rowHeight + 8))))
          }
        ).padding(.top, 33)
      }
    }
  }

  private func controls(_ lane: Int, compact: Bool) -> some View {
    let tint = inks[lane]
    return VStack(alignment: .leading, spacing: compact ? 0 : 7) {
      Button {
        selectedLane = lane
      } label: {
        HStack(spacing: compact ? 5 : 10) {
          Image(systemName: symbols[lane]).foregroundStyle(tint)
          Text(tracks[lane]).font(.system(size: compact ? 13 : 15, weight: .medium))
            .lineLimit(1).minimumScaleFactor(0.82)
          Spacer(minLength: 0)
        }
        .frame(height: 29).contentShape(.rect)
      }.buttonStyle(AltPress()).accessibilityAddTraits(selectedLane == lane ? .isSelected : [])
      HStack(spacing: 0) {
        switchButton("M", active: gain(lane) == 0, tint: tint, hint: "Mute " + tracks[lane]) {
          if lane == 0 {
            studio.toggleMute()
          } else {
            adjust(lane, value: gain(lane) == 0 ? previous[lane] : 0)
          }
        }
        switchButton("S", active: solo == lane, tint: tint, hint: "Solo " + tracks[lane]) {
          solo = solo == lane ? nil : lane
        }
        if !compact {
          Spacer(minLength: 0)
          Text(decibels(lane)).font(.system(size: 12, weight: .medium, design: .monospaced))
            .foregroundStyle(muted)
        }
      }
    }
    .padding(.horizontal, compact ? 7 : 12)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .background(selectedLane == lane ? tint.opacity(0.11) : pane, in: .rect(cornerRadius: 10))
  }

  private func switchButton(
    _ title: String, active: Bool, tint: Color, hint: String, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(
        active ? canvas : muted
      )
      .frame(width: 29, height: 24)
      .background(active ? tint : .white.opacity(0.08), in: .rect(cornerRadius: 5))
      .frame(width: 34, height: 35).contentShape(.rect)
    }.buttonStyle(AltPress()).accessibilityLabel(hint).accessibilityValue(active ? "On" : "Off")
  }

  private func waveRow(_ lane: Int, compact: Bool) -> some View {
    GeometryReader { geo in
      let tint = inks[lane]
      HStack(spacing: 0) {
        ForEach(studio.clips) { clip in
          let width = geo.size.width * clip.duration / max(0.01, studio.duration)
          let active = clip.id == studio.clip.id && lane == selectedLane
          let level = lane == 0 && clip.id != studio.clip.id ? clip.gain : gain(lane)
          let audible = level > 0 && (solo == nil || solo == lane)
          VStack(alignment: .leading, spacing: 3) {
            if !compact && width > 75 && lane == 0 {
              Text(clip.title).font(.system(size: 11, weight: .medium))
                .lineLimit(1).foregroundStyle(tint).padding(.leading, 7)
            }
            Waveform(seed: 19 * lane + clip.art + 10, ink: tint)
              .scaleEffect(x: 1, y: max(0.04, min(1.0, level * 0.7 + 0.23)))
          }
          .padding(.vertical, 9)
          .frame(width: max(0, width - 2), height: geo.size.height).clipped()
          .background(tint.opacity(active ? 0.25 : 0.09), in: .rect(cornerRadius: 7))
          .overlay(RoundedRectangle(cornerRadius: 7).stroke(active ? tint : .clear, lineWidth: 1.4))
          .opacity(audible ? 1 : 0.22)
          .frame(width: width).clipped()
        }
      }
    }
  }

  private func inspector(compact: Bool) -> some View {
    VStack(spacing: 12) {
      HStack(spacing: compact ? 9 : 18) {
        Image(systemName: "speaker.wave.2").foregroundStyle(inks[selectedLane])
        Text(tracks[selectedLane]).font(.system(size: compact ? 13 : 15, weight: .medium))
        Slider(
          value: Binding(
            get: { gain(selectedLane) },
            set: { value in
              if dragLane != nil {
                previewGain = value
              } else {
                studio.playing = false
                adjust(selectedLane, value: value)
              }
            }), in: 0...2
        ) {
          editing in
          if editing {
            studio.playing = false
            dragLane = selectedLane
          } else {
            if dragLane == selectedLane, let value = previewGain {
              adjust(selectedLane, value: value)
            }
            previewGain = nil
            dragLane = nil
          }
        }.tint(inks[selectedLane]).accessibilityLabel("Gain for " + tracks[selectedLane])
        Text(decibels(selectedLane)).font(.system(size: 13, weight: .medium, design: .monospaced))
          .frame(width: 75, alignment: .trailing)
      }.padding(.horizontal, compact ? 0 : 12).frame(height: 50)
      if compact { recommendation }
    }
  }
}

struct StoryEditor: View {
  @ObservedObject var studio: Studio
  @Environment(\.accessibilityReduceMotion) private var reduced
  private let canvas = Color(hex: 0xf6f6f4)
  private let ink = Color(hex: 0x25251f)
  private let muted = Color(hex: 0x696a61)
  private let accent = Color(hex: 0xb5421b)

  var body: some View {
    GeometryReader { geo in
      let compact = geo.size.width < 700
      let columns = compact ? 2 : 3
      let gap: CGFloat = compact ? 13 : 23
      let pad: CGFloat = compact ? 16 : 35
      let width = max(1, (geo.size.width - 2 * pad - CGFloat(columns - 1) * gap) / CGFloat(columns))
      let idealHeight = (geo.size.height - (compact ? 369 : 343)) / CGFloat(compact ? 3 : 2)
      let height = max(compact ? 94 : 133, min(width * (compact ? 0.76 : 0.62), idealHeight))
      VStack(spacing: compact ? 9 : 14) {
        header(compact: compact)
        ScrollViewReader { proxy in
          ScrollView {
            LazyVGrid(
              columns: Array(repeating: GridItem(.flexible(), spacing: gap), count: columns),
              spacing: compact ? 13 : 20
            ) {
              ForEach(Array(studio.clips.enumerated()), id: \.element.id) { index, clip in
                card(clip, index: index, compact: compact, width: width, height: height)
                  .id(clip.id)
              }
            }.padding(.horizontal, pad).padding(.vertical, 7)
              .animation(reduced ? nil : .snappy(duration: 0.3), value: studio.clips.map(\.id))
          }
          .onChange(of: studio.selected) {
            withAnimation(reduced ? nil : .smooth(duration: 0.24)) {
              proxy.scrollTo(studio.clip.id)
            }
          }
        }
        suggestion(compact: compact).padding(.horizontal, pad)
      }
      .padding(.top, compact ? 0 : 9).padding(.bottom, compact ? 10 : 22)
    }.foregroundStyle(ink).background(canvas)
  }

  private func header(compact: Bool) -> some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Storyboard").font(.system(size: compact ? 22 : 29, weight: .semibold))
        Text("\(studio.clips.count) scenes  ·  " + altTime(studio.duration))
          .font(.system(size: 13, weight: .medium)).foregroundStyle(muted)
      }
      Spacer(minLength: 0)
      AltTransport(studio: studio, accent: ink, onAccent: .white)
    }.padding(.horizontal, compact ? 17 : 35).frame(height: compact ? 64 : 69)
  }

  private func card(_ clip: Clip, index: Int, compact: Bool, width: CGFloat, height: CGFloat)
    -> some View
  {
    let selected = index == studio.selected
    return VStack(spacing: 0) {
      Button {
        studio.select(index)
      } label: {
        Shot(clip.art)
          .frame(width: width, height: height)
          .overlay(alignment: .topLeading) {
            Text(String(format: "%02d", index + 1))
              .font(.system(size: 12, weight: .semibold, design: .monospaced))
              .padding(.horizontal, 8).frame(height: 25)
              .foregroundStyle(.white)
              .background(selected ? accent : .black.opacity(0.54), in: .rect(cornerRadius: 7))
              .padding(compact ? 8 : 12)
          }
          .overlay(alignment: .bottomTrailing) {
            Text(String(format: "%.1f s", clip.duration))
              .font(.system(size: 11, weight: .medium, design: .monospaced))
              .foregroundStyle(.white).padding(.horizontal, 7).padding(.vertical, 4)
              .background(.black.opacity(0.56), in: .rect(cornerRadius: 5))
              .padding(compact ? 8 : 12)
          }
          .clipShape(.rect(cornerRadius: 12))
          .overlay(
            RoundedRectangle(cornerRadius: 15).inset(by: -3)
              .stroke(selected ? accent : .clear, lineWidth: 2.5))
      }
      .buttonStyle(AltPress()).accessibilityLabel("Scene \(index + 1), \(clip.title)")
      .accessibilityAddTraits(selected ? .isSelected : [])
      HStack(spacing: 3) {
        Text(clip.title).font(.system(size: compact ? 14 : 17, weight: .semibold))
          .lineLimit(1).minimumScaleFactor(0.8)
          .foregroundStyle(selected ? accent : ink)
        Spacer(minLength: 0)
        if selected && !compact {
          moveButtons
        } else if selected {
          Image(systemName: "checkmark.circle.fill").foregroundStyle(accent)
        }
      }.frame(height: compact ? 37 : 50)
    }.frame(width: width)
  }

  private var moveButtons: some View {
    HStack(spacing: 0) {
      AltIcon("Move earlier", "arrow.left") { studio.move(-1) }.disabled(studio.selected == 0)
      AltIcon("Move later", "arrow.right") { studio.move(1) }.disabled(
        studio.selected + 1 >= studio.clips.count)
    }.foregroundStyle(accent)
  }

  private func suggestion(compact: Bool) -> some View {
    let title = studio.clip.title
    let earlier = studio.selected > 0
    let caption: String
    if studio.selected == 1 && studio.clip.art == 1 && studio.clips.first?.art == 0 {
      caption =
        compact ? "Open on the red roof." : "Open on the red roof, then reveal the crossing."
    } else if earlier {
      caption = "Move “\(title)” one scene earlier."
    } else {
      caption = "Give “\(title)” a shorter opening."
    }
    return VStack(spacing: 3) {
      if compact {
        HStack {
          Text(title).font(.system(size: 16, weight: .medium))
          Spacer()
          moveButtons
        }
      }
      HStack(spacing: compact ? 10 : 17) {
        Image(systemName: "sparkles").font(.system(size: 19, weight: .medium)).foregroundStyle(
          accent)
        VStack(alignment: .leading, spacing: 4) {
          Text("Joon").font(.system(size: 13, weight: .semibold)).foregroundStyle(accent)
          Text(caption).font(.system(size: compact ? 14 : 16, weight: .medium))
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 0)
        AltAction(
          earlier ? "Move" : "Trim 1s", earlier ? "arrow.left" : "scissors", ink: .white,
          fill: accent
        ) {
          if earlier { studio.move(-1) } else { studio.trim(1) }
        }.disabled(!earlier && studio.clip.duration <= 1)
      }
      .padding(.horizontal, compact ? 13 : 22).padding(.vertical, compact ? 9 : 14)
      .background(Color(hex: 0xf5e6dc), in: .rect(cornerRadius: 16))
    }
  }
}

private enum Grade: String, CaseIterable, Identifiable {
  case neutral = "Original"
  case amber = "Saffron"
  case blue = "Fjord"
  case cool = "Bleach"
  case warm = "Copper"
  case mono = "Silver"
  var id: Self { self }
  var tint: Color {
    switch self {
    case .neutral: .clear
    case .amber: Color(hex: 0xffbf60)
    case .blue: Color(hex: 0x36b4dd)
    case .cool: Color(hex: 0xced6dd)
    case .warm: Color(hex: 0xfc6832)
    case .mono: .clear
    }
  }
  var saturation: Double {
    switch self {
    case .neutral: 1
    case .amber: 1.25
    case .blue: 1.24
    case .cool: 0.45
    case .warm: 1.18
    case .mono: 0
    }
  }

  func image(_ art: Int) -> some View {
    Canvas(opaque: true) { context, size in
      let still = context.resolve(Shot.images[art])
      let scale = max(
        size.width / max(1, still.size.width), size.height / max(1, still.size.height))
      let w = still.size.width * scale
      let h = still.size.height * scale
      context.addFilter(.saturation(saturation))
      context.addFilter(.contrast(self == .neutral ? 1 : self == .cool ? 1.46 : 1.16))
      context.draw(
        still, in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h))
    }
    .overlay { Rectangle().fill(tint).opacity(self == .cool ? 0.24 : 0.63).blendMode(.softLight) }
    .overlay { Rectangle().fill(tint).opacity(self == .mono ? 0 : 0.13).blendMode(.color) }
    .compositingGroup()
  }
}

struct CompareEditor: View {
  @ObservedObject var studio: Studio
  @State private var candidate = Grade.blue
  @State private var wipe = 0.47
  @State private var applied: [Int: Grade] = [:]
  @State private var amount = 1.0
  @State private var appliedAmounts: [Int: Double] = [:]
  @State private var fullPreview = false
  @Environment(\.accessibilityReduceMotion) private var reduced
  private let ink = Color(hex: 0x111214)
  private let accent = Color(hex: 0xf8d685)
  private let muted = Color(hex: 0xb7b7bc)
  private var appliedGrade: Grade { applied[studio.clip.id] ?? .neutral }
  private var appliedAmount: Double { appliedAmounts[studio.clip.id] ?? 1 }
  private var isCurrent: Bool { candidate == appliedGrade && amount == appliedAmount }
  private var original: Grade { isCurrent ? .neutral : appliedGrade }

  var body: some View {
    GeometryReader { geo in
      let compact = geo.size.width < 720
      let pad: CGFloat = compact ? 14 : 30
      let width = max(1, geo.size.width - pad * 2)
      let height =
        compact
        ? min(width * 1.05, max(220, geo.size.height - 360)) : max(250, geo.size.height - 244)
      ScrollView {
        VStack(spacing: compact ? 13 : 16) {
          monitor(width: width, height: height, compact: compact)
          HStack(spacing: 10) {
            Text(altTime(studio.frameTime)).font(
              .system(size: 13, weight: .medium, design: .monospaced))
            SeekLine(studio: studio, color: accent)
            Text(altTime(studio.duration)).font(.system(size: 13, design: .monospaced))
              .foregroundStyle(muted)
          }
          HStack(spacing: compact ? 5 : 16) {
            AltTransport(studio: studio, accent: .white, onAccent: ink)
            if !compact {
              Text(studio.clip.title).font(.system(size: 15, weight: .medium))
            }
            Spacer(minLength: 0)
            if !compact {
              strength.frame(maxWidth: 306)
              Spacer(minLength: 0)
            }
            AltIcon(
              fullPreview ? "Compare grades" : "Show full preview",
              fullPreview ? "rectangle.split.2x1" : "rectangle.inset.filled"
            ) {
              fullPreview.toggle()
            }
            AltAction(
              isCurrent ? "Reset" : "Apply look",
              isCurrent ? "arrow.counterclockwise" : "checkmark", ink: ink, fill: accent
            ) {
              if isCurrent {
                applied[studio.clip.id] = nil
                appliedAmounts[studio.clip.id] = nil
                fullPreview = false
              } else {
                applied[studio.clip.id] = candidate
                appliedAmounts[studio.clip.id] = amount
                fullPreview = true
              }
            }
          }
          options(compact: compact, width: width)
          if compact { strength.padding(.top, 8) }
        }.padding(.horizontal, pad).padding(.top, 5).padding(.bottom, 16)
      }
    }
    .foregroundStyle(.white).background(ink)
    .animation(reduced ? nil : .smooth(duration: 0.22), value: candidate)
    .animation(reduced ? nil : .smooth(duration: 0.25), value: fullPreview)
    .onChange(of: studio.clip.id) { fullPreview = false }
  }

  private var strength: some View {
    HStack(spacing: 14) {
      Text("Strength").font(.system(size: 14, weight: .medium)).foregroundStyle(muted)
      Slider(value: $amount, in: 0...1).tint(accent).accessibilityLabel("Look strength")
      Text(amount.formatted(.percent.precision(.fractionLength(0)))).font(
        .system(size: 13, design: .monospaced)
      )
      .frame(width: 44, alignment: .trailing)
    }
  }

  private func graded(_ look: Grade, strength: Double) -> some View {
    ZStack {
      Shot(studio.clip.art)
      look.image(studio.clip.art).opacity(strength)
    }
  }

  private func monitor(width: CGFloat, height: CGFloat, compact: Bool) -> some View {
    let x = width * wipe
    let edge: CGFloat = compact ? 12 : 22
    return ZStack(alignment: .leading) {
      graded(candidate, strength: amount)
      if !fullPreview {
        graded(original, strength: appliedAmount)
          .mask(alignment: .leading) { Rectangle().frame(width: x) }
        Rectangle().fill(.white).frame(width: 2).offset(x: x - 1)
        Image(systemName: "arrow.left.and.right")
          .font(.system(size: 16, weight: .semibold)).foregroundStyle(ink)
          .frame(width: 43, height: 43).background(.white, in: .circle)
          .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
          .offset(x: x - 21.5)
      }
    }
    .overlay(alignment: .top) {
      HStack {
        if !fullPreview && x >= 115 { gradeTag("A", original) }
        Spacer()
        if fullPreview || width - x >= 120 { gradeTag("B", candidate) }
      }.padding(edge)
    }
    .frame(width: width, height: height)
    .clipShape(.rect(cornerRadius: 13)).contentShape(.rect)
    .gesture(
      DragGesture(minimumDistance: 1).onChanged { value in
        fullPreview = false
        wipe = max(0.04, min(0.96, value.location.x / max(1, width)))
      }
    )
    .accessibilityElement()
    .accessibilityLabel("Compare \(original.rawValue) to \(candidate.rawValue)")
    .accessibilityValue(fullPreview ? "Full preview" : "\(Int(wipe * 100)) percent original")
    .accessibilityAdjustableAction { direction in
      fullPreview = false
      wipe = max(0.04, min(0.96, wipe + (direction == .increment ? 0.05 : -0.05)))
    }
  }

  private func gradeTag(_ key: String, _ look: Grade) -> some View {
    HStack(spacing: 9) {
      Text(key).font(.system(size: 11, weight: .bold)).foregroundStyle(ink)
        .frame(width: 21, height: 20)
        .background(key == "A" ? .white : accent, in: .rect(cornerRadius: 5))
      Text(look.rawValue).font(.system(size: 13, weight: .medium))
    }.padding(.leading, 6).padding(.trailing, 13).frame(height: 32)
      .background(.black.opacity(0.65), in: .rect(cornerRadius: 10))
  }

  private func options(compact: Bool, width: CGFloat) -> some View {
    let looks = Array(Grade.allCases.dropFirst())
    let gap: CGFloat = compact ? 10 : 15
    let size = max(
      1,
      min(
        164, (width - (compact ? 0 : 145) - CGFloat(looks.count - 1) * gap) / CGFloat(looks.count)))
    return VStack(alignment: .leading, spacing: 10) {
      if compact { agentLabel }
      HStack(spacing: gap) {
        if !compact { agentLabel }
        ForEach(looks) { look in
          Button {
            candidate = look
            fullPreview = isCurrent
          } label: {
            VStack(spacing: 8) {
              look.image(studio.clip.art)
                .frame(width: size, height: compact ? 59 : 65)
                .clipShape(.rect(cornerRadius: 8))
                .overlay(
                  RoundedRectangle(cornerRadius: 11).inset(by: -3)
                    .stroke(look == candidate ? accent : .clear, lineWidth: 2))
              Text(look.rawValue).font(.system(size: compact ? 12 : 13, weight: .medium))
                .foregroundStyle(look == candidate ? accent : muted)
            }
          }.buttonStyle(AltPress()).accessibilityAddTraits(look == candidate ? .isSelected : [])
        }
      }
    }.padding(.top, 4).frame(maxWidth: .infinity)
  }

  private var agentLabel: some View {
    Label("Joon looks", systemImage: "sparkles")
      .font(.system(size: 14, weight: .medium))
      .foregroundStyle(accent).frame(width: 115, height: 40, alignment: .leading)
  }
}
