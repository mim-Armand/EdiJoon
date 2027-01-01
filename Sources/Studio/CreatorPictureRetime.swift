import AVFoundation
import AudioToolbox
import CoreImage

struct PictureRetime: Equatable, Sendable {
  var speed = 1.0
  var preservePitch = true
  var reverse = false
  var hold: Int?
  var holdLength = 90
  var ramp: SpeedRamp?
  var blend = false

  func outputFrames(for clip: Clip) -> Int {
    if let ramp {
      guard ramp.isValid, !reverse, hold == nil else { return 0 }
      return max(1, Int((Double(clip.frames) * ramp.durationFactor).rounded()))
    }
    if hold != nil { return holdLength }
    guard speed.isFinite, (0.25...4).contains(speed) else { return 0 }
    return max(1, Int((Double(clip.frames) / speed).rounded()))
  }

  /// Keep the mix fully editable. For trimmed envelopes, interpolate at
  /// the cut in decibels, just as the playback tap does.
  func remapAudio(_ clip: Clip) -> CreatorAudioSettings {
    guard hold == nil, clip.hasAudio else { return .init() }
    var mix = clip.audio
    let duration = Double(outputFrames(for: clip)) / clip.rate.fps
    mix.retimeSpecialist(for: clip, duration: duration, reverse: reverse, ramp: ramp)
    let points = mix.points
    guard let first = points.first, let last = points.last else { return mix }
    let start = clip.sourceStart
    let end = start + clip.duration
    func at(_ t: Double) -> VolumePoint {
      VolumePoint(second: t, dB: mix.decibels(at: t))
    }
    var visible = points.filter { $0.second >= start && $0.second <= end }
    if first.second < start && visible.first?.second != start {
      visible.insert(at(start), at: 0)
    }
    if last.second > end && visible.last?.second != end { visible.append(at(end)) }
    if reverse { visible.reverse() }
    mix.points = visible.map { point in
      let delta = reverse ? end - point.second : point.second - start
      let fraction = delta / clip.duration
      return VolumePoint(
        second: (ramp?.outputFraction(fraction) ?? fraction) * duration, dB: point.dB)
    }
    return mix
  }

  /// Map the existing animation onto the new media clock. Keep endpoints
  /// even when a trimmed clip starts halfway through a keyframed motion.
  func remap(_ clip: Clip) -> PictureSettings {
    var picture = clip.picture
    picture.retimeRegions(for: clip, plan: self)
    let first = clip.sourceStart
    let last = first + Double(clip.frames - 1) / clip.rate.fps
    let length = Double(outputFrames(for: clip) - 1) / clip.rate.fps
    func outputTime(_ t: Double) -> Double {
      if let ramp {
        return ramp.outputFraction((t - first) / clip.duration) * Double(outputFrames(for: clip))
          / clip.rate.fps
      }
      let f = last > first ? (t - first) / (last - first) : 0
      return (reverse ? 1 - f : f) * length
    }
    let freeze = hold != nil || length == 0 || first == last
    func visibleTimes(_ original: [Double]) -> [Double] {
      if freeze { return [first + Double(hold ?? 0) / clip.rate.fps] }
      var times = original.filter { $0 >= first && $0 <= last }
      if let lead = original.last(where: { $0 < first }), times.first != first {
        times.insert(outputTime(lead).magnitude <= 86400 ? lead : first, at: 0)
      }
      if let tail = original.first(where: { $0 > last }), times.last != last {
        times.append(outputTime(tail).magnitude <= 86400 ? tail : last)
      }
      return times
    }
    if var keys = picture.keyframes, !keys.isEmpty {
      let times = visibleTimes(keys.map(\.time))
      let forward = times.map { picture.motion(at: $0) }
      keys = forward.enumerated().map { i, key in
        var v = key
        v.time = freeze ? 0 : outputTime(v.time)
        if reverse && i > 0 { v.eased = forward[i - 1].eased }
        return v
      }
      picture.keyframes = keys.sorted { $0.time < $1.time }
    }
    if var stability = picture.stability, !stability.offsets.isEmpty {
      var source = stability
      source.amount = 1
      let times = visibleTimes(source.offsets.map(\.time))
      stability.offsets = times.map { time in
        let offset = source.correction(at: time)
        return PictureStability.Offset(
          time: freeze ? 0 : outputTime(time), x: offset.x, y: offset.y)
      }.sorted { $0.time < $1.time }
      picture.stability = stability
    }
    return picture
  }
}

