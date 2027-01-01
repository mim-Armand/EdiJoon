import AVFoundation

/// Published only after freezing the actor's mutable AVFoundation objects.
/// The player can retain this snapshot while the next revision is assembled.
struct MediaComposition: @unchecked Sendable {
  let asset: AVComposition
  let videoComposition: AVVideoComposition?
  let audioMix: AVAudioMix?
  // Preserve the edits before AVAudioMix splits boosted and panned clips
  // across duplicate tracks. Offline rendering must process each clip once.
  let audioPlan: [Int: [MediaComposer.Edit]]?

  init(
    asset: AVComposition, videoComposition: AVVideoComposition?, audioMix: AVAudioMix?,
    audioPlan: [Int: [MediaComposer.Edit]]? = nil
  ) {
    self.asset = asset
    self.videoComposition = videoComposition
    self.audioMix = audioMix
    #if os(macOS)
      self.audioPlan = audioPlan
    #else
      self.audioPlan = nil
    #endif
  }

  struct AudioFile {
    let mappings: [CMTimeMapping]
    let sampleRate: Double
    let channels: UInt32
    let end: Double
  }
}

/// The custom compositor uses the same timing and geometry as the built-in
/// compositor. A nil track fills the canvas with black.
struct MediaVideoInstruction: Sendable {
  let timeRange: CMTimeRange
  var trackID: CMPersistentTrackID?
  let transform: CGAffineTransform
  let look: VideoLook
  var scene: PictureScene?
}

private enum CompositionError: LocalizedError {
  case missingTrack(String)
  case invalidTimeline

