import SwiftUI

/// Keep the tool strip within the viewport while its tip follows the visible
/// portion of the selection. Clip widths can be much smaller than one button.
struct PaletteFrame {
  let center: CGPoint
  let width: CGFloat
  let tip: CGFloat
  let height: CGFloat = 52

  init?(box: CGRect, railWidth: CGFloat) {
    let left = max(0, box.minX)
    let right = min(railWidth, box.maxX)
    guard left < right else { return nil }
    width = min(railWidth < 600 ? 326 : 385, railWidth - 4)
    let midpoint = (left + right) / 2
    let x = min(railWidth - 2 - width / 2, max(2 + width / 2, midpoint))
    center = CGPoint(x: x, y: box.minY - 11 - height / 2)
    let reach = width / 2 - 15
    tip = min(reach, max(-reach, midpoint - x))
  }
}

struct SelectionPalette: View {
  @ObservedObject var selection: RangeSelection
  let layout: RailLayout
  let map: TimelineMap
  let studio: Studio
  let apply: (RangeEdit, ClipRange) -> Void
  let move: (ClipRange) -> Void
  let clear: () -> Void
  let ripple: (ClipRange, Bool) -> Void
  @Environment(\.accessibilityReduceMotion) private var reduced
  @State private var hover: String?
  private let gold = Color(hex: 0xffd765)
  private let base = Color(hex: 0x24272e)

  var body: some View {
    ZStack(alignment: .topLeading) {
      if !selection.active, let range = selection.value, range.valid(in: studio),
        let frame = PaletteFrame(box: layout.selectionBox(range, map: map), railWidth: layout.width)
      {
        HStack(spacing: 0) {
          item("Cut", "scissors") { apply(.cut, range) }
          item("Copy", "doc.on.doc") { apply(.copy, range) }
          item("Delete", "trash", color: Color(hex: 0xff958d)) { apply(.delete, range) }
          Menu {
            let lane = range.layer + 1
            Section("Remove \(range.frames.count) frames and close the gap") {
              Button("V\(lane) and A\(lane) only") { ripple(range, false) }
              Button("All tracks, including hidden tracks", role: .destructive) {
                ripple(range, true)
              }
            }
          } label: {
            label("Ripple", "arrow.left.to.line", color: gold)
          }
          .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
          .accessibilityLabel("Ripple delete")
          .disabled(!studio.independent)
          .help("Delete and close the gap")
          divider
          item("Move", "arrow.up.and.down.and.arrow.left.and.right") { move(range) }
          Menu {
            effects(range, clip: studio.clips[range.index])
          } label: {
            label("Effects", "wand.and.stars", color: gold)
          }
          .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
          .accessibilityLabel("Selection effects")
          .help(range.kind == .audio ? "Adjust the selected audio" : "Change the selected picture")
          divider
          item("Clear", "xmark") { clear() }
        }
        .padding(.horizontal, 4)
        .frame(width: frame.width, height: frame.height)
        .background(base, in: .rect(cornerRadius: 14))
        .overlay(
          RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.17), lineWidth: 1)
        )
        .overlay(alignment: .bottom) {
          Rectangle().fill(base).frame(width: 10, height: 10)
            .rotationEffect(.degrees(45)).offset(x: frame.tip, y: 4)
            .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.46), radius: 10, y: 4)
        .position(frame.center)
        .transition(
          reduced ? .identity : .opacity.combined(with: .scale(scale: 0.97, anchor: .bottom)))
      }
    }
    .frame(width: layout.width, height: layout.height, alignment: .topLeading)
    .animation(reduced ? nil : .easeOut(duration: 0.12), value: selection.active)
  }

  var divider: some View {
    Rectangle().fill(.white.opacity(0.14)).frame(width: 1, height: 24)
  }

  func label(_ title: String, _ symbol: String, color: Color) -> some View {
    VStack(spacing: 4) {
      Image(systemName: symbol).font(.system(size: 15, weight: .medium)).frame(height: 18)
      Text(title).font(.system(size: 10, weight: .medium)).lineLimit(1).minimumScaleFactor(0.75)
    }
    .foregroundStyle(color)
    .frame(maxWidth: .infinity).frame(height: 44)
    .background(.white.opacity(hover == title ? 0.11 : 0), in: .rect(cornerRadius: 10))
    .contentShape(.rect)
    .onHover { active in hover = active ? title : nil }
  }

  func item(
    _ title: String, _ symbol: String, color: Color = .white,
    perform: @escaping () -> Void
  ) -> some View {
    Button(action: perform) { label(title, symbol, color: color) }
      .buttonStyle(.plain)
      .accessibilityLabel(title + " selection")
      .help(title + " selection")
  }

  @ViewBuilder func effects(_ range: ClipRange, clip: Clip) -> some View {
    if range.kind == .video {
      Section("Picture · \(range.frames.count) frames") {
        ForEach(VideoLook.allCases, id: \.self) { look in
          Button {
            apply(.look(look), range)
          } label: {
            if clip.look == look {
              Label(look.title, systemImage: "checkmark")
            } else {
              Text(look.title)
            }
          }.disabled(clip.look == look)
        }
      }
    } else {
      Section("Audio · \(range.frames.count) frames") {
        ForEach([0, 25, 50, 100, 150, 200], id: \.self) { percent in
          let gain = Double(percent) / 100
          let title =
            percent == 0 ? "Mute" : (percent == 100 ? "Original volume" : "\(percent)% volume")
          Button {
            apply(.gain(gain), range)
          } label: {
            if clip.gain == gain { Label(title, systemImage: "checkmark") } else { Text(title) }
          }.disabled(clip.gain == gain)
        }
      }
    }
  }
}