extension Studio {
  func retimeTouchesLinkedClips(_ clip: Clip, shiftLater: Bool) -> Bool {
    func linked(_ c: Clip) -> Bool {
      guard let entry = editing.items[c.id] else { return false }
      return entry.sync != nil || entry.group != nil
    }
    return linked(clip)
      || (shiftLater
        && clips.contains { $0.layer == clip.layer && $0.position >= clip.end && linked($0) })
  }

  /// Generated recordings are ordinary library assets, so existing playback,
  /// trimming, export and portable packaging all address the same exact frames.
  @discardableResult
  func installRetime(
    _ source: MediaSource, replacing clip: Clip, plan: PictureRetime,
    ripple: Bool, revision expected: UInt64
  ) -> Bool {
    let frames = plan.outputFrames(for: clip)
    guard !retimeTouchesLinkedClips(clip, shiftLater: ripple && frames != clip.frames),
      revision == expected, unlocked(clip.layer), !source.isOffline, source.hasVideo,
      frames > 0, frames <= rate.frameLimit - clip.position,
      source.frameCount(at: rate) >= frames, library.count < 4096, nextSourceID < Int(Int32.max),
      let index = clips.firstIndex(where: { $0.id == clip.id })
    else { return false }
    let art = nextSourceID
    var next = clips
    var state = editing
    let delta = frames - clip.frames
    if ripple && delta != 0 {
      for i in next.indices where next[i].layer == clip.layer && next[i].position >= clip.end {
        next[i].position += delta
      }
    }
    let hasSound = source.hasAudio && clip.hasAudio
    let content: TrackContent = hasSound ? .linked : .picture
    let fadeIn = hasSound ? min(frames, clip.fadeIn) : 0
    let picture = plan.remap(clip)
    next[index] = Clip(
      id: clip.id, art: art, title: source.name, duration: Double(frames) / rate.fps,
      gain: clip.gain, position: clip.position, layer: clip.layer, look: clip.look,
      sourceFrames: source.frameCount(at: rate), media: source, rate: rate, fadeIn: fadeIn,
      fadeOut: hasSound ? min(frames - fadeIn, clip.fadeOut) : 0,
      crossfade: hasSound ? clip.crossfade : 0, content: content, picture: picture,
      mutedGain: clip.mutedGain)
    state.items[clip.id, default: ClipOptions()].content = content
    state.items[clip.id]?.sync = nil
    state.items[clip.id]?.picture = picture
    state.items[clip.id]?.audio = hasSound ? plan.remapAudio(clip) : .init()
    if var notes = state.notes {
      // The new recording starts at zero and may run in the opposite direction.
      for i in notes.indices where notes[i].clipID == clip.id {
        let old = max(0, min(clip.frames - 1, notes[i].frame - clip.position))
        let fraction = Double(old) / Double(clip.frames)
        let mapped = min(
          frames - 1,
          Int(((plan.ramp?.outputFraction(fraction) ?? fraction) * Double(frames)).rounded()))
        notes[i].sourceFrame = plan.hold != nil ? 0 : (plan.reverse ? frames - 1 - mapped : mapped)
      }
      state.notes = notes
      state.followNotes(previous: clips, updated: next)
    }
    sources[art] = source
    nextSourceID += 1
    guard applyScene(next, state: state, target: clip.id) else {
      sources[art] = nil
      nextSourceID = art
      return false
    }
    return true
  }
}

