import SwiftUI

/// A tap sets the leading edge. A drag from the lifted interval preserves
/// the frame under the finger and keeps the original cut intact until drop.
struct RangePlacement {
  let fragment: RangeFragment
  let origin: ClipRange?
  let revision: UInt64

  struct Target: Equatable {
    let layer: Int
    let position: Int
    let valid: Bool
    var guide: Int?
  }

  @MainActor func target(
    _ point: CGPoint, from press: CGPoint?, map: TimelineMap, layout: RailLayout,
    in studio: Studio, skim: Skimmer? = nil
  ) -> Target? {
    guard revision == studio.revision, (0..<layout.width).contains(point.x),
      let row = layout.row(at: point.y), row.kind == fragment.kind
    else { return nil }
    let layer = row.layer ?? fragment.layer
    var offset = 0
    if let press, let origin, layout.selectionBox(origin, map: map).contains(press) {
      offset = max(0, map.frame(at: press.x) - origin.frames.lowerBound)
    }
    let desired = max(0, map.frame(at: point.x) - offset)
    if origin?.layer == layer && origin?.frames.lowerBound == desired {
      return Target(layer: layer, position: desired, valid: false)
    }
    let target = (skim ?? Skimmer()).snappedPlacement(
      at: desired, length: fragment.frames, layer: layer, map: map, studio: studio, lifting: origin)
    let unchanged = origin?.layer == layer && origin?.frames.lowerBound == target.position
    let valid =
      !unchanged && target.allowed && studio.canPlaceFragment(fragment, layer: layer)
      && (origin.map { studio.unlocked($0.layer) } ?? true)
    return Target(
      layer: layer, position: target.position, valid: valid, guide: valid ? target.guide : nil)
  }
}

struct PlacementSurface: View {
  let studio: Studio
  @ObservedObject var skim: Skimmer
  let placement: RangePlacement
  let layout: RailLayout
  let map: TimelineMap
  let cancel: () -> Void
  let commit: (Int, Int) -> Void
  @State private var proposal: RangePlacement.Target?
  @State private var dragging = false

  var body: some View {
    let fragment = placement.fragment
    let accent = layout.design.focus
    let verb = placement.origin == nil ? "Paste" : "Move"
    let medium = fragment.kind == .video ? "video" : "audio"
    ZStack(alignment: .topLeading) {
      Color.black.opacity(0.14)
      if let proposal {
        let row = layout.rect(fragment.kind, proposal.layer)
        let x = map.x(Double(proposal.position))
        let end = map.x(Double(proposal.position + fragment.frames))
        let color = proposal.valid ? accent : layout.design.head
        let box = RoundedRectangle(cornerRadius: 6)
        box.fill(color.opacity(0.28))
          .overlay(box.strokeBorder(color, lineWidth: 2.5))
          .overlay {
            if end - x > 20 {
              Image(systemName: proposal.valid ? "checkmark.circle.fill" : "nosign")
                .foregroundStyle(color).shadow(radius: 2)
            }
          }
          .frame(width: max(3, end - x), height: row.height)
          .offset(x: x, y: row.minY)
        if let guide = proposal.guide {
          SnapGuide(frame: guide, map: map, height: layout.height)
        }
      }
    }
    .frame(width: layout.width, height: layout.height, alignment: .topLeading)
    .clipped().contentShape(.rect)
    .onContinuousHover { phase in
      guard !dragging else { return }
      switch phase {
      case .active(let point):
        proposal = placement.target(
          point, from: nil, map: map, layout: layout, in: studio, skim: skim)
      case .ended: proposal = nil
      }
    }
    .gesture(
      DragGesture(minimumDistance: 0)
        .onChanged { value in
          dragging = true
          let target = placement.target(
            value.location, from: value.startLocation, map: map,
            layout: layout, in: studio, skim: skim)
          if proposal != target { proposal = target }
        }
        .onEnded { value in
          dragging = false
          let target = placement.target(
            value.location, from: value.startLocation, map: map,
            layout: layout, in: studio, skim: skim)
          proposal = nil
          if let target, target.valid {
            commit(target.layer, target.position)
          } else if !CGRect(x: 0, y: 0, width: layout.width, height: layout.height).contains(
            value.location)
          {
            cancel()
          } else {
            studio.announce("Choose free space on the \(medium) track")
          }
        }
    )
    .accessibilityElement()
    .accessibilityLabel("\(verb) to a free \(medium) row")
    .overlay(alignment: .top) {
      HStack(spacing: 7) {
        Image(systemName: placement.origin == nil ? "doc.on.clipboard" : "arrow.left.and.right")
          .foregroundStyle(accent)
        Text("\(verb) \(fragment.frames)f").bold()
        if let proposal {
          Text(
            proposal.valid
              ? stamp(Double(proposal.position) / studio.rate.fps, rate: studio.rate) : "Occupied"
          )
          .foregroundStyle(proposal.valid ? accent : layout.design.head).monospacedDigit()
        } else {
          Text(fragment.kind == .audio ? "Choose an audio row" : "Choose a video row")
            .foregroundStyle(.secondary)
        }
        IconKey(
          "arrow.right.and.line.vertical.and.arrow.left", "Toggle snapping", size: 15, hit: 34
        ) {
          proposal = nil
          skim.snapping.toggle()
        }
        .foregroundStyle(skim.snapping ? accent : .secondary)
        .accessibilityValue(skim.snapping ? "On" : "Off")
        IconKey("xmark", "Cancel placement", size: 13, hit: 34, action: cancel)
          .keyboardShortcut(.cancelAction)
      }
      .font(.system(size: 12)).lineLimit(1).minimumScaleFactor(0.75)
      .padding(.leading, 12)
      .background(Color(hex: 0x24272e), in: .capsule)
      .overlay(Capsule().strokeBorder(.white.opacity(0.18)))
      .shadow(radius: 5).offset(y: -12)
    }
  }
}
