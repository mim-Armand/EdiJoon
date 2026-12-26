import AVFoundation
import SwiftUI

/// Follow the visible cuts, including the point at which a covered shot resumes.
struct ShotComparison {
  let picture: ReelFrame
  let preview: ReelFrame?
  let outgoing: ReelFrame?
  let incoming: ReelFrame?
  let reference: ReelFrame
  let isPinned: Bool
  private var lowerLayer: Int?
  var candidate: ReelFrame { preview ?? reference }
  var label: String {
    if preview != nil { return "SKIM" }
    if isPinned { return "PINNED" }
    return lowerLayer.map { "V\($0 + 1) BELOW" } ?? "REFERENCE"
  }

  init(
    clips: [Clip], playhead: Int, preview: ReelFrame?, pin: Int?, pinIndex: Int? = nil,
    program: [ProgramSpan]? = nil, lookup: TimelineIndex? = nil, playing: Bool = false
  ) {
    let index = lookup ?? TimelineIndex(clips)
    picture = ReelFrame(playhead, in: clips, lookup: index)
    self.preview = preview
    let runs = program ?? clips.programSpans
    let point = picture.time
    var lo = 0
    var hi = runs.count
    while lo < hi {
      let mid = (lo + hi) / 2
      if runs[mid].end <= point { lo = mid + 1 } else { hi = mid }
    }
    let previous = runs.prefix(lo).last { $0.index != nil }
    let next = runs.dropFirst(lo + 1).first { $0.index != nil }
    func still(_ t: Int, _ i: Int?) -> ReelFrame {
      ReelFrame(t, in: clips, preferring: i, lookup: index)
    }
    outgoing = previous.map { still($0.end - 1, $0.index) }
    incoming = next.map { still($0.start, $0.index) }
    func lowerPicture(_ picture: ReelFrame) -> Int? {
      guard clips.indices.contains(picture.index), picture.hasVideo else { return nil }
      for lane in (0..<clips[picture.index].layer).reversed() {
        if let i = index.hit(point, in: clips, layer: lane), clips[i].hasVideo,
          !clips[i].trackHidden
        {
          return i
        }
      }
      return nil
    }
    if let pin {
      reference = still(pin, pinIndex)
    } else if let base = lowerPicture(picture) {
      lowerLayer = clips[base].layer
      // Limit secondary decode work to about five previews per second at any frame rate.
      let step = playing && picture.media != nil ? max(1, Int((picture.rate.fps / 5).rounded())) : 1
      reference = still(max(clips[base].position, point / step * step), base)
    } else if let other = next ?? previous {
      reference = still((other.start + other.end) / 2, other.index)
    } else if picture.media != nil {
      reference = still(clips[picture.index].position, picture.index)
    } else {
      reference = picture
    }
    isPinned = pin != nil
  }
}

/// Only the two live viewers participate in focus, menus and shortcuts.
/// OUT and IN are direct jumps to neighboring cut boundaries.
enum MonitorPane: CaseIterable, Hashable {
  case program, reference

  var title: String {
    switch self {
    case .program: "playhead"
    case .reference: "reference"
    }
  }

