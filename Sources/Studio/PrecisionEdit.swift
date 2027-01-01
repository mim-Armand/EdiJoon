import CutCore
import Foundation

/// Positions are exclusive at the right edge. A drag only changes a proposed
/// value. The underlying timeline, undo history and player change once at drop.
enum PrecisionTool: String, CaseIterable {
  case start = "Trim start"
  case end = "Trim end"
  case rollIn = "Roll start"
  case rollOut = "Roll end"
  case fadeIn = "Fade in"
  case fadeOut = "Fade out"
  case crossIn = "Crossfade at start"
  case crossOut = "Crossfade at end"

  var leading: Bool { self == .start || self == .rollIn || self == .fadeIn || self == .crossIn }
  var roll: Bool { self == .rollIn || self == .rollOut }
  var cross: Bool { self == .crossIn || self == .crossOut }
  var audio: Bool { self == .fadeIn || self == .fadeOut || cross }
  var title: String { cross ? "Crossfade" : rawValue }
}

struct PrecisionEdit: Equatable {
  let projectID: UUID
  let revision: UInt64
  let index: Int
  let id: Int
  let layer: Int
  let tool: PrecisionTool
  let left: Int?
  let right: Int?
  let boundary: Int
  let limits: ClosedRange<Int>
  /// Absolute boundary for a trim or roll, duration in frames for a fade.
  let value: Int

  init?(_ tool: PrecisionTool, index: Int, in studio: Studio) {
    guard studio.independent, studio.clips.indices.contains(index) else { return nil }
    let clips = studio.clips
    let clip = clips[index]
    self.tool = tool
    self.index = index
    projectID = studio.projectID
    revision = studio.revision
    id = clip.id
    layer = clip.layer
    let neighbors = studio.lookup.neighbors(at: clip.position - 1, in: clips, layer: clip.layer)
    let previous = neighbors.before
    let next = studio.lookup.neighbors(at: clip.position, in: clips, layer: clip.layer).after
    if tool == .fadeIn || tool == .fadeOut {
      let audio = clip.audioFrames
      guard !audio.isEmpty else { return nil }
      boundary = tool.leading ? audio.lowerBound : audio.upperBound
    } else {
      boundary = tool.leading ? clip.position : clip.end
    }
    left = tool.leading ? previous.flatMap { clips[$0].end == clip.position ? $0 : nil } : index
    right = tool.leading ? index : next.flatMap { clips[$0].position == clip.end ? $0 : nil }
    if tool.roll || tool.cross {
      guard let left, let right else { return nil }
      let a = clips[left]
      let b = clips[right]
      if tool.roll {
        value = boundary
        let lower = max(a.position + 1, b.position - b.sourceOffset)
        let upper = min(b.end - 1, a.position + Int(a.sourceFrames) - a.sourceOffset)
        limits = lower...upper
      } else {
        guard a.hasAudio, b.hasAudio, a.audioFrames.contains(boundary - 1),
          b.audioFrames.contains(boundary)
        else { return nil }
        value = a.crossfade
        limits = 0...studio.fadeLimit(index: left, kind: .crossfade)
      }
    } else if tool.audio {
      guard clip.hasAudio else { return nil }
      value = tool.leading ? clip.fadeIn : clip.fadeOut
      limits = 0...studio.fadeLimit(index: index, kind: tool.leading ? .fadeIn : .fadeOut)
    } else {
      value = boundary
      if tool.leading {
        let lower = max(previous.map { clips[$0].end } ?? 0, clip.position - clip.sourceOffset)
        limits = lower...(clip.end - 1)
      } else {
        let upper = min(
          next.map { clips[$0].position } ?? studio.rate.frameLimit,
          clip.position + Int(clip.sourceFrames) - clip.sourceOffset)
        limits = (clip.position + 1)...upper
      }
    }
  }

  func valid(in studio: Studio) -> Bool {
    projectID == studio.projectID && revision == studio.revision
      && studio.clips.indices.contains(index)
      && studio.clips[index].id == id
      && (left.map(studio.clips.indices.contains) ?? true)
      && (right.map(studio.clips.indices.contains) ?? true)
  }

  func loop(in studio: Studio, seconds: Double) -> Range<Int>? {
    guard valid(in: studio), seconds.isFinite, (0.25...5).contains(seconds) else { return nil }
    let radius = max(1, Int((studio.rate.fps * seconds).rounded()))
    return max(0, boundary - radius)..<min(studio.lookup.end, boundary + radius)
  }

  /// Sample the two original sources directly. The media offset tracks the
  /// proposed join even when it falls outside the currently visible excerpt.
  func frames(at proposed: Int, in studio: Studio) -> (out: ReelFrame?, incoming: ReelFrame?) {
    guard valid(in: studio), limits.contains(proposed) else { return (nil, nil) }
    let cut = tool.audio ? boundary : proposed
    func frame(_ index: Int?, _ position: Int) -> ReelFrame? {
      guard let index else { return nil }
      let clip = studio.clips[index]
      if index != self.index && !tool.roll && !tool.cross { return nil }
      return ReelFrame(edge: clip, index: index, time: position)
    }
    return (frame(left, cut - 1), frame(right, cut))
  }
}

extension ReelFrame {
  init(edge clip: Clip, index: Int, time: Int) {
    media = clip.media
    hasVideo = clip.hasVideo
    rate = clip.rate
    art = clip.art
    frame = clip.sourceOffset + time - clip.position
    name = clip.title
    look = clip.look
    self.index = index
    self.time = time
  }
}

