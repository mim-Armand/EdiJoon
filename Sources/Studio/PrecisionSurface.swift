import SwiftUI

struct PrecisionSurface: View {
  let studio: Studio
  let skim: Skimmer
  let edit: PrecisionEdit
  let proposed: Int
  let layout: RailLayout
  let map: TimelineMap
  let change: (PrecisionEdit, Int) -> Void
  let commit: (Int?) -> Void
  @GestureState private var dragging = false
  @State private var anchor: PrecisionEdit?
  @State private var snapped: Int?
  private var color: Color { layout.design.focus }

  private func row(_ edit: PrecisionEdit) -> CGRect {
    let audio = edit.tool.audio || !studio.clips[edit.index].hasVideo
    return layout.rect(audio ? .audio : .video, edit.layer)
  }

  private func knob(_ edit: PrecisionEdit, _ value: Int) -> CGFloat {
    var frame = value
    if edit.tool.audio {
      frame = edit.boundary + (edit.tool.leading ? value : -value)
    }
    return min(max(10, map.x(Double(frame))), layout.width - 10)
  }

  private var alternate: PrecisionEdit? {
    guard edit.valid(in: studio), !edit.tool.roll, !edit.tool.cross else { return nil }
    let other: PrecisionTool =
      edit.tool.audio
      ? (edit.tool.leading ? .fadeOut : .fadeIn) : (edit.tool.leading ? .end : .start)
    return PrecisionEdit(other, index: edit.index, in: studio)
  }

  var body: some View {
    ZStack(alignment: .topLeading) {
      if edit.valid(in: studio) {
        let target = row(edit)
        let x = knob(edit, proposed)
        let other = alternate
        Color.black.opacity(0.15)
        Canvas { context, size in
          let clip = studio.clips[edit.index]
          let start = map.x(Double(clip.position))
          let end = map.x(Double(clip.end))
          let rect = CGRect(x: start, y: target.minY, width: end - start, height: target.height)
          context.stroke(
            Path(roundedRect: rect, cornerRadius: 4),
            with: .color(color.opacity(0.8)), lineWidth: 2)
          let edge = map.x(Double(edit.boundary))
          if edit.tool.audio {
            var low = min(edge, x)
            var high = max(edge, x)
            if edit.tool.cross, let left = edit.left, let right = edit.right {
              let a = studio.clips[left]
              let b = studio.clips[right]
              let lead = a.crossfadeLead(into: b, frames: proposed)
              low = map.x(Double(edit.boundary - lead))
              high = map.x(Double(edit.boundary - lead + proposed))
            }
            if proposed > 0 {
              let region = CGRect(x: low, y: target.minY, width: high - low, height: target.height)
              context.fill(Path(region), with: .color(color.opacity(0.32)))
              context.stroke(
                AudioRamp.path(in: region, rising: edit.tool.leading, cross: edit.tool.cross),
                with: .color(.white), lineWidth: 2)
            }
          } else if proposed != edit.boundary {
            let grows = (proposed < edit.boundary) == edit.tool.leading
            let change = CGRect(
              x: min(x, edge), y: target.minY, width: abs(x - edge), height: target.height)
            context.fill(
              Path(change),
              with: .color(grows || edit.tool.roll ? color.opacity(0.4) : .black.opacity(0.72)))
          }
          context.fill(
            Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height)),
            with: .color(color.opacity(0.84)))
        }
        if let snapped {
          SnapGuide(frame: snapped, map: map, height: layout.height)
        }
        if let other, abs(knob(other, other.value) - x) > 28 {
          grip(other, at: knob(other, other.value), active: false)
        }
        grip(edit, at: x, active: true)
      }
    }
    .frame(width: layout.width, height: layout.height, alignment: .topLeading)
    .clipped().contentShape(.rect)
    .gesture(
      DragGesture(minimumDistance: 0)
        .updating($dragging) { _, active, _ in active = true }
        .onChanged(update)
        .onEnded { motion in
          guard anchor != nil else { return }
          let discard = motion.location.y < -48 || motion.location.y > layout.height + 48
          let result = discard ? nil : proposal(motion)
          anchor = nil
          snapped = nil
          commit(result)
        }
    )
    .onChange(of: dragging) {
      if !dragging && anchor != nil {
        anchor = nil
        snapped = nil
        commit(nil)
      }
    }
    .accessibilityElement()
    .accessibilityLabel(edit.tool.rawValue)
    .accessibilityValue("\(proposed) frames")
    .accessibilityAdjustableAction { direction in
      let frame = proposed + (direction == .increment ? 1 : -1)
      if edit.limits.contains(frame) { commit(frame) }
    }
  }

  private func grip(_ target: PrecisionEdit, at x: CGFloat, active: Bool) -> some View {
    let area = row(target)
    let symbol =
      target.tool.roll || target.tool.cross
      ? "arrow.left.and.right" : (target.tool.leading ? "chevron.right" : "chevron.left")
    return Image(systemName: symbol)
      .font(.system(size: 11, weight: .heavy)).foregroundStyle(Color.night)
      .frame(width: active ? 21 : 15, height: min(38, max(21, area.height)))
      .background(active ? color : .white.opacity(0.8), in: .rect(cornerRadius: 5))
      .shadow(color: .black.opacity(0.6), radius: 3)
      .position(x: x, y: area.midY)
  }

  private func update(_ motion: DragGesture.Value) {
    guard edit.valid(in: studio) else { return }
    if anchor == nil {
      let x = motion.startLocation.x
      let distance = abs(knob(edit, edit.value) - x)
      if let other = alternate, abs(knob(other, other.value) - x) < min(distance, 23) {
        anchor = other
      } else {
        anchor = edit
      }
    }
    guard let anchor else { return }
    change(anchor, proposal(motion))
  }

  private func proposal(_ motion: DragGesture.Value) -> Int {
    guard let anchor, anchor.valid(in: studio) else { return edit.value }
    let delta = Int(
      (motion.translation.width * Double(map.frames) / (map.width * map.viewport.zoom)).rounded())
    let sign = anchor.tool.audio && !anchor.tool.leading ? -1 : 1
    let value = min(
      anchor.limits.upperBound, max(anchor.limits.lowerBound, anchor.value + sign * delta))
    guard !anchor.tool.audio, delta != 0 else {
      snapped = nil
      return value
    }
    var ids: Set<Int> = [anchor.id]
    if anchor.tool.roll, let l = anchor.left, let r = anchor.right {
      ids = [studio.clips[l].id, studio.clips[r].id]
    }
    snapped = skim.snappedBoundary(
      value, within: anchor.limits, excluding: ids, map: map, studio: studio)
    return snapped ?? value
  }
}

