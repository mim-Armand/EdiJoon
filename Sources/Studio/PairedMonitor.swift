import SwiftUI

/// Follow the visible cuts, including the point at which a covered shot resumes.
struct ShotComparison {
  let picture: ReelFrame
  let preview: ReelFrame?
  let outgoing: ReelFrame?
  let incoming: ReelFrame?
  let reference: ReelFrame
  let isPinned: Bool
  var candidate: ReelFrame { preview ?? reference }
  var label: String {
    if preview != nil { return "SKIM" }
    if isPinned { return "PINNED" }
    return reference.time == picture.time && reference.index != picture.index
      ? "V1 BELOW" : "REFERENCE"
  }

  init(
    clips: [Clip], playhead: Int, preview: ReelFrame?, pin: Int?, pinIndex: Int? = nil,
    program: [ProgramSpan]? = nil
  ) {
    picture = ReelFrame(playhead, in: clips)
    self.preview = preview
    let runs = program ?? clips.programSpans
    let point = picture.time
    let previous = runs.last { $0.end <= point && $0.index != nil }
    let next = runs.first { $0.start > point && $0.index != nil }
    outgoing = previous.map { ReelFrame($0.end - 1, in: clips) }
    incoming = next.map { ReelFrame($0.start, in: clips) }
    if let pin {
      reference = ReelFrame(pin, in: clips, preferring: pinIndex)
    } else if let base = clips.shot(at: point, layer: 0), base != picture.index {
      reference = ReelFrame(point, in: clips, preferring: base)
    } else if let other = next ?? previous {
      reference = ReelFrame((other.start + other.end) / 2, in: clips)
    } else {
      reference = picture
    }
    isPinned = pin != nil
  }
}

/// A pane follows its role as the playhead, pin and skim change. Enlarging one
/// never copies a frame or moves the playhead.
enum MonitorPane: CaseIterable, Hashable {
  case program, reference, outgoing, incoming

  var title: String {
    switch self {
    case .program: "playhead"
    case .reference: "reference"
    case .outgoing: "OUT"
    case .incoming: "IN"
    }
  }

  func image(in shots: ShotComparison) -> ReelFrame? {
    switch self {
    case .program: shots.picture
    case .reference: shots.candidate
    case .outgoing: shots.outgoing
    case .incoming: shots.incoming
    }
  }

  var menuTitle: String { title.prefix(1).uppercased() + title.dropFirst() }
}

struct MonitorFocus: Equatable {
  private(set) var pane: MonitorPane?
  private(set) var fullWindow = false
  var fillPortrait = false

  mutating func toggle(_ target: MonitorPane) {
    if pane == target { self = MonitorFocus() } else { pane = target }
  }

  mutating func toggleWindow() {
    if pane == nil { pane = .program }
    fullWindow.toggle()
  }

  mutating func escape() {
    if fullWindow { fullWindow = false } else { self = MonitorFocus() }
  }
}

struct ShelfLayout {
  let gap: CGFloat
  let top: CGFloat
  let span: CGFloat
  let bottom: CGFloat
  let clearance: CGFloat

  init(width: CGFloat, height: CGFloat) {
    gap = height > 200 ? 12 : 4
    top = min((height - gap) * 0.735, width * 0.62)
    span = min(width, top * 2.3)
    bottom = min(height - gap - top, span * 0.25)
    clearance = height > 210 ? bottom + (height - top - bottom - gap) / 2 : 0
  }
}

struct PairedMonitor: View {
  let d: TimelineDesign
  let shots: ShotComparison
  let clips: [Clip]
  let showCuts: Bool
  @Binding var focus: MonitorFocus
  let seek: (ReelFrame) -> Void
  let pickReference: (ReelFrame) -> Void
  @State private var adjustments = ComparisonSettings()
  @State private var ratio: CGFloat = 0.5
  @GestureState private var savedRatio: CGFloat?
  @Environment(\.accessibilityReduceMotion) private var reduced
  private var current: ReelFrame { shots.picture }
  private var second: ReelFrame { shots.candidate }
  private var accent: Color { d.focus }

