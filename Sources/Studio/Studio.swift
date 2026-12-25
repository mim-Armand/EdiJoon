import CutCore
import SwiftUI

struct Clip: Identifiable, Hashable {
  let id: Int
  let art: Int
  let title: String
  let duration: Double
  let gain: Double
  var sourceStart: Double = 0
  var position = 0
  var layer = 0
  var look: VideoLook = .original
  var sourceFrames: Int64 = 150
  var media: MediaSource?
  var hasVideo: Bool { media?.hasVideo ?? true }
  var hasAudio: Bool { media?.hasAudio ?? true }
  var track: String { (hasVideo ? "V" : "A") + String(layer + 1) }
  var frames: Int { Int((duration * Studio.fps).rounded()) }
  var end: Int { position + frames }
  func contains(_ frame: Int) -> Bool { position <= frame && frame < end }
}

/// Visible intervals of the program, including black gaps. A lower shot can
/// appear twice when another shot covers only the middle of it.
struct ProgramSpan: Identifiable, Equatable {
  let index: Int?
  let start: Int
  var end: Int
  var id: Int { start }
}

extension Array where Element == Clip {
  func shot(at frame: Int, layer: Int? = nil, kind: TrackKind? = nil) -> Int? {
    var base: Int?
    var audio: Int?
    for i in indices where self[i].contains(frame) {
      let c = self[i]
      if let layer, c.layer != layer { continue }
      if kind == .video && !c.hasVideo || kind == .audio && !c.hasAudio { continue }
      if kind == nil && !c.hasVideo {
        if audio == nil || c.layer == 1 { audio = i }
      } else if c.layer == 1 || layer != nil {
        return i
      } else {
        base = i
      }
    }
    return base ?? audio
  }

  /// Rebuilt only on edits. Each layer is internally disjoint.
  var programSpans: [ProgramSpan] {
    let cuts = Set([0] + flatMap { [$0.position, $0.end] }).sorted()
    let ordered = indices.sorted { self[$0].position < self[$1].position }
    var cursor = 0
    var active: [Int?] = [nil, nil]
    var result: [ProgramSpan] = []
    for (a, b) in zip(cuts, cuts.dropFirst()) {
      for layer in active.indices {
        if let i = active[layer], self[i].end <= a { active[layer] = nil }
      }
      while cursor < ordered.count, self[ordered[cursor]].position == a {
        let i = ordered[cursor]
        if self[i].hasVideo { active[self[i].layer] = i }
        cursor += 1
      }
      let visible = active[1] ?? active[0]
      if let last = result.last, last.index == visible {
        result[result.count - 1].end = b
      } else {
        result.append(ProgramSpan(index: visible, start: a, end: b))
      }
    }
    return result
  }
}

/// One sorted index per layer, shared by transport ticks and both viewers.
struct TimelineIndex {
  private let lanes: [[Int]]
  let end: Int
  init(_ clips: [Clip]) {
    end = clips.map(\.end).max() ?? 0
    lanes = (0...1).map { layer in
      clips.indices.filter { clips[$0].layer == layer }.sorted {
        clips[$0].position < clips[$1].position
      }
    }
  }

  func hit(_ frame: Int, in clips: [Clip], layer: Int) -> Int? {
    let lane = lanes[layer]
    var lo = 0
    var hi = lane.count
    while lo < hi {
      let mid = (lo + hi) / 2
      if clips[lane[mid]].position <= frame { lo = mid + 1 } else { hi = mid }
    }
    guard lo > 0, clips[lane[lo - 1]].contains(frame) else { return nil }
    return lane[lo - 1]
  }

  func shot(_ frame: Int, in clips: [Clip]) -> Int? {
    let upper = hit(frame, in: clips, layer: 1)
    if let upper, clips[upper].hasVideo { return upper }
    let lower = hit(frame, in: clips, layer: 0)
    if let lower, clips[lower].hasVideo { return lower }
    return upper ?? lower
  }
}

/// One timeline per workspace. UI and agent callbacks run on the main queue.
final class Studio: ObservableObject {
  static let fps = 30.0
  static let reel = ["Red sails", "First light", "Deep blue", "Canyon road", "Pine pass", "Aurora"]
  let motion: Bool
  let independent: Bool
  let projectID = UUID()
  private static let titles = [
    "The crossing", "Headland", "Drift", "Northbound", "Cascades", "Last light",
  ]

