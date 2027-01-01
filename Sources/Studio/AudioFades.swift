import CutCore
import Foundation

enum FadeKind: CaseIterable, Hashable {
  case fadeIn, fadeOut, crossfade
}

extension Clip {
  var audioFades: EJAudioFades {
    EJAudioFades(fadeIn: Int64(fadeIn), fadeOut: Int64(fadeOut), crossfade: Int64(crossfade))
  }

  /// Apply sample trims in recording time, then shift onto the clip grid.
  /// A fade can use partial edge frames. Crossfades require whole handles.
  func availableAudio(wholeFrames: Bool = false) -> Range<Int> {
    guard hasAudio else { return 0..<0 }
    guard let media else { return 0..<Int(sourceFrames) }
    let timing = audio.precision
    let lower = max(media.audioSeconds.lowerBound, timing?.lower ?? 0)
    let upper = min(media.audioSeconds.upperBound, timing?.upper ?? 86400)
    guard upper > lower else { return 0..<0 }
    let maximum = Double(sourceFrames)
    let start = (lower + audio.delaySeconds) * rate.fps
    let end = (upper + audio.delaySeconds) * rate.fps
    let first = min(maximum, max(0, wholeFrames ? ceil(start - 1e-7) : floor(start + 1e-7)))
    let last = min(maximum, max(first, wholeFrames ? floor(end + 1e-7) : ceil(end - 1e-7)))
    return Int(first)..<Int(last)
  }

  /// The portion of this clip that actually contains sound, on the timeline.
  /// A video can have a silent head or tail, or expose no audio after trimming.
  var audioFrames: Range<Int> {
    let start = sourceOffset
    let audible = availableAudio().clamped(to: start..<(start + frames))
    return (position + audible.lowerBound - start)..<(position + audible.upperBound - start)
  }

  /// A collapsed row prefers a contributor that can actually be heard.
  /// Keep partly audible frames at the edge of a sample-accurate mute.
  func audible(at frame: Int) -> Bool {
    guard mixGain > 0, audio.busGain > 0, audioFrames.contains(frame) else { return false }
    let ranges = audio.redactedRanges
    guard !ranges.isEmpty else { return true }
    let instant = sourceStart + Double(frame - position) / rate.fps - audio.delaySeconds
    let lower = max(instant, media?.audioSeconds.lowerBound ?? 0, audio.precision?.lower ?? 0)
    let upper = min(
      instant + 1 / rate.fps, media?.audioSeconds.upperBound ?? 86400,
      audio.precision?.upper ?? 86400)
    guard upper > lower else { return false }
    var lo = 0
    var hi = ranges.count
    while lo < hi {
      let mid = (lo + hi) / 2
      if ranges[mid].upperBound <= lower { lo = mid + 1 } else { hi = mid }
    }
    return lo == ranges.count || ranges[lo].lowerBound > lower + 1e-9
      || ranges[lo].upperBound < upper - 1e-9
  }

  private func handles(into next: Clip) -> (before: Int, after: Int) {
    // Both sources must cover the same complete ramp, sample for sample.
    let left = availableAudio(wholeFrames: true)
    let right = next.availableAudio(wholeFrames: true)
    let edge = sourceOffset + frames
    guard left.contains(edge - 1), right.contains(next.sourceOffset) else { return (0, 0) }
    return (
      min(next.sourceOffset - right.lowerBound, edge - left.lowerBound),
      min(left.upperBound - edge, right.upperBound - next.sourceOffset)
    )
  }

  /// A crossfade needs extra audio from either side of the picture cut.
  /// Center it when possible and bias it towards the available handle otherwise.
  func crossfadeLead(into next: Clip, frames: Int) -> Int {
    let available = handles(into: next)
    return min(available.before, max(frames / 2, frames - available.after))
  }