  var body: some View {
    GeometryReader { g in
      let w = g.size.width
      let h = g.size.height
      let narrow = w < 650 && h > 175
      Group {
        if let pane = focus.pane {
          maximized(pane, w, h)
        } else if showCuts {
          neighbors(w, h, narrow, expanded: true)
        } else {
          switch d {
          case .tandem: tandem(w, h, narrow)
          case .balance: balance(w, h, narrow)
          case .inset, .wipe, .portrait, .detail:
            ComparisonModes(
              d: d, picture: current, candidate: second, skimming: shots.preview != nil,
              phone: narrow, pinned: shots.isPinned, settings: $adjustments)
          case .triptych: neighbors(w, h, narrow, expanded: false)
          case .shelf: shelf(w, h)
          case .switcher: switcher(w, h, narrow)
          case .cascade: cascade(w, h, narrow)
          case .scope: scope(w, h)
          case .cinema: cinema(w, h, narrow)
          default: EmptyView()
          }
        }
      }.frame(width: w, height: h).clipped()
        .animation(reduced ? nil : .smooth(duration: 0.20), value: showCuts)
        .animation(reduced ? nil : .smooth(duration: 0.22), value: focus)
        .onChange(of: shots.isPinned ? shots.reference : nil) {
          adjustments.pinChanged()
        }
    }
  }

  func tag(_ name: String, frame: ReelFrame, color: Color, compact: Bool) -> some View {
    HStack(spacing: 6) {
      Circle().fill(color).frame(width: 6, height: 6)
      Text(name).tracking(0.8).font(.system(size: 10, weight: .semibold))
      if !compact {
        Text(frame.label).font(.system(size: 11, weight: .medium, design: .monospaced))
      }
    }.lineLimit(1).minimumScaleFactor(0.75).foregroundStyle(.white)
      .padding(.horizontal, 9).padding(.vertical, 6)
      .background(.black.opacity(0.67), in: .rect(cornerRadius: 6))
  }

  func tile(
    _ f: ReelFrame, _ title: String, w: CGFloat, h: CGFloat,
    color: Color = .white, radius: CGFloat = 10, stroke: Bool = false
  ) -> some View {
    MotionFrame(art: f.art, frame: f.frame)
      .frame(width: max(1, w), height: max(1, h))
      .overlay(alignment: .topLeading) {
        if w > 65 && h > 42 {
          let inset: CGFloat = w > 180 && h > 100 ? 12 : 5
          let reserved: CGFloat = d != .tandem ? 0 : focus.pane != nil ? 88 : w < 185 ? 29 : 43
          tag(title, frame: f, color: color, compact: w - reserved < 181)
            .frame(maxWidth: max(1, w - reserved - 2 * inset), alignment: .leading)
            .padding(inset)
            #if os(macOS)
              .padding(.top, focus.fullWindow ? 25 : 0)
            #endif
        }
      }.clipShape(.rect(cornerRadius: radius))
      .overlay(
        RoundedRectangle(cornerRadius: radius).strokeBorder(
          stroke ? color : d.ink.opacity(0.10), lineWidth: stroke ? 1.3 : 0.6)
      )
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("\(title), \(f.name), \(f.label)")
  }
  @ViewBuilder func program(_ w: CGFloat, _ h: CGFloat) -> some View {
    if d == .tandem {
      tandemTile(.program, w, h)
    } else {
      tile(current, "PLAYHEAD", w: w, h: h, color: d.head)
        .contentShape(.rect)
        .onTapGesture(count: 2) { focus.toggle(.program) }
        .accessibilityAction(named: "Enlarge program") { focus.toggle(.program) }
    }
  }

