import Foundation

extension Studio {
  /// Map each pair of touching boundaries with one rule. A collapsed edit
  /// aborts the operation rather than exposing frames outside its source.
  private func conformed(_ originals: [Clip], to clock: FrameRate) throws -> [Clip] {
    if clock == rate { return originals }
    if library.values.contains(where: ProjectFile.needsOriginalDuration) {
      throw ImportError.changedRate
    }
    let factor = clock.fps / rate.fps
    func convert(_ n: Int) -> Int { Int((Double(n) * factor).rounded()) }
    return try originals.map { original in
      var c = original
      c.rate = clock
      c.position = convert(original.position)
      c.sourceFrames = original.media?.frameCount(at: clock) ?? Int64(ceil(5 * clock.fps - 1e-7))
      let source = convert(original.sourceOffset)
      let length = min(convert(original.end) - c.position, Int(c.sourceFrames) - source)
      guard length > 0 else { throw ImportError.changedRate }
      c.sourceStart = Double(source) / clock.fps
      c.duration = Double(length) / clock.fps
      c.fadeIn = min(length, convert(original.fadeIn))
      c.fadeOut = min(length - c.fadeIn, convert(original.fadeOut))
      c.crossfade = min(length - c.fadeIn, convert(original.crossfade))
      return c
    }
  }

  @discardableResult
  func setCanvas(_ output: VideoFormat?) -> Bool {
    let auto = clips.lazy.compactMap { $0.media?.format }.first
    let next = output ?? auto
    let clock = next?.rate ?? .standard
    guard next?.isValid != false, format != next || editing.customCanvas != (output != nil),
      let result = try? conformed(clips, to: clock)
    else { return false }
    var state = editing
    state.customCanvas = output != nil
    state.rescale(from: rate, to: clock)
    return publish(result, state: state, canvas: next)
  }

  func addMedia(_ items: [MediaSource], toLibraryOnly: Bool) throws {
    guard !items.isEmpty else { return }
    let replace = !imported && !clips.isEmpty
    guard items.count + (replace ? 0 : library.count) <= 4096,
      nextSourceID <= Int(Int32.max) - items.count
    else { throw ImportError.limit }
    var state = editing
    if replace {
      state.items = [:]
      state.overlays = []
      state.selection = nil
      state.notes = nil
      state.comparisons = nil
      state.specialist = nil
      state.sequenceID = nil
      state.sequenceName = nil
    }
    let canvas =
      (replace && !editing.customCanvas ? nil : format) ?? items.lazy.compactMap { $0.format }.first
    let clock = canvas?.rate ?? .standard
    var result = try conformed(replace ? [] : clips, to: clock)
    state.rescale(from: rate, to: clock)
    let nextID = nextClipID
    var tails = Array(repeating: 0, count: state.tracks.count)
    for c in result { tails[c.layer] = max(tails[c.layer], c.end) }
    let base = nextSourceID
    let start = result.count
    for (i, source) in items.enumerated() {
      if toLibraryOnly {
        state.library.append(base + i)
        continue
      }
      let suggested = source.hasVideo ? 0 : 1
      let order = [suggested] + Array(state.tracks.indices)
      guard
        let lane = order.first(where: { layer in
          let t = state.tracks[layer]
          return !t.locked
            && (t.content == .linked || (t.content == .sound && !source.hasVideo)
              || (t.content == .picture && !source.hasAudio))
        })
      else { throw ImportError.noTrack }
      let frames = source.frameCount(at: clock)
      let length = source.isStill ? max(1, Int((5 * clock.fps).rounded())) : Int(frames)
      result.append(
        Clip(
          id: nextID + i, art: base + i, title: source.name, duration: Double(length) / clock.fps,
          gain: 1, position: tails[lane], layer: lane, sourceFrames: frames, media: source,
          rate: clock))
      tails[lane] += length
    }
    let old = sources
    for (i, source) in items.enumerated() { sources[base + i] = source }
    nextSourceID += items.count
    guard publish(result, state: state, canvas: canvas) else {
      sources = old
      nextSourceID = base
      throw ImportError.changedRate
    }
    if !toLibraryOnly { seek(self.start(start), preferring: start) }
  }

  @discardableResult func placeSource(
    art: Int, range: Range<Int>, content: TrackContent,
    mode: PlacementMode, layer: Int
  ) -> Bool {
    guard let source = library[art], !source.isOffline, !range.isEmpty, range.lowerBound >= 0,
      range.upperBound <= source.frameCount(at: rate), content != .picture || source.hasVideo,
      content != .sound || source.hasAudio
    else { return false }
    let part = Clip(
      id: 0, art: art, title: source.name, duration: Double(range.count) / rate.fps,
      gain: 1, sourceStart: Double(range.lowerBound) / rate.fps, layer: layer,
      sourceFrames: source.frameCount(at: rate), media: source, rate: rate, content: content)
    return placeParts(
      SceneClipboard(parts: [part], options: [:], span: range.count), mode: mode, layer: layer,
      at: playheadFrame)
  }
}
