import CutCore
import Foundation

enum PlacementMode: String, CaseIterable, Identifiable {
  case append = "Append"
  case insert = "Insert"
  case overwrite = "Overwrite"
  case replace = "Replace"
  var id: Self { self }
  var explanation: String {
    switch self {
    case .append: "Add to the end of the chosen track."
    case .insert: "Split at the playhead and move later clips on the destination tracks forward."
    case .overwrite: "Cover this interval on the destination tracks. Later clips stay in place."
    case .replace: "Swap the selected shot, keeping its length, track and picture settings."
    }
  }
}

struct SceneClipboard {
  var parts: [Clip]
  var options: [Int: ClipOptions]
  var span: Int
}

enum SceneAction {
  case copy, delete, group, ungroup
  case move(Int)
}

extension Clip {
  var interval: Range<Int> { position..<end }
  func portion(_ inside: Range<Int>, id: Int) -> Clip {
    var part = self
    part.id = id
    part.position = inside.lowerBound
    part.sourceStart = Double(sourceOffset + part.position - position) / rate.fps
    part.duration = Double(inside.count) / rate.fps
    if part.position != position { part.fadeIn = 0 }
    if inside.upperBound != end {
      part.picture.removeTransition()
      part.fadeOut = 0
      part.crossfade = 0
    }
    part.fadeIn = min(part.fadeIn, part.frames)
    part.fadeOut = min(part.fadeOut, part.frames - part.fadeIn)
    return part
  }
}

/// All members translate by the same amount, so they cannot collide with
/// one another. Build the stationary intervals once for drag and menu checks.
struct GroupPlacement {
  let id: UUID
  private(set) var members = [Int]()
  private var fixed: [[Range<Int>]]

  init(_ id: UUID, in studio: Studio) {
    self.id = id
    fixed = Array(repeating: [], count: studio.editing.tracks.count)
    for (i, clip) in studio.clips.enumerated() {
      if studio.editing.items[clip.id]?.group == id {
        members.append(i)
      } else {
        fixed[clip.layer].append(clip.interval)
      }
    }
    for i in fixed.indices { fixed[i].sort { $0.lowerBound < $1.lowerBound } }
  }

  func fits(in studio: Studio, layers: Int, frames: Int) -> Bool {
    for i in members {
      let clip = studio.clips[i]
      let destination = clip.layer + layers
      let start = clip.position + frames
      guard studio.unlocked(clip.layer),
        studio.accepts(destination, video: clip.hasVideo, audio: clip.hasAudio),
        start >= 0, start <= studio.rate.frameLimit - clip.frames
      else { return false }
      let lane = fixed[destination]
      let next = lane.firstIndexAtOrAbove(start + 1) { $0.upperBound }
      if next < lane.count && lane[next].lowerBound < start + clip.frames { return false }
    }
    return !members.isEmpty
  }
}

extension Studio {
  var nextClipID: Int { Int(EJCutSerial(timeline)) + 1 }

  func sceneIDs(containing id: Int) -> Set<Int> {
    guard let group = editing.items[id]?.group else { return [id] }
    return Set(editing.items.compactMap { $0.value.group == group ? $0.key : nil })
  }

  /// A batch either commits every clip and track option or leaves the old
  /// cut intact. Never transfer a crossfade to an unrelated new neighbor.
  @discardableResult
  func applyScene(
    _ proposal: [Clip], state: EditingState, target: Int? = nil, joins: [Int: Int] = [:]
  ) -> Bool {
    var result = proposal
    var state = state
    for c in proposal
    where c.picture.transition == .cut && state.items[c.id]?.picture.transitionFrames ?? 0 > 0 {
      state.items[c.id]?.picture.removeTransition()
    }
    if result.contains(where: { $0.crossfade > 0 }) {
      let index = TimelineIndex(result)
      var neighbors = joins
      for c in clips where c.crossfade > 0 {
        if let next = lookup.hit(c.end, in: clips, layer: c.layer) {
          neighbors[c.id] = clips[next].id
        }
      }
      for i in result.indices where result[i].crossfade > 0 {
        let c = result[i]
        if let next = index.hit(c.end, in: result, layer: c.layer), result[next].hasAudio,
          result[next].fadeIn == 0, neighbors[c.id] == result[next].id
        {
          result[i].crossfade = min(
            c.crossfade, c.frames - c.fadeIn, result[next].frames - result[next].fadeOut,
            c.crossfadeLimit(into: result[next]))
        } else {
          result[i].crossfade = 0
        }
      }
    }
    guard publish(result, state: state, canvas: format) else { return false }
    if let target, let i = clips.firstIndex(where: { $0.id == target }) { select(i) }
    return true
  }