  /// Let the second tap win before dispatching a seek. The corner controls sit
  /// beside the gesture surface so they never issue an accidental seek.
  func tandemImage(_ pane: MonitorPane, _ frame: ReelFrame, _ w: CGFloat, _ h: CGFloat)
    -> some View
  {
    let title = pane == .reference ? shots.label : pane.title.uppercased()
    let color = pane == .program ? d.head : pane == .reference ? accent : Color.white
    return tile(
      frame, title, w: w, h: h, color: color, radius: focus.fullWindow ? 0 : 9,
      stroke: pane == .reference && focus.pane == nil
    )
    .contentShape(.rect)
    .gesture(
      TapGesture(count: 2).exclusively(before: TapGesture()).onEnded { taps in
        switch taps {
        case .first: focus.toggle(pane)
        case .second: if pane != .program { seek(frame) }
        }
      }
    )
    .accessibilityAddTraits(.isButton)
    .accessibilityAction {
      if pane == .program { focus.toggle(pane) } else { seek(frame) }
    }
    .accessibilityHint(
      pane != .program
        ? "Go to this frame"
        : focus.pane == nil ? "Maximize playhead" : "Restore comparison")
  }

  @ViewBuilder func tandemTile(_ pane: MonitorPane, _ w: CGFloat, _ h: CGFloat) -> some View {
    if let frame = pane.image(in: shots) {
      let small = w < 185 || h < 105
      let hit: CGFloat = small ? 34 : 42
      tandemImage(pane, frame, w, h)
        .overlay(alignment: .topTrailing) {
          IconKey(
            "arrow.up.left.and.arrow.down.right", "Maximize " + pane.title,
            size: small ? 11 : 14, hit: hit
          ) { focus.toggle(pane) }
          .foregroundStyle(.white)
          .background { Circle().fill(.black.opacity(0.60)).padding(5) }
          .padding(small ? 0 : 5)
        }
    } else {
      jump(nil, pane.title, w, h)
    }
  }

  func maximized(_ pane: MonitorPane, _ w: CGFloat, _ h: CGFloat) -> some View {
    let portrait = d == .tandem && h > w * 0.7
    let fill = portrait && focus.fillPortrait
    let width = fill ? w : min(w, h * 16 / 9)
    let height = fill ? h : min(h, w * 9 / 16)
    return ZStack {
      if focus.fullWindow { Color.black.ignoresSafeArea() }
      if let frame = pane.image(in: shots) {
        tandemImage(pane, frame, width, height)
      } else {
        Text(pane == .outgoing ? "Start of sequence" : "End of sequence")
          .font(.headline).foregroundStyle(.secondary)
      }
    }
    .frame(width: focus.fullWindow ? w : width, height: focus.fullWindow ? h : height)
    .overlay(alignment: .topTrailing) {
      HStack(spacing: 0) {
        if d == .tandem {
          if portrait {
            IconKey(
              fill ? "arrow.down.right.and.arrow.up.left.circle" : "crop",
              fill ? "Fit entire frame" : "Fill portrait view with center crop", hit: 40
            ) {
              focus.fillPortrait.toggle()
            }
          }
          IconKey(
            focus.fullWindow ? "rectangle.bottomthird.inset.filled" : "viewfinder",
            focus.fullWindow ? "Show timeline" : "Fill window", hit: 40
          ) {
            if focus.fullWindow { focus.escape() } else { focus.toggleWindow() }
          }
          .keyboardShortcut(focus.fullWindow ? .cancelAction : nil)
        }
        IconKey("arrow.down.right.and.arrow.up.left", "Restore comparison", hit: 40) {
          if focus.fullWindow { focus = MonitorFocus() } else { focus.escape() }
        }.keyboardShortcut(focus.fullWindow ? nil : .cancelAction)
      }
      .foregroundStyle(.white).background(.black.opacity(0.66), in: .capsule)
      .padding(9)
    }
  }
  func jump(
    _ f: ReelFrame?, _ name: String, _ w: CGFloat, _ h: CGFloat,
    _ color: Color = .white, border: Bool = false
  ) -> some View {
    Button {
      if let f { seek(f) }
    } label: {
      if let f {
        tile(f, name, w: w, h: h, color: color, radius: 8, stroke: border)
      } else {
        RoundedRectangle(cornerRadius: 8).fill(d.ink.opacity(0.045))
          .frame(width: max(1, w), height: max(1, h))
          .overlay {
            Text(name == "OUT" ? "Start" : "End").font(.caption).foregroundStyle(.secondary)
          }
      }
    }.buttonStyle(.plain).disabled(f == nil)
      .help(f == nil ? "Sequence boundary" : "Go to " + (f?.label ?? ""))
  }