extension Studio {
  /// A range look or gain splits the clip at each interior boundary. Preserve
  /// the entire audible ramp on its original fragment, including any silent
  /// picture frames between a clip edge and the start or end of its audio.
  func dividesFade(_ range: ClipRange) -> Bool {
    guard range.valid(in: self) else { return false }
    return dividesFade(index: range.index, at: range.frames.lowerBound)
      || dividesFade(index: range.index, at: range.frames.upperBound)
  }

  func dividesFade(index: Int, at edge: Int) -> Bool {
    let clip = clips[index]
    guard independent, clip.position < edge, edge < clip.end else { return false }
    let previous = lookup.hit(clip.position - 1, in: clips, layer: clip.layer)
    let incoming = previous.map { clips[$0].crossfade } ?? 0
    // Both fragments have to reserve the whole transition, even when the
    // current source handles bias most of the overlap towards one side.
    let start =
      clip.fadeIn > 0 ? clip.audioFrames.lowerBound + clip.fadeIn : clip.position + incoming
    let end =
      clip.fadeOut > 0 ? clip.audioFrames.upperBound - clip.fadeOut : clip.end - clip.crossfade
    return edge < start || edge > end
  }

  @discardableResult func applyPrecision(_ edit: PrecisionEdit, value: Int) -> Bool {
    guard edit.valid(in: self), unlocked(edit.layer), edit.limits.contains(value),
      value != edit.value
    else {
      return false
    }
    let success: Bool
    if edit.tool.audio {
      let owner = edit.tool.cross ? edit.left! : edit.index
      let kind: FadeKind = edit.tool.cross ? .crossfade : edit.tool.leading ? .fadeIn : .fadeOut
      success = setFade(id: clips[owner].id, kind: kind, frames: value)
    } else {
      if edit.tool.roll, let a = edit.left, let b = edit.right {
        success = EJCutRoll(
          timeline, revision, UInt64(clips[a].id), UInt64(clips[b].id), Int64(value))
      } else {
        success = EJCutEdge(timeline, revision, UInt64(edit.id), edit.tool.leading, Int64(value))
      }
      if success { refresh() }
    }
    guard success else { return false }
    let edge = edit.tool.audio ? edit.boundary : value
    seek(Double(edit.tool.leading ? edge : edge - 1) / rate.fps, preferring: edit.index)
    return true
  }

  @discardableResult func ripple(_ range: ClipRange, allLayers: Bool) -> Bool {
    guard range.valid(in: self), unlocked(range.layer),
      range.frames.clamped(to: range.limits) == range.frames,
      !allLayers
        || !clips.contains(where: { !unlocked($0.layer) && $0.end > range.frames.lowerBound })
    else { return false }
    let position = range.frames.lowerBound
    // CutCore handles a lane-only edit or a plain timeline directly. A
    // program edit also has to move text, markers and paired media together.
    if allLayers
      && (!editing.items.isEmpty || !overlays.isEmpty || editing.notes != nil
        || editing.selection != nil)
    {
      // Imported captions and timeline markers can extend beyond the final
      // shot. Shift that material too, without extending the playable cut.
      let end = max(
        lookup.end, overlays.lazy.map(\.end).max() ?? 0,
        editing.notes?.lazy.map { $0.frame + 1 }.max() ?? 0)
      let kept = [0..<position, range.frames.upperBound..<end].filter { !$0.isEmpty }
      guard let map = TranscriptMap(keeping: kept, end: end),
        let edit = mappedCut(map, keepSelection: true),
        applyScene(edit.clips, state: edit.state, joins: edit.joins)
      else { return false }
    } else if clips.allSatisfy({
      (allLayers || $0.layer == range.layer) && range.frames.lowerBound <= $0.position
        && range.frames.upperBound >= $0.end
    }) {
      return publish([], state: editing, canvas: format)
    } else {
      guard
        EJCutRipple(
          timeline, revision, UInt64(range.id),
          Int64(position - clips[range.index].position),
          Int64(range.frames.count), allLayers)
      else { return false }
      if !allLayers,
        position == clips[range.index].position
          || range.frames.upperBound == clips[range.index].end,
        let outgoing = lookup.hit(position - 1, in: clips, layer: range.layer),
        clips[outgoing].picture.transition != .cut
      {
        // At an existing edge no new IDs are allocated. Drop the transition
        // explicitly so a dissolve cannot bring back the deleted frames.
        var state = editing
        state.items[clips[outgoing].id]?.picture.removeTransition()
        reload(state)
      } else {
        reload()
      }
    }
    seek(
      Double(position) / rate.fps, preferring: lookup.hit(position, in: clips, layer: range.layer))
    return true
  }

  /// A gap is a lane property. The other lane can still be playing.
  func gap(on layer: Int, at frame: Int) -> Range<Int>? {
    guard unlocked(layer), frame >= 0 else { return nil }
    let pair = lookup.neighbors(at: frame, in: clips, layer: layer)
    let start = pair.before.map { clips[$0].end } ?? 0
    guard start <= frame, let after = pair.after else { return nil }
    return start..<clips[after].position
  }

  @discardableResult func closeGap(on layer: Int, at frame: Int) -> Bool {
    guard let gap = gap(on: layer, at: frame),
      EJCutCloseGap(timeline, revision, Int32(layer), Int64(gap.lowerBound), Int64(gap.count))
    else { return false }
    refresh()
    let start = gap.lowerBound
    seek(Double(start) / rate.fps, preferring: lookup.hit(start, in: clips, layer: layer))
    return true
  }
}
