import AVFoundation

/// Trim continuous source intervals separately. A gap between uses must not
/// silently disclose intervening footage or unrelated library recordings.
struct CompactPlan: Sendable {
  struct Segment: Sendable {
    var art: Int
    var span: Range<Int>
    var uses: [Int]
  }
  var segments = [Segment]()
  var extraFrames = 0
  var stills = 0

  init(_ clips: [Clip], margin: Int) {
    let lookup = TimelineIndex(clips)
    var spare = Array(repeating: 0, count: clips.count)
    for (i, c) in clips.enumerated() {
      let length = max(
        c.crossfade, c.picture.transition == .dissolve ? c.picture.transitionFrames : 0)
      guard length > 0, let j = lookup.hit(c.end, in: clips, layer: c.layer) else { continue }
      spare[i] = max(spare[i], length)
      spare[j] = max(spare[j], length)
    }
    let groups = Dictionary(grouping: clips.indices, by: { clips[$0].art })
    for key in groups.keys.sorted() {
      guard let members = groups[key], let first = members.first else { continue }
      if clips[first].media?.isStill == true {
        segments.append(Segment(art: key, span: 0..<Int(clips[first].sourceFrames), uses: members))
        stills += 1
        continue
      }
      let pieces = members.map { i -> Segment in
        let c = clips[i]
        let padding = max(0, min(c.rate.frameLimit, margin), spare[i])
        let delay = c.hasAudio ? c.audio.delaySeconds * c.rate.fps : 0
        var lo = max(0, c.sourceOffset - padding)
        var hi = min(Int(c.sourceFrames), c.sourceOffset + c.frames + padding)
        if delay != 0, let timing = c.audio.precision {
          let first = max(
            Int(floor((timing.lower ?? 0) * c.rate.fps + 1e-7)),
            c.sourceOffset - spare[i] - Int(ceil(delay)))
          let last = min(
            Int(c.sourceFrames), Int(ceil((timing.upper ?? 86400) * c.rate.fps - 1e-7)),
            c.sourceOffset + c.frames + spare[i] - Int(floor(delay)))
          if first < last {
            lo = min(lo, first)
            hi = max(hi, last)
          }
        }
        return Segment(art: key, span: lo..<hi, uses: [i])
      }.sorted { $0.span.lowerBound < $1.span.lowerBound }
      for part in pieces {
        if let last = segments.indices.last, segments[last].art == key,
          segments[last].span.upperBound >= part.span.lowerBound
        {
          segments[last].span =
            segments[last].span
            .lowerBound..<max(segments[last].span.upperBound, part.span.upperBound)
          segments[last].uses.append(contentsOf: part.uses)
        } else {
          segments.append(part)
        }
      }
    }
    for block in segments where clips[block.uses[0]].media?.isStill != true {
      var start = block.span.lowerBound
      for i in block.uses.sorted(by: { clips[$0].sourceOffset < clips[$1].sourceOffset }) {
        let c = clips[i]
        extraFrames += max(0, c.sourceOffset - start)
        start = max(start, c.sourceOffset + c.frames)
      }
      extraFrames += max(0, block.span.upperBound - start)
    }
  }

  private static func trim(
    _ media: MediaSource, frames: Range<Int>, rate: FrameRate, to file: URL
  ) async throws {
    let movie = media.hasVideo
    guard
      let session = AVAssetExportSession(
        asset: media.asset,
        presetName: movie ? AVAssetExportPresetHighestQuality : AVAssetExportPresetAppleM4A)
    else { throw CompactError.unavailable }
    let duration = try await media.asset.load(.duration)
    session.timeRange = CMTimeRange(
      start: rate.time(frames.lowerBound), end: min(duration, rate.time(frames.upperBound)))
    session.metadata = []
    try await session.export(to: file, as: movie ? .mov : .m4a)
  }

  #if os(macOS)
    @discardableResult
    static func trimOnMac(
      _ media: MediaSource, frames: Range<Int>, rate: FrameRate, to file: URL, offlineAudio: Bool,
      needsSoundTrack: Bool = false,
      progress: @escaping @Sendable (Double) async -> Void = { _ in }
    ) async throws -> Bool {
      let span = CMTimeRange(start: rate.time(frames.lowerBound), duration: rate.time(frames.count))
      let sound = media.audioTimeRange?.intersection(span)
      // The SDR compositor and the generic highest-quality preset can both
      // discard the source's dynamic range or its alpha channel.
      if media.hasVideo, let picture = try await CompactPicture.inspect(media.asset) {
        return try await ExportWorker().trim(
          media, picture: picture, span: span, needsSoundTrack: needsSoundTrack, to: file,
          progress: progress)
      }
      guard offlineAudio && media.hasAudio else {
        try await trim(media, frames: frames, rate: rate, to: file)
        return media.hasAudio
      }
      guard let sound, sound.duration > .zero else { throw CompactError.short }
      // Keep silent heads and tails as empty edits. Fades and crossfade
      // handles in a reopened project depend on the actual recording bounds.
      let audio = CMTimeRange(start: sound.start - span.start, duration: sound.duration)
      let raw = Clip(
        id: 1, art: Studio.reel.count, title: media.name, duration: span.duration.seconds,
        gain: 1, sourceStart: span.start.seconds, sourceFrames: media.frameCount(at: rate),
        media: media, rate: rate)
      let format = media.format.map { VideoFormat(rate: rate, size: $0.size) }
      try await MediaExport.write(
        [raw], format: format, to: file, compactAudioRange: audio, progress: progress)
      return true
    }
  #endif