  @ViewBuilder func tandem(_ w: CGFloat, _ h: CGFloat, _ narrow: Bool) -> some View {
    if narrow || h > w * 0.7 {
      let margin: CGFloat = 7
      let above = min(w * 0.62, h * 0.65)
      let below = min(h - above - margin, w * 0.27)
      VStack(spacing: margin) {
        program(w, above)
        referenceRow(w, below)
      }
    } else {
      let gap: CGFloat = h < 190 ? 5 : 12
      let right = min(w * 0.37, max(130, h * 1.1))
      let left = min(w - right - gap, h * 1.95)
      let major = min(h, max(70, right * 0.60))
      let small = max(1, min(h - major - gap, right * 0.31))
      HStack(spacing: gap) {
        program(left, h)
        VStack(spacing: gap) {
          tandemTile(.reference, right, major)
          if small > 32 {
            HStack(spacing: gap) {
              tandemTile(.outgoing, (right - gap) / 2, small)
              tandemTile(.incoming, (right - gap) / 2, small)
            }
          }
        }
      }
    }
  }

  func referenceRow(_ w: CGFloat, _ h: CGFloat) -> some View {
    let gap: CGFloat = w < 500 ? 5 : 10
    let edge = (w - gap * 2) * 0.265
    return HStack(spacing: gap) {
      if d == .tandem {
        tandemTile(.outgoing, edge, h)
        tandemTile(.reference, w - gap * 2 - edge * 2, h)
        tandemTile(.incoming, edge, h)
      } else {
        jump(shots.outgoing, "OUT", edge, h)
        jump(second, shots.label, w - gap * 2 - edge * 2, h, accent, border: true)
        jump(shots.incoming, "IN", edge, h)
      }
    }
  }

  func balance(_ w: CGFloat, _ h: CGFloat, _ narrow: Bool) -> some View {
    let vertical = narrow || h > w * 0.7
    let size = max(1, (vertical ? h : w) - 6)
    let a = size * ratio
    let b = size - a
    let layout =
      vertical ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
    return layout {
      program(vertical ? w : a, vertical ? a : h)
      jump(second, shots.label, vertical ? w : b, vertical ? b : h, accent, border: true)
    }
    .overlay(alignment: .topLeading) {
      ZStack {
        Circle().fill(Color(hex: 0x15171b)).frame(width: 31, height: 31)
        Circle().strokeBorder(accent, lineWidth: 1.5).frame(width: 31, height: 31)
        Image(systemName: vertical ? "arrow.up.and.down" : "arrow.left.and.right")
          .font(.system(size: 13, weight: .bold)).foregroundStyle(accent)
      }
      .frame(width: 46, height: 46).contentShape(.rect)
      .gesture(
        DragGesture(minimumDistance: 0, coordinateSpace: .global).updating($savedRatio) {
          _, start, _ in
          if start == nil { start = ratio }
        }.onChanged { value in
          let delta = vertical ? value.translation.height : value.translation.width
          ratio = min(0.73, max(0.27, (savedRatio ?? 0.5) + delta / size))
        }.onEnded { _ in
          if abs(ratio - 0.5) < 0.025 { ratio = 0.5 }
        }
      )
      .accessibilityElement().accessibilityLabel("Picture balance")
      .accessibilityValue("\(Int(ratio*100)) percent")
      .accessibilityAdjustableAction { direction in
        ratio = max(0.27, min(0.73, ratio + (direction == .increment ? 0.05 : -0.05)))
      }
      .position(x: vertical ? w / 2 : a + 3, y: vertical ? a + 3 : h / 2)
    }
  }

