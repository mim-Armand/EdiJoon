import SwiftUI

enum TimelineDesign: Int, CaseIterable, Identifiable {
  case glide, loupe, match, tide, slate, navigator, theatre, stagger, shuttle
  case tandem, balance, inset, triptych, wipe, shelf, portrait, switcher, detail, cascade, scope,
    cinema
  var id: Int { rawValue }
  static let original = Array(allCases.prefix(while: { $0 != .tandem }))
  static let paired = Array(allCases.dropFirst(original.count))
  var isPaired: Bool { id >= Self.tandem.rawValue }
  var group: [TimelineDesign] { isPaired ? Self.paired : Self.original }
  var position: Int { isPaired ? id - Self.tandem.rawValue : id }
  var number: String { String(format: "%02d", position + 1) }
  func adjacent(_ step: Int) -> Self {
    let count = group.count
    return group[(position + count + step % count) % count]
  }
  var timeProfile: Int { isPaired ? [0, 2, 6, 7, 3, 4, 5, 0, 8, 1, 6, 2][position] : id }
  var startsLayered: Bool {
    [.stagger, .tandem, .triptych, .wipe, .switcher, .cascade, .scope].contains(self)
  }
  var startsWithSound: Bool {
    [.tandem, .balance, .inset, .shelf, .portrait, .detail, .scope].contains(self)
  }
  enum BarPlacement { case abovePicture, aboveTracks, belowTracks }
  var barPlacement: BarPlacement {
    switch self {
    case .triptych, .shelf, .scope: .abovePicture
    case .navigator, .balance, .wipe, .switcher, .detail: .aboveTracks
    default: .belowTracks
    }
  }
  var immersive: Bool { self == .cinema || self == .theatre }

  var name: String { String(describing: self).capitalized }
  var light: Bool { [.loupe, .slate, .shelf, .cascade].contains(self) }
  var surface: Color {
    Color(
      hex: [
        0x141517, 0xe8e5df, 0x161819, 0x0c1d25, 0xf9f7f1, 0x14171f, 0x080909, 0x17161c, 0x101113,
        0x101217, 0x101417, 0x121822, 0x17151a, 0x101113, 0xeeeae2, 0x11181b, 0x15151b, 0x0e181b,
        0xf3efe9, 0x090a0d, 0x090a0a,
      ][id])
  }
  var ink: Color { light ? Color(hex: 0x20201e) : Color(hex: 0xf7f8fa) }
  var focus: Color {
    Color(
      hex: [
        0x56e3cc, 0x1355ce, 0xffb455, 0x85f0ee, 0xad4321, 0xaab8ff, 0xfff0ac, 0xe7b0fe, 0xdafa58,
        0x60e5cd, 0xffba66, 0xacbaff, 0xdbb6ff, 0xdef987, 0x17645f, 0x8de4ee, 0xb5b8ff, 0x6fe6bf,
        0x86402e, 0xfebf6d, 0xf6e3b9,
      ][id])
  }
  var head: Color { light ? Color(hex: 0xc44321) : Color(hex: 0xff685f) }
  var radius: CGFloat { [9, 3, 3, 6, 12, 5, 6, 8, 3, 7, 4, 9, 6, 5, 4, 10, 6, 4, 10, 3, 7][id] }
  var first: Int { [1, 0, 3, 2, 4, 5, 3, 1, 5, 1, 3, 2, 4, 0, 3, 1, 2, 4, 1, 3, 5][id] }
  var review: Int { [2, 1, 4, 1, 3, 4, 2, 3, 5, 2, 4, 1, 2, 1, 2, 2, 3, 3, 3, 2, 4][id] }
  var scale: Double {
    [
      1.22, 1.12, 1.42, 1.32, 1.0, 2.5, 1.12, 1.0, 1.85, 1.33, 1.64, 1.5, 1.14, 1.75, 1.34, 1.24,
      1.14, 2.18, 1.22, 1.3, 1.48,
    ][id]
  }
  var hint: String {
    [
      "Follow the hairline while both ends of the filmstrip stay visible.",
      "Check the frame in a round glass above a perforated strip.",
      "Compare the parked shot with the frame under your finger.",
      "Find a picture cut by its place on the waveform.",
      "Check the first and last image on a numbered shot card.",
      "Keep the entire edit above a magnified working range.",
      "Review footage without taking the picture out of view.",
      "Alternate shots between lanes to separate adjacent handles.",
      "Check the two frames on either side of the hairline.",
      "Keep a large program monitor beside the skim and both neighboring shots.",
      "Compare two shots at the same size. Drag their seam to change the balance.",
      "Drag the floating reference to a clear corner of the picture.",
      "Inspect the neighboring OUT and IN frames around the current picture.",
      "Move the comparison divider across the two frames.",
      "Use the shelf below the picture to check either side of the shot.",
      "Drag the vertical frame over the original. Tap the crop to check the original or the reference.",
      "Choose a reference from the contact sheet. A skim temporarily takes its place.",
      "Drag the focus box. Tap the magnified view to compare the original or the reference.",
      "Bring a neighboring card to the front to inspect its boundary frame.",
      "Compare two wide frames aligned vertically. Tap the lower frame to jump there.",
      "Maximize the main picture and tuck the comparison into a corner.",
    ][id]
  }
}

