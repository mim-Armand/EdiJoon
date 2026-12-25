import AVFoundation

private enum ExportFailure: LocalizedError {
  case destination, format, encoding, verification

  var errorDescription: String? {
    switch self {
    case .destination: "Choose a new file in a writable folder."
    case .format: "This device can’t encode the project’s original video or audio format."
    case .encoding: "The media encoder stopped before the edit finished."
    case .verification: "The exported file didn’t match the project’s picture, sound or timing."
    }
  }
}

/// Export a snapshot of the cut. Do not publish a partial or silently downscaled
/// movie, even if an encoder fails or the user cancels during finalization.
enum MediaExport {
  static func write(
    _ clips: [Clip], format: VideoFormat?, to url: URL,
    progress: @escaping @Sendable (Double) async -> Void
  ) async throws {
    try Task.checkCancellation()
    guard url.isFileURL, !FileManager.default.fileExists(atPath: url.path) else {
      throw ExportFailure.destination
    }
    // A composition references file URLs. Retain security grants through the
    // last read, even when the editor changes projects during this export.
    defer { withExtendedLifetime(clips) {} }
    let movie = clips.contains(where: \.hasVideo)
    let temporary = url.deletingLastPathComponent()
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension(movie ? "mov" : "m4a")
    defer { try? FileManager.default.removeItem(at: temporary) }
    await progress(0)
    let cut = try await MediaComposer().build(clips, format: format, exporting: true)
    guard movie == (cut.videoComposition != nil) else { throw ExportFailure.format }
    try await ExportWorker().encode(cut, to: temporary, progress: progress)
    try Task.checkCancellation()
    try await verify(temporary, against: cut)
    try Task.checkCancellation()
    try FileManager.default.moveItem(at: temporary, to: url)
    await progress(1)
  }

  private static func verify(_ url: URL, against cut: MediaComposition) async throws {
    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    let (playable, duration) = try await asset.load(.isPlayable, .duration)
    let expected = try await cut.asset.load(.duration)
    let tolerance = cut.videoComposition?.frameDuration.seconds ?? 0.025
    guard playable, duration.seconds > 0,
      abs(duration.seconds - expected.seconds) <= tolerance + 0.001
    else { throw ExportFailure.verification }
    if cut.audioMix != nil {
      let audio = try await asset.loadTracks(withMediaType: .audio)
      guard !audio.isEmpty else { throw ExportFailure.verification }
    }
    if let video = cut.videoComposition {
      guard let track = try await asset.loadTracks(withMediaType: .video).first else {
        throw ExportFailure.verification
      }
      let (size, fps) = try await track.load(.naturalSize, .nominalFrameRate)
      let rate = 1 / video.frameDuration.seconds
      guard size == video.renderSize, abs(rate - Double(fps)) <= max(0.002, rate * 0.0001) else {
        throw ExportFailure.verification
      }
    }
  }
}

/// Synchronous sample-buffer reads stay on this job's serial executor. Bound
/// memory by respecting writer backpressure and releasing each sample as soon
/// as it is handed to AVFoundation. Never materialize a whole movie in Data.
private actor ExportWorker {
  private nonisolated let queue = DispatchSerialQueue(label: "EdiJoon.export", qos: .userInitiated)
  nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

  private struct Stream {
    let output: AVAssetReaderOutput
    let input: AVAssetWriterInput
    var finished = false
  }

  func encode(
    _ cut: MediaComposition, to url: URL, progress: @escaping @Sendable (Double) async -> Void
  ) async throws {
    let duration = try await cut.asset.load(.duration)
    let reader = try AVAssetReader(asset: cut.asset)
    let writer = try AVAssetWriter(
      outputURL: url, fileType: cut.videoComposition == nil ? .m4a : .mov)
    writer.directoryForTemporaryFiles = url.deletingLastPathComponent()
    var streams: [Stream] = []
    if let video = cut.videoComposition {
      let tracks = try await cut.asset.loadTracks(withMediaType: .video)
      let output = AVAssetReaderVideoCompositionOutput(
        videoTracks: tracks,
        videoSettings: [
          kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
      output.videoComposition = video
      let input = try videoInput(for: video, writer: writer)
      writer.movieTimeScale = input.mediaTimeScale
      streams.append(Stream(output: output, input: input))
    }
    if let mix = cut.audioMix {
      let tracks = try await cut.asset.loadTracks(withMediaType: .audio)
      let output = AVAssetReaderAudioMixOutput(
        audioTracks: tracks,
        audioSettings: [
          AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000,
          AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
          AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
      output.audioMix = mix
      let input = AVAssetWriterInput(
        mediaType: .audio,
        outputSettings: [
          AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
          AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000,
        ])
      streams.append(Stream(output: output, input: input))
    }
    for stream in streams {
      guard reader.canAdd(stream.output), writer.canAdd(stream.input) else {
        throw ExportFailure.format
      }
      stream.output.alwaysCopiesSampleData = false
      reader.add(stream.output)
      writer.add(stream.input)
    }

    try Task.checkCancellation()
    defer {
      if reader.status == .reading { reader.cancelReading() }
      if writer.status == .writing { writer.cancelWriting() }
    }
    guard writer.startWriting() else { throw writer.error ?? ExportFailure.encoding }
    writer.startSession(atSourceTime: .zero)
    guard reader.startReading() else { throw reader.error ?? ExportFailure.encoding }

    var lastReport = ContinuousClock.now
    var lastSample = 0.0
    while !streams.allSatisfy(\.finished) {
      try Task.checkCancellation()
      if reader.status == .failed { throw reader.error ?? ExportFailure.encoding }
      guard writer.status == .writing else { throw writer.error ?? ExportFailure.encoding }
      var advanced = false
      for i in streams.indices
      where !streams[i].finished && streams[i].input.isReadyForMoreMediaData {
        advanced = true
        let stream = streams[i]
        try autoreleasepool {
          guard let sample = stream.output.copyNextSampleBuffer() else {
            if let error = reader.error { throw error }
            stream.input.markAsFinished()
            streams[i].finished = true
            return
          }
          guard stream.input.append(sample) else { throw writer.error ?? ExportFailure.encoding }
          lastSample = max(lastSample, sample.presentationTimeStamp.seconds)
        }
      }
      if lastReport.duration(to: .now) >= .milliseconds(120) {
        await progress(min(0.99, lastSample / duration.seconds))
        lastReport = .now
      }
      if !advanced { try await Task.sleep(for: .milliseconds(2)) }
    }
    try Task.checkCancellation()
    guard reader.status == .completed else { throw reader.error ?? ExportFailure.encoding }
    writer.endSession(atSourceTime: duration)
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? ExportFailure.encoding }
  }

  private func videoInput(for video: AVVideoComposition, writer: AVAssetWriter) throws
    -> AVAssetWriterInput
  {
    let size = video.renderSize
    let fps = 1 / video.frameDuration.seconds
    let highResolution = max(size.width, size.height) > 4096 || min(size.width, size.height) > 2304
    let codecs: [AVVideoCodecType] = highResolution ? [.hevc, .h264] : [.h264, .hevc]
    for codec in codecs {
      let settings: [String: Any] = [
        AVVideoCodecKey: codec, AVVideoWidthKey: Int(size.width),
        AVVideoHeightKey: Int(size.height),
        AVVideoCompressionPropertiesKey: [AVVideoExpectedSourceFrameRateKey: fps],
      ]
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
