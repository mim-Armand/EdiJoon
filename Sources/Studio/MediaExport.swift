import AVFoundation

enum ExportFailure: LocalizedError {
  case preflight(String)
  case destination, format, encoding, verification

  var errorDescription: String? {
    switch self {
    case .preflight(let reason): reason
    case .destination: String(localized: "Choose a new file in a writable folder.")
    case .format:
      String(localized: "This device can’t encode the project’s original video or audio format.")
    case .encoding: String(localized: "The media encoder stopped before the edit finished.")
    case .verification:
      String(localized: "The exported file didn’t match the project’s picture, sound or timing.")
    }
  }
}

/// Export a snapshot of the cut. Do not publish a partial or silently downscaled
/// movie, even if an encoder fails or the user cancels during finalization.
enum MediaExport {
  static func write(
    _ sourceClips: [Clip], format: VideoFormat?, to url: URL,
    options requested: ExportOptions? = nil, range: Range<Int>? = nil,
    master: MasterProfile? = nil, graphicsOnly: Bool = false, compactAudioRange: CMTimeRange? = nil,
    progress: @escaping @Sendable (Double) async -> Void
  ) async throws {
    try Task.checkCancellation()
    guard url.isFileURL, !FileManager.default.fileExists(atPath: url.path) else {
      throw ExportFailure.destination
    }
    var clips = sourceClips
    if graphicsOnly {
      guard master?.transparent == true else { throw ExportFailure.format }
      for i in clips.indices { clips[i].trackHidden = true }
    }
    // A composition references file URLs. Retain security grants through the
    // last read, even when the editor changes projects during this export.
    defer { withExtendedLifetime(clips) {} }
    let options = requested ?? master?.options ?? .defaults(clips)
    let preflight = await ExportCheck.inspect(
      clips, format: format, options: options, range: range,
      folder: url.deletingLastPathComponent(), master: master,
      graphicsOnly: graphicsOnly
    )
    try Task.checkCancellation()
    if let reason = preflight.issues.first { throw ExportFailure.preflight(reason) }
    if master == .png { try PNGSequence.checkTemporarySpace(for: preflight.bytes) }
    let movie = options.container.movie
    let temporary = url.deletingLastPathComponent()
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension(master == .png ? "zip" : options.container.rawValue)
    defer { try? FileManager.default.removeItem(at: temporary) }
    await progress(0)
    let project = ExportOptions.projectFormat(clips, format: format)
    var cut = try await MediaComposer().build(
      clips, format: options.canvas(project), exporting: true, audioOnly: !movie,
      transparent: master?.transparent == true)
    if master == .hlg {
      cut = try SpecialistHDR.prepare(cut)
    } else if master?.codec != nil {
      // Request the same SDR space from the compositor that the ProRes
      // encoder declares in the file, including for SD and alpha masters.
      guard let video = cut.videoComposition?.mutableCopy() as? AVMutableVideoComposition else {
        throw ExportFailure.format
      }
      video.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
      video.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
      video.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
      cut = MediaComposition(
        asset: cut.asset, videoComposition: video, audioMix: cut.audioMix, audioPlan: cut.audioPlan)
    }
    guard movie == (cut.videoComposition != nil) else { throw ExportFailure.format }
    let rate = format?.rate ?? clips.first?.rate ?? .standard
    let silentRange =
      range.map { frames in
        !clips.contains { $0.hasAudio && $0.audioFrames.overlaps(frames) }
      } ?? false
    if movie && (graphicsOnly || silentRange) {
      cut = MediaComposition(
        asset: cut.asset, videoComposition: cut.videoComposition, audioMix: nil)
    }
    if movie, options.cadence != .original {
      guard let video = cut.videoComposition?.mutableCopy() as? AVMutableVideoComposition else {
        throw ExportFailure.format
      }
      video.frameDuration = options.cadence.rate(rate).frameDuration
      cut = MediaComposition(
        asset: cut.asset, videoComposition: video, audioMix: cut.audioMix, audioPlan: cut.audioPlan)
    }
    let times = range.map {
      CMTimeRange(start: rate.time($0.lowerBound), end: rate.time($0.upperBound))
    }
    if master == .png {
      try await PNGSequence.write(cut, to: temporary, times: times, progress: progress)
    } else {
      try await ExportWorker().encode(
        cut, to: temporary, options: options, times: times, master: master,
        compactAudioRange: compactAudioRange, progress: progress)
      try Task.checkCancellation()
      try await verify(temporary, against: cut, times: times, options: options, master: master)
    }
    try Task.checkCancellation()
    try FileManager.default.moveItem(at: temporary, to: url)
    await progress(1)
  }