  static func write(
    _ snapshot: ProjectSnapshot, to url: URL, margin: Int,
    progress: @escaping @Sendable (Double) async -> Void
  ) async throws {
    let plan = CompactPlan(snapshot.clips, margin: margin)
    guard !plan.segments.isEmpty else { throw CompactError.unavailable }
    let folder = try ProjectStorage.scratchFile("Trimmed")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
    let rate = snapshot.format?.rate ?? .standard
    let originals = snapshot.allMedia
    var clips = snapshot.clips
    var state = snapshot.editing
    state.catalog = MediaCatalog()
    state.library = []
    state.sequences = nil
    state.specialist = nil
    state.sequenceID = nil
    state.comparisons = nil
    var marks = [Int: Set<Int>]()
    for (i, part) in plan.segments.enumerated() {
      try Task.checkCancellation()
      guard let media = originals[part.art], !media.isOffline else {
        throw CompactError.unavailable
      }
      let newID = Studio.reel.count + i
      let result: MediaSource
      if media.isStill
        || (part.span.lowerBound == 0 && part.span.upperBound == media.frameCount(at: rate))
      {
        result = media
      } else {
        let movie = media.hasVideo
        let file = folder.appendingPathComponent("Take-\(i+1)").appendingPathExtension(
          movie ? "mov" : "m4a")
        #if os(macOS)
          let needsSound = part.uses.contains { index in
            let clip = clips[index]
            return clip.content == .sound || clip.fadeIn > 0 || clip.fadeOut > 0
              || clip.crossfade > 0
          }
          let expectsAudio = try await trimOnMac(
            media, frames: part.span, rate: rate, to: file,
            offlineAudio: media.hasAudio && PreviewOutput.requiresOfflineAudio,
            needsSoundTrack: needsSound
          ) { fraction in
            await progress(0.8 * (Double(i) + fraction) / Double(plan.segments.count))
          }
        #else
          let expectsAudio = media.hasAudio
          try await trim(media, frames: part.span, rate: rate, to: file)
        #endif
        result = try await MediaSource.open(file)
        guard result.frameCount(at: rate) >= part.span.count, result.hasVideo == media.hasVideo,
          result.hasAudio == expectsAudio
        else { throw CompactError.short }
      }
      let shift = part.span.lowerBound
      for j in part.uses {
        let old = clips[j]
        clips[j].art = newID
        clips[j].media = result
        clips[j].sourceStart = Double(old.sourceOffset - shift) / rate.fps
        clips[j].sourceFrames = result.frameCount(at: rate)
        if var settings = state.items[old.id], shift != 0 {
          settings.offsetRecording(by: Double(shift) / rate.fps)
          state.items[old.id] = settings
        }
      }
      if let existing = snapshot.marks[part.art] {
        marks[newID] = Set(existing.filter(part.span.contains).map { $0 - shift })
      }
      if var notes = state.notes {
        let ids = Set(part.uses.map { clips[$0].id })
        for n in notes.indices where notes[n].clipID.map(ids.contains) == true {
          if let f = notes[n].sourceFrame { notes[n].sourceFrame = max(0, f - shift) }
        }
        state.notes = notes
      }
      await progress(0.8 * Double(i + 1) / Double(plan.segments.count))
    }
    let copy = ProjectSnapshot(
      clips: clips, format: snapshot.format, playhead: snapshot.playhead,
      selected: snapshot.selected, unmuteGains: snapshot.unmuteGains, marks: marks,
      thumbnailFrame: snapshot.thumbnailFrame, editing: state)
    try await ProjectFile.savePortable(copy, to: url, updating: false) {
      await progress(0.8 + 0.2 * $0)
    }
  }

  enum CompactError: LocalizedError {
    case unavailable, short
    var errorDescription: String? {
      switch self {
      case .unavailable: String(localized: "Check that all used sources are online and readable.")
      case .short:
        String(
          localized:
            "The trimmed recording could not preserve the edit. Use a full portable copy for this source."
        )
      }
    }
  }
}

extension ClipOptions {
  mutating func offsetRecording(by shift: Double) {
    audio.offsetSpecialist(by: shift)
    picture.offsetSpecialist(by: -shift)
    // Keep the original interpolation domain, including one pre-roll point.
    // Synthesizing a new start would restart easing and alter the motion.
    if var keys = picture.keyframes {
      if let first = keys.lastIndex(where: { $0.time <= shift }) { keys.removeFirst(first) }
      for i in keys.indices { keys[i].time -= shift }
      picture.keyframes = keys
    }
    if var stability = picture.stability {
      if let first = stability.offsets.lastIndex(where: { $0.time <= shift }) {
        stability.offsets.removeFirst(first)
      }
      for i in stability.offsets.indices { stability.offsets[i].time -= shift }
      picture.stability = stability
    }
    let keys = audio.points
    if let last = keys.last(where: { $0.second <= shift }) {
      var level = last.dB
      if let next = keys.first(where: { $0.second > shift }) {
        level += (next.dB - last.dB) * (shift - last.second) / (next.second - last.second)
      }
      audio.points =
        [VolumePoint(second: 0, dB: level)]
        + keys.filter { $0.second > shift }.map {
          VolumePoint(second: $0.second - shift, dB: $0.dB)
        }
    } else {
      audio.points = keys.map { VolumePoint(second: $0.second - shift, dB: $0.dB) }
    }
  }
}