  var errorDescription: String? {
    switch self {
    case .missingTrack(let name): "Couldn’t read the media tracks in \(name)."
    case .invalidTimeline: String(localized: "Couldn’t prepare this edit for playback.")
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
  fileprivate struct Track {
    let id: CMPersistentTrackID
    let available: CMTimeRange
    let geometry: VideoGeometry?
    var mono = false
    var proxy: URL?
    var audioFile: MediaComposition.AudioFile?
  }

  private struct Tracks {
    let video: Track?
    let audio: Track?

    init(_ source: MediaSource, proxy: URL? = nil) async throws {
      let asset = source.asset
      if source.hasVideo && !source.isStill && !source.isOffline {
        let videoAsset =
          proxy.map {
            AVURLAsset(url: $0, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
          } ?? asset
        guard let track = try await videoAsset.loadTracks(withMediaType: .video).first else {
          throw CompositionError.missingTrack(source.name)
        }
        let (size, transform, time) = try await track.load(
          .naturalSize, .preferredTransform, .timeRange)
        guard let geometry = VideoGeometry(size: size, transform: transform) else {
          throw CompositionError.missingTrack(source.name)
        }
        video = Track(id: track.trackID, available: time, geometry: geometry, proxy: proxy)
      } else {
        video = nil
      }
      if !source.isOffline, let time = source.audioTimeRange {
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
          throw CompositionError.missingTrack(source.name)
        }
        let descriptions = try await track.load(.formatDescriptions)
        let mono =
          !descriptions.isEmpty
          && descriptions.allSatisfy {
            CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mChannelsPerFrame == 1
          }
        var sound = Track(id: track.trackID, available: time, geometry: nil, mono: mono)
        #if os(macOS)
          sound.audioFile = try? await OfflineAudio.file(for: track)
        #endif
        audio = sound
      } else {
        audio = nil
      }
    }
  }

  private var cache: [UUID: Tracks] = [:]

  /// Track starts can differ within a file. Preserve their offset from the
  /// file clock and leave any missing part of a track as silence or black.
  struct Edit {
    let segment: AVCompositionTrackSegment
    let source: MediaSource
    let audioFile: MediaComposition.AudioFile?
    let geometry: VideoGeometry?
    let look: VideoLook
    let gain: Float
    let pan: Float
    let processing: SoundSection?
    let mono: Bool
    let fadeIn: CMTimeRange?
    let fadeOut: CMTimeRange?
    var target: CMTimeRange { segment.timeMapping.target }

    fileprivate init?(
      _ clip: Clip, track: Track, frames: Range<Int>, source: MediaSource,
      fadeIn: Int = 0, fadeOut: Int = 0
    ) {
      // Offsets are measured on the project grid, even for mixed-rate media.
      // Keep source and destination durations equal to preserve playback speed.
      let offset = clip.sourceOffset + frames.lowerBound - clip.position
      let wanted = CMTimeRange(
        start: clip.rate.time(offset), duration: clip.rate.time(frames.count))
      let delay = track.geometry == nil ? (clip.audio.precision?.offset ?? .zero) : .zero
      // Shift the recording, not the cut. AVFoundation accepts rational
      // sample times, so a one-sample nudge never snaps to a picture frame.
      let shifted = CMTimeRange(start: wanted.start - delay, duration: wanted.duration)
      let available = shifted.intersection(track.available)
      guard available.isValid, !available.isEmpty, available.duration.isNumeric else { return nil }
      let destination = clip.rate.time(frames.lowerBound) + (available.start - shifted.start)
      self.source = source
      audioFile = track.audioFile
      segment = AVCompositionTrackSegment(
        url: track.proxy ?? source.url, trackID: track.id, sourceTimeRange: available,
        targetTimeRange: CMTimeRange(start: destination, duration: available.duration))
      geometry = track.geometry
      look = clip.look
      gain = clip.trackMuted ? 0 : Float(min(2, max(0, clip.mixGain)))
      pan = Float(min(1, max(-1, clip.pan)))
      processing =
        track.geometry == nil
        ? SoundSection(
          start: destination.seconds, end: (destination + available.duration).seconds,
          offset: available.start.seconds - destination.seconds,
          settings: clip.audio.active ? clip.audio : CreatorAudioSettings(),
          boost: clip.audio.active ? Double(max(gain, 1)) : 1) : nil
      mono = track.mono
      // Ramps live on the timeline. Keep their inner boundaries on the
      // displayed frame grid and clip the outer edges to the first and
      // last audible samples, even when the tap trims part of the segment.
      if fadeIn == 0 && fadeOut == 0 {
        self.fadeIn = nil
        self.fadeOut = nil
      } else {
        let audio = clip.availableAudio().clamped(to: offset..<(offset + frames.count))
        let base = clip.position - clip.sourceOffset
        var first = destination
        var last = destination + available.duration
        if let timing = clip.audio.precision {
          let origin = destination - available.start
          if let lower = timing.lower {
            first = max(first, origin + CMTime(seconds: lower, preferredTimescale: 1_000_000_000))
          }
          if let upper = timing.upper {
            last = min(last, origin + CMTime(seconds: upper, preferredTimescale: 1_000_000_000))
          }
        }
        let firstEnd = min(last, clip.rate.time(base + audio.lowerBound + fadeIn))
        let lastStart = max(first, clip.rate.time(base + audio.upperBound - fadeOut))
        self.fadeIn =
          fadeIn > 0 && firstEnd > first ? CMTimeRange(start: first, end: firstEnd) : nil
        self.fadeOut =
          fadeOut > 0 && lastStart < last ? CMTimeRange(start: lastStart, end: last) : nil
      }
    }

    func mix(into input: AVMutableAudioMixInputParameters, bus: Int, balance: Float) {
      let volume = min(1, gain - Float(bus)) * balance
      if let fadeIn {
        input.setVolumeRamp(
          fromStartVolume: 0, toEndVolume: volume, timeRange: fadeIn)
      }
      // Explicitly hold the gain between ramps. A single volume point can
      // interpolate toward the next clip's fade-in through this whole shot.
      let holdStart = fadeIn?.end ?? target.start
      let holdEnd = fadeOut?.start ?? target.end
      if holdStart < holdEnd {
        input.setVolumeRamp(
          fromStartVolume: volume, toEndVolume: volume,
          timeRange: CMTimeRange(start: holdStart, end: holdEnd))
      }
      if let fadeOut {
        input.setVolumeRamp(
          fromStartVolume: volume, toEndVolume: 0, timeRange: fadeOut)
      }
    }
  }

  func build(
    _ clips: [Clip], format: VideoFormat? = nil, exporting: Bool = false,
    audioOnly: Bool = false, previews: [UUID: URL] = [:], transparent: Bool = false
  ) async throws
    -> MediaComposition
  {
    try Task.checkCancellation()
    guard let rate = format?.rate ?? clips.first?.rate, rate.isValid, format?.isValid != false,
      clips.allSatisfy({ $0.rate == rate })
    else { throw CompositionError.invalidTimeline }
    // Also protect callers that supply their own preview URLs.
    var proxies = exporting || audioOnly ? [:] : previews
    if !proxies.isEmpty {
      for id in PreviewPlan.originalIDs(clips) { proxies.removeValue(forKey: id) }
    }
    var sources: [UUID: Tracks] = [:]
    for clip in clips where !audioOnly || clip.hasAudio {
      guard let media = clip.media else { throw CompositionError.invalidTimeline }
      if sources[media.id] != nil { continue }
      let proxy = proxies[media.id]
      if let previous = cache[media.id], previous.video?.proxy == proxy {
        sources[media.id] = previous
      } else {
        sources[media.id] = try await Tracks(media, proxy: proxy)
        try Task.checkCancellation()
      }
    }
    try Task.checkCancellation()
    cache = sources
    if audioOnly {
      guard let last = clips.map(\.end).max(), last > 0 else {
        throw CompositionError.invalidTimeline
      }
      let asset = AVMutableComposition()
      let sound = try audioEdits(clips, sources: sources)
      guard let audio = try makeAudio(sound, in: asset, until: rate.time(last)),
        let frozen = asset.copy() as? AVComposition
      else { throw CompositionError.invalidTimeline }
      return MediaComposition(asset: frozen, videoComposition: nil, audioMix: audio, audioPlan: sound)
    }
    guard let last = clips.map(\.end).max(), last > 0 else {
      throw CompositionError.invalidTimeline
    }
    let end = rate.time(last)
    let asset = AVMutableComposition()
    if clips.needsPictureLayers || transparent {
      let video = try await makeStack(
        clips, sources: sources, in: asset, until: end,
        size: format?.size, rate: rate, exporting: exporting, transparent: transparent)
      let sound = try audioEdits(clips, sources: sources)
      let audio = try makeAudio(sound, in: asset, until: end)
      try Task.checkCancellation()
      guard let frozen = asset.copy() as? AVComposition else {
        throw CompositionError.invalidTimeline
      }
      return MediaComposition(asset: frozen, videoComposition: video, audioMix: audio, audioPlan: sound)
    }
    let runs = clips.programSpans

    // Resolve occlusion before decoding, so an overlap needs one video
    // decoder. Preserve both audio layers, even under a covered picture.
    var pictures: [Edit] = []
    for run in runs {
      try Task.checkCancellation()
      if let index = run.index, clips[index].hasVideo, !clips[index].trackHidden,
        let media = clips[index].media,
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
    return MediaComposition(asset: frozen, videoComposition: video, audioMix: audio, audioPlan: sound)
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
        let window = AudioWindow(lane, index: i, lead: lead)
        if let media = clip.media, let track = sources[media.id]?.audio,
          let edit = Edit(
            clip, track: track, frames: window.frames, source: media,
            fadeIn: max(incoming, clip.fadeIn), fadeOut: max(window.outgoing, clip.fadeOut))
        {
          var bus = layer
          if let previous = sound[layer]?.last {
            // AVAudioMix can carry the preceding level into the next render
            // buffer at a discontinuity. Start a fade on a silent track so
            // its initial samples can't inherit the previous clip's gain.
            let discontinuous =
              previous.target.end == edit.target.start
              && ((previous.fadeOut != nil) != (edit.fadeIn != nil))
            if previous.target.end > edit.target.start
              || (discontinuous
                && (sound[layer + 32]?.last?.target.end ?? .zero) <= edit.target.start)
            {
              bus += 32
            }
          }
          sound[bus, default: []].append(edit)
        }
        lead = window.nextLead
        incoming = window.outgoing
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
      guard let edits = sound[key], let first = edits.first else { continue }
      // Pan belongs to a track. Preserve the normal one-track path at center.
      // Mono needs two channel-labelled contributions for intermediate pan.
      if first.pan == 0 {
        try addAudio(edits, in: asset, until: end, parameters: &parameters)
      } else {
        let mono = edits.filter(\.mono)
        let stereo = edits.filter { !$0.mono }
        for side in [StereoSide.left, .right] where side.level(first.pan) > 0 {
          try addAudio(mono, in: asset, until: end, parameters: &parameters, side: side)
        }
        try addAudio(stereo, in: asset, until: end, parameters: &parameters)
      }
    }
    let mix = AVMutableAudioMix()
    mix.inputParameters = parameters
    return mix.copy() as? AVAudioMix
  }

  private func addAudio(
    _ edits: [Edit], in asset: AVMutableComposition, until end: CMTime,
    parameters: inout [AVAudioMixInputParameters], side: StereoSide? = nil
  ) throws {
    guard let first = edits.first else { return }
    let balance = side?.level(first.pan) ?? 1
    // AVAudioMix uses a 0...1 fader. Only boosted intervals require a
    // second synchronized contribution, with the excess above unity.
    for bus in 0...1 {
      // Processed clips apply excess gain inside their existing tap so a
      // limiter sees the full level and needs only one filter state.
      let portion =
        bus == 0 ? edits : edits.filter { $0.gain > 1 && $0.processing?.settings.active != true }
      guard !portion.isEmpty else { continue }
      let track = try addTrack(.audio, portion, in: asset, until: end)
      let input = AVMutableAudioMixInputParameters(track: track)
      if let side { try side.route(track) }
      if portion.contains(where: { $0.processing?.settings.active == true }) {
        let processing = portion.compactMap(\.processing)
        input.audioTapProcessor = try SoundProcessing.tap(
          processing, pan: side == nil ? first.pan : 0)
      } else if side == nil && first.pan != 0 {
        input.audioTapProcessor = try StereoSide.tap(first.pan)
      }
      var cursor = CMTime.zero
      for edit in portion {
        // The mixer may start a buffer before the first ramp. Prime the
        // preceding silence at zero to avoid a full-volume onset spike.
        if let fadeIn = edit.fadeIn, cursor < fadeIn.start {
          input.setVolume(0, at: cursor)
        }
        edit.mix(into: input, bus: bus, balance: balance)
        cursor = edit.target.end
      }
      parameters.append(input)
    }
  }
}

extension Array where Element == Clip {
  var needsPictureLayers: Bool {
    if first?.overlays.contains(where: \.burn) == true { return true }
    return contains {
      $0.hasVideo
        && ($0.picture != PictureSettings() || $0.media?.isStill == true
          || $0.media?.isOffline == true || $0.trackHidden)
    }
  }
}

extension MediaComposer {
  fileprivate struct Visual {
    var layer: PictureLayer
    let range: CMTimeRange
  }

  /// Sweep in/out events once at edit time. Each frame visits only active
  /// layers and each lane uses a second decoder only for overlapping shots.
  private func makeStack(
    _ clips: [Clip], sources: [UUID: Tracks], in asset: AVMutableComposition,
    until end: CMTime, size: CGSize?, rate: FrameRate, exporting: Bool, transparent: Bool
  ) async throws -> AVVideoComposition? {
    let original =
      size ?? clips.lazy.compactMap { $0.media?.format?.size }.first
      ?? CGSize(width: 1920, height: 1080)
    let canvas = exporting ? original : VideoGeometry.previewSize(for: original)
    let overlays = CaptionTrack(clips.first?.overlays ?? [])
    let visible = clips.indices.filter { clips[$0].hasVideo && !clips[$0].trackHidden }
    guard !visible.isEmpty || !overlays.isEmpty || clips.contains(where: { $0.hasVideo }) else {
      return nil
    }
    var visuals: [Visual] = []
    for (_, indices) in Dictionary(grouping: visible, by: { clips[$0].layer }) {
      let sorted = indices.sorted { clips[$0].position < clips[$1].position }
      var incoming: PictureTransition?
      var edits: [[(Int, Edit)]] = [[], []]
      for i in sorted.indices {
        try Task.checkCancellation()
        let clip = clips[sorted[i]]
        let next =
          i + 1 < sorted.count && clips[sorted[i + 1]].position == clip.end
          ? clips[sorted[i + 1]] : nil
        let outgoing = PictureTransition(clip, next)
        let first = incoming?.style == .dissolve ? incoming!.frames.lowerBound : clip.position
        let last = outgoing?.style == .dissolve ? outgoing!.frames.upperBound : clip.end
        defer { incoming = next == nil ? nil : outgoing }
        guard let media = clip.media else { throw CompositionError.invalidTimeline }
        if media.isOffline { continue }
        let geometry = sources[media.id]?.video?.geometry
        let layer = PictureLayer(
          lane: clip.layer, start: clip.position, end: clip.end, settings: clip.picture,
          look: clip.look, incoming: incoming, outgoing: outgoing,
          still: media.isStill ? media : nil,
          transform: geometry?.transform ?? .identity, sourceStart: clip.sourceStart,
          peakZoom: clip.picture.keyframes?.map(\.scale).max() ?? 1)
        if media.isStill {
          visuals.append(
            Visual(layer: layer, range: CMTimeRange(start: rate.time(first), end: rate.time(last))))
        } else if let track = sources[media.id]?.video,
          let edit = Edit(clip, track: track, frames: first..<last, source: media)
        {
          let bus = (edits[0].last?.1.target.end ?? .zero) > edit.target.start ? 1 : 0
          edits[bus].append((visuals.count, edit))
          visuals.append(Visual(layer: layer, range: edit.target))
        }
      }
      for bus in edits where !bus.isEmpty {
        let track = try addTrack(.video, bus.map(\.1), in: asset, until: end)
        let scale = rate.frameDuration.timescale
        track.naturalTimeScale = max(1, 48_000 / scale) * scale
        for (index, _) in bus { visuals[index].layer.track = track.trackID }
      }
    }
    struct Event {
      let time: CMTime
      let index: Int
      let add: Bool
    }
    var events: [Event] = []
    for (i, visual) in visuals.enumerated() {
      events.append(Event(time: visual.range.start, index: i, add: true))
      events.append(Event(time: visual.range.end, index: i, add: false))
    }
    events.sort { $0.time < $1.time }
    var instructions: [MediaVideoInstruction] = []
    var layers = Set<Int>()
    var cursor = CMTime.zero
    var needsClock: [Int] = []
    func emit(until point: CMTime) throws {
      guard cursor < point else { return }
      try Task.checkCancellation()
      var slice: [PictureLayer] = layers.map { visuals[$0].layer }
      slice.sort { a, b in
        if a.lane != b.lane { return a.lane < b.lane }
        return a.start < b.start
      }
      if !slice.contains(where: { $0.track != nil }) { needsClock.append(instructions.count) }
      instructions.append(
        MediaVideoInstruction(
          timeRange: CMTimeRange(start: cursor, end: point),
          trackID: nil, transform: .identity,
          look: .original,
          scene: PictureScene(layers: slice, text: overlays, rate: rate, transparent: transparent)))
      cursor = point
    }
    for event in events {
      try emit(until: event.time)
      if event.add { layers.insert(event.index) } else { layers.remove(event.index) }
    }
    try emit(until: end)
    // Reuse the source clock wherever video covers the frame. A synthetic
    // sample is only necessary for intervals with no visible movie track.
    if !needsClock.isEmpty {
      let clock = try await PictureClock.add(to: asset, end: end)
      for i in needsClock { instructions[i].trackID = clock }
    }
    let video = AVMutableVideoComposition()
    video.renderSize = canvas
    video.frameDuration = rate.frameDuration
    MediaEffects.configure(video, instructions: instructions)
    return video.copy() as? AVVideoComposition
  }
}