/// The asset reader, writer and synchronous PCM copies live on a dedicated
/// serial queue. The reverse path holds one bounded window of pixels at a time.
actor PictureRetimer {
  private nonisolated let queue = DispatchSerialQueue(label: "EdiJoon.retime", qos: .userInitiated)
  nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

  func write(
    _ clip: Clip, plan: PictureRetime, to url: URL,
    progress: @Sendable (Double) async -> Void
  ) async throws -> MediaSource {
    let length = plan.outputFrames(for: clip)
    guard let media = clip.media, clip.hasVideo, !media.isStill, !media.isOffline,
      let format = media.format,
      let video = try await media.asset.loadTracks(withMediaType: .video).first,
      length > 0, length <= clip.rate.frameLimit,
      !FileManager.default.fileExists(atPath: url.path),
      plan.hold.map({ (0..<clip.frames).contains($0) }) ?? true
    else { throw CreatorPictureError.missing }
    defer { withExtendedLifetime(media) {} }
    var complete = false
    defer { if !complete { try? FileManager.default.removeItem(at: url) } }
    let rate = clip.rate
    let duration = rate.time(length)
    let start = rate.time(clip.sourceOffset + (plan.hold ?? 0))
    let motion = plan.hold == nil
    let source = CMTimeRange(start: start, duration: rate.time(motion ? clip.frames : 1))
    let available = try await video.load(.timeRange).intersection(source)
    guard available.duration > .zero else { throw CreatorPictureError.missing }
    let asset = AVMutableComposition()
    guard
      let target = asset.addMutableTrack(
        withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
    else { throw CreatorPictureError.incompatible }
    target.naturalTimeScale = max(1, 48000 / rate.numerator) * rate.numerator
    // Preserve any empty lead or tail in the source. Stretching just the
    // available picture to fill an audio-led recording changes sync.
    let offset = motion ? available.start - source.start : .zero
    try target.insertTimeRange(available, of: video, at: offset)
    let span = motion ? source.duration : available.duration
    if offset + available.duration < span {
      target.insertEmptyTimeRange(CMTimeRange(start: offset + available.duration, end: span))
    }
    // For a ramp, read each source frame once and sample the exact inverse
    // curve. Constant retimes retain the existing composition fast path.
    let videoDuration = plan.ramp == nil ? duration : span
    if plan.ramp == nil {
      target.scaleTimeRange(CMTimeRange(start: .zero, duration: span), toDuration: duration)
    }
    let (natural, transform) = try await video.load(.naturalSize, .preferredTransform)
    guard let geometry = VideoGeometry(size: natural, transform: transform) else {
      throw CreatorPictureError.incompatible
    }
    let size = CGSize(
      width: ceil(format.size.width / 2) * 2, height: ceil(format.size.height / 2) * 2)
    let videoComposition = AVMutableVideoComposition()
    let instruction = AVMutableVideoCompositionInstruction()
    instruction.timeRange = CMTimeRange(start: .zero, duration: videoDuration)
    let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: target)
    layer.setTransform(geometry.fit(in: size), at: .zero)
    instruction.layerInstructions = [layer]
    videoComposition.instructions = [instruction]
    videoComposition.renderSize = size
    videoComposition.frameDuration = rate.frameDuration

    var sound: (original: AVAssetTrack, scaled: AVMutableCompositionTrack)?
    if motion, clip.hasAudio,
      let track = try await media.asset.loadTracks(withMediaType: .audio).first
    {
      let span = try await track.load(.timeRange).intersection(source)
      if span.duration > .zero {
        guard
          let destination = asset.addMutableTrack(
            withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw CreatorPictureError.incompatible }
        let offset = span.start - source.start
        try destination.insertTimeRange(span, of: track, at: offset)
        let tail = offset + span.duration
        if tail < source.duration {
          destination.insertEmptyTimeRange(CMTimeRange(start: tail, end: source.duration))
        }
        if let ramp = plan.ramp {
          try ramp.scaleAudio(destination, from: source.duration, to: duration)
        } else {
          destination.scaleTimeRange(
            CMTimeRange(start: .zero, duration: source.duration), toDuration: duration)
        }
        sound = (track, destination)
      }
    }
    try Task.checkCancellation()
    let pitch: AVAudioTimePitchAlgorithm = plan.preservePitch ? .spectral : .varispeed
    let reversed = plan.reverse && motion
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    writer.directoryForTemporaryFiles = url.deletingLastPathComponent()
    let settings: [String: Any] = [
      AVVideoCodecKey: max(size.width, size.height) > 4096
        ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
      AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
      AVVideoCompressionPropertiesKey: [
        AVVideoExpectedSourceFrameRateKey: rate.fps,
        AVVideoAverageBitRateKey: min(
          120_000_000, max(2_000_000, Int(size.width * size.height * rate.fps * 0.25))),
      ],
    ]
    guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
      throw CreatorPictureError.incompatible
    }
    let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    videoInput.mediaTimeScale = target.naturalTimeScale
    writer.movieTimeScale = target.naturalTimeScale
    let blend = plan.ramp != nil && plan.blend
    let attributes: [String: Any]? =
      blend
      ? [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: Int(size.width),
        kCVPixelBufferHeightKey as String: Int(size.height),
        kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
      ] : nil
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: videoInput, sourcePixelBufferAttributes: attributes)
    guard writer.canAdd(videoInput) else { throw CreatorPictureError.incompatible }
    writer.add(videoInput)
    let pcmURL = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".pcm")
    defer { try? FileManager.default.removeItem(at: pcmURL) }
    var audioInput: AVAssetWriterInput?
    var audio: RetimedAudio?
    if let sound {
      let input = AVAssetWriterInput(
        mediaType: .audio,
        outputSettings: [
          AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2,
          AVEncoderBitRateKey: 256000,
        ])
      guard writer.canAdd(input) else { throw CreatorPictureError.incompatible }
      writer.add(input)
      audioInput = input
      var offline: (() throws -> CMSampleBuffer?)?
      #if os(macOS)
        if PreviewOutput.requiresOfflineAudio {
          let sourceAudio = try await OfflineAudio(
            asset: media.asset, track: sound.original, range: source, channels: 2)
          let retimed = try OfflineRetime(
            source: sourceAudio, plan: plan, input: source.duration, output: duration)
          offline = retimed.next
        }
      #endif
      audio = try RetimedAudio(
        asset: asset, track: sound.scaled, pitch: pitch, reverse: reversed ? pcmURL : nil,
        duration: duration, offline: offline)
    }
    try Task.checkCancellation()
    guard writer.startWriting() else { throw writer.error ?? CreatorPictureError.incompatible }
    defer { if writer.status == .writing { writer.cancelWriting() } }
    writer.startSession(atSourceTime: .zero)
    // Stay in the encoder's two-plane YUV format. Roughly 48 MiB of
    // reversed output frames allows four UHD frames per seek on a phone.
    let bytesPerFrame = size.width * size.height * 1.5
    let batch = reversed ? min(48, max(1, Int(50_331_648 / bytesPerFrame))) : length
    var pending = [CVPixelBuffer]()
    var output: RetimedPictures?
    var frame = 0
    var last = ContinuousClock.now
    var deadline = last.advanced(by: .seconds(60))
    while frame < length || audioInput != nil {
      try Task.checkCancellation()
      guard writer.status == .writing else {
        throw writer.error ?? CreatorPictureError.incompatible
      }
      var advanced = false
      if let input = audioInput, input.isReadyForMoreMediaData, let audio {
        try autoreleasepool {
          if let sample = try audio.next() {
            guard input.append(sample) else {
              throw writer.error ?? CreatorPictureError.incompatible
            }
          } else {
            input.markAsFinished()
            audioInput = nil
          }
        }
        advanced = true
      }
      if frame < length && videoInput.isReadyForMoreMediaData {
        if output == nil || (reversed && pending.isEmpty) {
          let remaining = length - frame
          let count = min(batch, remaining)
          let first = reversed ? remaining - count : 0
          let part = try AVAssetReader(asset: asset)
          let lead = reversed ? Int(ceil(rate.fps / format.rate.fps / plan.speed)) : 0
          let start = max(0, first - lead)
          part.timeRange = CMTimeRange(
            start: rate.time(start), end: reversed ? rate.time(first + count) : videoDuration)
          let images = AVAssetReaderVideoCompositionOutput(
            videoTracks: [target],
            videoSettings: [
              kCVPixelBufferPixelFormatTypeKey as String:
                blend ? kCVPixelFormatType_32BGRA : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            ])
          images.videoComposition = videoComposition
          images.alwaysCopiesSampleData = false
          guard part.canAdd(images) else { throw CreatorPictureError.incompatible }
          part.add(images)
          guard part.startReading() else { throw part.error ?? CreatorPictureError.incompatible }
          let samples = RetimedPictures(reader: part, output: images)
          output = samples
          if reversed {
            for i in first..<(first + count) {
              try Task.checkCancellation()
              try autoreleasepool {
                try pending.append(samples.image(at: rate.time(i)))
              }
            }
            part.cancelReading()
          }
        }
        try autoreleasepool {
          // A project frame can span multiple source frames. A hold must
          // always sample the first, including on high frame-rate originals.
          let time: CMTime
          if let ramp = plan.ramp {
            let fraction = ramp.sourceFraction(Double(frame) / Double(length))
            time = CMTime(seconds: fraction * span.seconds, preferredTimescale: 600000)
          } else {
            time = motion ? rate.time(frame) : .zero
          }
          let buffer =
            try reversed
            ? pending.popLast()
            : output?.image(
              at: time, blendIn: blend ? adaptor.pixelBufferPool : nil)
          guard let buffer else { throw CreatorPictureError.timing }
          guard adaptor.append(buffer, withPresentationTime: rate.time(frame)) else {
            throw writer.error ?? CreatorPictureError.incompatible
          }
        }
        frame += 1
        if frame == length { videoInput.markAsFinished() }
        advanced = true
      }
      if last.duration(to: .now) > .milliseconds(120) {
        await progress(Double(frame) / Double(length))
        last = .now
      }
      if advanced {
        deadline = ContinuousClock.now.advanced(by: .seconds(60))
      } else {
        guard ContinuousClock.now < deadline else { throw CreatorPictureError.timing }
        try await Task.sleep(for: .milliseconds(2))
      }
    }
    output = nil
    writer.endSession(atSourceTime: duration)
    await writer.finishWriting()
    guard writer.status == .completed else {
      throw writer.error ?? CreatorPictureError.incompatible
    }
    let result = try await MediaSource.open(url)
    try Task.checkCancellation()
    guard result.hasVideo, result.hasAudio == (sound != nil), result.frameCount(at: rate) >= length,
      abs(result.duration - duration.seconds) <= 1 / rate.fps
    else { throw CreatorPictureError.timing }
    complete = true
    return result
  }
}

