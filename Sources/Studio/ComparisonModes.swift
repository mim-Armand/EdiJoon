import SwiftUI

/// Owned by the paired workspace so temporary OUT / IN and program views
/// can be removed without losing the crop, divider or inset position.
struct ComparisonSettings {
  var corner = CGPoint(x: 1, y: 0)
  var divider: CGFloat = 0.54
  var aim = CGPoint(x: 0.5, y: 0.5)
  var linked = false

  func showsProgramCrop(skimming: Bool) -> Bool { linked && !skimming }
  mutating func pinChanged() { linked = false }
}

/// Monitor-only adjustments. Moving a crop, wipe or inset never seeks the timeline.
struct ComparisonModes: View {
  let d: TimelineDesign
  let picture: ReelFrame
  let candidate: ReelFrame
  let skimming: Bool
  let phone: Bool

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let pinned: Bool
  @Binding var settings: ComparisonSettings
  @GestureState(resetTransaction: Transaction(animation: .smooth(duration: 0.24))) private
    var travel: CGSize = .zero

  private let aspect: CGFloat = 16.0 / 9.0
  private var gap: CGFloat { phone ? 6 : 12 }
  private var radius: CGFloat { phone ? 9 : 13 }
  private var motion: Animation? { reduceMotion ? nil : .smooth(duration: 0.24) }

  var body: some View {
    GeometryReader { proxy in
      let size = proxy.size
      Group {
        switch d {
        case .inset:
          inset(monitorSize(size))
        case .wipe:
          wipe(monitorSize(size))
        case .portrait:
          portrait(size)
        case .detail:
          detail(size)
        default:
          EmptyView()
        }
      }
      .frame(width: size.width, height: size.height)
    }
  }

  private func monitorSize(_ size: CGSize) -> CGSize {
    CGSize(width: min(size.width, 2.30 * size.height), height: min(size.height, size.width * 0.75))
  }

  private func badge(_ frame: ReelFrame, primary: Bool, width: CGFloat) -> some View {
    HStack(spacing: 6) {
      Circle().fill(primary ? d.head : d.focus).frame(width: 6, height: 6)
      Text(primary ? "A" : skimming ? "SKIM" : pinned ? "PINNED" : "B")
        .font(.system(size: 10, weight: .bold))
      if width >= 132 {
        Text(frame.label).font(.system(size: 11, weight: .medium, design: .monospaced))
      }
    }
    .foregroundStyle(.white).lineLimit(1).fixedSize()
    .padding(.horizontal, 8).frame(height: 23)
    .background(.black.opacity(0.68), in: .rect(cornerRadius: 6))
    .padding(width < 165 ? 6 : 11)
    .accessibilityHidden(true)
  }

  private func frame(_ shot: ReelFrame, size: CGSize) -> some View {
    MotionFrame(art: shot.art, frame: shot.frame)
      .frame(width: size.width, height: size.height)
      .accessibilityLabel("\(shot.name), \(shot.label)")
  }

