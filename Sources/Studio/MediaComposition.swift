import AVFoundation

/// Published only after freezing the actor's mutable AVFoundation objects.
/// The player can retain this snapshot while the next revision is assembled.
struct MediaComposition: @unchecked Sendable {
  let asset: AVComposition
  let videoComposition: AVVideoComposition?
  let audioMix: AVAudioMix?
}

/// The custom compositor uses the same timing and geometry as the built-in
/// compositor. A nil track fills the canvas with black.
struct MediaVideoInstruction: Sendable {
  let timeRange: CMTimeRange
  let trackID: CMPersistentTrackID?
  let transform: CGAffineTransform
  let look: VideoLook
}

private enum CompositionError: LocalizedError {
  case missingTrack(String)
  case invalidTimeline

  var errorDescription: String? {
    switch self {
    case .missingTrack(let name): "Couldn’t read the media tracks in \(name)."
    case .invalidTimeline: "Couldn’t prepare this edit for playback."
    }
  }
}

/// Normalize the entire transformed rectangle, including rotations, flips
/// and nonzero origins. Choose an even-sized, at most 1080p preview canvas.
struct VideoGeometry {
  let transform: CGAffineTransform
  let bounds: CGRect

  init?(size: CGSize, transform: CGAffineTransform) {
    let bounds = CGRect(origin: .zero, size: size).applying(transform)
    guard bounds.width > 0, bounds.height > 0, bounds.width.isFinite, bounds.height.isFinite,
      bounds.minX.isFinite, bounds.minY.isFinite
    else { return nil }
    self.bounds = bounds
    self.transform = transform
  }

  var canvas: CGSize { Self.previewSize(for: bounds.size) }

  static func previewSize(for size: CGSize) -> CGSize {
    let scale = min(
      1, 1920 / max(size.width, size.height),
      1080 / min(size.width, size.height))
    func even(_ value: CGFloat) -> CGFloat { max(2, (value * scale / 2).rounded(.down) * 2) }
    return CGSize(width: even(size.width), height: even(size.height))
  }

  func fit(in canvas: CGSize) -> CGAffineTransform {
    let scale = min(canvas.width / bounds.width, canvas.height / bounds.height)
    return
      transform
      .concatenating(CGAffineTransform(scaleX: scale, y: scale))
      .concatenating(
        CGAffineTransform(
          translationX: canvas.width / 2 - bounds.midX * scale,
          y: canvas.height / 2 - bounds.midY * scale))
  }
}