  private let timeline: OpaquePointer
  private var explicitTarget: Int?
  private var dismissal: Task<Void, Never>?
  private var sources: [Int: MediaSource] = [:]
  private var nextSourceID = Studio.reel.count
  private(set) var lookup: TimelineIndex
  // A transaction either replaces the whole sample or appends real files.
  // Clearing the clipboard across this boundary keeps both kinds disjoint.
  var imported: Bool { clips.first?.media != nil }
  private(set) var program: [ProgramSpan]
  @Published private(set) var clips: [Clip] {
    didSet {
      program = clips.programSpans
      lookup = TimelineIndex(clips)
      if (oldValue.first?.media != nil) != imported { clipboard = nil }
      pruneSources()
    }
  }
  @Published var selected: Int = 1
  @Published var time: Double = 7.5
  @Published var playing = false
  @Published var sheet = false
  @Published var notice: String?
  @Published private(set) var clipboard: RangeFragment?

  init(motion: Bool = false, independent: Bool = false) {
    self.motion = motion
    self.independent = independent
    let lengths: [Int64] = [105, 150, 90, 135, 75, 135]
    let initial = Self.titles.indices.map { i in
      EJSegment(
        id: UInt64(i + 1), source: Int32(i), sourceFrames: Int64(5 * Self.fps),
        start: 0, frames: motion ? lengths[i] : Int64(5 * Self.fps), gain: 1)
    }
    let cut = initial.withUnsafeBufferPointer {
      independent
        ? EJCutCreateLayered($0.baseAddress!, $0.count) : EJCutCreate($0.baseAddress!, $0.count)
    }!
    timeline = cut
    let shots = Self.read(cut, motion: motion)
    clips = shots
    program = shots.programSpans
    lookup = TimelineIndex(shots)
  }

  deinit {
    dismissal?.cancel()
    EJCutDestroy(timeline)
  }

  private static func read(_ cut: OpaquePointer, motion: Bool, sources: [Int: MediaSource] = [:])
    -> [Clip]
  {
    (0..<EJCutCount(cut)).map { i in
      var item = EJSegment()
      let ok = EJCutRead(cut, i, &item)
      precondition(ok)
      let art = Int(item.source)
      return Clip(
        id: Int(item.id), art: art, title: sources[art]?.name ?? (motion ? reel : titles)[art],
        duration: Double(item.frames) / fps, gain: item.gain,
        sourceStart: Double(item.start) / fps, position: Int(EJCutPosition(cut, i)),
        layer: Int(EJCutLayer(cut, i)), look: VideoLook(rawValue: EJCutEffect(cut, i)) ?? .original,
        sourceFrames: item.sourceFrames, media: sources[art])
    }
  }

  /// Publish the entire batch in one revision. Source IDs stay valid across
  /// cuts, clipboard operations, undo and redo, even for repeated filenames.
  func importMedia(_ items: [MediaSource]) throws {
    guard !items.isEmpty else { return }
    guard items.count <= 4096, nextSourceID <= Int(Int32.max) - items.count else {
      throw ImportError.limit
    }
    let base = nextSourceID
    let entries = items.enumerated().map { i, source in
      EJImport(source: Int32(base + i), frames: source.frames, layer: source.hasVideo ? 0 : 1)
    }
    let replace = !imported
    let first = replace ? 0 : clips.count
    guard
      entries.withUnsafeBufferPointer({
        EJCutImport(timeline, revision, $0.baseAddress!, $0.count, replace, 86400 * Int64(Self.fps))
      })
    else { throw ImportError.limit }
    nextSourceID += items.count
    for (i, source) in items.enumerated() { sources[base + i] = source }
    playing = false
    clips = Self.read(timeline, motion: motion, sources: sources)
    seek(start(first), preferring: first)
  }