  private func inset(_ size: CGSize) -> some View {
    let width = min(size.width * (phone ? 0.40 : 0.33), size.height * 0.82)
    let small = CGSize(width: width, height: width / aspect)
    let inset = min(gap * 1.6, size.height * 0.07)
    let dx = max(0, size.width - width - 2 * inset)
    let dy = max(0, size.height - small.height - 2 * inset)
    let x = min(dx, max(0, settings.corner.x * dx + travel.width))
    let y = min(dy, max(0, settings.corner.y * dy + travel.height))
    return ZStack(alignment: .topLeading) {
      frame(picture, size: size)
      if x > 140 || y > 40 {
        badge(picture, primary: true, width: size.width)
      }
      frame(candidate, size: small)
        .overlay(alignment: .topLeading) {
          if width > 82 { badge(candidate, primary: false, width: width) }
        }
        .overlay(alignment: .bottom) {
          Capsule().fill(.white.opacity(0.90)).frame(width: min(width * 0.2, 36), height: 3)
            .shadow(color: .black, radius: 2).padding(.bottom, 6)
        }
        .clipShape(.rect(cornerRadius: radius * 0.8))
        .overlay(RoundedRectangle(cornerRadius: radius * 0.8).strokeBorder(d.focus, lineWidth: 2))
        .shadow(color: .black.opacity(0.5), radius: 12, y: 5)
        .contentShape(.rect)
        .gesture(
          DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .updating($travel) { value, delta, _ in delta = value.translation }
            .onEnded { value in
              let end = value.predictedEndTranslation
              let right = settings.corner.x * dx + end.width > dx / 2
              let bottom = settings.corner.y * dy + end.height > dy / 2
              withAnimation(motion) {
                settings.corner = CGPoint(x: right ? 1 : 0, y: bottom ? 1 : 0)
              }
            }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Floating reference, \(candidate.name), \(candidate.label)")
        .accessibilityValue(
          "\(settings.corner.y == 0 ? "Top" : "Bottom") \(settings.corner.x == 0 ? "left" : "right")"
        )
        .accessibilityAction(named: "Switch side") { settings.corner.x = 1 - settings.corner.x }
        .accessibilityAction(named: "Switch height") { settings.corner.y = 1 - settings.corner.y }
        .offset(x: inset + x, y: inset + y)
    }
    .clipShape(.rect(cornerRadius: radius))
  }

  private func wipe(_ size: CGSize) -> some View {
    let cut = settings.divider * size.width
    return ZStack(alignment: .topLeading) {
      frame(candidate, size: size)
      frame(picture, size: size)
        .mask(alignment: .leading) { Rectangle().frame(width: cut) }
      if cut > 80 { badge(picture, primary: true, width: cut) }
      if size.width - cut > 80 {
        badge(candidate, primary: false, width: size.width - cut)
          .frame(width: size.width, alignment: .trailing)
      }
      Rectangle().fill(.white).frame(width: 2, height: size.height)
        .shadow(color: .black.opacity(0.65), radius: 2)
        .overlay {
          Image(systemName: "arrow.left.and.right")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.black).frame(width: 34, height: 34)
            .background(.white, in: .circle)
            .shadow(color: .black.opacity(0.32), radius: 5, y: 2)
        }
        .offset(x: cut - 1)
    }
    .clipShape(.rect(cornerRadius: radius))
    .contentShape(.rect)
    .gesture(
      DragGesture(minimumDistance: 0)
        .onChanged { settings.divider = min(0.96, max(0.04, $0.location.x / max(1, size.width))) }
    )
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Compare \(picture.name) with \(candidate.name)")
    .accessibilityValue("\(Int((settings.divider * 100).rounded())) percent of the current frame")
    .accessibilityAdjustableAction { direction in
      settings.divider = min(
        0.96, max(0.04, settings.divider + (direction == .increment ? 0.05 : -0.05)))
    }
    .accessibilityAction(named: "Center divider") { settings.divider = 0.5 }
  }

  // In taller windows, use the space beside the vertical crop to show both sources.
  private func portrait(_ size: CGSize) -> some View {
    let stacked = size.width < size.height * 1.92
    let sourceAspect = stacked ? aspect / 2 : aspect
    let h = max(1, min(size.height, (size.width - gap) / (sourceAspect + 1 / aspect)))
    let sourceH = max(1, stacked ? (h - gap) / 2 : h)
    let source = CGSize(width: sourceH * aspect, height: sourceH)
    let cropSize = CGSize(width: h / aspect, height: h)
    return HStack(spacing: gap) {
      VStack(spacing: gap) {
        sourceFrame(picture, primary: true, size: source)
        if stacked { sourceFrame(candidate, primary: false, size: source) }
      }
      reference(size: cropSize)
    }
  }

  @ViewBuilder private func detail(_ size: CGSize) -> some View {
    if size.width < size.height * 1.95 {
      let w = max(2 * gap, min(size.width, (size.height - gap / 2) / (1 / aspect + 0.5)))
      let side = (w - gap) / 2
      let square = CGSize(width: side, height: side)
      VStack(spacing: gap) {
        sourceFrame(picture, primary: true, size: CGSize(width: w, height: w / aspect))
        HStack(spacing: gap) {
          crop(picture, primary: true, size: square)
          crop(candidate, primary: false, size: square)
        }
      }
    } else {
      let h = max(1, min(size.height, (size.width - gap) / (aspect + 1)))
      HStack(spacing: gap) {
        sourceFrame(picture, primary: true, size: CGSize(width: aspect * h, height: h))
        reference(size: CGSize(width: h, height: h))
      }
    }
  }

  // The guide and the enlarged image use the same normalized 16:9 source rect.
  private var region: CGRect {
    let height: CGFloat = d == .portrait ? 1 : 1.0 / 3.0
    let width: CGFloat = d == .portrait ? 1 / (aspect * aspect) : height / aspect
    return CGRect(
      x: min(1 - width, max(0, settings.aim.x - width / 2)),
      y: min(1 - height, max(0, settings.aim.y - height / 2)),
      width: width, height: height)
  }