  private static func verify(
    _ url: URL, against cut: MediaComposition, times: CMTimeRange?,
    options: ExportOptions, master: MasterProfile?
  ) async throws {
    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    let (playable, duration) = try await asset.load(.isPlayable, .duration)
    let full = try await cut.asset.load(.duration)
    let expected = times?.duration ?? full
    let tolerance = cut.videoComposition?.frameDuration.seconds ?? 0.025
    guard playable, duration.seconds > 0,
      abs(duration.seconds - expected.seconds) <= tolerance + 0.001
    else { throw ExportFailure.verification }
    if cut.audioMix != nil {
      let audio = try await asset.loadTracks(withMediaType: .audio)
      guard let first = audio.first,
        let description = try await first.load(.formatDescriptions).first,
        let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
        stream.mSampleRate == Double(options.sampleRate), stream.mChannelsPerFrame == 2,
        master == nil || (stream.mFormatID == kAudioFormatLinearPCM && stream.mBitsPerChannel == 24)
      else { throw ExportFailure.verification }
    }
    if let video = cut.videoComposition {
      guard let track = try await asset.loadTracks(withMediaType: .video).first else {
        throw ExportFailure.verification
      }
      if let subtype = master?.subtype {
        guard try await track.load(.formatDescriptions).first?.mediaSubType.rawValue == subtype
        else {
          throw ExportFailure.verification
        }
      }
      if master == .hlg, try await !SpecialistHDR.verify(track) { throw ExportFailure.verification }
      let (size, fps) = try await track.load(.naturalSize, .nominalFrameRate)
      let rate = 1 / video.frameDuration.seconds
      // An interval may end between output frames after cadence conversion.
      let fpsTolerance =
        options.cadence == .original ? max(0.002, rate * 0.0001) : 1 / expected.seconds + 0.002
      guard size == video.renderSize, abs(rate - Double(fps)) <= fpsTolerance else {
        throw ExportFailure.verification
      }
    }
  }
}