/// A composition reader can coalesce identical frames, for example during
/// slow motion or a hold. Sample the presentation clock rather than assuming
/// that every copyNextSampleBuffer() corresponds to one frame on the timeline.
private final class RetimedPictures {
  let reader: AVAssetReader
  let output: AVAssetReaderVideoCompositionOutput
  private var next: CMSampleBuffer?
  private var current: CVPixelBuffer?
  private var currentTime = CMTime.zero

  init(reader: AVAssetReader, output: AVAssetReaderVideoCompositionOutput) {
    self.reader = reader
    self.output = output
  }

  deinit {
    if reader.status == .reading { reader.cancelReading() }
  }

  func image(at time: CMTime, blendIn pool: CVPixelBufferPool? = nil) throws -> CVPixelBuffer {
    if next == nil, current == nil { next = output.copyNextSampleBuffer() }
    while let sample = next, current == nil || sample.presentationTimeStamp <= time {
      currentTime = sample.presentationTimeStamp
      current = sample.imageBuffer
      next = output.copyNextSampleBuffer()
    }
    if let error = reader.error { throw error }
    guard let current else { throw CreatorPictureError.timing }
    guard let pool, let next, let following = next.imageBuffer, time > currentTime,
      next.presentationTimeStamp > currentTime
    else { return current }
    let fraction = (time - currentTime).seconds / (next.presentationTimeStamp - currentTime).seconds
    var destination: CVPixelBuffer?
    guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &destination) == kCVReturnSuccess,
      let destination
    else { throw CreatorPictureError.incompatible }
    let blend = CIImage(cvPixelBuffer: current).applyingFilter(
      "CIDissolveTransition",
      parameters: [
        kCIInputTargetImageKey: CIImage(cvPixelBuffer: following), kCIInputTimeKey: fraction,
      ])
    let context =
      StillRenderer().forceCPU ? StillRenderer.cpu : StillRenderer.metal ?? StillRenderer.cpu
    let render = try context.startTask(
      toRender: blend, to: CIRenderDestination(pixelBuffer: destination))
    _ = try render.waitUntilCompleted()
    return destination
  }
}

