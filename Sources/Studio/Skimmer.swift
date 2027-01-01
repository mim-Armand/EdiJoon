import SwiftUI

/// Tandem geometry, palette and first-launch framing.
enum TimelineDesign: CaseIterable {
  case tandem
  var timeProfile: Int { 0 }
  var surface: Color { Color(hex: 0x101217) }
  var ink: Color { Color(hex: 0xf7f8fa) }
  var focus: Color { Color(hex: 0x60e5cd) }
  var head: Color { Color(hex: 0xff685f) }
  var radius: CGFloat { 7 }
  var first: Int { 1 }
  var review: Int { 2 }
  var scale: Double { 1.33 }
}

struct ReelFrame: Equatable {
  let media: MediaSource?
  let hasVideo: Bool
  let rate: FrameRate
  let art: Int
  let frame: Int
  let name: String
  let look: VideoLook
  let index: Int
  let time: Int
  init(
    _ projectFrame: Int, in clips: [Clip], skimLayer: Int?, kind: TrackKind? = nil,
    lookup: TimelineIndex? = nil
  ) {
    let hit = skimLayer.flatMap { layer -> Int? in
      if let lookup {
        guard let i = lookup.hit(projectFrame, in: clips, layer: layer) else { return nil }
        if kind == .video && !clips[i].hasVideo || kind == .audio && !clips[i].hasAudio {
          return nil
        }
        return i
      }
      return clips.shot(at: projectFrame, layer: layer, kind: kind)
    }
    self.init(projectFrame, in: clips, preferring: hit, lookup: lookup)
  }

  init(
    _ projectFrame: Int, in clips: [Clip], preferring preferred: Int? = nil,
    lookup: TimelineIndex? = nil
  ) {
    rate = clips.first?.rate ?? .standard
    let end = lookup?.end ?? clips.reduce(0) { max($0, $1.end) }
    let point = max(0, min(projectFrame, end - 1))
    time = point
    let hit = preferred.flatMap {
      clips.indices.contains($0) && clips[$0].contains(point) ? $0 : nil
    }
    guard let i = hit ?? (lookup == nil ? clips.shot(at: point) : lookup?.shot(point, in: clips))
    else {
      media = nil
      hasVideo = false
      art = -1
      index = -1
      frame = 0
      look = .original
      name = "Gap"
      return
    }
    let c = clips[i]
    media = c.media
    hasVideo = c.hasVideo
    art = c.art
    name = c.title
    look = c.look
    index = i
    frame = c.sourceOffset + point - c.position
  }
  var label: String { stamp(Double(time) / rate.fps, rate: rate) }
}

struct TimelineMap: Equatable {
  var viewport: TimeViewport
  var lens: TimeLens
  let frames: Int
  var rate: FrameRate = .standard
  var width: CGFloat { lens.width }
  func x(_ frame: Double) -> CGFloat {
    lens.warp((frame / Double(frames) - viewport.offset) * width * viewport.zoom)
  }
  func frame(at x: CGFloat) -> Int {
    let fraction = viewport.offset + lens.unwarp(x) / max(1, width) / viewport.zoom
    return min(frames - 1, max(0, Int((Double(frames) * fraction + 1e-8).rounded(.down))))
  }
}

struct ShotSpan: Identifiable, Equatable {
  let clip: Clip
  let index: Int
  let start: Int
  let left: CGFloat
  let right: CGFloat
  var width: CGFloat { max(0, right - left) }
  var id: Int { clip.id }
  var renderID: String { "\(id)/\(start)" }
  var source: Int { clip.sourceOffset }
  func gripX(_ viewWidth: CGFloat) -> CGFloat {
    let lo = max(0, left)
    let hi = min(right, viewWidth)
    return min(hi - 12, max(lo + 12, (lo + hi) / 2))
  }
}

extension TimelineMap {
  // Include both touching clips at a boundary. The final pixel test excludes
  // fully hidden shots and retains fractional frames at high zoom.
  var visibleFrames: ClosedRange<Int> {
    let first = Int(floor(Double(frames) * viewport.offset))
    let last = Int(ceil(Double(frames) * (viewport.offset + 1 / viewport.zoom)))
    return first...last
  }