/// Normalized ramp lines are also visible when the trim tools are closed.
struct AudioRamp {
  let start, end: CGFloat
  let layer: Int
  let rising, cross: Bool

  static func visible(in studio: Studio, map: TimelineMap) -> [AudioRamp] {
    var ramps: [AudioRamp] = []
    for clip in studio.clips where clip.fadeIn > 0 || clip.fadeOut > 0 || clip.crossfade > 0 {
      func add(_ start: Int, _ length: Int, rising: Bool, cross: Bool = false) {
        guard length > 0 else { return }
        let x = map.x(Double(start))
        let end = map.x(Double(start + length))
        guard x < map.width, end > 0 else { return }
        ramps.append(AudioRamp(start: x, end: end, layer: clip.layer, rising: rising, cross: cross))
      }
      add(clip.position, clip.fadeIn, rising: true)
      add(clip.end - clip.fadeOut, clip.fadeOut, rising: false)
      if clip.crossfade > 0,
        let next = studio.lookup.hit(clip.end, in: studio.clips, layer: clip.layer)
      {
        let lead = clip.crossfadeLead(into: studio.clips[next], frames: clip.crossfade)
        add(clip.end - lead, clip.crossfade, rising: false, cross: true)
      }
    }
    return ramps
  }

  static func path(in rect: CGRect, rising: Bool, cross: Bool = false) -> Path {
    var path = Path()
    func line(_ up: Bool) {
      path.move(to: CGPoint(x: rect.minX, y: up ? rect.maxY : rect.minY))
      path.addLine(to: CGPoint(x: rect.maxX, y: up ? rect.minY : rect.maxY))
    }
    line(rising)
    if cross { line(!rising) }
    return path
  }
}
