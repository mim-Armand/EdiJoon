import SwiftUI

/// Keep the gesture's original range. Recomputing the active grip as the
/// viewport shrinks would let the opposite grip take over mid-drag.
struct PictureNavigation {
  enum Target { case left, right, range, background }
  let target: Target
  let start: CGFloat
  let width: CGFloat
  let initial: TimeViewport

  init(start: CGFloat, width: CGFloat, viewport: TimeViewport) {
    self.start = start
    self.width = max(1, width)
    initial = viewport
    let left = self.width * viewport.offset
    let range = self.width / viewport.zoom
    let right = left + range
    // Even at 48× on a phone, preserve a center area to grab the range.
    let inside = min(18, range / 4)
    if start >= left - 14 && start <= left + inside {
      target = .left
    } else if start <= right + 14 && start >= right - inside {
      target = .right
    } else if start > left && start < right && viewport.zoom > 1 {
      target = .range
    } else {
      target = .background
    }
  }

  func centered(at x: CGFloat) -> TimeViewport {
    var result = initial
    if result.zoom == 1 { result.magnify(2, at: 0) }
    result.offset = min(1 - 1 / result.zoom, max(0, x / width - 0.5 / result.zoom))
    return result
  }

  func dragged(to x: CGFloat) -> TimeViewport {
    var result = initial
    let delta = (x - start) / width
    let span = 1 / initial.zoom
    switch target {
    case .range:
      result.pan(-delta * initial.zoom)
    case .left:
      let length = min(initial.offset + span, max(1.0 / 48, span - delta))
      result.magnify(span / length, at: 1)
    case .right:
      let length = min(1 - initial.offset, max(1.0 / 48, span + delta))
      result.magnify(span / length, at: 0)
    case .background:
      return centered(at: x)
    }
    return result
  }
}

/// Independent of hover, zoom and playback, so those frequent updates only
/// redraw the range outline and the two position indicators.
struct PictureRibbon: View, Equatable {
  let clips: [Clip]
  let program: [ProgramSpan]
  let total: Int
  let width: CGFloat
  let height: CGFloat

  var body: some View {
    if program.count == 1 && program.first?.index == nil {
      let map = TimelineMap(
        viewport: TimeViewport(), lens: TimeLens(width: width, focus: nil, strength: 0, profile: 0),
        frames: total, rate: clips.first?.rate ?? .standard)
      SoundLane(map: map, d: .tandem, shots: map.spans(clips), mixed: true)
        .frame(width: width, height: height)
    } else {
      HStack(spacing: 0) {
        ForEach(program) { run in
          let frames = run.end - run.start
          let length = width * CGFloat(frames) / CGFloat(total)
          if let index = run.index, length >= 3 {
            let clip = clips[index]
            let count = min(frames, max(1, Int((length / max(54, height * 2.4)).rounded())))
            let first = clip.sourceOffset + run.start - clip.position
            HStack(spacing: 0) {
              ForEach(0..<count, id: \.self) { i in
                let frame = first + frames * (2 * i + 1) / (count * 2)
                Miniature(art: clip.art, frame: frame, media: clip.media, rate: clip.rate)
                  .equatable().videoLook(
                    clip.look
                  )
                  .frame(width: length / CGFloat(count), height: height)
              }
            }
            .frame(width: length, height: height)
            .overlay(alignment: .leading) {
              Rectangle().fill(.black.opacity(0.55)).frame(width: 1)
            }
          } else {
            Color.black.frame(width: length, height: height)
          }
        }
      }
      .frame(width: width, height: height)
      .background(.black)
    }
  }
}

struct PictureNavigator: View {
  @ObservedObject var studio: Studio
  @ObservedObject var skim: Skimmer
  let d: TimelineDesign
  let preview: ReelFrame?
  let height: CGFloat
  @State private var drag: PictureNavigation?
  @GestureState private var dragging = false