  /// Dropping redo or aging a snapshot out of history can make a file
  /// unreachable. Release its grant, decoded peaks and any queued work.
  private func pruneSources() {
    guard !sources.isEmpty else { return }
    if imported && Set(clips.map(\.art)).count == sources.count { return }
    var retained = [UInt8](repeating: 0, count: nextSourceID)
    EJCutMarkSources(timeline, &retained, retained.count)
    if let clipboard { retained[clipboard.art] = 1 }
    for key in sources.keys where retained[key] == 0 { sources[key] = nil }
  }

  var revision: UInt64 { EJCutRevision(timeline) }
  var hasSelection: Bool { clips.indices.contains(selected) }
  var selectedClip: Clip? { hasSelection ? clips[selected] : nil }
  var clip: Clip {
    selectedClip
      ?? Clip(id: 0, art: -1, title: "Gap", duration: 0, gain: 0, position: playheadFrame)
  }
  // Edits rebuild the visible spans. Their final boundary is the project end,
  // so pointer motion and playback don't need to scan the cut for its length.
  private var totalFrames: Int { program.last?.end ?? 0 }
  var duration: Double { Double(totalFrames) / Self.fps }
  var canUndo: Bool { EJCutCanUndo(timeline) }
  var canRedo: Bool { EJCutCanRedo(timeline) }

  // Keep continuous transport time for smooth playback. An edit addresses the
  // frame containing that instant, even when playback stops at the end.
  var playheadFrame: Int {
    let frame = Int((time * Self.fps + 1e-9).rounded(.down))
    return min(max(0, frame), totalFrames - 1)
  }
  var frameTime: Double { Double(playheadFrame) / Self.fps }

  private func startFrame(_ index: Int) -> Int {
    if index < 0 { return 0 }
    return clips.indices.contains(index) ? clips[index].position : totalFrames
  }

  func start(_ index: Int) -> Double {
    Double(startFrame(index)) / Self.fps
  }

  func targetClip(_ index: Int) {
    guard clips.indices.contains(index) else { return }
    explicitTarget = clips[index].id
    if selected != index { selected = index }
  }

  func select(_ index: Int) {
    guard clips.indices.contains(index) else { return }
    targetClip(index)
    time = Double(startFrame(index) + clips[index].frames / 2) / Self.fps
  }

  func seek(_ t: Double, preferring index: Int? = nil) {
    guard t.isFinite else { return }
    time = min(max(0, t), duration)
    let frame = playheadFrame
    // Explicitly selecting the covered clip edits it without changing the output.
    let preferred = index.flatMap {
      clips.indices.contains($0) && clips[$0].contains(frame) ? $0 : nil
    }
    let target = preferred ?? lookup.shot(frame, in: clips) ?? -1
    explicitTarget = preferred.map { clips[$0].id }
    if selected != target { selected = target }
  }

  /// Frame-stepping keeps an explicitly targeted clip selected until its edge.
  /// Normal playback and ruler seeks follow the visible program.
  func stepFrame(_ direction: Int) {
    guard direction == -1 || direction == 1 else { return }
    let target = max(0, min(totalFrames - 1, playheadFrame + direction))
    let keep = hasSelection && explicitTarget == clip.id && clip.contains(playheadFrame)
    seek(Double(target) / Self.fps, preferring: keep ? selected : nil)
  }

  private func refresh() {
    clips = Self.read(timeline, motion: motion, sources: sources)
    seek(time)
  }

  func split() {
    guard hasSelection else { return }
    let offset = playheadFrame - startFrame(selected)
    let original = clip
    guard time < duration, offset > 0, offset < original.frames,
      EJCutSplit(timeline, revision, UInt64(original.id), Int64(offset))
    else {
      announce("Move the playhead inside a clip")
      return
    }
    let next = selected + 1
    clips = Self.read(timeline, motion: motion, sources: sources)
    seek(start(next), preferring: next)
  }

  func remove() {
    guard hasSelection else { return }
    guard clips.count > 1 else {
      announce("Keep at least one clip")
      return
    }
    let index = selected
    if EJCutRemove(timeline, revision, UInt64(clip.id)) {
      clips = Self.read(timeline, motion: motion, sources: sources)
      if independent { seek(time) } else { select(min(index, clips.count - 1)) }
    }
  }