  @discardableResult
  func scene(_ action: SceneAction, ids: Set<Int>, interval: Range<Int>? = nil) -> Bool {
    let chosen = clips.filter { ids.contains($0.id) && (interval?.overlaps($0.interval) ?? true) }
    guard !chosen.isEmpty else { return false }
    let start = max(interval?.lowerBound ?? 0, chosen.map(\.position).min()!)
    var state = editing
    var serial = nextClipID
    func allocate(_ id: Int) -> Int {
      defer { serial += 1 }
      if var metadata = editing.items[id] {
        metadata.sync = nil
        state.items[serial] = metadata
      }
      return serial
    }
    var parts = [Clip]()
    var remainder = [Clip]()
    for clip in clips {
      let span = interval.map { clip.interval.clamped(to: $0) } ?? clip.interval
      guard ids.contains(clip.id), !span.isEmpty else {
        remainder.append(clip)
        continue
      }
      if case .copy = action {} else if !unlocked(clip.layer) { return false }
      if clip.position < span.lowerBound {
        remainder.append(clip.portion(clip.position..<span.lowerBound, id: allocate(clip.id)))
      }
      if clip.end > span.upperBound {
        remainder.append(clip.portion(span.upperBound..<clip.end, id: allocate(clip.id)))
      }
      parts.append(clip.portion(span, id: clip.id))
    }
    switch action {
    case .copy:
      for i in parts.indices { parts[i].position -= start }
      sceneClipboard = SceneClipboard(
        parts: parts, options: editing.items.filter { ids.contains($0.key) },
        span: parts.map(\.end).max()!)
      objectWillChange.send()
      return true
    case .delete: return applyScene(remainder, state: state)
    case .group, .ungroup:
      let group: UUID?
      if case .group = action {
        guard parts.count > 1 else { return false }
        group = UUID()
      } else {
        group = nil
      }
      for c in parts { state.items[c.id, default: ClipOptions()].group = group }
    case .move(let position):
      guard position >= 0, position <= rate.frameLimit, position != start else { return false }
      for i in parts.indices {
        parts[i].position += position - start
        guard parts[i].end <= rate.frameLimit else { return false }
      }
    }
    return applyScene(remainder + parts, state: state, target: parts.first?.id)
  }

