import CutCore
import SwiftUI

struct Clip: Identifiable, Hashable {
  var id: Int
  var art: Int
  let title: String
  var duration: Double
  var gain: Double
  var sourceStart: Double = 0
  var position = 0
  var layer = 0
  var look: VideoLook = .original
  var sourceFrames: Int64 = 150
  var media: MediaSource?
  var rate: FrameRate = .standard
  var fadeIn = 0
  var fadeOut = 0
  /// Duration of the overlap with the next shot on this lane, in project frames.
  var crossfade = 0
  var sourceOffset: Int { Int((sourceStart * rate.fps).rounded()) }
  var content = TrackContent.linked
  var picture = PictureSettings()
  var audio = CreatorAudioSettings()
  var overlays: [TextOverlay] = []
  var staleScene = false
  var trackHidden = false
  var trackMuted = false
  var mutedGain: Double?
  var mixScale = 1.0
  var pan = 0.0
  var mixGain: Double { trackMuted || !hasAudio ? 0 : min(2, gain * mixScale) }
  var hasVideo: Bool { content != .sound && (media?.hasVideo ?? true) }
  var hasAudio: Bool { content != .picture && (media?.hasAudio ?? true) }
  var track: String { (hasVideo ? "V" : "A") + String(layer + 1) }
  var frames: Int { Int((duration * rate.fps).rounded()) }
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
      if kind == .video && layer == nil && c.trackHidden { continue }
      if kind == .video && !c.hasVideo || kind == .audio && !c.hasAudio { continue }
      if kind == nil && (!c.hasVideo || c.trackHidden) {
        if !c.hasVideo && (audio.map({ self[$0].layer < c.layer }) ?? true) { audio = i }
      } else if base.map({ self[$0].layer < c.layer }) ?? true {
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
    var active = [Int?](repeating: nil, count: (map(\.layer).max() ?? 1) + 1)
    var result: [ProgramSpan] = []
    for (a, b) in zip(cuts, cuts.dropFirst()) {
      for layer in active.indices {
        if let i = active[layer], self[i].end <= a { active[layer] = nil }
      }
      while cursor < ordered.count, self[ordered[cursor]].position == a {
        let i = ordered[cursor]
        if self[i].hasVideo && !self[i].trackHidden { active[self[i].layer] = i }
        cursor += 1
      }
      let visible = active.last(where: { $0 != nil }) ?? nil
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
  private let indicesByID: [Int: Int]
  let rampIndices: [Int]
  let layeredPictures: Bool
  let text: CaptionTrack
  let end: Int
  init(_ clips: [Clip]) {
    layeredPictures = clips.needsPictureLayers
    text = CaptionTrack(clips.first?.overlays ?? [])
    end = clips.map(\.end).max() ?? 0
    var rows = [[Int]](repeating: [], count: max(2, (clips.map(\.layer).max() ?? 1) + 1))
    var indices = [Int: Int](minimumCapacity: clips.count)
    var ramps = [Int]()
    for i in clips.indices {
      let clip = clips[i]
      rows[clip.layer].append(i)
      indices[clip.id] = i
      if clip.fadeIn > 0 || clip.fadeOut > 0 || clip.crossfade > 0 { ramps.append(i) }
    }
    indicesByID = indices
    rampIndices = ramps
    for layer in rows.indices { rows[layer].sort { clips[$0].position < clips[$1].position } }
    lanes = rows
  }

  func index(of id: Int) -> Int? { indicesByID[id] }

  /// A lens changes spacing within the viewport but never moves its ends.
  /// Only the lanes and time interval on screen need filmstrips and waveforms.
  func visibleIndices(in clips: [Clip], layers: Set<Int>?, frames: ClosedRange<Int>) -> [Int] {
    var result = [Int]()
    for layer in lanes.indices where layers?.contains(layer) != false {
      let lane = lanes[layer]
      let first = lane.firstIndexAtOrAbove(frames.lowerBound) { clips[$0].end }
      for i in lane[first...] {
        if clips[i].position > frames.upperBound { break }
        result.append(i)
      }
    }
    return result
  }

  /// The lanes are disjoint. When the next clip is the one being moved, its
  /// unchanged length puts the following clip beyond the proposed end too.
  func canMove(_ clip: Clip, to layer: Int, at start: Int, in clips: [Clip]) -> Bool {
    let pair = neighbors(at: start, in: clips, layer: layer)
    if let i = pair.before, clips[i].id != clip.id, clips[i].end > start { return false }
    if let i = pair.after, clips[i].id != clip.id, clips[i].position < start + clip.frames {
      return false
    }
    return true
  }

  func target(_ row: TrackRow, at frame: Int, in clips: [Clip]) -> Int? {
    if let layer = row.layer {
      guard let i = hit(frame, in: clips, layer: layer) else { return nil }
      return (row.kind == .video ? clips[i].hasVideo : clips[i].hasAudio) ? i : nil
    }
    var muted: Int?
    for layer in lanes.indices.reversed() {
      guard let i = hit(frame, in: clips, layer: layer) else { continue }
      if row.kind == .video {
        if clips[i].hasVideo && !clips[i].trackHidden { return i }
      } else if clips[i].hasAudio {
        if clips[i].audible(at: frame) { return i }
        if muted == nil { muted = i }
      }
    }
    return muted
  }

  func hit(_ frame: Int, in clips: [Clip], layer: Int) -> Int? {
    let hit = neighbors(at: frame, in: clips, layer: layer).before
    guard let hit, clips[hit].contains(frame) else { return nil }
    return hit
  }

  /// Last clip starting at or before frame, and the next one on this lane.
  func neighbors(at frame: Int, in clips: [Clip], layer: Int) -> (before: Int?, after: Int?) {
    guard lanes.indices.contains(layer) else { return (nil, nil) }
    let lane = lanes[layer]
    var lo = 0
    var hi = lane.count
    while lo < hi {
      let mid = (lo + hi) / 2
      if clips[lane[mid]].position <= frame { lo = mid + 1 } else { hi = mid }
    }
    return (lo > 0 ? lane[lo - 1] : nil, lo < lane.count ? lane[lo] : nil)
  }

  func shot(_ frame: Int, in clips: [Clip]) -> Int? {
    var audio: Int?
    for layer in lanes.indices.reversed() where !lanes[layer].isEmpty {
      guard let i = hit(frame, in: clips, layer: layer) else { continue }
      if clips[i].hasVideo && !clips[i].trackHidden { return i }
      if !clips[i].hasVideo && audio == nil { audio = i }
    }
    return audio
  }
}

/// One timeline per workspace. UI and agent callbacks run on the main queue.
final class Studio: ObservableObject {
  static let fps = FrameRate.standard.fps  // The illustrated sample's clock.
  private(set) var format: VideoFormat?
  var rate: FrameRate { format?.rate ?? .standard }
  static let reel = ["Red sails", "First light", "Deep blue", "Canyon road", "Pine pass", "Aurora"]
  let motion: Bool
  let independent: Bool
  private(set) var projectID = UUID()
  private var savedThumbnail: (frame: Int, rate: FrameRate)?
  /// Keep the original frame clock through undo and a first video import
  /// into an audio-only timeline. Saving snaps gaps to a nearby visible cut.
  var thumbnailFrame: Int? {
    guard let savedThumbnail, totalFrames > 0 else { return nil }
    let seconds = Double(savedThumbnail.frame) / savedThumbnail.rate.fps
    return min(totalFrames - 1, Int((seconds * rate.fps).rounded()))
  }
  private(set) var mediaGeneration: UInt64 = 0
  struct PlaybackKey: Equatable {
    let revision: UInt64
    let media: UInt64
  }
  var playbackKey: PlaybackKey { PlaybackKey(revision: revision, media: mediaGeneration) }

  func refreshPlaybackSources() {
    objectWillChange.send()
    mediaGeneration &+= 1
  }

  func relocateMedia(_ replacements: [UUID: MediaSource]) {
    guard !replacements.isEmpty else { return }
    for (key, source) in sources {
      if let local = replacements[source.id] { sources[key] = local }
    }
    for token in linkHistory.keys {
      for (art, source) in linkHistory[token] ?? [:] {
        if let local = replacements[source.id] { linkHistory[token]?[art] = local }
      }
    }
    mediaGeneration &+= 1
    reload()
  }
  private static let titles = [
    "The crossing", "Headland", "Drift", "Northbound", "Cascades", "Last light",
  ]

  let timeline: OpaquePointer
  private var explicitTarget: Int?
  private var dismissal: Task<Void, Never>?
  var editing = EditingState()
  var syncOffsets = [Int: Int]()
  // Only sources that have been relinked need per-revision references.
  var currentLinks = [Int: MediaSource]()
  var linkHistory = [UInt64: [Int: MediaSource]]()
  var states: [UInt64: EditingState] = [0: EditingState()]
  var hasAbandonedRedo = false
  var sceneClipboard: SceneClipboard?
  var sources: [Int: MediaSource] = [:]
  var nextSourceID = Studio.reel.count
  private(set) var lookup: TimelineIndex
  private var moveGroup: GroupPlacement?
  /// Includes media only reachable through history or the clipboard.
  var retainedMediaURLs: [URL] {
    if linkHistory.isEmpty { return sources.values.map(\.url) }
    var urls = Set(sources.values.map(\.url))
    for links in linkHistory.values { urls.formUnion(links.values.map(\.url)) }
    return Array(urls)
  }
  // A transaction either replaces the whole sample or appends real files.
  // Clearing the clipboard across this boundary keeps both kinds disjoint.
  var imported: Bool { clips.first?.media != nil || (clips.isEmpty && !editing.library.isEmpty) }
  private(set) var program: [ProgramSpan]
  @Published var clips: [Clip] {
    didSet {
      moveGroup = nil
      let previousRate = rate
      format = VideoFormat.read(timeline)
      if previousRate != rate {
        clipboard = nil
        sceneClipboard = nil
      }
      program = clips.programSpans
      lookup = TimelineIndex(clips)
      if let fragment = clipboard, !belongsToProject(fragment) { clipboard = nil }
      if let first = sceneClipboard?.parts.first, (first.media != nil) != imported {
        sceneClipboard = nil
      }
      pruneSources()
    }
  }
  @Published var selected: Int = 1
  @Published var time: Double = 7.5
  @Published var playing = false
  @Published var sheet = false
  @Published var notice: String?
  @Published private(set) var clipboard: RangeFragment?

  init(motion: Bool = false, independent: Bool = false, empty: Bool = false) {
    self.motion = motion
    self.independent = independent
    if empty {
      timeline = EJCutCreateEmpty(independent)!
      clips = []
      program = []
      lookup = TimelineIndex([])
      selected = -1
      time = 0
      return
    }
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

  @discardableResult func startEmptyProject() -> Bool {
    guard EJCutStartEmpty(timeline, revision) else { return false }
    dismissal?.cancel()
    dismissal = nil
    notice = nil
    sheet = false
    playing = false
    projectID = UUID()
    savedThumbnail = nil
    clipboard = nil
    sources.removeAll()
    currentLinks = [:]
    linkHistory = [:]
    states = [EJCutSnapshotToken(timeline): EditingState()]
    editing = EditingState()
    sceneClipboard = nil
    syncOffsets = [:]
    nextSourceID = Self.reel.count
    clips = []
    seek(0)
    return true
  }

  static func read(_ cut: OpaquePointer, motion: Bool, sources: [Int: MediaSource] = [:])
    -> [Clip]
  {
    let rate = VideoFormat.read(cut)?.rate ?? .standard
    return (0..<EJCutCount(cut)).map { i in
      var item = EJSegment()
      let ok = EJCutRead(cut, i, &item)
      precondition(ok)
      let art = Int(item.source)
      let fades = EJCutFades(cut, i)
      return Clip(
        id: Int(item.id), art: art, title: sources[art]?.name ?? (motion ? reel : titles)[art],
        duration: Double(item.frames) / rate.fps, gain: item.gain,
        sourceStart: Double(item.start) / rate.fps, position: Int(EJCutPosition(cut, i)),
        layer: Int(EJCutLayer(cut, i)), look: VideoLook(rawValue: EJCutEffect(cut, i)) ?? .original,
        sourceFrames: item.sourceFrames, media: sources[art], rate: rate,
        fadeIn: Int(fades.fadeIn), fadeOut: Int(fades.fadeOut), crossfade: Int(fades.crossfade),
        mutedGain: item.gain == 0 ? EJCutUnmuteGain(cut, i) : nil)
    }
  }

  /// Publish the entire batch in one revision. Source IDs stay valid across
  /// cuts, clipboard operations, undo and redo, even for repeated filenames.
  func importMedia(_ items: [MediaSource]) throws {
    guard !items.isEmpty else { return }
    guard items.count <= 4096 - (imported ? clips.count : 0),
      nextSourceID <= Int(Int32.max) - items.count
    else {
      throw ImportError.limit
    }
    let output = format ?? items.lazy.compactMap { $0.format }.first
    let clock = output?.rate ?? .standard
    if clock != rate && library.values.contains(where: ProjectFile.needsOriginalDuration) {
      throw ImportError.changedRate
    }
    if items.contains(where: \.isStill) || editing.hasChanges {
      try addMedia(items, toLibraryOnly: false)
      return
    }
    let rescaled =
      imported && format == nil && output != nil
      ? clips.compactMap { $0.media?.frameCount(at: clock) } : []
    let base = nextSourceID
    let entries = items.enumerated().map { i, source in
      EJImport(
        source: Int32(base + i), frames: source.frameCount(at: clock),
        layer: source.hasVideo ? 0 : 1)
    }
    let replace = !imported
    let first = replace ? 0 : clips.count
    guard
      entries.withUnsafeBufferPointer({
        entries in
        rescaled.withUnsafeBufferPointer { lengths in
          EJCutImport(
            timeline, revision, entries.baseAddress!, entries.count, replace,
            Int64(clock.frameLimit),
            output?.core ?? EJFormat(), lengths.baseAddress, lengths.count)
        }
      })
    else { throw rescaled.isEmpty ? ImportError.limit : ImportError.changedRate }
    nextSourceID += items.count
    for (i, source) in items.enumerated() { sources[base + i] = source }
    playing = false
    reload()
    seek(start(first), preferring: first)
  }

  /// Dropping redo or aging a snapshot out of history can make a file
  /// unreachable. Release its grant, decoded peaks and any queued work.
  private func pruneSources() {
    guard !sources.isEmpty else { return }
    if imported && Set(clips.map(\.art)).count == sources.count { return }
    var retained = [UInt8](repeating: 0, count: nextSourceID)
    EJCutMarkSources(timeline, &retained, retained.count)
    if let clipboard, retained.indices.contains(clipboard.art) { retained[clipboard.art] = 1 }
    for state in states.values {
      for art in state.library where retained.indices.contains(art) { retained[art] = 1 }
    }
    if let sceneClipboard {
      for c in sceneClipboard.parts where retained.indices.contains(c.art) { retained[c.art] = 1 }
    }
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
  var duration: Double { Double(totalFrames) / rate.fps }
  var canUndo: Bool { EJCutCanUndo(timeline) }
  var canRedo: Bool { EJCutCanRedo(timeline) }

  // Keep continuous transport time for smooth playback. An edit addresses the
  // frame containing that instant, even when playback stops at the end.
  var playheadFrame: Int {
    let frame = Int((time * rate.fps + 1e-7).rounded(.down))
    return max(0, min(frame, totalFrames - 1))
  }
  var frameTime: Double { Double(playheadFrame) / rate.fps }

  private func startFrame(_ index: Int) -> Int {
    if index < 0 { return 0 }
    return clips.indices.contains(index) ? clips[index].position : totalFrames
  }

  func start(_ index: Int) -> Double {
    Double(startFrame(index)) / rate.fps
  }

  func targetClip(_ index: Int) {
    guard clips.indices.contains(index) else { return }
    explicitTarget = clips[index].id
    if selected != index { selected = index }
  }

  func select(_ index: Int) {
    guard clips.indices.contains(index) else { return }
    targetClip(index)
    time = Double(startFrame(index) + clips[index].frames / 2) / rate.fps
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
    seek(Double(target) / rate.fps, preferring: keep ? selected : nil)
  }

  func refresh() {
    reload()
    seek(time)
  }

  func split() {
    guard hasSelection else { return }
    guard unlocked(clip.layer) else {
      announce("Unlock this track to split it.")
      return
    }
    guard !dividesFade(index: selected, at: playheadFrame) else {
      announce("Move the split past the audio fade or shorten the fade first.")
      return
    }
    let offset = playheadFrame - startFrame(selected)
    let original = clip
    guard time < duration, offset > 0, offset < original.frames,
      EJCutSplit(timeline, revision, UInt64(original.id), Int64(offset))
    else {
      announce("Move the playhead inside a clip")
      return
    }
    let next = selected + 1
    reload()
    seek(start(next), preferring: next)
  }

  func remove() {
    guard hasSelection else { return }
    guard unlocked(clip.layer) else {
      announce("Unlock this track to edit it.")
      return
    }
    if clips.count == 1 && independent {
      _ = publish([], state: editing, canvas: format)
      return
    }
    let index = selected
    if EJCutRemove(timeline, revision, UInt64(clip.id)) {
      reload()
      if independent { seek(time) } else { select(min(index, clips.count - 1)) }
    }
  }

  func trim(_ seconds: Double) {
    guard hasSelection else { return }
    guard unlocked(clip.layer), seconds.isFinite, seconds > 0, seconds < clip.duration else {
      announce("Trim less than the length of the clip")
      return
    }
    let frames = Int64((clip.duration * rate.fps).rounded()) - Int64((seconds * rate.fps).rounded())
    let sourceFrame = Int64((clip.sourceStart * rate.fps).rounded())
    let index = selected
    guard EJCutTrim(timeline, revision, UInt64(clip.id), sourceFrame, frames) else {
      announce("Trim at least one frame and keep one frame")
      return
    }
    reload()
    if time >= duration || playheadFrame >= clips[index].end { select(index) }
  }

  func volume(_ gain: Double) {
    guard hasSelection, unlocked(clip.layer), clip.hasAudio, gain.isFinite else { return }
    if EJCutGain(timeline, revision, UInt64(clip.id), min(2, max(0, gain))) {
      reload()
    }
  }

  func toggleMute() {
    guard hasSelection else { return }
    volume(clip.gain == 0 ? unmuteGain(at: selected) : 0)
  }
  func unmuteGain(at index: Int) -> Double { EJCutUnmuteGain(timeline, index) }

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
      reload()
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
    guard independent, position >= 0, let index = lookup.index(of: id) else { return false }
    let item = clips[index]
    guard unlocked(item.layer),
      accepts(layer, video: item.hasVideo, audio: item.hasAudio),
      position <= rate.frameLimit - item.frames,
      item.position != position || item.layer != layer
    else { return false }
    if let group = editing.items[id]?.group {
      if moveGroup?.id != group { moveGroup = GroupPlacement(group, in: self) }
      return moveGroup?.fits(
        in: self, layers: layer - item.layer, frames: position - item.position) == true
    }
    return lookup.canMove(item, to: layer, at: position, in: clips)
  }

  @discardableResult
  func place(id: Int, layer: Int, at position: Int) -> Bool {
    guard canPlace(id: id, layer: layer, at: position) else { return false }
    if let group = editing.items[id]?.group {
      guard let moveGroup, moveGroup.id == group, let index = lookup.index(of: id) else {
        return false
      }
      var result = clips
      let delta = position - clips[index].position
      let rows = layer - clips[index].layer
      for i in moveGroup.members {
        result[i].layer += rows
        result[i].position += delta
      }
      guard applyScene(result, state: editing) else { return false }
    } else {
      guard EJCutPlace(timeline, revision, UInt64(id), Int32(layer), Int64(position)) else {
        return false
      }
      refresh()
    }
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
    notice = NSLocalizedString(text, comment: "")
    dismissal = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(2))
      if !Task.isCancelled { self?.notice = nil }
    }
  }

  func agent() { if !clips.isEmpty { sheet = true } }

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
  let fadeIn: Int
  let fadeOut: Int
  let kind: TrackKind
  let options: ClipOptions

  init?(_ range: ClipRange, in studio: Studio) {
    guard studio.independent, range.valid(in: studio) else { return nil }
    let clip = studio.clips[range.index]
    guard range.frames.lowerBound >= clip.position, range.frames.upperBound <= clip.end else {
      return nil
    }
    var settings = studio.editing.items[clip.id] ?? ClipOptions()
    if range.frames.upperBound != clip.end { settings.picture.removeTransition() }
    options = settings
    art = clip.art
    sourceFrames = clip.sourceFrames
    source =
      clip.sourceOffset + range.frames.lowerBound - clip.position
    frames = range.frames.count
    layer = clip.layer
    look = clip.look
    gain = clip.gain
    unmuteGain = studio.unmuteGain(at: range.index)
    // Only a copied edge carries its fade. A crossfade belongs to a join.
    fadeIn = range.frames.lowerBound == clip.position ? min(clip.fadeIn, frames) : 0
    fadeOut = range.frames.upperBound == clip.end ? min(clip.fadeOut, frames) : 0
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
  private func belongsToProject(_ fragment: RangeFragment) -> Bool {
    imported ? sources[fragment.art] != nil : Self.reel.indices.contains(fragment.art)
  }

  func canPlaceFragment(_ fragment: RangeFragment, layer: Int) -> Bool {
    belongsToProject(fragment)
      && accepts(
        layer,
        video: fragment.options.content != .sound && (sources[fragment.art]?.hasVideo ?? true),
        audio: fragment.options.content != .picture && (sources[fragment.art]?.hasAudio ?? true))
  }

  /// Validate against the portions that remain after lifting the range.
  /// Adjacent frames and overlaps on the other layer are always legal.
  func fits(_ fragment: RangeFragment, lifting range: ClipRange? = nil, layer: Int, at start: Int)
    -> Bool
  {
    guard independent, canPlaceFragment(fragment, layer: layer), start >= 0,
      start <= rate.frameLimit - fragment.frames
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
    if case .copy = action {
    } else if !unlocked(range.layer) {
      announce("Unlock this track first.")
      return false
    }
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
      if clips.count == 1 && fragment.frames == clips[0].frames {
        guard publish([], state: editing, canvas: format) else { return false }
        if case .cut = action { clipboard = fragment }
        return true
      }
      guard EJCutDeleteRange(timeline, revision, id, offset, count) else { return false }
      if case .cut = action { clipboard = fragment }
      preferred = nil
    case .move(let layer, let position):
      guard fits(fragment, lifting: range, layer: layer, at: position),
        EJCutMoveRange(timeline, revision, id, offset, count, Int32(layer), Int64(position))
      else { return false }
      destination = position
    case .look(let look):
      guard range.kind == .video, !dividesFade(range),
        EJCutRangeEffect(timeline, revision, id, offset, count, look.rawValue)
      else { return false }
      if range.frames.contains(playheadFrame) { destination = playheadFrame }
    case .gain(let gain):
      guard range.kind == .audio, !dividesFade(range),
        EJCutRangeGain(timeline, revision, id, offset, count, gain)
      else { return false }
      if range.frames.contains(playheadFrame) { destination = playheadFrame }
    }
    reload()
    seek(
      Double(destination) / rate.fps,
      preferring: preferred.flatMap { id in clips.firstIndex { $0.id == id } })
    return true
  }

  @discardableResult
  func paste(layer: Int, at position: Int) -> Bool {
    guard let f = clipboard, fits(f, layer: layer, at: position),
      editing.hasValidLinks(active: clips.map(\.art) + [f.art])
    else { return false }
    var item = EJSegment(
      id: 0, source: Int32(f.art), sourceFrames: f.sourceFrames,
      start: Int64(f.source), frames: Int64(f.frames), gain: f.gain)
    guard
      EJCutInsertWithFades(
        timeline, revision, &item, f.look.rawValue, Int32(layer), Int64(position), f.unmuteGain,
        EJAudioFades(fadeIn: Int64(f.fadeIn), fadeOut: Int64(f.fadeOut), crossfade: 0))
    else { return false }
    var state = editing
    var options = f.options
    if let route = activeRoutes[options.audio.bus] { options.audio.route = route }
    options.sync = nil
    options.group = nil
    state.items[Int(EJCutSerial(timeline))] = options
    reload(state)
    seek(Double(position) / rate.fps, preferring: clips.count - 1)
    return true
  }
}

extension Studio {
  func snapshotForSaving(marks: [Int: Set<Int>] = [:]) -> ProjectSnapshot {
    ProjectSnapshot(
      clips: clips, format: format, playhead: playheadFrame, selected: selected,
      unmuteGains: clips.indices.map { unmuteGain(at: $0) }, marks: marks,
      thumbnailFrame: thumbnailFrame, editing: editing, library: library)
  }