  var body: some View {
    GeometryReader { geometry in
      let width = max(1, geometry.size.width)
      let total = max(1, studio.lookup.end)
      let h = max(1, height - min(14, height * 0.19))
      let x = width * skim.viewport.offset
      let range = width / skim.viewport.zoom
      let radius = min(6, range / 3)
      let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
      ZStack(alignment: .leading) {
        PictureRibbon(
          clips: studio.clips, program: studio.program, total: total, width: width, height: h
        ).equatable()
          .overlay(alignment: .leading) {
            Rectangle().fill(.black.opacity(0.54)).frame(width: x)
          }
          .overlay(alignment: .trailing) {
            Rectangle().fill(.black.opacity(0.54)).frame(width: max(0, width - x - range))
          }
          .clipShape(.rect(cornerRadius: 6))
        shape.strokeBorder(.black.opacity(0.5), lineWidth: 3)
          .overlay(shape.strokeBorder(d.focus, lineWidth: dragging ? 2.5 : 1.75))
          .frame(width: range, height: h)
          .overlay(alignment: .leading) { grip(.left, range: range, h: h) }
          .overlay(alignment: .trailing) { grip(.right, range: range, h: h) }
          .offset(x: x)
        marker(frame: studio.playheadFrame, total: total, width: width, h: h, saved: true)
        if let preview {
          marker(frame: preview.time, total: total, width: width, h: h, saved: false)
        }
      }
      .frame(width: width, height: height)
      .contentShape(Rectangle())
      .gesture(navigation(width))
      .onChange(of: dragging) { if !dragging { drag = nil } }
      .help("Tap to center, drag the range to pan or its ends to zoom. Double-tap to fit.")
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Picture overview")
      .accessibilityValue(rangeDescription)
      .accessibilityHint("Adjust to pan the working range.")
      .accessibilityAdjustableAction { direction in
        pause()
        if skim.viewport.zoom == 1 { skim.zoom(2) }
        skim.viewport.pan(direction == .increment ? -0.25 : 0.25)
      }
      .accessibilityAction(named: "Zoom in") {
        pause()
        skim.zoom(1.6)
      }
      .accessibilityAction(named: "Zoom out") {
        pause()
        skim.zoom(1 / 1.6)
      }
      .accessibilityAction(named: "Fit full timeline") { fit() }
    }
    .frame(height: height)
  }

  private var rangeDescription: String {
    let first = studio.duration * skim.viewport.offset
    let end = first + studio.duration / skim.viewport.zoom
    return "\(stamp(first, rate: studio.rate)) to \(stamp(end, rate: studio.rate))"
  }

  private func grip(_ edge: PictureNavigation.Target, range: CGFloat, h: CGFloat) -> some View {
    let selected = drag?.target == edge
    let width = min(range / 4, selected ? 13 : 9)
    return RoundedRectangle(cornerRadius: min(4, width / 2))
      .fill(d.focus)
      .frame(width: width, height: min(h, max(16, h * 0.66)))
      .overlay {
        if width >= 6 {
          Capsule().fill(d.surface.opacity(0.85)).frame(width: 1.7, height: min(14, h * 0.36))
        }
      }
  }

  private func marker(frame: Int, total: Int, width: CGFloat, h: CGFloat, saved: Bool) -> some View
  {
    let location = (CGFloat(frame) + 0.5) * width / CGFloat(total)
    return Rectangle()
      .fill(saved ? d.head : d.focus)
      .frame(width: saved ? 2 : 1, height: h)
      .overlay(alignment: .top) {
        if saved {
          RoundedRectangle(cornerRadius: 2).fill(d.head).frame(width: 8, height: 6).offset(y: -2)
        } else {
          Circle().fill(d.focus).frame(width: 6, height: 6).offset(y: -2)
        }
      }
      .shadow(color: .black.opacity(0.8), radius: 1)
      .offset(x: location - (saved ? 1 : 0.5))
  }

  private func pause() {
    studio.playing = false
    skim.stop()
  }

  private func fit() {
    pause()
    skim.viewport = TimeViewport()
  }

  private func navigation(_ width: CGFloat) -> some Gesture {
    let move = DragGesture(minimumDistance: 3)
      .updating($dragging) { _, active, _ in active = true }
      .onChanged { value in
        if drag == nil {
          pause()
          drag = PictureNavigation(
            start: value.startLocation.x, width: width, viewport: skim.viewport)
        }
        if let drag { skim.viewport = drag.dragged(to: value.location.x) }
      }
      .onEnded { value in
        if let drag { skim.viewport = drag.dragged(to: value.location.x) }
        drag = nil
      }
    let tap = SpatialTapGesture(count: 2).exclusively(before: SpatialTapGesture())
      .onEnded { result in
        switch result {
        case .first:
          fit()
        case .second(let value):
          pause()
          let x = value.location.x
          let action = PictureNavigation(start: x, width: width, viewport: skim.viewport)
          skim.viewport = action.centered(at: x)
        }
      }
    return move.exclusively(before: tap)
  }
}