  @discardableResult
  func placeParts(_ payload: SceneClipboard, mode: PlacementMode, layer: Int?, at position: Int)
    -> Bool
  {
    guard let first = payload.parts.first, (0...rate.frameLimit).contains(position),
      first.rate == rate, payload.span > 0, payload.span <= rate.frameLimit,
      payload.parts.allSatisfy({
        $0.media == nil ? !imported : sources[$0.art] != nil && (imported || clips.isEmpty)
      })
    else { return false }
    var state = editing
    var serial = nextClipID
    if mode == .replace {
      guard let original = selectedClip, unlocked(original.layer), payload.parts.count == 1,
        first.frames >= original.frames,
        accepts(original.layer, video: first.hasVideo, audio: first.hasAudio)
      else { return false }
      var replacement = first.portion(
        first.position..<(first.position + original.frames), id: original.id)
      replacement.position = original.position
      replacement.layer = original.layer
      replacement.look = original.look
      replacement.picture = original.picture
      replacement.crossfade = 0
      state.items[original.id, default: ClipOptions()].content = first.content
      state.items[original.id]?.sync = nil
      if let incoming = payload.options[first.id] {
        var options = state.items[original.id] ?? ClipOptions()
        if let regions = incoming.picture.specialist?.regions, !regions.isEmpty {
          var image = options.picture.specialist ?? SpecialistPicture()
          image.regions = regions
          image.blur = incoming.picture.specialist?.blur ?? image.blur
          options.picture.specialist = image
        }
        if !incoming.audio.redactedRanges.isEmpty {
          options.audio.clearRedactions()
          for range in incoming.audio.redactedRanges {
            guard options.audio.redact(range) else { return false }
          }
        }
        state.items[original.id] = options
      }
      var output = clips
      output[selected] = replacement
      return applyScene(output, state: state, target: original.id)
    }
    let lanes = Set(payload.parts.map { layer ?? $0.layer })
    guard
      payload.parts.allSatisfy({
        accepts(layer ?? $0.layer, video: $0.hasVideo, audio: $0.hasAudio)
      })
    else { return false }
    let start =
      mode == .append ? (clips.filter { lanes.contains($0.layer) }.map(\.end).max() ?? 0) : position
    guard start <= rate.frameLimit - payload.span else { return false }
    let end = start + payload.span
    var result = [Clip]()
    for clip in clips {
      guard lanes.contains(clip.layer), clip.end > start,
        mode == .insert || (mode == .overwrite && clip.position < end)
      else {
        result.append(clip)
        continue
      }
      if clip.position < start {
        result.append(clip.portion(clip.position..<start, id: clip.id))
      }
      let tail = mode == .insert ? max(clip.position, start) : end
      if tail < clip.end {
        var after = clip.portion(tail..<clip.end, id: clip.id)
        if clip.position < start {
          after.id = serial
          state.items[serial] = editing.items[clip.id]
          state.items[serial]?.sync = nil
          serial += 1
        }
        if mode == .insert { after.position += payload.span }
        result.append(after)
      }
    }
    let target = serial
    var groups: [UUID: UUID] = [:]
    var pairs = [UUID: UUID]()
    let pairSizes = Dictionary(
      grouping: payload.parts.compactMap { payload.options[$0.id]?.sync }, by: { $0 }
    ).mapValues(\.count)
    var joins = [Int: Int]()
    if payload.parts.contains(where: { $0.crossfade > 0 }) {
      let index = TimelineIndex(payload.parts)
      for (i, c) in payload.parts.enumerated() where c.crossfade > 0 {
        if let other = index.hit(c.end, in: payload.parts, layer: c.layer) {
          joins[target + i] = target + other
        }
      }
    }
    let routes = activeRoutes
    for var clip in payload.parts {
      var options = payload.options[clip.id] ?? ClipOptions()
      if let route = routes[options.audio.bus] { options.audio.route = route }
      if let group = options.group {
        if groups[group] == nil { groups[group] = UUID() }
        options.group = groups[group]
      }
      if let pair = options.sync, pairSizes[pair] == 2 {
        if pairs[pair] == nil { pairs[pair] = UUID() }
        options.sync = pairs[pair]
      } else {
        options.sync = nil
      }
      options.content = clip.content
      state.items[serial] = options
      clip.position += start
      clip.id = serial
      clip.layer = layer ?? clip.layer
      result.append(clip)
      serial += 1
    }
    return applyScene(result, state: state, target: target, joins: joins)
  }

  @discardableResult
  func pasteSelection(mode: PlacementMode, layer: Int) -> Bool {
    guard let f = clipboard else { return false }
    var part = Clip(
      id: 0, art: f.art, title: sources[f.art]?.name ?? "", duration: Double(f.frames) / rate.fps,
      gain: f.gain, sourceStart: Double(f.source) / rate.fps,
      layer: layer, look: f.look, sourceFrames: f.sourceFrames, media: sources[f.art], rate: rate,
      fadeIn: f.fadeIn, fadeOut: f.fadeOut, content: f.options.content)
    part.mutedGain = f.gain == 0 ? f.unmuteGain : nil
    part.picture = f.options.picture
    return placeParts(
      SceneClipboard(parts: [part], options: [0: f.options], span: f.frames), mode: mode,
      layer: layer, at: playheadFrame)
  }

