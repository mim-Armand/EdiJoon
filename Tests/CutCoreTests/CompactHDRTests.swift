#if os(macOS)
  import AVFoundation
  import Testing
  import VideoToolbox

  @testable import StudioApp

  /// Build one second of source pixels with a real soundtrack. Pass the
  /// original PCM packets through so fixture setup never opens an audio queue.
  enum CompactMovieFixture {
    private enum Failure: Error { case format, writing, pixels, reading }

    static func write(
      to url: URL, settings: [String: Any], pixelFormat: OSType,
      draw: (CVPixelBuffer, Int) throws -> Void
    ) async throws {
      guard let width = settings[AVVideoWidthKey] as? Int,
        let height = settings[AVVideoHeightKey] as? Int
      else { throw Failure.format }
      let (format, packets) = try await MediaFixtures.tonePackets(
        duration: FrameRate.standard.time(30))
      var pcm = packets
      let audio = AVAssetWriterInput(
        mediaType: .audio, outputSettings: nil, sourceFormatHint: format)
      let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
      let video = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
      let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: video,
        sourcePixelBufferAttributes: [
          kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
          kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
        ])
      guard writer.canAdd(video), writer.canAdd(audio) else { throw Failure.format }
      writer.add(video)
      writer.add(audio)
      guard writer.startWriting() else { throw writer.error ?? Failure.writing }
      defer { if writer.status == .writing { writer.cancelWriting() } }
      writer.startSession(atSourceTime: .zero)
      guard let pool = adaptor.pixelBufferPool else { throw Failure.pixels }
      let deadline = ContinuousClock.now + .seconds(30)
      var audioDone = false
      var frame = 0
      while frame < 30 || !audioDone {
        try Task.checkCancellation()
        guard writer.status == .writing, ContinuousClock.now < deadline else {
          throw writer.error ?? Failure.writing
        }
        var advanced = false
        if !audioDone && audio.isReadyForMoreMediaData {
          if let packet = pcm.popFirst() {
            guard audio.append(packet) else { throw writer.error ?? Failure.writing }
          } else {
            audio.markAsFinished()
            audioDone = true
          }
          advanced = true
        }
        if frame < 30 && video.isReadyForMoreMediaData {
          var value: CVPixelBuffer?
          guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &value) == kCVReturnSuccess,
            let buffer = value, CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess
          else { throw Failure.pixels }
          do {
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            try draw(buffer, frame)
          }
          guard adaptor.append(buffer, withPresentationTime: FrameRate.standard.time(frame))
          else { throw writer.error ?? Failure.writing }
          frame += 1
          if frame == 30 { video.markAsFinished() }
          advanced = true
        }
        if !advanced { try await Task.sleep(for: .milliseconds(2)) }
      }
      writer.endSession(atSourceTime: FrameRate.standard.time(30))
      await writer.finishWriting()
      guard writer.status == .completed else { throw writer.error ?? Failure.writing }
    }

    private static let tenBit = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
    // HDR10 MaxCLL = 1,000 nits and MaxFALL = 400 nits, big endian.
    static let lightLevels = Data([0x03, 0xe8, 0x01, 0x90])

    static func hdr(to url: URL, transfer: String) async throws {
      var settings: [String: Any] = [
        AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: 320, AVVideoHeightKey: 192,
      ]
      SpecialistHDR.configure(&settings, fps: 30, bitrate: 4_000_000)
      if !(await MasterProfile.supported()).contains(.hlg) {
        // Older Macs can still exercise both HDR transfers using ProRes.
        settings[AVVideoCodecKey] = AVVideoCodecType.proRes422HQ
        settings[AVVideoCompressionPropertiesKey] = nil
      } else if transfer == AVVideoTransferFunction_SMPTE_ST_2084_PQ,
        var properties = settings[AVVideoCompressionPropertiesKey] as? [String: Any]
      {
        properties[kVTCompressionPropertyKey_ContentLightLevelInfo as String] = lightLevels
        settings[AVVideoCompressionPropertiesKey] = properties
      }
      settings[AVVideoColorPropertiesKey] = [
        AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
        AVVideoTransferFunctionKey: transfer,
        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
      ]
      try await write(to: url, settings: settings, pixelFormat: tenBit) { pixel, frame in
        SpecialistHDR.tag(pixel)
        CVBufferSetAttachment(
          pixel, kCVImageBufferTransferFunctionKey, transfer as CFString, .shouldPropagate)
        // The retained span ramps from dark gray into the highlights. Black
        // frames outside it make a shifted or keyframe-rounded trim visible.
        let luma = (6..<24).contains(frame) ? 173 + 43 * (frame - 6) : 64
        for plane in 0...1 {
          guard let base = CVPixelBufferGetBaseAddressOfPlane(pixel, plane) else {
            throw Failure.pixels
          }
          let rows = CVPixelBufferGetHeightOfPlane(pixel, plane)
          let stride = CVPixelBufferGetBytesPerRowOfPlane(pixel, plane)
          base.initializeMemory(
            as: UInt16.self, repeating: UInt16(plane == 0 ? luma : 512) << 6,
            count: rows * stride / 2)
        }
      }
    }

    static func levels(_ media: MediaSource) async throws -> [Int] {
      guard let track = try await media.asset.loadTracks(withMediaType: .video).first else {
        throw Failure.format
      }
      let reader = try AVAssetReader(asset: media.asset)
      let output = AVAssetReaderTrackOutput(
        track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: tenBit])
      guard reader.canAdd(output) else { throw Failure.format }
      reader.add(output)
      guard reader.startReading() else { throw reader.error ?? Failure.reading }
      defer { if reader.status == .reading { reader.cancelReading() } }
      var levels: [Int] = []
      while let sample = output.copyNextSampleBuffer() {
        guard sample.presentationTimeStamp == FrameRate.standard.time(levels.count),
          let pixel = sample.imageBuffer, CVPixelBufferGetPixelFormatType(pixel) == tenBit,
          CVPixelBufferLockBaseAddress(pixel, .readOnly) == kCVReturnSuccess
        else { throw Failure.pixels }
        defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
        guard let plane = CVPixelBufferGetBaseAddressOfPlane(pixel, 0) else { throw Failure.pixels }
        let row = CVPixelBufferGetHeightOfPlane(pixel, 0) / 2
        let column = CVPixelBufferGetWidthOfPlane(pixel, 0) / 2
        let offset = row * CVPixelBufferGetBytesPerRowOfPlane(pixel, 0) + 2 * column
        levels.append(Int(plane.load(fromByteOffset: offset, as: UInt16.self) >> 6))
      }
      guard reader.status == .completed else { throw reader.error ?? Failure.reading }
      return levels
    }
  }

  @Suite(.serialized) struct CompactMovieTests {
    @Test(arguments: [
      AVVideoTransferFunction_ITU_R_2100_HLG, AVVideoTransferFunction_SMPTE_ST_2084_PQ,
    ])
    func compactTrimPreservesTenBitHighlightsAndSound(_ transfer: String) async throws {
      let folder = FileManager.default.temporaryDirectory
      let original = folder.appendingPathComponent(UUID().uuidString + ".mov")
      let trimmed = folder.appendingPathComponent(UUID().uuidString + ".mov")
      defer {
        try? FileManager.default.removeItem(at: original)
        try? FileManager.default.removeItem(at: trimmed)
      }
      try await CompactMovieFixture.hdr(to: original, transfer: transfer)
      let source = try await MediaSource.open(original)
      let frames = 6..<24
      try await CompactPlan.trimOnMac(
        source, frames: frames, rate: .standard, to: trimmed, offlineAudio: true)
      let copy = try await MediaSource.open(trimmed)
      #expect(copy.format == source.format)
      #expect(copy.frames == Int64(frames.count))
      for movie in [source, copy] {
        let track = try #require(try await movie.asset.loadTracks(withMediaType: .video).first)
        // A passthrough edit list could hide the leading keyframe and private
        // pre-roll while still presenting precisely eighteen decoded frames.
        let cursor = try #require(track.makeSampleCursorAtFirstSampleInDecodeOrder())
        #expect(cursor.stepInDecodeOrder(byCount: movie.frames) == movie.frames - 1)
        let description = try #require(try await track.load(.formatDescriptions).first)
        let profile = PictureProfile(description)
        #expect(profile.primaries == AVVideoColorPrimaries_ITU_R_2020)
        #expect(profile.matrix == AVVideoYCbCrMatrix_ITU_R_2020)
        #expect(profile.transfer == transfer)
        let codec = CMFormatDescriptionGetMediaSubType(description)
        if codec == kCMVideoCodecType_HEVC {
          // A 10-bit decoder output alone would also accept upconverted SDR.
          let atoms = CMFormatDescriptionGetExtension(
            description, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms
          )
          let config = try #require((atoms as? [String: Any])?["hvcC"] as? Data)
          try #require(config.count >= 19)
          #expect(config[17] & 7 >= 2)
          #expect(config[18] & 7 >= 2)
          if transfer == AVVideoTransferFunction_SMPTE_ST_2084_PQ {
            let levels = CMFormatDescriptionGetExtension(
              description, extensionKey: kCMFormatDescriptionExtension_ContentLightLevelInfo)
            #expect(levels as? Data == CompactMovieFixture.lightLevels)
          }
        } else {
          let proRes: [MasterProfile] = [.standard, .hq, .lt, .proxy, .alpha]
          #expect(
            proRes.contains { $0.subtype == codec } || codec == kCMVideoCodecType_AppleProRes4444XQ)
        }
      }
      let before = try await CompactMovieFixture.levels(source)
      let after = try await CompactMovieFixture.levels(copy)
      try #require(before.count == 30 && after.count == frames.count)
      #expect(after[0] < 200 && after[17] > 880)
      for (input, output) in zip(before[frames], after) {
        #expect(abs(input - output) < 12)
      }
      let range = try #require(copy.audioTimeRange)
      #expect(abs(range.start.seconds) < 0.001)
      #expect(abs(range.duration.seconds - 0.6) < 0.001)
      let sound = try AVAudioFile(forReading: trimmed)
      defer { sound.close() }
      let buffer = try #require(
        AVAudioPCMBuffer(pcmFormat: sound.processingFormat, frameCapacity: 8192))
      try sound.read(into: buffer)
      let channel = try #require(buffer.floatChannelData?[0])
      let samples = UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))
      let peak = try #require(samples.max())
      #expect((0.20...0.30).contains(peak))
    }
  }
#endif