  @ViewBuilder func neighbor(
    _ pane: MonitorPane, _ frame: ReelFrame?, _ skimming: Bool, _ w: CGFloat, _ h: CGFloat
  ) -> some View {
    if d == .tandem {
      tandemTile(pane, w, h)
    } else {
      jump(
        frame, skimming ? shots.label : pane.title, w, h, skimming ? accent : .white,
        border: skimming)
    }
  }

  @ViewBuilder func neighbors(_ w: CGFloat, _ h: CGFloat, _ narrow: Bool, expanded: Bool)
    -> some View
  {
    let showReference = !expanded && (shots.preview != nil || shots.isPinned)
    let leftSkim = showReference && second.time < current.time
    let rightSkim = showReference && !leftSkim
    let left = leftSkim ? second : shots.outgoing
    let right = rightSkim ? second : shots.incoming
    let gap: CGFloat = narrow ? 6 : 12
    if narrow || h > w * 0.76 {
      let major = min(w * 0.62, (h - gap) * 0.61)
      let minor = min(h - gap - major, w * 0.32)
      VStack(spacing: gap) {
        program(w, major)
        HStack(spacing: gap) {
          neighbor(.outgoing, left, leftSkim, (w - gap) / 2, minor)
          neighbor(.incoming, right, rightSkim, (w - gap) / 2, minor)
        }
      }
    } else {
      let side = max(1, (w - 2 * gap) * (expanded ? 0.304 : 0.214))
      let mid = w - 2 * gap - 2 * side
      let sh = min(h, side * (expanded ? 0.76 : 0.82))
      HStack(spacing: gap) {
        neighbor(.outgoing, left, leftSkim, side, sh)
        program(mid, min(h, mid * 0.69))
        neighbor(.incoming, right, rightSkim, side, sh)
      }
    }
  }

  func shelf(_ w: CGFloat, _ h: CGFloat) -> some View {
    let layout = ShelfLayout(width: w, height: h)
    return VStack(spacing: layout.gap) {
      program(layout.span, layout.top).shadow(color: .black.opacity(0.12), radius: 5, y: 3)
      referenceRow(layout.span, layout.bottom)
    }
  }

  func galleryButton(_ i: Int, width: CGFloat, height: CGFloat) -> some View {
    let clip = clips[i]
    let start = clip.position
    let time = start + clip.frames / 2
    let f = ReelFrame(time, in: clips, preferring: i)
    let active = f.index == second.index
    return Button {
      pickReference(f)
    } label: {
      Miniature(art: f.art, frame: f.frame).frame(width: width, height: height)
        .overlay(alignment: .bottomLeading) {
          Text(String(format: "%02d", i + 1)).font(
            .system(size: 10, weight: .bold, design: .monospaced)
          )
          .padding(4).foregroundStyle(.white).background(
            .black.opacity(0.65), in: .rect(cornerRadius: 3)
          ).padding(4)
        }
        .clipShape(.rect(cornerRadius: 6))
        .overlay(
          RoundedRectangle(cornerRadius: 6).strokeBorder(active ? accent : .clear, lineWidth: 2))
    }.buttonStyle(.plain).accessibilityLabel("Compare with \(clip.title)")
      .accessibilityValue(active ? "Selected" : "")
  }

