import SwiftUI

/// Keep gesture positions in source coordinates, independent of letterboxing
/// and rotation of the editor window. A drag selects an existing handle before
/// adding a new vertex, so touching a small dot never requires pixel precision.
struct SpecialistPictureCanvas: View {
  let image: CGImage?
  let mode: SpecialistPicturePanel.Mode
  let original: Bool
  let time: Double
  let start: Double
  let end: Double
  @Binding var edits: SpecialistPicture
  @Binding var selected: UUID?
  @Binding var vertex: Int
  @State private var dragging: Int?
  @State private var box: CGRect?

  private var editable: Bool { !original && (mode == .mask || mode == .blur) }

  var body: some View {
    GeometryReader { geo in
      let size = geo.size
      ZStack {
        Canvas { context, size in
          context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white.opacity(0.12)))
          var tiles = Path()
          for row in 0...Int(size.height / 12) {
            for column in stride(from: row % 2, through: Int(size.width / 12), by: 2) {
              tiles.addRect(CGRect(x: column * 12, y: row * 12, width: 12, height: 12))
            }
          }
          context.fill(tiles, with: .color(.white.opacity(0.08)))
        }
        if let image {
          Image(decorative: image, scale: 1).resizable()
        } else {
          ProgressView()
        }
        if editable {
          guides(size)
        }
      }
      .clipped().contentShape(Rectangle())
      .gesture(draw(in: size), including: editable ? .all : .none)
      .onChange(of: mode) {
        dragging = nil
        box = nil
      }
    }
    .accessibilityLabel(mode == .blur ? "Draw a blur region" : "Source picture")
    .accessibilityHint(mode == .mask ? "Add and adjust vertices in the mask controls below." : "")
  }

  private func guides(_ size: CGSize) -> some View {
    Canvas { context, _ in
      func stroke(_ path: Path, _ color: Color) {
        context.stroke(path, with: .color(.black.opacity(0.8)), lineWidth: 3)
        context.stroke(path, with: .color(color), lineWidth: 1.5)
      }
      if mode == .mask {
        let points = edits.mask.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
        var path = Path()
        if !points.isEmpty { path.addLines(points) }
        if points.count > 2 { path.closeSubpath() }
        stroke(path, .mint)
        for i in points.indices {
          let point = points[i]
          let radius: CGFloat = i == vertex ? 5 : 3.5
          let dot = Path(
            ellipseIn: CGRect(
              x: point.x - radius, y: point.y - radius,
              width: 2 * radius, height: 2 * radius))
          context.fill(dot, with: .color(i == vertex ? .mint : .white))
          context.stroke(dot, with: .color(.black), lineWidth: 1)
        }
      }
      if mode == .blur {
        let scale = CGAffineTransform(scaleX: size.width, y: size.height)
        for region in edits.regions where region.start <= time && time < region.end {
          let active = region.id == selected
          if active && box != nil { continue }
          stroke(Path(region.rect(at: time).applying(scale)), active ? .mint : .white)
        }
        if let box { stroke(Path(box.applying(scale)), .mint) }
      }
    }
  }

  private func draw(in size: CGSize) -> some Gesture {
    func unit(_ p: CGPoint) -> CGPoint {
      CGPoint(
        x: min(1, max(0, p.x / max(1, size.width))),
        y: min(1, max(0, p.y / max(1, size.height))))
    }
    return DragGesture(minimumDistance: 0)
      .onChanged { value in
        let location = unit(value.location)
        if mode == .mask {
          if dragging == nil {
            let distances = edits.mask.map { p in
              hypot(
                p.x * size.width - value.startLocation.x, p.y * size.height - value.startLocation.y)
            }
            if let i = distances.indices.min(by: { distances[$0] < distances[$1] }),
              distances[i] <= 16
            {
              dragging = i
            } else if edits.mask.count < 128 {
              dragging = edits.mask.count
              edits.mask.append(location)
            }
          }
          if let dragging, edits.mask.indices.contains(dragging) {
            vertex = dragging
            edits.mask[dragging] = location
          }
        } else if mode == .blur {
          let a = unit(value.startLocation)
          box =
            CGRect(x: a.x, y: a.y, width: location.x - a.x, height: location.y - a.y).standardized
        }
      }
      .onEnded { _ in
        defer {
          dragging = nil
          box = nil
        }
        guard mode == .blur, let box, box.width >= 0.015, box.height >= 0.015 else { return }
        let key = SubjectKey(time: time, rect: box)
        if let i = edits.regions.firstIndex(where: { $0.id == selected }),
          edits.regions[i].start <= time, time < edits.regions[i].end
        {
          edits.regions[i].correct(key)
        } else if edits.regions.count < 32 {
          let region = SubjectRegion(start: start, end: end, keys: [key])
          edits.regions.append(region)
          selected = region.id
        }
      }
  }
}