struct ReelFrame: Equatable {
  let art: Int
  let frame: Int
  let name: String
  let index: Int
  let time: Int
  init(_ projectFrame: Int, in clips: [Clip]) {
    var offset = 0
    let point = max(0, projectFrame)
    for (i, c) in clips.enumerated() {
      if point < offset + c.frames || i == clips.count - 1 {
        let local = min(point - offset, c.frames - 1)
        art = c.art
        name = c.title
        index = i
        frame = Int((c.sourceStart * Studio.fps).rounded()) + local
        time = offset + local
        return
      }
      offset += c.frames
    }
    preconditionFailure("An edit always has a shot")
  }
  var label: String { stamp(Double(time) / Studio.fps) }
}

struct TimelineMap {
  var viewport: TimeViewport
  var lens: TimeLens
  let frames: Int
  var width: CGFloat { lens.width }
  func x(_ frame: Double) -> CGFloat {
    lens.warp((frame / Double(frames) - viewport.offset) * width * viewport.zoom)
  }
  func frame(at x: CGFloat) -> Int {
    let fraction = viewport.offset + lens.unwarp(x) / max(1, width) / viewport.zoom
    return min(frames - 1, max(0, Int((Double(frames) * fraction + 1e-8).rounded(.down))))
  }
}

struct ShotSpan: Identifiable {
  let clip: Clip
  let index: Int
  let start: Int
  let left: CGFloat
  let right: CGFloat
  var width: CGFloat { max(0, right - left) }
  var id: Int { clip.id }
  var source: Int { Int((clip.sourceStart * Studio.fps).rounded()) }
  func gripX(_ viewWidth: CGFloat) -> CGFloat {
    let lo = max(0, left)
    let hi = min(right, viewWidth)
    return min(hi - 12, max(lo + 12, (lo + hi) / 2))
  }
}

extension TimelineMap {
  func spans(_ clips: [Clip]) -> [ShotSpan] {
    var start = 0
    return clips.enumerated().compactMap { i, c in
      defer { start += c.frames }
      let l = x(Double(start))
      let r = x(Double(start + c.frames))
      guard r > 0 && l < width else { return nil }
      return ShotSpan(clip: c, index: i, start: start, left: l, right: r)
    }
  }
}

struct ClipDrag: Equatable {
  let id: Int
  let revision: UInt64
  let origin: Int
  var target: Int
  var point: CGPoint
}