  @ViewBuilder func switcher(_ w: CGFloat, _ h: CGFloat, _ narrow: Bool) -> some View {
    if narrow || h > w * 0.74 || h < 170 {
      let gap: CGFloat = 6
      let railH = min(84, max(28, h * 0.15))
      let free = h - railH - gap * 2
      VStack(spacing: gap) {
        ScrollView(.horizontal) {
          LazyHStack(spacing: 5) {
            ForEach(clips.indices, id: \.self) { i in
              galleryButton(i, width: railH * 1.48, height: railH)
            }
          }
        }.scrollIndicators(.hidden).frame(width: w, height: railH)
        if h > 170 {
          program(w, free * 0.59)
          jump(second, shots.label, w, free * 0.41, accent, border: true)
        } else {
          HStack(spacing: gap) {
            program((w - gap) / 2, free + gap)
            jump(second, shots.label, (w - gap) / 2, free + gap, accent, border: true)
          }
        }

      }
    } else {
      let side = w * 0.324
      let gap: CGFloat = 8
      let hw = (side - gap * 2) / 3
      let hh = min((h - gap * 3) * 0.23, hw * 0.72)
      let bankH = hh * 2 + gap
      HStack(spacing: 12) {
        VStack(spacing: gap) {
          jump(second, shots.label, side, h - gap - bankH, accent, border: true)
          ScrollView {
            LazyVGrid(
              columns: Array(repeating: GridItem(.fixed(hw), spacing: gap), count: 3), spacing: gap
            ) {
              ForEach(clips.indices, id: \.self) { i in
                galleryButton(i, width: hw, height: hh)
              }
            }
          }.scrollIndicators(.hidden).frame(width: side, height: bankH)
        }
        program(w - side - 12, h)
      }
    }
  }

  func cascade(_ w: CGFloat, _ h: CGFloat, _ narrow: Bool) -> some View {
    let vertical = narrow || h > w * 0.74
    let mainW = vertical ? w : w * 0.606
    let mainH = min(h * (vertical ? 0.57 : 0.90), mainW * 0.63)
    let cardW = vertical ? min(w * 0.57, (h - mainH) * 1.32) : min(w * 0.222, h * 0.78)
    let cardH = min(cardW * 0.62, h * (vertical ? 0.32 : 0.58))
    let gap = vertical ? CGFloat(4) : 22
    let layout =
      vertical ? AnyLayout(VStackLayout(spacing: gap)) : AnyLayout(HStackLayout(spacing: gap))
    return layout {
      program(mainW, mainH)
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white, lineWidth: 4))
        .shadow(color: .black.opacity(0.13), radius: 10, y: 6)
      ZStack {
        if let outgoing = shots.outgoing {
          card(outgoing, "OUT", cardW, cardH).rotationEffect(.degrees(-8))
            .offset(x: -cardW * 0.23, y: -cardH * 0.14)
        }
        if let incoming = shots.incoming {
          card(incoming, "IN", cardW, cardH).rotationEffect(.degrees(8))
            .offset(x: cardW * 0.23, y: cardH * 0.14)
        }
        card(second, shots.label, cardW, cardH)
      }.frame(width: vertical ? w : w - mainW - gap, height: vertical ? h - mainH - gap : h)
    }
  }
  func card(_ frame: ReelFrame, _ text: String, _ w: CGFloat, _ h: CGFloat) -> some View {
    jump(frame, text, w, h, accent)
      .overlay(
        RoundedRectangle(cornerRadius: 9).stroke(.white, lineWidth: 4).allowsHitTesting(false)
      )
      .shadow(color: .black.opacity(0.24), radius: 9, y: 5)
  }
  func scope(_ w: CGFloat, _ h: CGFloat) -> some View {
    let half = max(1, (h - 4) * 0.5)
    let span = min(w, half * 3.56)
    return VStack(spacing: 4) {
      tile(current, "PLAYHEAD", w: span, h: half, color: d.head, radius: 2)
      jump(second, shots.label, span, half, accent)
    }
  }
  func cinema(_ w: CGFloat, _ h: CGFloat, _ narrow: Bool) -> some View {
    let width = min(w * (narrow ? 0.46 : 0.278), h * 1.42)
    return Color.clear.frame(width: w, height: h)
      .overlay(alignment: .topTrailing) {
        jump(second, shots.label, width, width * 0.5625, accent, border: true)
          .shadow(color: .black.opacity(0.32), radius: 11, y: 6).padding(.top, 8)
      }
  }
}