  /// A collapsed view shows just what plays. Keep the actual clip index so
  /// moving or selecting a visible fragment still addresses the whole shot.
  func spans(_ clips: [Clip], program: [ProgramSpan]) -> [ShotSpan] {
    let range = visibleFrames
    let first = program.firstIndexAtOrAbove(range.lowerBound) { $0.end }
    return program[first...].prefix(while: { $0.start <= range.upperBound }).compactMap { run in
      guard let i = run.index else { return nil }
      let left = x(Double(run.start))
      let right = x(Double(run.end))
      guard right > 0 && left < width else { return nil }
      let c = clips[i]
      let part = Clip(
        id: c.id, art: c.art, title: c.title, duration: Double(run.end - run.start) / c.rate.fps,
        gain: c.gain, sourceStart: c.sourceStart + Double(run.start - c.position) / c.rate.fps,
        position: run.start, layer: c.layer, look: c.look, sourceFrames: c.sourceFrames,
        media: c.media, rate: c.rate)
      return ShotSpan(clip: part, index: i, start: run.start, left: left, right: right)
    }
  }

  func spans(_ clips: [Clip]) -> [ShotSpan] {
    spans(clips, indices: clips.indices)
  }

  func spans(_ clips: [Clip], indices: some Sequence<Int>) -> [ShotSpan] {
    indices.compactMap { i in
      let c = clips[i]
      let start = c.position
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
  var grabOffset = 0
  var drop: LayerDrop?
}

/// Only the floating placement preview needs every cursor sample. The rail
/// itself just dims the source and highlights the destination lane.
@MainActor final class ClipMotion: ObservableObject {
  @Published fileprivate(set) var value: ClipDrag?
}

enum TrackKind: Equatable { case video, audio }

struct TrackRow: Equatable {
  let kind: TrackKind
  let layer: Int?  // nil addresses the combined row

  // A muted upper shot must not mask the only audible contributor in a mix.
  // Explicit rows remain addressable even when muted.
  func target(at frame: Int, in clips: [Clip], lookup: TimelineIndex? = nil) -> Int? {
    (lookup ?? TimelineIndex(clips)).target(self, at: frame, in: clips)
  }
}

enum RangeEdge: Equatable { case start, end }

/// The anchor and the inclusive pointer frame belong to a single clip. Store
/// the result as a half-open project range, just like the edit engine.
struct ClipRange: Equatable {
  let projectID: UUID
  let id: Int
  let index: Int
  let revision: UInt64
  let kind: TrackKind
  let layer: Int
  let limits: Range<Int>
  private(set) var anchor: Int
  var tip: Int
  var frames: Range<Int> { min(anchor, tip)..<(max(anchor, tip) + 1) }
  var rowName: String { (kind == .audio ? "A" : "V") + String(layer + 1) }

  func frame(_ edge: RangeEdge) -> Int {
    edge == .start ? frames.lowerBound : frames.upperBound - 1
  }

  mutating func adjust(_ edge: RangeEdge, to frame: Int) {
    // Re-anchor at the opposite endpoint, including for reverse drags.
    // A handle stops at a one-frame selection instead of swapping sides.
    let fixed = self.frame(edge == .start ? .end : .start)
    let next =
      edge == .start
      ? min(fixed, max(limits.lowerBound, frame))
      : max(fixed, min(limits.upperBound - 1, frame))
    guard next != self.frame(edge) else { return }
    anchor = fixed
    tip = next
  }

  init?(index: Int, frames: Range<Int>, kind: TrackKind, studio: Studio) {
    guard studio.clips.indices.contains(index), !frames.isEmpty else { return nil }
    let clip = studio.clips[index]
    guard clip.interval.clamped(to: frames) == frames,
      kind == .video ? clip.hasVideo : clip.hasAudio
    else { return nil }
    projectID = studio.projectID
    revision = studio.revision
    self.index = index
    self.kind = kind
    id = clip.id
    layer = clip.layer
    limits = clip.interval
    anchor = frames.lowerBound
    tip = frames.upperBound - 1
  }

  init?(point: CGPoint, layout: RailLayout, map: TimelineMap, studio: Studio) {
    guard (0..<layout.width).contains(point.x), let row = layout.row(at: point.y) else {
      return nil
    }
    let frame = map.frame(at: point.x)
    guard let i = studio.lookup.target(row, at: frame, in: studio.clips) else { return nil }
    let clip = studio.clips[i]
    projectID = studio.projectID
    index = i
    id = clip.id
    revision = studio.revision
    kind = row.kind
    layer = clip.layer
    if row.kind == .video && row.layer == nil,
      let part = studio.program.first(where: { $0.start <= frame && frame < $0.end })
    {
      limits = part.start..<part.end
    } else {
      limits = clip.position..<clip.end
    }
    anchor = frame
    tip = frame
  }

  func valid(in studio: Studio) -> Bool {
    projectID == studio.projectID && revision == studio.revision
      && studio.clips.indices.contains(index)
      && studio.clips[index].id == id
  }
}

/// Only the overlay and its duration readout subscribe to range motion.
/// Dragging across many pixels within one project frame produces no redraw.
@MainActor final class RangeSelection: ObservableObject {
  @Published private(set) var value: ClipRange?
  private var previous: ClipRange?
  @Published private var mapping: TimelineMap?
  private var resize: (edge: RangeEdge, offset: CGFloat)?
  var active: Bool { mapping != nil }
  var activeEdge: RangeEdge? { resize?.edge }

  func begin(_ range: ClipRange, map: TimelineMap) {
    previous = value
    resize = nil
    mapping = map
    value = range
  }

  func beginResize(_ edge: RangeEdge, at x: CGFloat, map: TimelineMap, studio: Studio) {
    guard !active, let range = value, range.valid(in: studio) else { return }
    previous = range
    // Grips have larger touch targets than the gold frame boundaries. Keep
    // the press offset from the selected frame center to avoid a first jump.
    resize = (edge, map.x(Double(range.frame(edge)) + 0.5) - x)
    mapping = map
  }

  func nudge(_ edge: RangeEdge, by frames: Int, studio: Studio) {
    guard !active, var range = value, range.valid(in: studio) else { return }
    studio.playing = false
    range.adjust(edge, to: range.frame(edge) + frames)
    if range != value { value = range }
  }

  func update(_ x: CGFloat) {
    guard let mapping, var range = value else { return }
    if let resize {
      // An off-center grip must still reach the first and last visible frames.
      let projected = x <= 0 || x >= mapping.width.nextDown ? x : x + resize.offset
      range.adjust(resize.edge, to: mapping.frame(at: projected))
      if range != value { value = range }
      return
    }
    let frame = min(range.limits.upperBound - 1, max(range.limits.lowerBound, mapping.frame(at: x)))
    guard frame != range.tip else { return }
    range.tip = frame
    value = range
  }

  func finish(_ point: CGPoint?, studio: Studio) {
    guard active else { return }
    defer {
      resize = nil
      mapping = nil
      previous = nil
    }
    guard let point, value?.valid(in: studio) == true else {
      value = previous?.valid(in: studio) == true ? previous : nil
      return
    }
    update(point.x)
    if let value { studio.targetClip(value.index) }
  }

  func clear() {
    resize = nil
    if active { mapping = nil }
    previous = nil
    if value != nil { value = nil }
  }
}

/// The drag proposal is also the preview. Never ripple, replace, or teleport
/// a colliding shot to an unrelated gap elsewhere on the track.
struct LayerDrop: Equatable {
  let layer: Int
  let position: Int
  let allowed: Bool
  let guide: Int?

  @MainActor init?(
    drag: ClipDrag, point: CGPoint, layout: RailLayout, scale: TimelineMap, studio: Studio,
    skim: Skimmer
  ) {
    guard drag.revision == studio.revision, studio.clips.indices.contains(drag.origin),
      (0..<layout.width).contains(point.x)
    else { return nil }
    let clip = studio.clips[drag.origin]
    guard clip.id == drag.id else { return nil }
    let lane: Int
    if clip.hasVideo {
      guard point.y >= layout.ruler, point.y < layout.videoEnd else { return nil }
      lane = layout.layer(at: point.y) ?? clip.layer
    } else {
      guard let audio = layout.audioRow(at: point.y) else { return nil }
      lane = layout.splitAudio ? audio : clip.layer
    }
    layer = lane
    let cursor = scale.frame(at: point.x)
    let desired = max(0, cursor - drag.grabOffset)
    if desired == clip.position && lane == clip.layer {
      position = desired
      allowed = true
      guide = nil
    } else {
      let target = skim.snappedPlacement(
        at: desired, length: clip.frames, layer: lane, map: scale, studio: studio,
        excluding: studio.sceneIDs(containing: clip.id), cursor: cursor)
      position = target.position
      allowed =
        target.allowed && studio.unlocked(clip.layer)
        && studio.accepts(lane, video: clip.hasVideo, audio: clip.hasAudio)
        && (studio.editing.items[clip.id]?.group == nil
          || studio.canPlace(id: clip.id, layer: lane, at: target.position))
      guide = target.guide
    }
  }
}

/// Review, navigation and edits are separate. During a skim only the lens moves.
@MainActor final class Skimmer: ObservableObject {
  let selection = RangeSelection()
  @Published private(set) var audioFocus: Int?
  @Published private(set) var hasRange = false
  @Published var viewport = TimeViewport()
  @Published var pointer: CGFloat?
  @Published private(set) var skimLayer: Int?
  @Published private(set) var skimKind: TrackKind?
  @Published private(set) var focus: CGFloat?
  @Published var lensScale = 1.0
  @Published private(set) var strength = 0.0
  let motion = ClipMotion()
  private(set) var drag: ClipDrag? {
    get { motion.value }
    set {
      guard newValue != motion.value else { return }
      if newValue?.id != motion.value?.id || newValue?.drop?.layer != motion.value?.drop?.layer
        || newValue?.drop == nil
      {
        objectWillChange.send()
      }
      motion.value = newValue
    }
  }
  @Published var moveTool = false
  @Published var snapping = true
  @Published var keys: [Int: Set<Int>] = [:] {
    didSet {
      orderedMarks = nil
      markAnchor = nil
    }
  }
  private var markAnchor: (FrameRate, [Int: Set<Int>])?
  private var displayedRate: FrameRate = .standard

  func loadMarks(_ values: [Int: Set<Int>], at rate: FrameRate) {
    keys = values
    displayedRate = rate
  }

  // Keep the unrounded positions until the next user edit. Undoing an FPS
  // change restores adjacent marks even if both mapped to a single frame.
  @discardableResult func marks(for studio: Studio) -> [Int: Set<Int>] {
    let clock = studio.rate
    guard clock != displayedRate else { return keys }
    let anchor = markAnchor ?? (displayedRate, keys)
    var updated = [Int: Set<Int>]()
    for (art, frames) in anchor.1 {
      let count =
        studio.sources[art].map { Int($0.frameCount(at: clock)) }
        ?? Int(ceil(5 * clock.fps - 1e-7))
      updated[art] = Set(
        frames.map { min(count - 1, Int((Double($0) * clock.fps / anchor.0.fps).rounded())) })
    }
    displayedRate = clock
    if keys != updated { keys = updated }
    markAnchor = anchor
    return keys
  }
  var snapIndex: SnapIndex?
  private var orderedMarks: [Int: [Int]]?
  var snapMarks: [Int: [Int]] {
    if let orderedMarks { return orderedMarks }
    let sorted = keys.mapValues { $0.sorted() }
    orderedMarks = sorted
    return sorted
  }
  var reduced = false
  private var animation: Task<Void, Never>?
  private var inertia: Task<Void, Never>?
  private var initialFocus: CGFloat = 0
  private var lastWidth: CGFloat = 0
  private var staged: (frame: Int, revision: UInt64, index: Int?)?
  deinit {
    animation?.cancel()
    inertia?.cancel()
  }

  func map(_ studio: Studio, _ d: TimelineDesign, width: CGFloat) -> TimelineMap {
    TimelineMap(
      viewport: viewport,
      lens: TimeLens(
        width: max(1, width), focus: focus, strength: strength * lensScale, profile: d.timeProfile),
      frames: max(1, studio.lookup.end), rate: studio.rate)
  }
  func setUp(
    _ studio: Studio, design d: TimelineDesign, width: CGFloat, reviewing: Bool,
    selectSample: Bool = true
  ) {
    stop()
    clearRange()
    moveTool = false
    guard !studio.clips.isEmpty, studio.duration > 0 else {
      viewport = TimeViewport()
      return
    }
    let demo = selectSample && studio.revision == 0
    if demo, let i = studio.clips.firstIndex(where: { $0.art == d.first }) {
      studio.select(i)
    }
    let anchor = studio.time / studio.duration
    let magnification =
      width < 650
      ? min(2.4, max(1.8, d.scale * 1.3)) : d.scale
    viewport = TimeViewport()
    viewport.magnify(magnification, at: anchor)
    let i = studio.clips.firstIndex(where: { $0.art == d.review }) ?? max(0, studio.selected)
    let skim =
      (studio.start(i) + studio.clips[i].duration * 0.55) / studio.duration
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
    guard studio.duration > 0, pointer == nil, drag == nil, !selection.active else { return }
    let centerFrame = (Double(studio.playheadFrame) + 0.5) / (studio.duration * studio.rate.fps)
    if centerFrame < viewport.offset || centerFrame >= viewport.offset + 1 / viewport.zoom {
      center(centerFrame)
    }
  }
  /// Audition can start many seconds away from a magnified cut. Recenter
  /// only if the revised edge would be outside the user's current viewport.
  func revealEdge(_ edit: PrecisionEdit, in studio: Studio) {
    guard edit.valid(in: studio), studio.lookup.end > 0 else { return }
    let fraction = Double(edit.boundary) / Double(studio.lookup.end)
    if fraction < viewport.offset || fraction > viewport.offset + 1 / viewport.zoom {
      center(fraction)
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
    if skimLayer != nil { skimLayer = nil }
    if focus != nil { focus = nil }
    if strength != 0 { strength = 0 }
    if drag != nil { drag = nil }
    if !hasRange { focusAudio(nil) }
    if selection.active { clearRange() }
    staged = nil
  }
  func clearRange() {
    selection.clear()
    if hasRange {
      hasRange = false
      focusAudio(nil)
    }
  }

  func togglePlayback(_ studio: Studio) {
    stop()
    if !studio.playing, let range = selection.value, range.valid(in: studio) {
      studio.seek(Double(range.frames.lowerBound) / studio.rate.fps, preferring: range.index)
    }
    studio.playing.toggle()
  }

  func advancePlayback(_ studio: Studio, to next: Double) {
    if let range = selection.value, range.valid(in: studio) {
      let endTime = Double(range.frames.upperBound - 1) / studio.rate.fps
      studio.seek(min(endTime, next), preferring: range.index)
      if next >= endTime { studio.playing = false }
    } else {
      studio.seek(next)
      if studio.time >= studio.duration { studio.playing = false }
    }
  }
  private func focusAudio(_ row: Int?) {
    guard row != audioFocus else { return }
    audioFocus = row
  }
  func setStrength(_ target: Double) {
    animation?.cancel()
    let start = strength
    if reduced || lensScale == 0 || abs(start - target) < 0.001 {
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
    displayedRate = clip.rate
    if keys[clip.art, default: []].contains(local) {
      keys[clip.art]?.remove(local)
    } else {
      keys[clip.art, default: []].insert(local)
    }
  }
  func handle(
    _ event: TimelineEvent, studio: Studio, design d: TimelineDesign, size: CGSize,
    layout supplied: RailLayout? = nil
  ) {
    let w = size.width
    guard w > 0, size.height > 0 else { return }
    let scale = map(studio, d, width: w)
    let bounds = CGRect(origin: .zero, size: size)
    let layout =
      supplied
      ?? RailLayout(design: d, width: w, height: size.height, independent: studio.independent)
    switch event {
    case .press:
      // Keep the frame under the press stable until the gesture resolves.
      inertia?.cancel()
      animation?.cancel()
    case .beginInspection:
      if hasRange && studio.playing { studio.playing = false }
      clearRange()
    case .hover(let pt):
      // Crossing the rail to reach a range handle or its popover must not
      // warp the time scale or move a waveform away from the pointer.
      guard drag == nil, !hasRange, bounds.contains(pt) else { return }
      let audio = layout.audioRow(at: pt.y)
      focusAudio(audio)
      guard !moveTool || audio != nil else {
        if pointer != nil { pointer = nil }
        return
      }
      inertia?.cancel()
      let px = pt.x
      let row = studio.independent ? layout.row(at: pt.y) : nil
      if skimKind != row?.kind { skimKind = row?.kind }
      var layer = row?.layer
      if let row, row.kind == .audio, layer == nil,
        let target = studio.lookup.target(row, at: scale.frame(at: px), in: studio.clips)
      {
        layer = studio.clips[target].layer
      }
      if layer != skimLayer { skimLayer = layer }
      // Audio uses vertical enlargement. Keep its time scale still so the
      // waveform under the pointer does not slide during a selection.
      if audio != nil {
        if focus != nil || strength != 0 {
          animation?.cancel()
          focus = nil
          strength = 0
        }
        if pointer != px { pointer = px }
        return
      }
      if pointer == nil || focus == nil || lastWidth != w {
        // Anchor the first touch. Small moves travel at magnified speed. Larger
        // sweeps follow the pointer and can still reach both project ends.
        initialFocus = px
        lastWidth = w
        focus = px
        setStrength(1)
      } else if animation?.isCancelled == true && strength < 1 {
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
      guard !hasRange else { return }
      if pointer != nil { pointer = nil }
      if skimLayer != nil { skimLayer = nil }
      if drag == nil { focusAudio(nil) }
      if drag == nil && !selection.active { setStrength(0) }
    case .stage(let pt):
      let frame = scale.frame(at: pt.x)
      let row = studio.independent ? layout.row(at: pt.y) : nil
      let target =
        row?.layer != nil || row?.kind == .audio
        ? row?.target(at: frame, in: studio.clips, lookup: studio.lookup) : nil
      staged = (frame, studio.revision, target)
    case .unstage:
      staged = nil
    case .commit(let pt):
      defer { staged = nil }
      guard drag == nil, bounds.contains(pt) else { return }
      inertia?.cancel()
      guard let staged, staged.revision == studio.revision else { return }
      let frame = staged.frame
      studio.playing = false
      clearRange()
      studio.seek(Double(frame) / studio.rate.fps, preferring: staged.index)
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
    case .rangeStart(let pt):
      guard drag == nil,
        let range = ClipRange(point: pt, layout: layout, map: scale, studio: studio)
      else { return }
      if moveTool { moveTool = false }
      inertia?.cancel()
      animation?.cancel()
      staged = nil
      studio.playing = false
      pointer = nil
      skimLayer = nil
      focusAudio(range.kind == .audio ? range.layer : nil)
      selection.begin(range, map: scale)
      if !hasRange { hasRange = true }
    case .resizeStart(let edge, let pt):
      guard hasRange, drag == nil else { return }
      inertia?.cancel()
      animation?.cancel()
      staged = nil
      studio.playing = false
      selection.beginResize(edge, at: pt.x, map: scale, studio: studio)
    case .rangeDrag(let pt):
      selection.update(pt.x)
    case .rangeEnd(let location):
      selection.finish(location, studio: studio)
      let range = selection.value
      if hasRange != (range != nil) { hasRange = range != nil }
      focusAudio(range?.kind == .audio ? range?.layer : nil)
      if focus != nil || strength != 0 { setStrength(0) }
    case .reorderStart(let pt):
      guard bounds.contains(pt) else { return }
      let frame = scale.frame(at: pt.x)
      let i: Int
      if studio.independent {
        guard let row = layout.row(at: pt.y),
          let target = studio.lookup.target(row, at: frame, in: studio.clips),
          row.kind == .video || !studio.clips[target].hasVideo
        else { return }
        i = target
      } else {
        guard let target = studio.lookup.shot(frame, in: studio.clips) else { return }
        i = target
      }
      clearRange()
      inertia?.cancel()
      animation?.cancel()
      studio.playing = false
      pointer = nil
      var move = ClipDrag(
        id: studio.clips[i].id, revision: studio.revision, origin: i, target: i, point: pt,
        grabOffset: frame - studio.clips[i].position)
      if studio.independent {
        move.drop = LayerDrop(
          drag: move, point: pt, layout: layout, scale: scale, studio: studio, skim: self)
      }
      drag = move
    case .reorderDrag(let pt):
      guard var d = drag else { return }
      d.point = pt
      if studio.independent {
        d.drop = LayerDrop(
          drag: d, point: pt, layout: layout, scale: scale, studio: studio, skim: self)
      } else {
        d.target = ReelFrame(scale.frame(at: pt.x), in: studio.clips).index
      }
      drag = d
    case .reorderEnd(let location):
      defer {
        drag = nil
        focusAudio(nil)
        setStrength(0)
      }
      guard let d = drag, d.revision == studio.revision, let pt = location, bounds.contains(pt)
      else { return }
      if studio.independent {
        guard
          let drop = LayerDrop(
            drag: d, point: pt, layout: layout, scale: scale, studio: studio, skim: self)
        else { return }
        if drop.allowed {
          studio.place(id: d.id, layer: drop.layer, at: drop.position)
        } else {
          let lane = drop.layer + 1
          studio.announce(
            "V\(lane) and A\(lane) share a lane. Drop in a gap or on the other layer.")
        }
      } else {
        let target = ReelFrame(scale.frame(at: pt.x), in: studio.clips).index
        if target != d.origin { studio.reorder(id: d.id, to: target) }
      }
    }
  }
}