/// Read scaled sound once, so the pitch processor has continuous input.
/// Only reverse playback needs disk staging. Chunks retain stereo pairing.
private final class RetimedAudio {
  private let reader: AVAssetReader?
  private let forward: () throws -> CMSampleBuffer?
  var file: FileHandle?
  var format: CMAudioFormatDescription?
  var remaining = 0
  var cursor = 0
  private let sampleRate: Int32 = 48000
  private let stride = 4

  init(
    asset: AVAsset, track: AVAssetTrack, pitch: AVAudioTimePitchAlgorithm, reverse: URL?,
    duration: CMTime, offline: (() throws -> CMSampleBuffer?)?
  ) throws {
    if let offline {
      reader = nil
      forward = offline
    } else {
      let reader = try AVAssetReader(asset: asset)
      self.reader = reader
      reader.timeRange = CMTimeRange(start: .zero, duration: duration)
      let output = AVAssetReaderAudioMixOutput(
        audioTracks: [track],
        audioSettings: [
          AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000,
          AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
          AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
      output.audioTimePitchAlgorithm = pitch
      guard reader.canAdd(output) else { throw CreatorPictureError.incompatible }
      reader.add(output)
      guard reader.startReading() else { throw reader.error ?? CreatorPictureError.incompatible }
      forward = {
        let sample = output.copyNextSampleBuffer()
        if sample == nil && reader.status != .completed {
          throw reader.error ?? CreatorPictureError.timing
        }
        return sample
      }
    }
    if let url = reverse {
      guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
        throw CocoaError(.fileWriteUnknown)
      }
      let handle = try FileHandle(forUpdating: url)
      file = handle
      remaining = Int(duration.convertScale(sampleRate, method: .roundHalfAwayFromZero).value)
      try handle.truncate(atOffset: UInt64(remaining * stride))
      while true {
        try Task.checkCancellation()
        let more = try autoreleasepool {
          guard let sample = try forward() else { return false }
          if format == nil { format = sample.formatDescription }
          let offset = Int(
            sample.presentationTimeStamp.convertScale(sampleRate, method: .roundHalfAwayFromZero)
              .value)
          let start = max(0, offset)
          let frames = min(remaining, offset + sample.numSamples) - start
          guard frames > 0 else { return true }
          guard let buffer = sample.dataBuffer else { throw CreatorPictureError.incompatible }
          var bytes = Data(count: frames * stride)
          let status = bytes.withUnsafeMutableBytes { storage in
            CMBlockBufferCopyDataBytes(
              buffer, atOffset: (start - offset) * stride,
              dataLength: storage.count, destination: storage.baseAddress!)
          }
          guard status == noErr else { throw CreatorPictureError.incompatible }
          try handle.seek(toOffset: UInt64(start * stride))
          try handle.write(contentsOf: bytes)
          return true
        }
        if !more { break }
      }
      guard format != nil else { throw CreatorPictureError.timing }
    }
  }

  deinit {
    try? file?.close()
    if let reader, reader.status == .reading { reader.cancelReading() }
  }

  func next() throws -> CMSampleBuffer? {
    guard let file, let format else { return try forward() }
    guard remaining > 0 else { return nil }
    let count = min(8192, remaining)
    remaining -= count
    try file.seek(toOffset: UInt64(remaining * stride))
    guard var bytes = try file.read(upToCount: count * stride), bytes.count == count * stride else {
      throw CreatorPictureError.timing
    }
    bytes.withUnsafeMutableBytes { raw in
      var pairs = raw.bindMemory(to: UInt32.self)
      pairs.reverse()
    }
    let sample = try Self.stereo(bytes, at: cursor, format: format)
    cursor += count
    return sample
  }

  static func stereo(_ bytes: Data, at cursor: Int, format: CMAudioFormatDescription) throws
    -> CMSampleBuffer
  {
    var block: CMBlockBuffer?
    guard
      CMBlockBufferCreateWithMemoryBlock(
        allocator: kCFAllocatorDefault, memoryBlock: nil,
        blockLength: bytes.count, blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
        offsetToData: 0, dataLength: bytes.count, flags: 0, blockBufferOut: &block) == noErr,
      let block
    else { throw CreatorPictureError.incompatible }
    let status = bytes.withUnsafeBytes { storage in
      CMBlockBufferReplaceDataBytes(
        with: storage.baseAddress!, blockBuffer: block,
        offsetIntoDestination: 0, dataLength: storage.count)
    }
    guard status == noErr else { throw CreatorPictureError.incompatible }
    var sample: CMSampleBuffer?
    guard
      CMAudioSampleBufferCreateReadyWithPacketDescriptions(
        allocator: kCFAllocatorDefault,
        dataBuffer: block, formatDescription: format, sampleCount: bytes.count / 4,
        presentationTimeStamp: CMTime(value: Int64(cursor), timescale: 48000),
        packetDescriptions: nil, sampleBufferOut: &sample) == noErr, let sample
    else { throw CreatorPictureError.incompatible }
    return sample
  }
}

#if os(macOS)
  /// Host only the time processor. An independent offline audio unit pulls
  /// from decoded file samples and has no connection to any audio device.
  private final class OfflineRetime {
    private struct Section {
      let end: Int
      let rate: Float
    }

