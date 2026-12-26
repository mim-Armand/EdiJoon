import SwiftUI

struct PrecisionControls: View {
  let studio: Studio
  let skim: Skimmer
  let edit: PrecisionEdit
  let proposed: Int
  let compact: Bool
  let short: Bool
  @Binding var radius: Double
  let choose: (PrecisionTool) -> Void
  let commit: (Int?) -> Void
  let loop: () -> Void
  let closeGap: (Int, Int) -> Void
  let done: () -> Void

  private var accent: Color { TimelineDesign.tandem.focus }
  private var value: String {
    edit.tool.audio ? "\(proposed)f" : stamp(Double(proposed) / studio.rate.fps, rate: studio.rate)
  }

  var body: some View {
    if edit.valid(in: studio) {
      if compact && !short {
        VStack(spacing: 2) {
          HStack(spacing: 3) {
            menu
            Spacer(minLength: 0)
            snap
            loopKey
            finish
          }
          HStack(spacing: 3) {
            summary
            Spacer(minLength: 0)
            adjust
          }
        }
      } else {
        HStack(spacing: compact ? 0 : 6) {
          menu
          if !compact {
            summary
            Spacer(minLength: 2)
          }
          adjust
          Spacer(minLength: 0)
          if !compact { snap }
          loopKey
          finish
        }
      }
    }
  }

  private var summary: some View {
    let clip = studio.clips[edit.index]
    let hint: String = {
      if edit.limits.lowerBound == edit.limits.upperBound {
        return edit.tool.cross || edit.tool.roll
          ? "Trim clips for spare frames" : "No room to extend"
      }
      if edit.tool.audio {
        return "Up to \(edit.limits.upperBound)f"
      }
      return "−\(proposed - edit.limits.lowerBound)f  /  +\(edit.limits.upperBound - proposed)f"
    }()
    return VStack(alignment: .leading, spacing: 2) {
      Text((edit.tool.audio ? "A\(clip.layer + 1)" : clip.track) + "  " + clip.title)
        .font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
      Text(hint).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
        .lineLimit(1).minimumScaleFactor(0.78)
    }.padding(.leading, compact ? 0 : 8)
      .accessibilityHint(
        edit.tool.audio ? "Available fade length" : "Available frames before and after")
  }

  private var menu: some View {
    let clip = studio.clips[edit.index]
    return Menu {
      Section("Clip edges") {
        choices([.start, .end, .rollIn, .rollOut])
        if let gap = studio.gap(on: clip.layer, at: clip.position - 1) {
          Button("Close gap before · \(gap.count)f") { closeGap(clip.layer, gap.lowerBound) }
        }
        if let gap = studio.gap(on: clip.layer, at: clip.end) {
          Button("Close gap after · \(gap.count)f") { closeGap(clip.layer, gap.lowerBound) }
        }
      }
      if clip.hasAudio && !clip.audioFrames.isEmpty {
        Section("Sound") {
          choices([.fadeIn, .fadeOut, .crossIn, .crossOut])
          if edit.tool.audio {
            Button("Remove fade") { commit(0) }.disabled(edit.value == 0)
            ForEach([0.1, 0.25, 0.5, 1.0], id: \.self) { seconds in
              let frames = max(1, Int((studio.rate.fps * seconds).rounded()))
              Button("Set \(seconds.formatted())s · \(frames)f") { commit(frames) }
                .disabled(frames > edit.limits.upperBound)
            }
          }
        }
      }
      Picker("Loop on each side", selection: $radius) {
        ForEach([0.5, 1, 2, 3, 5] as [Double], id: \.self) { seconds in
          Text("\(seconds.formatted()) seconds").tag(seconds)
        }
      }
      if short && compact {
        Toggle("Snapping", isOn: Binding(get: { skim.snapping }, set: { skim.snapping = $0 }))
      }
    } label: {
      HStack(spacing: 6) {
        if !compact { Image(systemName: edit.tool.audio ? "waveform" : "timeline.selection") }
        Text(edit.tool.title).lineLimit(1)
        Image(systemName: "chevron.down").font(.caption2)
      }.font(.system(size: 13, weight: .semibold)).foregroundStyle(accent)
        .padding(.horizontal, 10).frame(height: 38)
        .background(accent.opacity(0.12), in: .rect(cornerRadius: 9))
    }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
      .accessibilityLabel("Trim and audio tools, \(edit.tool.rawValue)")
  }

  @ViewBuilder private func choices(_ options: [PrecisionTool]) -> some View {
    ForEach(options, id: \.rawValue) { tool in
      Button {
        choose(tool)
      } label: {
        if edit.tool == tool {
          Label(tool.rawValue, systemImage: "checkmark")
        } else {
          Text(tool.rawValue)
        }
      }.disabled(PrecisionEdit(tool, index: edit.index, in: studio) == nil)
    }
  }

  private var adjust: some View {
    HStack(spacing: 0) {
      IconKey("minus", "Decrease by one frame", hit: compact && short ? 28 : 40) {
        commit(edit.value - 1)
      }
      .disabled(edit.value <= edit.limits.lowerBound)
      #if os(iOS)
        .keyboardShortcut(.leftArrow, modifiers: [])
      #endif
      Text(value).font(.system(size: 13, weight: .semibold, design: .monospaced))
        .lineLimit(1).minimumScaleFactor(0.7).frame(width: short && compact ? 62 : 86)
        .foregroundStyle(proposed == edit.value ? Color.white : accent)
      IconKey("plus", "Increase by one frame", hit: compact && short ? 28 : 40) {
        commit(edit.value + 1)
      }
      .disabled(edit.value >= edit.limits.upperBound)
      #if os(iOS)
        .keyboardShortcut(.rightArrow, modifiers: [])
      #endif
    }.background(.white.opacity(0.07), in: .rect(cornerRadius: 10))
  }

  private var snap: some View {
    SnapKey(skim: skim)
  }
  private var loopKey: some View {
    Button(action: loop) {
      HStack(spacing: 6) {
        Image(systemName: studio.playing ? "pause.fill" : "repeat")
        if !compact {
          Text(studio.playing ? "Pause" : "Loop \(radius.formatted())s")
        }
      }.frame(minWidth: 38, minHeight: 40)
        .font(.system(size: 14, weight: .medium)).contentShape(.rect)
    }.buttonStyle(.plain).foregroundStyle(studio.playing ? accent : Color.white)
      .accessibilityLabel(studio.playing ? "Pause loop" : "Loop around the cut")
      .help("Loop \(radius.formatted())s on each side of the edit (Space)")
      .keyboardShortcut(.space, modifiers: [])
  }
  private var finish: some View {
    Button(action: done) {
      HStack(spacing: 5) {
        Image(systemName: "checkmark")
        if !compact || !short { Text("Done") }
      }.font(.system(size: 13, weight: .bold)).padding(.horizontal, 10).frame(height: 36)
        .background(accent, in: .capsule).foregroundStyle(Color.night)
    }.buttonStyle(.plain).accessibilityLabel("Finish trimming")
      .keyboardShortcut(.cancelAction)
  }
}

struct SnapKey: View {
  @ObservedObject var skim: Skimmer
  var body: some View {
    IconKey("arrow.right.and.line.vertical.and.arrow.left", "Toggle snapping", hit: 36) {
      skim.snapping.toggle()
    }.foregroundStyle(skim.snapping ? TimelineDesign.tandem.focus : .white.opacity(0.65))
      .accessibilityValue(skim.snapping ? "On" : "Off")
      .keyboardShortcut("s", modifiers: [])
  }
}
