import CutCore
import SwiftUI

struct Clip: Identifiable, Hashable {
  let id: Int
  let art: Int
  let title: String
  let duration: Double
  let gain: Double
  var sourceStart: Double = 0
  var frames: Int { Int((duration * Studio.fps).rounded()) }
}

/// One timeline per workspace. UI and agent callbacks run on the main queue.
final class Studio: ObservableObject {
  static let fps = 30.0
  static let reel = ["Red sails", "First light", "Deep blue", "Canyon road", "Pine pass", "Aurora"]
  let motion: Bool
  let projectID = UUID()
  private static let titles = [
    "The crossing", "Headland", "Drift", "Northbound", "Cascades", "Last light",
  ]

  private let timeline: OpaquePointer
  private var lastAudibleGain: [Int: Double] = [:]
  private var dismissal: Task<Void, Never>?
  @Published private(set) var clips: [Clip]
  @Published var selected: Int = 1
  @Published var time: Double = 7.5
  @Published var playing = false
  @Published var sheet = false
  @Published var notice: String?

  init(motion: Bool = false) {
    self.motion = motion
    let lengths: [Int64] = [105, 150, 90, 135, 75, 135]
    let initial = Self.titles.indices.map { i in
      EJSegment(
        id: UInt64(i + 1), source: Int32(i), sourceFrames: Int64(5 * Self.fps),
        start: 0, frames: motion ? lengths[i] : Int64(5 * Self.fps), gain: 1)
    }
    let cut = initial.withUnsafeBufferPointer { EJCutCreate($0.baseAddress!, $0.count) }!
    timeline = cut
    clips = Self.read(cut, motion: motion)
  }

  deinit {
    dismissal?.cancel()
    EJCutDestroy(timeline)
  }

  private static func read(_ cut: OpaquePointer, motion: Bool) -> [Clip] {
    (0..<EJCutCount(cut)).map { i in
      var item = EJSegment()
      let ok = EJCutRead(cut, i, &item)
      precondition(ok)
      let art = Int(item.source)
      return Clip(
        id: Int(item.id), art: art, title: (motion ? reel : titles)[art],
        duration: Double(item.frames) / fps, gain: item.gain,
        sourceStart: Double(item.start) / fps)
    }
  }

  var revision: UInt64 { EJCutRevision(timeline) }
  var clip: Clip { clips[min(max(selected, 0), clips.count - 1)] }
  var duration: Double { Double(EJCutFrames(timeline)) / Self.fps }
  var canUndo: Bool { EJCutCanUndo(timeline) }
  var canRedo: Bool { EJCutCanRedo(timeline) }

  // Keep continuous transport time for smooth playback. An edit addresses the
  // frame containing that instant, even when playback stops at the end.
  var playheadFrame: Int {
    let frame = Int((time * Self.fps + 1e-9).rounded(.down))
    return min(max(0, frame), Int(EJCutFrames(timeline)) - 1)
  }
  var frameTime: Double { Double(playheadFrame) / Self.fps }

  private func startFrame(_ index: Int) -> Int {
    clips.prefix(max(0, index)).reduce(0) { $0 + $1.frames }
  }

  func start(_ index: Int) -> Double {
    Double(startFrame(index)) / Self.fps
  }

  func select(_ index: Int) {
    guard clips.indices.contains(index) else { return }
    selected = index
    time = Double(startFrame(index) + clips[index].frames / 2) / Self.fps
  }

  func seek(_ t: Double) {
    guard t.isFinite else { return }
    time = min(max(0, t), duration)
    // Sum integer frames so adjacent fractional clips share one boundary.
    let frame = playheadFrame
    var edge = 0
    for (i, item) in clips.enumerated() {
      edge += item.frames
      if frame < edge {
        if selected != i { selected = i }
        break
      }
    }
  }

  private func refresh() {
    clips = Self.read(timeline, motion: motion)
    seek(time)
  }

  func split() {
    let offset = playheadFrame - startFrame(selected)
    let original = clip
    guard time < duration, offset > 0, offset < original.frames,
      EJCutSplit(timeline, revision, UInt64(original.id), Int64(offset))
    else {
      announce("Move the playhead inside a clip")
      return
    }
    let next = selected + 1
    clips = Self.read(timeline, motion: motion)
    if original.gain == 0 { lastAudibleGain[clips[next].id] = lastAudibleGain[original.id] }
    seek(start(next))
  }

  func remove() {
    guard clips.count > 1 else {
      announce("Keep at least one clip")
      return
    }
    let index = selected
    if EJCutRemove(timeline, revision, UInt64(clip.id)) {
      clips = Self.read(timeline, motion: motion)
      select(min(index, clips.count - 1))
    }
  }

  func trim(_ seconds: Double) {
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
    clips = Self.read(timeline, motion: motion)
    if time >= duration || playheadFrame >= startFrame(index + 1) { select(index) }
  }

  func volume(_ gain: Double) {
    guard gain.isFinite else { return }
    if EJCutGain(timeline, revision, UInt64(clip.id), min(2, max(0, gain))) {
      if gain <= 0 && clip.gain > 0 { lastAudibleGain[clip.id] = clip.gain }
      clips = Self.read(timeline, motion: motion)
    }
  }

  func toggleMute() {
    volume(clip.gain == 0 ? (lastAudibleGain[clip.id] ?? 1) : 0)
  }

  func move(_ direction: Int) {
    guard direction == -1 || direction == 1, clips.indices.contains(selected) else { return }
    let target = selected + direction
    guard clips.indices.contains(target) else {
      announce("Already at the edge of the timeline")
      return
    }
    if EJCutMove(timeline, revision, UInt64(clip.id), target) {
      clips = Self.read(timeline, motion: motion)
      select(target)
    }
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