/// Own all metadata and composition mutation away from the UI. Segment
/// assembly runs once per edit, never from a timer, seek or playhead update.
actor MediaComposer {
  private struct Track {
    let id: CMPersistentTrackID
    let available: CMTimeRange
    let geometry: VideoGeometry?
  }

  private struct Tracks {
    let video: Track?
    let audio: Track?

    init(_ source: MediaSource) async throws {
      let asset = source.asset
      if source.hasVideo {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
          throw CompositionError.missingTrack(source.name)
        }
        let (size, transform, time) = try await track.load(
          .naturalSize, .preferredTransform, .timeRange)
        guard let geometry = VideoGeometry(size: size, transform: transform) else {
          throw CompositionError.missingTrack(source.name)
        }
        video = Track(id: track.trackID, available: time, geometry: geometry)
      } else {
        video = nil
      }
      if let time = source.audioTimeRange {
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
          throw CompositionError.missingTrack(source.name)
        }
        audio = Track(id: track.trackID, available: time, geometry: nil)
      } else {
        audio = nil
      }
    }
  }

  private var cache: [UUID: Tracks] = [:]

  /// Track starts can differ within a file. Preserve their offset from the
  /// file clock and leave any missing part of a track as silence or black.
  private struct Edit {
    let segment: AVCompositionTrackSegment
    let geometry: VideoGeometry?
    let look: VideoLook
    let gain: Float
    let fadeIn: CMTime
    let fadeOut: CMTime
    var target: CMTimeRange { segment.timeMapping.target }

    init?(
      _ clip: Clip, track: Track, frames: Range<Int>, source: MediaSource,
      fadeIn: Int = 0, fadeOut: Int = 0
    ) {
      // Offsets are measured on the project grid, even for mixed-rate media.
      // Keep source and destination durations equal to preserve playback speed.
      let offset = clip.sourceOffset + frames.lowerBound - clip.position
      let wanted = CMTimeRange(
        start: clip.rate.time(offset), duration: clip.rate.time(frames.count))
      let available = wanted.intersection(track.available)
      guard available.isValid, !available.isEmpty, available.duration.isNumeric else { return nil }
      let destination = clip.rate.time(frames.lowerBound) + (available.start - wanted.start)
      segment = AVCompositionTrackSegment(
        url: source.url, trackID: track.id, sourceTimeRange: available,
        targetTimeRange: CMTimeRange(start: destination, duration: available.duration))
      geometry = track.geometry
      look = clip.look
      gain = Float(min(2, max(0, clip.gain)))
      // Match the displayed frame boundaries, clipping just the outermost
      // samples of partial frames. Never rescale a crossfade because a ramp
      // on the opposite end starts late or finishes early.
      if fadeIn == 0 && fadeOut == 0 {
        self.fadeIn = .zero
        self.fadeOut = .zero
      } else {
        let audio = clip.availableAudio().clamped(to: offset..<(offset + frames.count))
        let firstEnd = clip.rate.time(audio.lowerBound + fadeIn)
        let lastStart = clip.rate.time(audio.upperBound - fadeOut)
        self.fadeIn = min(available.duration, max(.zero, firstEnd - available.start))
        self.fadeOut = min(available.duration - self.fadeIn, max(.zero, available.end - lastStart))
      }
    }

    func mix(into input: AVMutableAudioMixInputParameters, bus: Int) {
      let volume = min(1, gain - Float(bus))
      if fadeIn > .zero {
        input.setVolumeRamp(
          fromStartVolume: 0, toEndVolume: volume,
          timeRange: CMTimeRange(start: target.start, duration: fadeIn))
      }
      // Explicitly hold the gain between ramps. A single volume point can
      // interpolate toward the next clip's fade-in through this whole shot.
      let holdStart = target.start + fadeIn
      let holdEnd = target.end - fadeOut
      if holdStart < holdEnd {
        input.setVolumeRamp(
          fromStartVolume: volume, toEndVolume: volume,
          timeRange: CMTimeRange(start: holdStart, end: holdEnd))
      }
      if fadeOut > .zero {
        input.setVolumeRamp(
          fromStartVolume: volume, toEndVolume: 0,
          timeRange: CMTimeRange(start: target.end - fadeOut, duration: fadeOut))
      }
    }
  }

  func build(_ clips: [Clip], format: VideoFormat? = nil, exporting: Bool = false) async throws
    -> MediaComposition
  {
    try Task.checkCancellation()
    guard let rate = format?.rate ?? clips.first?.rate, rate.isValid, format?.isValid != false,
      clips.allSatisfy({ $0.rate == rate })
    else { throw CompositionError.invalidTimeline }
    var sources: [UUID: Tracks] = [:]
    for clip in clips {
      guard let media = clip.media else { throw CompositionError.invalidTimeline }
      if sources[media.id] != nil { continue }
      if let previous = cache[media.id] {
        sources[media.id] = previous
      } else {
        sources[media.id] = try await Tracks(media)
        try Task.checkCancellation()
      }
    }
    try Task.checkCancellation()
    cache = sources
    let runs = clips.programSpans
    guard let last = clips.map(\.end).max(), last > 0 else {
      throw CompositionError.invalidTimeline
    }
    let end = rate.time(last)
    let asset = AVMutableComposition()

    // Resolve occlusion before decoding, so an overlap needs one video
    // decoder. Preserve both audio layers, even under a covered picture.
    var pictures: [Edit] = []
    for run in runs {
      try Task.checkCancellation()
      if let index = run.index, let media = clips[index].media,
        let track = sources[media.id]?.video,
        let edit = Edit(clips[index], track: track, frames: run.start..<run.end, source: media)
      {
        pictures.append(edit)
      }
    }
    let sound = try audioEdits(clips, sources: sources)
    guard !pictures.isEmpty || !sound.isEmpty else { throw CompositionError.invalidTimeline }
    let video = try makeVideo(
      pictures, in: asset, until: end, size: format?.size, rate: rate, exporting: exporting)
    let audio = try makeAudio(sound, in: asset, until: end)
    try Task.checkCancellation()
    guard let frozen = asset.copy() as? AVComposition else {
      throw CompositionError.invalidTimeline
    }
    return MediaComposition(asset: frozen, videoComposition: video, audioMix: audio)
  }

  /// Extend only the audio source ranges into their spare handles. Reuse at
  /// most two tracks per lane for overlapping audio and abutting fade ramps.
  private func audioEdits(_ clips: [Clip], sources: [UUID: Tracks]) throws -> [Int: [Edit]] {
    var sound: [Int: [Edit]] = [:]
    for (layer, shots) in Dictionary(grouping: clips.filter(\.hasAudio), by: \.layer) {
      let lane = shots.sorted { $0.position < $1.position }
      var incoming = 0
      var lead = 0
      for i in lane.indices {
        try Task.checkCancellation()
        let clip = lane[i]
        var outgoing = 0
        var nextLead = 0
        if clip.crossfade > 0, i + 1 < lane.count, lane[i + 1].position == clip.end {
          let next = lane[i + 1]
          outgoing = min(clip.crossfade, clip.crossfadeLimit(into: next))
          nextLead = clip.crossfadeLead(into: next, frames: outgoing)
        }
        let frames = (clip.position - lead)..<(clip.end + outgoing - nextLead)
        if let media = clip.media, let track = sources[media.id]?.audio,
          let edit = Edit(
            clip, track: track, frames: frames, source: media,
            fadeIn: max(incoming, clip.fadeIn), fadeOut: max(outgoing, clip.fadeOut))
        {
          var bus = layer
          if let previous = sound[layer]?.last {
            // AVAudioMix can carry the preceding level into the next render
            // buffer at a discontinuity. Start a fade on a silent track so
            // its initial samples can't inherit the previous clip's gain.
            let discontinuous =
              previous.target.end == edit.target.start
              && ((previous.fadeOut > .zero) != (edit.fadeIn > .zero))
            if previous.target.end > edit.target.start
              || (discontinuous
                && (sound[layer + 2]?.last?.target.end ?? .zero) <= edit.target.start)
            {
              bus += 2
            }
          }
          sound[bus, default: []].append(edit)
        }
        lead = nextLead
        incoming = outgoing
      }
    }
    return sound
  }

  /// Assign each track once. Repeated insertions would continually shift and
  /// revalidate the tail of a long timeline.
  private func addTrack(
    _ type: AVMediaType, _ edits: [Edit], in asset: AVMutableComposition,
    until end: CMTime
  ) throws -> AVMutableCompositionTrack {
    guard
      let track = asset.addMutableTrack(
        withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)
    else { throw CompositionError.invalidTimeline }
    var segments: [AVCompositionTrackSegment] = []
    var cursor = CMTime.zero
    for edit in edits {
      try Task.checkCancellation()
      guard edit.target.start >= cursor, edit.target.end <= end else {
        throw CompositionError.invalidTimeline
      }
      if edit.target.start > cursor {
        segments.append(
          AVCompositionTrackSegment(timeRange: CMTimeRange(start: cursor, end: edit.target.start)))
      }
      segments.append(edit.segment)
      cursor = edit.target.end
    }
    if cursor < end {
      segments.append(AVCompositionTrackSegment(timeRange: CMTimeRange(start: cursor, end: end)))
    }
    track.segments = segments
    return track
  }

  private func makeVideo(
    _ pictures: [Edit], in asset: AVMutableComposition, until end: CMTime,
    size: CGSize?, rate: FrameRate, exporting: Bool
  )
    throws -> AVVideoComposition?
  {
    guard let geometry = pictures.first?.geometry else { return nil }
    let original = size ?? geometry.bounds.size
    let canvas = exporting ? original : VideoGeometry.previewSize(for: original)
    let track = try addTrack(.video, pictures, in: asset, until: end)
    // A trim may make a different-rate file the first remaining segment.
    // Keep the composition's own grid independent of that file's timescale.
    let scale = rate.frameDuration.timescale
    track.naturalTimeScale = max(1, 48_000 / scale) * scale
    let video = AVMutableVideoComposition()
    video.renderSize = canvas
    video.frameDuration = rate.frameDuration
    var instructions: [AVVideoCompositionInstruction] = []
    let hasEffects = pictures.contains { $0.look != .original }
    var effects: [MediaVideoInstruction] = []
    var cursor = CMTime.zero
    func append(_ range: CMTimeRange, edit: Edit? = nil) {
      let transform = edit?.geometry?.fit(in: canvas) ?? .identity
      let instruction = AVMutableVideoCompositionInstruction()
      instruction.timeRange = range
      if edit != nil {
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        layer.setTransform(transform, at: range.start)
        instruction.layerInstructions = [layer]
      } else {
        instruction.layerInstructions = []  // default opaque black
      }
      instructions.append(instruction)
      if hasEffects {
        effects.append(
          MediaVideoInstruction(
            timeRange: range, trackID: edit == nil ? nil : track.trackID, transform: transform,
            look: edit?.look ?? .original))
      }
      cursor = range.end
    }
    for edit in pictures {
      try Task.checkCancellation()
      if cursor < edit.target.start { append(CMTimeRange(start: cursor, end: edit.target.start)) }
      append(edit.target, edit: edit)
    }
    if cursor < end { append(CMTimeRange(start: cursor, end: end)) }
    video.instructions = instructions
    if hasEffects { MediaEffects.configure(video, instructions: effects) }
    return video.copy() as? AVVideoComposition
  }

  private func makeAudio(_ sound: [Int: [Edit]], in asset: AVMutableComposition, until end: CMTime)
    throws -> AVAudioMix?
  {
    guard !sound.isEmpty else { return nil }
    var parameters: [AVAudioMixInputParameters] = []
    for key in sound.keys.sorted() {
      guard let edits = sound[key] else { continue }
      // AVAudioMix uses a 0...1 fader. Only boosted intervals require a
      // second synchronized contribution, with the excess above unity.
      for bus in 0...1 {
        let portion = bus == 0 ? edits : edits.filter { $0.gain > 1 }
        guard !portion.isEmpty else { continue }
        let track = try addTrack(.audio, portion, in: asset, until: end)
        let input = AVMutableAudioMixInputParameters(track: track)
        var cursor = CMTime.zero
        for edit in portion {
          // The mixer may start a buffer before the first ramp. Prime the
          // preceding silence at zero to avoid a full-volume onset spike.
          if edit.fadeIn > .zero && cursor < edit.target.start {
            input.setVolume(0, at: cursor)
          }
          edit.mix(into: input, bus: bus)
          cursor = edit.target.end
        }
        parameters.append(input)
      }
    }
    let mix = AVMutableAudioMix()
    mix.inputParameters = parameters
    return mix.copy() as? AVAudioMix
  }
}