  private func sourceFrame(_ shot: ReelFrame, primary: Bool, size: CGSize) -> some View {
    let guide = region.applying(CGAffineTransform(scaleX: size.width, y: size.height))
    return frame(shot, size: size)
      .overlay {
        Path { path in
          path.addRect(CGRect(origin: .zero, size: size))
          path.addRect(guide)
        }
        .fill(.black.opacity(d == .portrait ? 0.42 : 0.17), style: FillStyle(eoFill: true))
        Rectangle().strokeBorder(.white, lineWidth: 1.5)
          .frame(width: guide.width, height: guide.height)
          .overlay {
            if d == .portrait {
              Path { grid in
                for i in 1...2 {
                  let x = guide.width * CGFloat(i) / 3
                  let y = guide.height * CGFloat(i) / 3
                  grid.move(to: CGPoint(x: x, y: 0))
                  grid.addLine(to: CGPoint(x: x, y: guide.height))
                  grid.move(to: CGPoint(x: 0, y: y))
                  grid.addLine(to: CGPoint(x: guide.width, y: y))
                }
              }.stroke(.white.opacity(0.48), lineWidth: 0.7)
            } else {
              Image(systemName: "plus").font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white).shadow(radius: 2)
            }
          }
          .position(x: guide.midX, y: guide.midY)
      }
      .overlay(alignment: .topLeading) { badge(shot, primary: primary, width: size.width) }
      .clipShape(.rect(cornerRadius: radius))
      .contentShape(.rect)
      .gesture(
        DragGesture(minimumDistance: 0).onChanged { value in
          settings.aim = CGPoint(
            x: value.location.x / max(1, size.width), y: value.location.y / max(1, size.height))
        }
      )
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Framing guide on \(shot.name)")
      .accessibilityValue(
        "\(Int(region.midX * 100)) percent across, \(Int(region.midY * 100)) percent down"
      )
      .accessibilityAdjustableAction { direction in
        settings.aim.x = region.midX + (direction == .increment ? 0.05 : -0.05)
      }
      .accessibilityActions {
        if d == .detail {
          Button("Move up") { settings.aim.y = region.midY - 0.05 }
          Button("Move down") { settings.aim.y = region.midY + 0.05 }
        }
        Button("Center guide") { settings.aim = CGPoint(x: 0.5, y: 0.5) }
      }
  }

  private func reference(size: CGSize) -> some View {
    let showingProgram = settings.showsProgramCrop(skimming: skimming)
    return Button {
      withAnimation(motion) { settings.linked.toggle() }
    } label: {
      crop(showingProgram ? picture : candidate, primary: showingProgram, size: size)
        .overlay(alignment: .bottomTrailing) {
          Image(systemName: showingProgram ? "link" : "arrow.triangle.swap")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white).frame(width: 30, height: 30)
            .background(.black.opacity(0.64), in: .circle).padding(8)
        }
        .contentShape(.rect)
    }.buttonStyle(.plain)
      .help(showingProgram ? "Show the reference crop" : "Show the current frame crop")
      .accessibilityLabel(showingProgram ? "Show reference crop" : "Show current frame crop")
      .accessibilityValue(showingProgram ? picture.name : candidate.name)
  }

  private func crop(_ shot: ReelFrame, primary: Bool, size: CGSize) -> some View {
    let rect = region
    return Canvas(opaque: true) { ctx, output in
      let full = CGSize(width: output.width / rect.width, height: output.height / rect.height)
      ctx.translateBy(x: -rect.minX * full.width, y: -rect.minY * full.height)
      MotionFrame.draw(&ctx, size: full, art: shot.art, frame: shot.frame)
    }
    .frame(width: size.width, height: size.height)
    .overlay(alignment: .topLeading) {
      if size.width > 78 { badge(shot, primary: primary, width: size.width) }
    }
    .overlay(alignment: .bottomLeading) {
      if size.width > 100 {
        Text(d == .portrait ? "9:16" : "3×")
          .font(.system(size: 11, weight: .semibold, design: .monospaced))
          .foregroundStyle(.white).padding(.horizontal, 8).frame(height: 23)
          .background(.black.opacity(0.68), in: .rect(cornerRadius: 6)).padding(10)
      }
    }
    .clipShape(.rect(cornerRadius: radius))
    .overlay(
      RoundedRectangle(cornerRadius: radius).strokeBorder(
        primary ? d.head : d.focus, lineWidth: 1.5)
    )
    .accessibilityLabel("Cropped \(shot.name), \(shot.label)")
  }
}