  /// Decoding and file access finish before this single C++ transaction.
  /// A rejected file must not disturb the current edit or its undo stack.
  func restore(_ project: ProjectSnapshot) throws {
    let clock = project.format?.rate ?? .standard
    guard project.format?.isValid != false, project.clips.count == project.unmuteGains.count,
      (0...4096).contains(project.clips.count),
      project.library.keys.allSatisfy({ (Self.reel.count..<(Self.reel.count + 4096)).contains($0) })
    else { throw CocoaError(.fileReadCorruptFile) }
    var references = project.library
    let real = project.clips.first?.media != nil
    for clip in project.clips {
      guard clip.rate == clock, clip.id > 0, clip.id <= Int(UInt32.max),
        project.editing.tracks.indices.contains(clip.layer),
        clip.hasAudio || (clip.fadeIn == 0 && clip.fadeOut == 0 && clip.crossfade == 0),
        clip.duration.isFinite, clip.duration > 0, clip.duration <= 86400 + 1 / clock.fps,
        clip.sourceStart.isFinite, (0...86400).contains(clip.sourceStart),
        (clip.media != nil) == real
      else { throw CocoaError(.fileReadCorruptFile) }
      if let source = clip.media {
        guard (Self.reel.count..<(Self.reel.count + 4096)).contains(clip.art),
          references[clip.art] == nil || references[clip.art] == source,
          clip.sourceFrames == source.frameCount(at: clock)
        else { throw CocoaError(.fileReadCorruptFile) }
        references[clip.art] = source
      } else if !Self.reel.indices.contains(clip.art)
        || (project.format != nil && !project.editing.customCanvas)
      {
        throw CocoaError(.fileReadCorruptFile)
      }
    }
    guard project.editing.library.allSatisfy({ references[$0] != nil }) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let oldSources = sources
    let oldNext = nextSourceID
    sources = references
    nextSourceID = max(Self.reel.count, (references.keys.max() ?? 0) + 1)
    guard
      publish(
        project.clips, state: project.editing, canvas: project.format, opening: true,
        gains: project.unmuteGains)
    else {
      sources = oldSources
      nextSourceID = oldNext
      throw CocoaError(.fileReadCorruptFile)
    }
    playing = false
    projectID = UUID()
    savedThumbnail = project.thumbnailFrame.map { (min(max(0, $0), clock.frameLimit - 1), clock) }
    clipboard = nil
    seek(Double(project.playhead) / clock.fps, preferring: project.selected)
    if clips.indices.contains(project.selected) { targetClip(project.selected) }
  }
}