  func trim(_ seconds: Double) {
    guard hasSelection else { return }
    guard seconds.isFinite, seconds > 0, seconds < clip.duration else {
      announce("Trim less than the length of the clip")
      return
    }
    let frames = Int64((clip.duration * Self.fps).rounded()) - Int64((seconds * Self.fps).rounded())
    let sourceFrame = Int64((clip.sourceStart * Self.fps).rounded())
    let index = selected
    guard EJCutTrim(timeline, revision, UInt64(clip.id), sourceFrame, frames) else {
      announce("Trim at least one frame and keep one frame")
      return
    }
    clips = Self.read(timeline, motion: motion, sources: sources)
    if time >= duration || playheadFrame >= clips[index].end { select(index) }
  }

  func volume(_ gain: Double) {
    guard hasSelection, clip.hasAudio, gain.isFinite else { return }
    if EJCutGain(timeline, revision, UInt64(clip.id), min(2, max(0, gain))) {
      clips = Self.read(timeline, motion: motion, sources: sources)
    }
  }

  func toggleMute() {
    guard hasSelection else { return }
    volume(clip.gain == 0 ? unmuteGain(at: selected) : 0)
  }
  fileprivate func unmuteGain(at index: Int) -> Double { EJCutUnmuteGain(timeline, index) }

  func move(_ direction: Int) {
    guard direction == -1 || direction == 1, clips.indices.contains(selected) else { return }
    if independent {
      guard let frame = nudgeTarget(index: selected, direction: direction) else {
        announce("No room on \(clip.track)")
        return
      }
      place(id: clip.id, layer: clip.layer, at: frame)
      return
    }
    let target = selected + direction
    guard clips.indices.contains(target) else {
      announce("Already at the edge of the timeline")
      return
    }
    if EJCutMove(timeline, revision, UInt64(clip.id), target) {
      clips = Self.read(timeline, motion: motion, sources: sources)
      select(target)
    }
  }

  func nudgeTarget(index: Int, direction: Int) -> Int? {
    guard clips.indices.contains(index), direction == -1 || direction == 1 else { return nil }
    let c = clips[index]
    let target = c.position + direction
    return canPlace(id: c.id, layer: c.layer, at: target) ? target : nil
  }

  func canPlace(id: Int, layer: Int, at position: Int) -> Bool {
    guard independent, (0...1).contains(layer), position >= 0,
      let item = clips.first(where: { $0.id == id }),
      position <= 24 * 60 * 60 * Int(Self.fps) - item.frames,
      item.position != position || item.layer != layer
    else { return false }
    return !clips.contains {
      $0.id != id && $0.layer == layer && position < $0.end && $0.position < position + item.frames
    }
  }

  @discardableResult
  func place(id: Int, layer: Int, at position: Int) -> Bool {
    guard canPlace(id: id, layer: layer, at: position),
      EJCutPlace(timeline, revision, UInt64(id), Int32(layer), Int64(position))
    else { return false }
    refresh()
    // Keep the moved clip selected for subsequent nudges even if the playhead
    // is elsewhere. Playback or a fresh seek will follow the program again.
    if let i = clips.firstIndex(where: { $0.id == id }) {
      selected = i
      explicitTarget = id
    }
    return true
  }

  /// A drag is a single history operation and keeps the parked project time.
  func reorder(id: Int, to index: Int) {
    guard id > 0, clips.indices.contains(index) else { return }
    if EJCutMove(timeline, revision, UInt64(id), index) { refresh() }
  }

  func undo() { if EJCutUndo(timeline, revision) { refresh() } }
  func redo() { if EJCutRedo(timeline, revision) { refresh() } }

  func announce(_ text: String) {
    dismissal?.cancel()
    notice = text
    dismissal = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(2))
      if !Task.isCancelled { self?.notice = nil }
    }
  }

  func agent() { sheet = true }

  /// A display-only envelope for the prototype's illustrated tracks.
  static func wave(_ count: Int, seed: Int) -> [Double] {
    guard count > 0 else { return [] }
    var heights = [Float](repeating: 0, count: count)
    heights.withUnsafeMutableBufferPointer {
      EJCutDisplayBins(UInt32(truncatingIfNeeded: seed), $0.baseAddress!, $0.count)
    }
    return heights.map(Double.init)
  }
}