  @discardableResult
  func addTrack(_ content: TrackContent, name: String) -> Bool {
    var state = editing
    let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard state.tracks.count < 32 else { return false }
    state.tracks.append(
      EditTrack(
        layer: state.tracks.count,
        name: clean.isEmpty ? "\(content.rawValue) \(state.tracks.count+1)" : clean,
        content: content))
    return setState(state)
  }

  @discardableResult func reorderTrack(_ layer: Int, to other: Int) -> Bool {
    guard layer != other, unlocked(layer), unlocked(other) else { return false }
    var state = editing
    let moved = state.tracks.remove(at: layer)
    state.tracks.insert(moved, at: other)
    let order = Dictionary(
      uniqueKeysWithValues: state.tracks.enumerated().map { ($0.element.layer, $0.offset) })
    guard state.tracks.allSatisfy({ !$0.locked || order[$0.layer] == $0.layer }) else {
      return false
    }
    for i in state.tracks.indices { state.tracks[i].layer = i }
    var result = clips
    for i in result.indices { result[i].layer = order[result[i].layer]! }
    return publish(result, state: state, canvas: format)
  }

  @discardableResult func detachSound(index: Int) -> Bool {
    guard clips.indices.contains(index) else { return false }
    let c = clips[index]
    guard c.hasVideo, c.hasAudio, unlocked(c.layer), !c.audioFrames.isEmpty else { return false }
    var state = editing
    var result = clips
    let lane =
      state.tracks.first { track in
        track.content == .sound && !track.locked
          && !clips.contains { $0.layer == track.layer && $0.interval.overlaps(c.interval) }
      }?.layer ?? state.tracks.count
    if lane == state.tracks.count {
      guard lane < 32 else { return false }
      state.tracks.append(EditTrack(layer: lane, name: "Detached sound", content: .sound))
    }
    let sync = UUID()
    state.items[c.id, default: ClipOptions()].content = .picture
    state.items[c.id]?.sync = sync
    var sound = c
    sound.id = nextClipID
    sound.content = .sound
    sound.layer = lane
    sound.crossfade = 0
    result[index].content = .picture
    result[index].fadeIn = 0
    result[index].fadeOut = 0
    result[index].crossfade = 0
    if let previous = lookup.hit(c.position - 1, in: clips, layer: c.layer) {
      result[previous].crossfade = 0
    }
    state.items[sound.id] = ClipOptions(content: .sound, sync: sync)
    state.items[sound.id]?.audio = c.audio
    state.items[c.id]?.audio = .init()
    return publish(result + [sound], state: state, canvas: format)
  }

  func pair(for index: Int) -> (video: Int, audio: Int, offset: Int)? {
    guard clips.indices.contains(index), let sync = editing.items[clips[index].id]?.sync,
      let other = clips.indices.first(where: {
        $0 != index && editing.items[clips[$0].id]?.sync == sync
          && clips[$0].art == clips[index].art
      })
    else { return nil }
    let v = clips[index].hasVideo ? index : other
    let a = v == index ? other : index
    return (
      v, a, clips[a].position - clips[a].sourceOffset - clips[v].position + clips[v].sourceOffset
    )
  }

  @discardableResult func syncSound(index: Int, relink: Bool) -> Bool {
    guard let pair = pair(for: index) else { return false }
    var result = clips
    var state = editing
    let picture = clips[pair.video]
    let audio = clips[pair.audio]
    guard unlocked(picture.layer), unlocked(audio.layer) else { return false }
    if relink {
      guard accepts(picture.layer, video: true, audio: true) else { return false }
      state.items[picture.id]?.content = .linked
      state.items[picture.id]?.sync = nil
      state.items[picture.id]?.audio = audio.audio
      result[pair.video].gain = audio.gain
      result[pair.video].mutedGain = audio.mutedGain
      result[pair.video].fadeIn = min(audio.fadeIn, picture.frames)
      result[pair.video].fadeOut = min(audio.fadeOut, picture.frames - result[pair.video].fadeIn)
      result[pair.video].content = .linked
      result.remove(at: pair.audio)
    } else {
      guard pair.offset != 0, audio.position >= pair.offset else { return false }
      result[pair.audio].position -= pair.offset
    }
    return applyScene(result, state: state, target: picture.id)
  }
}