/// Review, navigation and edits are separate. During a skim only the lens moves.
@MainActor final class Skimmer: ObservableObject {
  @Published var viewport = TimeViewport()
  @Published var pointer: CGFloat?
  @Published private(set) var focus: CGFloat?
  @Published private(set) var strength = 0.0
  @Published var drag: ClipDrag?
  @Published var moveTool = false
  @Published var keys: [Int: Set<Int>] = [:]
  var reduced = false
  private var animation: Task<Void, Never>?
  private var inertia: Task<Void, Never>?
  private var initialFocus: CGFloat = 0
  private var lastWidth: CGFloat = 0
  private var staged: (frame: Int, revision: UInt64)?
  deinit {
    animation?.cancel()
    inertia?.cancel()
  }

  func map(_ studio: Studio, _ d: TimelineDesign, width: CGFloat) -> TimelineMap {
    TimelineMap(
      viewport: viewport,
      lens: TimeLens(
        width: max(1, width), focus: focus, strength: strength, profile: d.timeProfile),
      frames: max(1, Int((studio.duration * Studio.fps).rounded())))
  }
  func setUp(
    _ studio: Studio, design d: TimelineDesign, width: CGFloat, reviewing: Bool,
    selectSample: Bool = true
  ) {
    stop()
    moveTool = false
    let demo = selectSample && studio.revision == 0
    if demo, let i = studio.clips.firstIndex(where: { $0.art == d.first }) {
      studio.select(i)
    }
    let anchor = studio.time / studio.duration
    let magnification =
      width < 650
      ? (d.isPaired ? min(2.4, max(1.8, d.scale * 1.3)) : max(2.45, d.scale * 1.4)) : d.scale
    viewport = TimeViewport()
    viewport.magnify(magnification, at: anchor)
    let i = studio.clips.firstIndex(where: { $0.art == d.review }) ?? studio.selected
    let skim =
      (studio.start(i) + studio.clips[i].duration * (d == .shuttle ? 0.80 : 0.55)) / studio.duration
    center(demo ? (anchor + skim) / 2 : anchor)
    if reviewing {
      let x = min(width - 5, max(5, (skim - viewport.offset) * viewport.zoom * width))
      pointer = x
      focus = x
      initialFocus = x
      strength = 1
    }
  }
  func follow(_ studio: Studio) {
    guard pointer == nil, drag == nil else { return }
    let centerFrame = (Double(studio.playheadFrame) + 0.5) / (studio.duration * Studio.fps)
    if centerFrame < viewport.offset || centerFrame >= viewport.offset + 1 / viewport.zoom {
      center(centerFrame)
    }
  }
  func center(_ fraction: Double) {
    viewport.offset = min(1 - 1 / viewport.zoom, max(0, fraction - 0.5 / viewport.zoom))
  }
  func zoom(_ scale: Double, at anchor: Double = 0.5) {
    stop()
    viewport.magnify(scale, at: anchor)
  }
  func stop() {
    inertia?.cancel()
    animation?.cancel()
    if pointer != nil { pointer = nil }
    if focus != nil { focus = nil }
    if strength != 0 { strength = 0 }
    if drag != nil { drag = nil }
    staged = nil
  }
  func setStrength(_ target: Double) {
    animation?.cancel()
    let start = strength
    if reduced || abs(start - target) < 0.001 {
      strength = target
      if target == 0 { focus = nil }
      return
    }
    animation = Task { [weak self] in
      let clock = ContinuousClock()
      let began = clock.now
      while !Task.isCancelled {
        let dt = (clock.now - began).components
        let fraction = min(1, (Double(dt.seconds) + Double(dt.attoseconds) / 1e18) / 0.16)
        self?.strength = start + (target - start) * (1 - pow(1 - fraction, 3))
        if fraction >= 1 {
          if target == 0 { self?.focus = nil }
          return
        }
        try? await Task.sleep(for: .milliseconds(10))
      }
    }
  }
  func coast(_ speed: CGFloat, width: CGFloat) {
    inertia?.cancel()
    guard !reduced, abs(speed) > 40, width > 0 else { return }
    inertia = Task { [weak self] in
      var velocity = max(-5, min(5, speed / width))
      let clock = ContinuousClock()
      var last = clock.now
      while abs(velocity) > 0.018 && !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(12)) } catch { return }
        let now = clock.now
        let elapsed = (now - last).components
        last = now
        let dt = min(0.06, Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
        guard let self else { return }
        let old = self.viewport
        self.viewport.pan(velocity * dt)
        if old == self.viewport { return }
        velocity *= exp(-6.5 * dt)
      }
    }
  }
  func mark(_ clip: Clip, at local: Int) {
    if keys[clip.art, default: []].contains(local) {
      keys[clip.art]?.remove(local)
    } else {
      keys[clip.art, default: []].insert(local)
    }
  }
  func handle(_ event: TimelineEvent, studio: Studio, design d: TimelineDesign, size: CGSize) {
    let w = size.width
    guard w > 0, size.height > 0 else { return }
    let scale = map(studio, d, width: w)
    let bounds = CGRect(origin: .zero, size: size)
    switch event {
    case .hover(let pt):
      guard drag == nil, !moveTool, bounds.contains(pt) else { return }
      inertia?.cancel()
      let px = pt.x
      if pointer == nil || lastWidth != w {
        // Anchor the first touch. Small moves travel at magnified speed. Larger
        // sweeps follow the pointer and can still reach both project ends.
        initialFocus = px
        lastWidth = w
        focus = px
        setStrength(1)
      }
      let band = min(105, w * 0.15)
      // Regain fine control after a fast sweep without jumping to a different frame.
      if let last = pointer, abs(last - initialFocus) >= band * 1.8, abs(px - last) < 6 {
        initialFocus = last
      }
      let delta = px - initialFocus
      let u = min(1, max(0, (abs(delta) - band * 0.4) / (band * 1.4)))
      focus = initialFocus + delta * u * u * (3 - 2 * u)
      pointer = px
    case .leave:
      pointer = nil
      if drag == nil { setStrength(0) }
    case .stage(let pt):
      staged = (scale.frame(at: pt.x), studio.revision)
    case .unstage:
      staged = nil
    case .commit(let pt):
      defer { staged = nil }
      guard drag == nil, bounds.contains(pt) else { return }
      inertia?.cancel()
      guard let staged, staged.revision == studio.revision else { return }
      let frame = staged.frame
      studio.playing = false
      studio.seek(Double(frame) / Studio.fps)
    case .pan(let dx):
      if studio.playing { studio.playing = false }
      stop()
      viewport.pan(dx / w)
    case .coast(let speed):
      coast(speed, width: w)
    case .zoom(let factor, let x):
      if studio.playing { studio.playing = false }
      let underPointer = viewport.offset + scale.lens.unwarp(x) / (w * viewport.zoom)
      zoom(factor, at: x / w)
      viewport.offset = min(1 - 1 / viewport.zoom, max(0, underPointer - x / (w * viewport.zoom)))
    case .reorderStart(let pt):
      guard bounds.contains(pt) else { return }
      let i = ReelFrame(scale.frame(at: pt.x), in: studio.clips).index
      inertia?.cancel()
      animation?.cancel()
      studio.playing = false
      pointer = nil
      drag = ClipDrag(
        id: studio.clips[i].id, revision: studio.revision, origin: i, target: i, point: pt)
    case .reorderDrag(let pt):
      guard var d = drag else { return }
      d.point = pt
      d.target = ReelFrame(scale.frame(at: pt.x), in: studio.clips).index
      drag = d
    case .reorderEnd(let location):
      defer {
        drag = nil
        setStrength(0)
      }
      guard let d = drag, d.revision == studio.revision, let pt = location, bounds.contains(pt)
      else { return }
      let target = ReelFrame(scale.frame(at: pt.x), in: studio.clips).index
      if target != d.origin { studio.reorder(id: d.id, to: target) }
    }
  }
}