  func crossfadeLimit(into next: Clip) -> Int {
    let available = handles(into: next)
    return max(
      0,
      min(
        available.before + available.after, audioFrames.count - fadeIn,
        next.audioFrames.count - next.fadeOut))
  }
}

extension Array where Element == Clip {
  /// The engine sees the source duration, but an audio track can cover only
  /// part of that time. Shrink impossible ramps in the current transaction,
  /// before publishing it. Undo and redo retain their own effective values.
  mutating func constrainFades(in timeline: OpaquePointer) {
    let revision = EJCutRevision(timeline)
    var starts = [[Int: Int]](repeating: [:], count: 32)
    var indexed = false
    for i in indices {
      var clip = self[i]
      guard clip.fadeIn > 0 || clip.fadeOut > 0 || clip.crossfade > 0 else { continue }
      let duration = clip.audioFrames.count
      clip.fadeIn = Swift.min(duration, clip.fadeIn)
      clip.fadeOut = Swift.min(duration - clip.fadeIn, clip.fadeOut)
      if clip.crossfade > 0 {
        if !indexed {
          indexed = true
          for j in indices { starts[self[j].layer][self[j].position] = j }
        }
        // Core already reserves time between neighboring joins. A clip
        // with a shortened audio span can only touch one of those joins.
        let next = starts[clip.layer][clip.end]
        let limit = next.map { clip.crossfadeLimit(into: self[$0]) } ?? 0
        clip.crossfade = Swift.min(clip.crossfade, limit)
      }
      if clip.fadeIn != self[i].fadeIn || clip.fadeOut != self[i].fadeOut
        || clip.crossfade != self[i].crossfade
      {
        let updated = EJCutConstrainFades(timeline, revision, i, clip.audioFades)
        precondition(updated)
        self[i] = clip
      }
    }
  }
}

extension Studio {
  func fadeLimit(id: Int, kind: FadeKind) -> Int {
    guard let index = clips.firstIndex(where: { $0.id == id }) else { return 0 }
    return fadeLimit(index: index, kind: kind)
  }

  func fadeLimit(index: Int, kind: FadeKind) -> Int {
    guard independent, clips.indices.contains(index) else { return 0 }
    let clip = clips[index]
    let duration = clip.audioFrames.count
    guard duration > 0 else { return 0 }
    let previous = lookup.hit(clip.position - 1, in: clips, layer: clip.layer)
    let incoming = previous.map { clips[$0].crossfade } ?? 0
    // Reserve the full opposite transition so consecutive ramps never
    // overlap even if a later trim changes which side supplies the handle.
    switch kind {
    case .fadeIn: return max(0, duration - clip.fadeOut - clip.crossfade)
    case .fadeOut: return max(0, duration - clip.fadeIn - incoming)
    case .crossfade:
      guard let index = lookup.hit(clip.end, in: clips, layer: clip.layer) else { return 0 }
      let next = clips[index]
      guard next.hasAudio else { return 0 }
      return max(
        0,
        min(
          duration - clip.fadeIn - incoming, next.audioFrames.count - next.fadeOut - next.crossfade,
          clip.crossfadeLimit(into: next)))
    }
  }

  @discardableResult
  func setFade(id: Int, kind: FadeKind, frames: Int) -> Bool {
    guard let index = clips.firstIndex(where: { $0.id == id }), unlocked(clips[index].layer),
      clips[index].hasAudio,
      frames >= 0, frames <= fadeLimit(index: index, kind: kind)
    else { return false }
    var settings = clips[index].audioFades
    switch kind {
    case .fadeIn: settings.fadeIn = Int64(frames)
    case .fadeOut:
      settings.fadeOut = Int64(frames)
      if frames > 0 { settings.crossfade = 0 }
    case .crossfade:
      settings.crossfade = Int64(frames)
      if frames > 0 { settings.fadeOut = 0 }
    }
    guard EJCutSetFades(timeline, revision, UInt64(id), settings) else { return false }
    playing = false
    refresh()
    targetClip(index)
    return true
  }
}