    private let source: OfflineAudio
    private let unit: AUAudioUnit
    private let speed: AUParameter
    private let render: AURenderBlock
    private let output: AVAudioPCMBuffer
    private let format: AVAudioFormat
    private var sections: ArraySlice<Section>
    private var sample: CMSampleBuffer?
    private var offset = 0
    private var rendered = 0
    private var cursor = 0

    init(source: OfflineAudio, plan: PictureRetime, input: CMTime, output duration: CMTime) throws {
      self.source = source
      let spans = try plan.ramp?.sections(duration: duration.seconds) ?? [0.0..<1.0]
      var schedule: [Section] = []
      var before = 0
      var after = 0
      // Match SpeedRamp.scaleAudio's 48 kHz grid. Use the rounded movie
      // duration even for constant speeds, so the last picture stays in sync.
      for span in spans.reversed() {
        let x = span.upperBound
        let end = Int((duration.seconds * (plan.ramp?.outputFraction(x) ?? x) * 48_000).rounded())
        let stop = Int((input.seconds * x * 48_000).rounded())
        guard stop > before, end > after else { throw CreatorPictureError.timing }
        schedule.append(Section(end: end, rate: Float(stop - before) / Float(end - after)))
        before = stop
        after = end
      }
      sections = schedule[...]
      let preserve = plan.preservePitch && schedule.contains { $0.rate != 1 }
      let unit = try AUAudioUnit(
        componentDescription: AudioComponentDescription(
          componentType: kAudioUnitType_FormatConverter,
          componentSubType: preserve ? kAudioUnitSubType_NewTimePitch : kAudioUnitSubType_Varispeed,
          componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0,
          componentFlagsMask: 0))
      self.unit = unit
      let address = preserve ? kNewTimePitchParam_Rate : kVarispeedParam_PlaybackRate
      guard let speed = unit.parameterTree?.parameter(withAddress: AUParameterAddress(address)),
        let first = schedule.first,
        schedule.allSatisfy({ (speed.minValue...speed.maxValue).contains($0.rate) }),
        let pcm = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2),
        let buffer = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 1024),
        let format = AVAudioFormat(
          commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 2, interleaved: true)
      else { throw CreatorPictureError.incompatible }
      self.format = format
      self.speed = speed
      output = buffer
      unit.isRenderingOffline = true
      unit.maximumFramesToRender = 4096
      try unit.outputBusses[0].setFormat(pcm)
      try unit.inputBusses[0].setFormat(pcm)
      speed.value = first.rate
      render = unit.renderBlock
      try unit.allocateRenderResources()
      // Discard the processor's startup delay. The source supplies zeros
      // after its last frame to flush the remaining sound.
      let latency = Int((unit.latency * 48_000).rounded())
      while rendered < latency {
        try process(min(Int(buffer.frameCapacity), latency - rendered))
      }
    }

    deinit { unit.deallocateRenderResources() }

    private func pull(_ count: Int, into list: UnsafeMutablePointer<AudioBufferList>) throws {
      let planes = UnsafeMutableAudioBufferListPointer(list)
      guard planes.count == 2, let left = planes[0].mData?.assumingMemoryBound(to: Float.self),
        let right = planes[1].mData?.assumingMemoryBound(to: Float.self),
        planes.allSatisfy({ $0.mDataByteSize >= count * 4 })
      else { throw CreatorPictureError.incompatible }
      var written = 0
      while written < count {
        if sample == nil { sample = try source.next() }
        guard let sample else {
          left.advanced(by: written).update(repeating: 0, count: count - written)
          right.advanced(by: written).update(repeating: 0, count: count - written)
          break
        }
        let n = min(count - written, sample.numSamples - offset)
        try sample.withAudioBufferList { buffers, _ in
          guard n > 0, buffers.count == 1, buffers[0].mNumberChannels == 2,
            buffers[0].mDataByteSize >= (offset + n) * 8,
            let data = buffers[0].mData?.assumingMemoryBound(to: Float.self)
          else { throw CreatorPictureError.incompatible }
          for i in 0..<n {
            left[written + i] = data[2 * (offset + i)]
            right[written + i] = data[2 * (offset + i) + 1]
          }
        }
        written += n
        offset += n
        if offset == sample.numSamples {
          self.sample = nil
          offset = 0
        }
      }
    }

    private func process(_ count: Int) throws {
      try Task.checkCancellation()
      var timestamp = AudioTimeStamp()
      timestamp.mFlags = .sampleTimeValid
      timestamp.mSampleTime = Double(rendered)
      var flags = AudioUnitRenderActionFlags()
      var failure: Error?
      output.frameLength = AVAudioFrameCount(count)
      let status = render(&flags, &timestamp, output.frameLength, 0, output.mutableAudioBufferList)
      {
        [self] _, _, frames, _, list in
        do {
          try pull(Int(frames), into: list)
          return noErr
        } catch {
          failure = error
          return kAudio_ParamError
        }
      }
      if let failure { throw failure }
      guard status == noErr else { throw CreatorPictureError.timing }
      rendered += count
    }

    func next() throws -> CMSampleBuffer? {
      guard let section = sections.first else { return nil }
      let count = min(Int(output.frameCapacity), section.end - cursor)
      try process(count)
      guard let channels = output.floatChannelData else { throw CreatorPictureError.incompatible }
      var bytes = Data(count: count * 4)
      try bytes.withUnsafeMutableBytes { raw in
        let pairs = raw.bindMemory(to: Int16.self)
        for i in 0..<count {
          for c in 0..<2 {
            let value = channels[c][i]
            guard value.isFinite else { throw CreatorPictureError.incompatible }
            pairs[2 * i + c] = Int16(min(32767, max(-32768, (value * 32768).rounded())))
          }
        }
      }
      let result = try RetimedAudio.stereo(bytes, at: cursor, format: format.formatDescription)
      cursor += count
      if cursor == section.end {
        sections.removeFirst()
        if let next = sections.first { speed.value = next.rate }
      }
      return result
    }
  }
#endif