  func image(in shots: ShotComparison) -> ReelFrame {
    switch self {
    case .program: shots.picture
    case .reference: shots.candidate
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

struct PairedMonitor: View {
  @AppStorage("editor.referenceShare") private var share = 0.37
  private var referenceFraction: CGFloat { min(0.49, max(0.25, share)) }
  let d: TimelineDesign
  let shots: ShotComparison
  var studio: Studio?
  var livePlayer: AVPlayer?
  var canvas: CGSize?
  let showCuts: Bool
  @Binding var focus: MonitorFocus
  let placing: Bool
  var precision: (out: ReelFrame?, incoming: ReelFrame?)?
  let seek: (ReelFrame) -> Void
  @Environment(\.accessibilityReduceMotion) private var reduced
  private var accent: Color { d.focus }

  var body: some View {
    GeometryReader { g in
      let w = g.size.width
      let h = g.size.height
      let narrow = w < 650 && h > 175
      Group {
        if let precision {
          let portrait = (canvas?.height ?? 9) > (canvas?.width ?? 16)
          let ratio = portrait ? CGFloat(9.0 / 16) : CGFloat(16.0 / 9)
          if let left = precision.out, let right = precision.incoming {
            if h > w * 0.72 && !portrait {
              let height = max(1, (h - 8) / 2)
              VStack(spacing: 8) {
                edgeTile(left, "OUT", w, height)
                edgeTile(right, "IN", w, height)
              }
            } else {
              let width = max(1, (w - 8) / 2)
              HStack(spacing: 8) {
                edgeTile(left, "OUT", width, min(h, width / ratio))
                edgeTile(right, "IN", width, min(h, width / ratio))
              }
            }
          } else if let frame = precision.out ?? precision.incoming {
            edgeTile(
              frame, precision.out == nil ? "IN" : "OUT", min(w, h * ratio), min(h, w / ratio))
          }
        } else if let pane = focus.pane {
          maximized(pane, w, h)
        } else if showCuts {
          neighbors(w, h, narrow)
        } else {
          tandem(w, h, narrow)
        }
      }.frame(width: w, height: h).clipped()
        .animation(reduced ? nil : .smooth(duration: 0.20), value: showCuts)
        .animation(reduced ? nil : .smooth(duration: 0.22), value: focus)
    }
  }

  private func edgeTile(_ frame: ReelFrame, _ title: String, _ width: CGFloat, _ height: CGFloat)
    -> some View
  {
    tile(frame, title, w: width, h: height, color: accent, stroke: true)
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
    color: Color = .white, radius: CGFloat = 10, stroke: Bool = false, reserved: CGFloat = 0,
    program: Bool = false
  ) -> some View {
    ZStack {
      if program, let livePlayer, f.hasVideo || studio?.needsCompositing == true {
        PlaybackSurface(player: livePlayer).background(.black).allowsHitTesting(false)
      } else if program, let studio, studio.needsCompositing {
        Color.black
        CompositePreview(studio: studio, frame: f.time).aspectRatio(
          studio.pictureCanvas, contentMode: .fit)
      } else if program, let canvas, f.hasVideo && f.media != nil {
        Color.black
        MediaPicture(frame: f, quality: .viewer)
          .aspectRatio(canvas, contentMode: .fit)
      } else {
        MediaPicture(
          frame: f, quality: program || focus.pane != nil ? .viewer : .preview,
          trackingEdge: precision != nil)
      }
    }
    .frame(width: max(1, w), height: max(1, h))
    .overlay(alignment: .topLeading) {
      if w > 65 && h > 42 {
        let inset: CGFloat = w > 180 && h > 100 ? 12 : 5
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
  /// Let the second tap win before dispatching a seek. The corner controls sit
  /// beside the gesture surface so they never issue an accidental seek.
  func tandemImage(_ pane: MonitorPane, _ w: CGFloat, _ h: CGFloat)
    -> some View
  {
    let frame = pane.image(in: shots)
    let title = pane == .reference ? shots.label : pane.title.uppercased()
    let color = pane == .program ? d.head : accent
    let reserved: CGFloat = focus.pane != nil ? 128 : w < 185 ? 29 : 43
    return tile(
      frame, title, w: w, h: h, color: color, radius: focus.fullWindow ? 0 : 9,
      stroke: pane == .reference && focus.pane == nil, reserved: reserved, program: pane == .program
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

  func tandemTile(_ pane: MonitorPane, _ w: CGFloat, _ h: CGFloat) -> some View {
    let small = w < 185 || h < 105
    let hit: CGFloat = small ? 34 : 42
    return tandemImage(pane, w, h)
      .overlay(alignment: .topTrailing) {
        IconKey(
          "arrow.up.left.and.arrow.down.right", "Maximize " + pane.title,
          size: small ? 11 : 14, hit: hit
        ) { focus.toggle(pane) }
        .foregroundStyle(.white)
        .background { Circle().fill(.black.opacity(0.60)).padding(5) }
        .padding(small ? 0 : 5)
      }
  }

  func maximized(_ pane: MonitorPane, _ w: CGFloat, _ h: CGFloat) -> some View {
    let portrait = h > w * 0.7
    let fill = portrait && focus.fillPortrait
    let width = fill ? w : min(w, h * 16 / 9)
    let height = fill ? h : min(h, w * 9 / 16)
    return ZStack {
      if focus.fullWindow { Color.black.ignoresSafeArea() }
      tandemImage(pane, width, height)
    }
    .frame(width: focus.fullWindow ? w : width, height: focus.fullWindow ? h : height)
    .overlay(alignment: .topTrailing) {
      HStack(spacing: 0) {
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
        IconKey("arrow.down.right.and.arrow.up.left", "Restore comparison", hit: 40) {
          focus = MonitorFocus()
        }.keyboardShortcut(focus.fullWindow || placing ? nil : .cancelAction)
      }
      .foregroundStyle(.white).background(.black.opacity(0.66), in: .capsule)
      .padding(9)
    }
  }
  func jump(
    _ f: ReelFrame?, _ name: String, _ w: CGFloat, _ h: CGFloat
  ) -> some View {
    Button {
      if let f { seek(f) }
    } label: {
      if let f {
        tile(f, name, w: w, h: h, radius: 8)
          .contentShape(.rect)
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
      let above = min(w * 9 / 16, h * (1.02 - referenceFraction))
      let below = min(h - above - margin, w * 0.27)
      VStack(spacing: margin) {
        tandemTile(.program, w, above)
        referenceRow(w, below)
      }
    } else {
      let gap: CGFloat = h < 190 ? 5 : 12
      let right = min(w * referenceFraction, max(130, h * 1.1))
      let left = min(w - right - gap, h * 1.95)
      let major = min(h, max(70, right * 0.60))
      let small = max(1, min(h - major - gap, right * 0.31))
      HStack(spacing: gap) {
        tandemTile(.program, left, h)
        VStack(spacing: gap) {
          tandemTile(.reference, right, major)
          if small > 32 {
            HStack(spacing: gap) {
              jump(shots.outgoing, "OUT", (right - gap) / 2, small)
              jump(shots.incoming, "IN", (right - gap) / 2, small)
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
      jump(shots.outgoing, "OUT", edge, h)
      tandemTile(.reference, w - gap * 2 - edge * 2, h)
      jump(shots.incoming, "IN", edge, h)
    }
  }

  @ViewBuilder func neighbors(_ w: CGFloat, _ h: CGFloat, _ narrow: Bool) -> some View {
    let gap: CGFloat = narrow ? 6 : 12
    if narrow || h > w * 0.76 {
      let major = min(w * 0.62, (h - gap) * 0.61)
      let minor = min(h - gap - major, w * 0.32)
      VStack(spacing: gap) {
        tandemTile(.program, w, major)
        HStack(spacing: gap) {
          jump(shots.outgoing, "OUT", (w - gap) / 2, minor)
          jump(shots.incoming, "IN", (w - gap) / 2, minor)
        }
      }
    } else {
      let side = max(1, (w - 2 * gap) * 0.304)
      let mid = w - 2 * gap - 2 * side
      let sh = min(h, side * 0.76)
      HStack(spacing: gap) {
        jump(shots.outgoing, "OUT", side, sh)
        tandemTile(.program, mid, min(h, mid * 0.69))
        jump(shots.incoming, "IN", side, sh)
      }
    }
  }
}