/// Editing copies a source interval and its settings. No rendered frames or
/// external pasteboard contents are retained.
struct RangeFragment: Equatable {
  let art: Int
  let sourceFrames: Int64
  let source: Int
  let frames: Int
  let layer: Int
  let look: VideoLook
  let gain: Double
  let unmuteGain: Double
  let kind: TrackKind

  init?(_ range: ClipRange, in studio: Studio) {
    guard studio.independent, range.valid(in: studio) else { return nil }
    let clip = studio.clips[range.index]
    guard range.frames.lowerBound >= clip.position, range.frames.upperBound <= clip.end else {
      return nil
    }
    art = clip.art
    sourceFrames = clip.sourceFrames
    source =
      Int((clip.sourceStart * Studio.fps).rounded()) + range.frames.lowerBound - clip.position
    frames = range.frames.count
    layer = clip.layer
    look = clip.look
    gain = clip.gain
    unmuteGain = studio.unmuteGain(at: range.index)
    kind = range.kind
  }
}

enum RangeEdit {
  case cut, copy, delete
  case move(layer: Int, position: Int)
  case look(VideoLook)
  case gain(Double)
}

extension Studio {
  /// Validate against the portions that remain after lifting the range.
  /// Adjacent frames and overlaps on the other layer are always legal.
  func fits(_ fragment: RangeFragment, lifting range: ClipRange? = nil, layer: Int, at start: Int)
    -> Bool
  {
    guard independent, (0...1).contains(layer), start >= 0,
      start <= 24 * 60 * 60 * Int(Self.fps) - fragment.frames
    else { return false }
    let end = start + fragment.frames
    return !clips.contains { clip in
      guard layer == clip.layer, start < clip.end, clip.position < end else { return false }
      guard let range, clip.id == range.id else { return true }
      return (clip.position < range.frames.lowerBound && start < range.frames.lowerBound)
        || (clip.end > range.frames.upperBound && end > range.frames.upperBound)
    }
  }

  @discardableResult
  func editRange(_ action: RangeEdit, _ range: ClipRange) -> Bool {
    guard let fragment = RangeFragment(range, in: self) else { return false }
    let id = UInt64(range.id)
    let first = range.frames.lowerBound
    let offset = Int64(first - clips[range.index].position)
    let count = Int64(fragment.frames)
    var destination = first
    var preferred: Int? = range.id
    switch action {
    case .copy:
      clipboard = fragment
      pruneSources()
      return true
    case .cut, .delete:
      guard EJCutDeleteRange(timeline, revision, id, offset, count) else { return false }
      if case .cut = action { clipboard = fragment }
      preferred = nil
    case .move(let layer, let position):
      guard fits(fragment, lifting: range, layer: layer, at: position),
        EJCutMoveRange(timeline, revision, id, offset, count, Int32(layer), Int64(position))
      else { return false }
      destination = position
    case .look(let look):
      guard range.kind == .video,
        EJCutRangeEffect(timeline, revision, id, offset, count, look.rawValue)
      else { return false }
      if range.frames.contains(playheadFrame) { destination = playheadFrame }
    case .gain(let gain):
      guard range.kind == .audio,
        EJCutRangeGain(timeline, revision, id, offset, count, gain)
      else { return false }
      if range.frames.contains(playheadFrame) { destination = playheadFrame }
    }
    clips = Self.read(timeline, motion: motion, sources: sources)
    seek(
      Double(destination) / Self.fps,
      preferring: preferred.flatMap { id in clips.firstIndex { $0.id == id } })
    return true
  }

  @discardableResult
  func paste(layer: Int, at position: Int) -> Bool {
    guard let f = clipboard, fits(f, layer: layer, at: position) else { return false }
    var item = EJSegment(
      id: 0, source: Int32(f.art), sourceFrames: f.sourceFrames,
      start: Int64(f.source), frames: Int64(f.frames), gain: f.gain)
    guard
      EJCutInsert(
        timeline, revision, &item, f.look.rawValue, Int32(layer), Int64(position), f.unmuteGain)
    else { return false }
    clips = Self.read(timeline, motion: motion, sources: sources)
    seek(Double(position) / Self.fps, preferring: clips.count - 1)
    return true
  }
}