/// Synchronous sample-buffer reads stay on this job's serial executor. Bound
/// memory by respecting writer backpressure and releasing each sample as soon
/// as it is handed to AVFoundation. Never materialize a whole movie in Data.
actor ExportWorker {
  private nonisolated let queue = DispatchSerialQueue(label: "EdiJoon.export", qos: .userInitiated)
  nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

  struct Stream {
    let output: CompositionSamples
    let input: AVAssetWriterInput
    var pictureBounds: CMTimeRange?
    var finished = false

    func next() throws -> CMSampleBuffer? {
      guard let pictureBounds else { return try output.next() }
      // Writer session boundaries hide samples outside the edit but don't
      // remove their data. Never write preroll or postroll to a compact copy.
      while let sample = try output.next() {
        try Task.checkCancellation()
        // A compressed reader also emits empty edit boundary markers.
        guard sample.numSamples > 0 else { continue }
        let time = sample.presentationTimeStamp
        guard time.isNumeric else { throw ExportFailure.encoding }
        if time >= pictureBounds.end { continue }
        if time < pictureBounds.start {
          guard sample.duration.isNumeric, time + sample.duration > pictureBounds.start else {
            continue
          }
        }
        return sample
      }
      return nil
    }
  }

  func encode(
    _ cut: MediaComposition, to url: URL, options: ExportOptions, times: CMTimeRange?,
    master: MasterProfile?, compactAudioRange: CMTimeRange?,
    progress: @escaping @Sendable (Double) async -> Void
  ) async throws {
    let full = try await cut.asset.load(.duration)
    let interval = times ?? CMTimeRange(start: .zero, duration: full)
    let writer = try AVAssetWriter(outputURL: url, fileType: options.container.fileType)
    writer.directoryForTemporaryFiles = url.deletingLastPathComponent()
    var streams: [Stream] = []
    if let video = cut.videoComposition {
      let tracks = try await cut.asset.loadTracks(withMediaType: .video)
      let output = AVAssetReaderVideoCompositionOutput(
        videoTracks: tracks,
        videoSettings: [
          kCVPixelBufferPixelFormatTypeKey as String: master == .hlg
            ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_32BGRA
        ])
      output.videoComposition = video
      let input = try videoInput(for: video, writer: writer, options: options, master: master)
      writer.movieTimeScale = input.mediaTimeScale
      streams.append(Stream(output: .native(output), input: input))
    }
    if cut.audioMix != nil {
      let tracks = try await cut.asset.loadTracks(withMediaType: .audio)
      // A compact copy already selected file decoding. Keep its narrower
      // source bounds even if the output device changes during preparation.
      let compact: CompositionSamples?
      #if os(macOS)
        compact = try compactAudioRange.map { .offline(try OfflineAudio(mix: cut, range: $0)) }
      #else
        compact = nil
      #endif
      // The writer converts native-rate mixes or 48 kHz file mixes to the
      // requested rate, including the converter tail at the range boundary.
      let output =
        try compact
        ?? CompositionSamples.audio(
          cut, tracks: tracks, range: interval, sampleRate: nil)
      let settings = options.audioSettings(master: master)
      guard writer.canApply(outputSettings: settings, forMediaType: .audio)
      else { throw ExportFailure.format }
      let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
      streams.append(Stream(output: output, input: input))
    }
    try await write(
      streams, from: cut.asset, interval: interval, writer: writer, progress: progress)
  }

  func write(
    _ sources: [Stream], from asset: AVAsset, interval: CMTimeRange, writer: AVAssetWriter,
    progress: @escaping @Sendable (Double) async -> Void
  ) async throws {
    var streams = sources
    let reader = try CompositionSamples.reader(
      for: streams.map(\.output), asset: asset, range: interval, failure: ExportFailure.format)
    for stream in streams {
      guard writer.canAdd(stream.input) else { throw ExportFailure.format }
      writer.add(stream.input)
    }

    try Task.checkCancellation()
    defer {
      if let reader, reader.status == .reading { reader.cancelReading() }
      if writer.status == .writing { writer.cancelWriting() }
    }
    guard writer.startWriting() else { throw writer.error ?? ExportFailure.encoding }
    writer.startSession(atSourceTime: interval.start)
    if let reader, !reader.startReading() { throw reader.error ?? ExportFailure.encoding }

    var lastReport = ContinuousClock.now
    var lastSample = 0.0
    while !streams.allSatisfy(\.finished) {
      try Task.checkCancellation()
      if let reader, reader.status == .failed { throw reader.error ?? ExportFailure.encoding }
      guard writer.status == .writing else { throw writer.error ?? ExportFailure.encoding }
      var advanced = false
      for i in streams.indices
      where !streams[i].finished && streams[i].input.isReadyForMoreMediaData {
        advanced = true
        let stream = streams[i]
        try autoreleasepool {
          guard let sample = try stream.next() else {
            if let error = reader?.error { throw error }
            stream.input.markAsFinished()
            streams[i].finished = true
            return
          }
          guard stream.input.append(sample) else { throw writer.error ?? ExportFailure.encoding }
          lastSample = max(lastSample, (sample.presentationTimeStamp - interval.start).seconds)
        }
      }
      if lastReport.duration(to: .now) >= .milliseconds(120) {
        await progress(min(0.99, lastSample / interval.duration.seconds))
        lastReport = .now
      }
      if !advanced { try await Task.sleep(for: .milliseconds(2)) }
    }
    try Task.checkCancellation()
    if let reader, reader.status != .completed { throw reader.error ?? ExportFailure.encoding }
    writer.endSession(atSourceTime: interval.end)
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? ExportFailure.encoding }
  }

  private func videoInput(
    for video: AVVideoComposition, writer: AVAssetWriter, options: ExportOptions,
    master: MasterProfile?
  ) throws
    -> AVAssetWriterInput
  {
    let size = video.renderSize
    let fps = 1 / video.frameDuration.seconds
    let highResolution = max(size.width, size.height) > 4096 || min(size.width, size.height) > 2304
    let codecs: [AVVideoCodecType] =
      switch options.codec {
      case .automatic: highResolution ? [.hevc, .h264] : [.h264, .hevc]
      case .h264: [.h264]
      case .hevc: [.hevc]
      }
    for codec in master?.codec.map({ [$0] }) ?? codecs {
      var settings: [String: Any] = [
        AVVideoCodecKey: codec, AVVideoWidthKey: Int(size.width),
        AVVideoHeightKey: Int(size.height),
        AVVideoCompressionPropertiesKey: [
          AVVideoExpectedSourceFrameRateKey: fps,
          AVVideoAverageBitRateKey: options.videoRate(size, fps: fps),
        ],
      ]
      if master != nil { settings.removeValue(forKey: AVVideoCompressionPropertiesKey) }
      if master == .hlg {
        SpecialistHDR.configure(
          &settings, fps: fps, bitrate: MasterProfile.hlg.bitsPerSecond(size, fps: fps))
      } else if master?.codec != nil {
        settings[AVVideoColorPropertiesKey] = [
          AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
          AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
          AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ]
      }
      guard writer.canApply(outputSettings: settings, forMediaType: .video) else { continue }
      let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
      // Force an integral number of ticks per project frame. In particular,
      // 30000/1001 and 60000/1001 cannot be represented by a 600 Hz grid.
      let scale = video.frameDuration.timescale
      input.mediaTimeScale = max(1, 48_000 / scale) * scale
      return input
    }
    throw ExportFailure.format
  }
}
