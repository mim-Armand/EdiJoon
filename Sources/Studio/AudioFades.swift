import CoreMedia
import CutCore
import Foundation

enum FadeKind: CaseIterable, Hashable {
  case fadeIn, fadeOut, crossfade
}

extension Clip {
  var audioFades: EJAudioFades {
    EJAudioFades(fadeIn: Int64(fadeIn), fadeOut: Int64(fadeOut), crossfade: Int64(crossfade))
  }

  /// Express the track in the same integer grid as a clip. The last frame
  /// can contain a partial buffer, just like the last frame of an import.
  private var availableAudio: Range<Int> {
    guard let media else { return 0..<Int(sourceFrames) }
    guard let time = media.audioTimeRange, time.isValid, !time.isEmpty,
      time.start.isNumeric, time.end.isNumeric
    else { return 0..<0 }
    let maximum = Double(sourceFrames)
    let first = min(maximum, max(0, floor(time.start.seconds * rate.fps + 1e-7)))
    let last = min(maximum, max(first, ceil(time.end.seconds * rate.fps - 1e-7)))
    return Int(first)..<Int(last)
  }

  private func handles(into next: Clip) -> (before: Int, after: Int) {
    let left = availableAudio
    let right = next.availableAudio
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
    return available.before + available.after
  }
}

extension Studio {
  func fadeLimit(id: Int, kind: FadeKind) -> Int {
    guard let index = clips.firstIndex(where: { $0.id == id }) else { return 0 }
    return fadeLimit(index: index, kind: kind)
  }

  func fadeLimit(index: Int, kind: FadeKind) -> Int {
    guard independent, clips.indices.contains(index), clips[index].hasAudio else { return 0 }
    let clip = clips[index]
    let previous = lookup.hit(clip.position - 1, in: clips, layer: clip.layer)
    let incoming = previous.map { clips[$0].crossfade } ?? 0
    // Reserve the full opposite transition so consecutive ramps never
    // overlap even if a later trim changes which side supplies the handle.
    switch kind {
    case .fadeIn: return clip.frames - clip.fadeOut - clip.crossfade
    case .fadeOut: return clip.frames - clip.fadeIn - incoming
    case .crossfade:
      guard let index = lookup.hit(clip.end, in: clips, layer: clip.layer) else { return 0 }
      let next = clips[index]
      guard next.hasAudio else { return 0 }
      return min(
        clip.frames - clip.fadeIn - incoming, next.frames - next.fadeOut - next.crossfade,
        clip.crossfadeLimit(into: next))
    }
  }

  @discardableResult
  func setFade(id: Int, kind: FadeKind, frames: Int) -> Bool {
    guard let index = clips.firstIndex(where: { $0.id == id }), clips[index].hasAudio,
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