struct SpeedRampGraph: View {
  @Binding var ramp: SpeedRamp
  @Binding var selected: Int
  let position: Double
  @State private var dragging: Int?
  private let inset = 12.0

  var body: some View {
    GeometryReader { geo in
      let w = max(1, geo.size.width - inset * 2)
      let h = max(1, geo.size.height - inset * 2)
      let dots = ramp.points.map {
        CGPoint(x: inset + $0.x * w, y: inset + (4 - $0.speed) / 3.75 * h)
      }
      Canvas { context, size in
        var grid = Path()
        for level in [0.25, 1.0, 2.0, 3.0, 4.0] {
          let y = inset + (4 - level) / 3.75 * h
          grid.move(to: CGPoint(x: inset, y: y))
          grid.addLine(to: CGPoint(x: inset + w, y: y))
        }
        context.stroke(grid, with: .color(.secondary.opacity(0.4)), lineWidth: 0.5)
        var line = Path()
        line.addLines(dots)
        context.stroke(line, with: .color(.accentColor), lineWidth: 2)
        let head = CGRect(x: inset + position * w - 0.5, y: 0, width: 1, height: size.height)
        context.fill(Path(head), with: .color(.primary.opacity(0.4)))
        for i in dots.indices {
          let p = dots[i]
          let dot = Path(ellipseIn: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12))
          context.fill(dot, with: .color(i == selected ? .accentColor : .primary))
        }
      }
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0).onChanged { gesture in
          let x = min(1, max(0, (gesture.location.x - inset) / w))
          let rate = (4 - (gesture.location.y - inset) / h * 3.75) * 20
          let speed = min(4, max(0.25, rate.rounded() / 20))
          if dragging == nil {
            let distances = dots.map {
              hypot($0.x - gesture.startLocation.x, $0.y - gesture.startLocation.y)
            }
            if let i = distances.indices.min(by: { distances[$0] < distances[$1] }),
              distances[i] <= 19
            {
              dragging = i
            } else if ramp.points.count < 16, ramp.points.allSatisfy({ abs($0.x - x) >= 0.025 }) {
              let i = ramp.points.firstIndex(where: { $0.x > x }) ?? ramp.points.count
              ramp.points.insert(.init(x: x, speed: speed), at: i)
              dragging = i
            }
            if let dragging { selected = dragging }
            return
          }
          guard let i = dragging, ramp.points.indices.contains(i) else { return }
          ramp.points[i].speed = speed
          if i > 0 && i + 1 < ramp.points.count {
            let left = ramp.points[i - 1].x + 0.015
            let right = ramp.points[i + 1].x - 0.015
            if left < right { ramp.points[i].x = min(right, max(left, x)) }
          }
        }.onEnded { _ in dragging = nil })
    }
    .frame(height: 120)
    .background(.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
    .accessibilityElement().accessibilityLabel("Speed curve")
    .accessibilityHint("Adjust the point speeds in the controls below.")
  }
}
