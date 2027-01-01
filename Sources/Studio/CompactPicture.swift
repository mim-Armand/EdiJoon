#if os(macOS)
  import AVFoundation
  import VideoToolbox

  /// Compact copies store editable source intervals. Keep the original
  /// transfer function and alpha separate from the timeline compositor.
  struct CompactPicture {
    let track: AVAssetTrack
    let description: CMFormatDescription
    let color: PictureProfile
    let hdr: Bool
    let alpha: Bool

    static func inspect(_ asset: AVAsset) async throws -> Self? {
      guard let track = try await asset.loadTracks(withMediaType: .video).first else {
        throw CompactPlan.CompactError.unavailable
      }
      let (formats, characteristics) = try await track.load(
        .formatDescriptions, .mediaCharacteristics)
      guard let first = formats.first else { throw CompactPlan.CompactError.unavailable }
      let color = PictureProfile(first)
      let hdr =
        characteristics.contains(.containsHDRVideo)
        || formats.contains {
          let transfer = PictureProfile($0).transfer
          return transfer == AVVideoTransferFunction_ITU_R_2100_HLG
            || transfer == AVVideoTransferFunction_SMPTE_ST_2084_PQ
        }
      let alpha =
        characteristics.contains(.containsAlphaChannel)
        || formats.contains { format in
          func value(_ key: CFString) -> Any? {
            CMFormatDescriptionGetExtension(format, extensionKey: key)
          }
          let codec = CMFormatDescriptionGetMediaSubType(format)
          return codec == kCMVideoCodecType_HEVCWithAlpha
            || value(kCMFormatDescriptionExtension_ContainsAlphaChannel) as? Bool == true
            || value(kCMFormatDescriptionExtension_AlphaChannelMode) != nil
            || (is4444(format) && value(kCMFormatDescriptionExtension_Depth) as? Int == 32)
        }
      // Some third-party ProRes writers omit the optional alpha flags.
      guard hdr || alpha || formats.contains(where: is4444) else { return nil }
      guard
        formats.allSatisfy({ PictureProfile($0) == color && $0.mediaSubType == first.mediaSubType })
      else { throw CompactPlan.CompactError.short }
      return Self(track: track, description: first, color: color, hdr: hdr, alpha: alpha)
    }

    private static func is4444(_ format: CMFormatDescription) -> Bool {
      let codec = CMFormatDescriptionGetMediaSubType(format)
      return codec == kCMVideoCodecType_AppleProRes4444
        || codec == kCMVideoCodecType_AppleProRes4444XQ
    }

    private var alphaMode: String? {
      CMFormatDescriptionGetExtension(
        description, extensionKey: kCMFormatDescriptionExtension_AlphaChannelMode) as? String
    }

    // Every ProRes frame is independent. Copy only the selected packets
    // without another lossy generation, including 12-bit color and alpha.
    private var intra: Bool {
      switch CMFormatDescriptionGetMediaSubType(description) {
      case kCMVideoCodecType_AppleProRes4444, kCMVideoCodecType_AppleProRes4444XQ,
        kCMVideoCodecType_AppleProRes422, kCMVideoCodecType_AppleProRes422HQ,
        kCMVideoCodecType_AppleProRes422LT, kCMVideoCodecType_AppleProRes422Proxy:
        return true
      default: return false
      }
    }

    func stream(writer: AVAssetWriter, range: CMTimeRange, fps: Double) async throws
      -> ExportWorker.Stream
    {
      let (transform, scale, rate) = try await track.load(
        .preferredTransform, .naturalTimeScale, .estimatedDataRate)
      let output: AVAssetReaderTrackOutput
      let input: AVAssetWriterInput
      if intra {
        output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        input = AVAssetWriterInput(
          mediaType: .video, outputSettings: nil, sourceFormatHint: description)
      } else {
        // Inter-frame codecs need a new keyframe at the cut. Decoding only
        // the selected interval excludes pictures in the surrounding GOP.
        let dimensions = CMVideoFormatDescriptionGetDimensions(description)
        let size = CGSize(width: Int(dimensions.width), height: Int(dimensions.height))
        var settings: [String: Any] = [
          AVVideoWidthKey: dimensions.width, AVVideoHeightKey: dimensions.height,
        ]
        preserveGeometry(in: &settings)
        let target = MasterProfile.hlg.bitsPerSecond(size, fps: fps)
        let bitrate =
          rate.isFinite && rate > 0
          ? min(target, max(512_000, Int(min(rate, Float(target))))) : target
        let pixels: OSType
        if alpha && !hdr {
          settings[AVVideoCodecKey] = AVVideoCodecType.hevcWithAlpha
          var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitrate, AVVideoExpectedSourceFrameRateKey: fps,
            kVTCompressionPropertyKey_TargetQualityForAlpha as String: 1.0,
          ]
          compression[kVTCompressionPropertyKey_AlphaChannelMode as String] = alphaMode
          settings[AVVideoCompressionPropertiesKey] = compression
          if !color.primaries.isEmpty && !color.transfer.isEmpty && !color.matrix.isEmpty {
            settings[AVVideoColorPropertiesKey] = [
              AVVideoColorPrimariesKey: color.primaries,
              AVVideoTransferFunctionKey: color.transfer,
              AVVideoYCbCrMatrixKey: color.matrix,
            ]
          }
          if writer.canApply(outputSettings: settings, forMediaType: .video) {
            pixels = kCVPixelFormatType_32BGRA
          } else {
            settings[AVVideoCodecKey] = AVVideoCodecType.proRes4444
            settings[AVVideoCompressionPropertiesKey] = nil
            settings[AVVideoColorPropertiesKey] = nil
            pixels = kCVPixelFormatType_4444AYpCbCr16
          }
        } else if alpha {
          settings[AVVideoCodecKey] = AVVideoCodecType.proRes4444
          pixels = kCVPixelFormatType_4444AYpCbCr16
        } else {
          guard
            color.transfer == AVVideoTransferFunction_ITU_R_2100_HLG
              || color.transfer == AVVideoTransferFunction_SMPTE_ST_2084_PQ
          else { throw CompactPlan.CompactError.short }
          settings[AVVideoCodecKey] = AVVideoCodecType.hevc
          settings[AVVideoColorPropertiesKey] = [
            AVVideoColorPrimariesKey: color.primaries.isEmpty
              ? AVVideoColorPrimaries_ITU_R_2020 : color.primaries,
            AVVideoTransferFunctionKey: color.transfer,
            AVVideoYCbCrMatrixKey: color.matrix.isEmpty
              ? AVVideoYCbCrMatrix_ITU_R_2020 : color.matrix,
          ]
          var compression: [String: Any] = [
            AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel,
            AVVideoExpectedSourceFrameRateKey: fps,
            AVVideoAverageBitRateKey: bitrate,
            kVTCompressionPropertyKey_PreserveDynamicHDRMetadata as String: true,
          ]
          for (key, property) in [
            (
              kCMFormatDescriptionExtension_MasteringDisplayColorVolume,
              kVTCompressionPropertyKey_MasteringDisplayColorVolume
            ),
            (
              kCMFormatDescriptionExtension_ContentLightLevelInfo,
              kVTCompressionPropertyKey_ContentLightLevelInfo
            ),
          ] {
            if let data = CMFormatDescriptionGetExtension(description, extensionKey: key) as? Data {
              compression[property as String] = data
            }
          }
          settings[AVVideoCompressionPropertiesKey] = compression
          pixels = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        }
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
          throw ExportFailure.format
        }
        output = AVAssetReaderTrackOutput(
          track: track,
          outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: pixels, AVVideoAllowWideColorKey: true,
          ])
        input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
      }
      input.transform = transform
      input.mediaTimeScale = scale
      return .init(output: .native(output), input: input, pictureBounds: range)
    }

    private func preserveGeometry(in settings: inout [String: Any]) {
      func values(_ key: CFString) -> [String: NSNumber] {
        CMFormatDescriptionGetExtension(description, extensionKey: key) as? [String: NSNumber]
          ?? [:]
      }
      let aspect = values(kCMFormatDescriptionExtension_PixelAspectRatio)
      if let x = aspect[kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing as String],
        let y = aspect[kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing as String]
      {
        settings[AVVideoPixelAspectRatioKey] = [
          AVVideoPixelAspectRatioHorizontalSpacingKey: x,
          AVVideoPixelAspectRatioVerticalSpacingKey: y,
        ]
      }
      let crop = CMVideoFormatDescriptionGetCleanAperture(description, originIsAtTopLeft: true)
      let size = CMVideoFormatDescriptionGetDimensions(description)
      if crop != CGRect(x: 0, y: 0, width: Int(size.width), height: Int(size.height)) {
        settings[AVVideoCleanApertureKey] = [
          AVVideoCleanApertureWidthKey: crop.width, AVVideoCleanApertureHeightKey: crop.height,
          AVVideoCleanApertureHorizontalOffsetKey: crop.midX - CGFloat(size.width) / 2,
          AVVideoCleanApertureVerticalOffsetKey: crop.midY - CGFloat(size.height) / 2,
        ]
      }
    }

    private var displaySize: CGSize {
      CMVideoFormatDescriptionGetPresentationDimensions(
        description, usePixelAspectRatio: true, useCleanAperture: true)
    }

    fileprivate func verify(_ url: URL, span: CMTimeRange, sounds: [CompactSound]) async throws {
      let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
      guard let result = try await Self.inspect(asset), result.alpha == alpha, result.hdr == hdr,
        !intra || result.description.mediaSubType == description.mediaSubType,
        alphaMode == nil || result.alphaMode == alphaMode,
        color.transfer.isEmpty || result.color.transfer == color.transfer,
        color.primaries.isEmpty || result.color.primaries == color.primaries,
        color.matrix.isEmpty || result.color.matrix == color.matrix,
        result.displaySize == displaySize,
        CMVideoFormatDescriptionGetCleanAperture(result.description, originIsAtTopLeft: true)
          == CMVideoFormatDescriptionGetCleanAperture(description, originIsAtTopLeft: true),
        abs(try await asset.load(.duration).seconds - span.duration.seconds) < 0.001
      else { throw CompactPlan.CompactError.short }
      if hdr && !result.intra {
        guard SpecialistHDR.isMain10(result.description) else {
          throw CompactPlan.CompactError.short
        }
      }
      for key in [
        kCMFormatDescriptionExtension_MasteringDisplayColorVolume,
        kCMFormatDescriptionExtension_ContentLightLevelInfo,
      ] {
        if let data = CMFormatDescriptionGetExtension(description, extensionKey: key) as? Data,
          CMFormatDescriptionGetExtension(result.description, extensionKey: key) as? Data != data
        {
          throw CompactPlan.CompactError.short
        }
      }
      let tracks = try await asset.loadTracks(withMediaType: .audio)
      guard tracks.count == sounds.count else { throw CompactPlan.CompactError.short }
      for (audio, plan) in zip(tracks, sounds) {
        let time = try await MediaSource.audioExtent(of: audio)
        let sound = plan.interval ?? span
        guard abs(time.start.seconds - (sound.start - span.start).seconds) < 0.001,
          abs(time.end.seconds - (sound.end - span.start).seconds) < 0.001,
          try await OfflineAudio.file(for: audio).channels == plan.channels
        else {
          throw CompactPlan.CompactError.short
        }
      }
    }
  }

  /// Retain microphone order and separate language tracks. Never mix the
  /// source down as if the compact project were a stereo delivery export.
  private struct CompactSound {
    let track: AVAssetTrack
    let interval: CMTimeRange?
    let channels: UInt32
    let settings: [String: Any]

    init(_ track: AVAssetTrack, span: CMTimeRange) async throws {
      self.track = track
      let overlap = try await MediaSource.audioExtent(of: track).intersection(span)
      interval = overlap.duration > .zero ? overlap : nil
      guard let format = try await track.load(.formatDescriptions).first,
        let stream = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
        (1...64).contains(stream.mChannelsPerFrame)
      else { throw ExportFailure.format }
      channels = stream.mChannelsPerFrame
      var settings = ExportOptions(container: .mov).audioSettings(master: .pcm24)
      settings[AVNumberOfChannelsKey] = Int(channels)
      if channels > 2 {
        var bytes = 0
        if let layout = CMAudioFormatDescriptionGetChannelLayout(format, sizeOut: &bytes), bytes > 0
        {
          settings[AVChannelLayoutKey] = Data(bytes: layout, count: bytes)
        } else {
          var layout = AudioChannelLayout()
          layout.mChannelLayoutTag = kAudioChannelLayoutTag_DiscreteInOrder | channels
          settings[AVChannelLayoutKey] = Data(
            bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
        }
      }
      self.settings = settings
    }
  }

  extension ExportWorker {
    func trim(
      _ source: MediaSource, picture: CompactPicture, span: CMTimeRange, needsSoundTrack: Bool,
      to url: URL, progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> Bool {
      try Task.checkCancellation()
      let file = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".mov")
      defer { try? FileManager.default.removeItem(at: file) }
      let writer = try AVAssetWriter(outputURL: file, fileType: .mov)
      writer.directoryForTemporaryFiles = file.deletingLastPathComponent()
      writer.movieTimeScale = 240_000
      guard let format = source.format else { throw ExportFailure.format }
      var streams = [
        try await picture.stream(writer: writer, range: span, fps: format.rate.fps)
      ]
      var sounds: [CompactSound] = []
      for track in try await source.asset.loadTracks(withMediaType: .audio) {
        sounds.append(try await CompactSound(track, span: span))
      }
      if !needsSoundTrack && sounds.allSatisfy({ $0.interval == nil }) { sounds.removeAll() }
      var isolated = [URL]()
      defer { for url in isolated { try? FileManager.default.removeItem(at: url) } }
      for (index, plan) in sounds.enumerated() {
        try Task.checkCancellation()
        let audio: OfflineAudio
        if let range = plan.interval {
          var single: URL?
          if index > 0 {
            let path = file.deletingLastPathComponent().appendingPathComponent(
              UUID().uuidString + ".mov")
            isolated.append(path)
            try await OfflineAudio.isolate(plan.track, to: path, range: range)
            single = path
          }
          audio = try await OfflineAudio(
            asset: source.asset, track: plan.track, range: range, channels: Int(plan.channels),
            fileURL: single)
        } else {
          // Preserve track indices and detached clips when all their
          // recorded samples fall outside this interval.
          audio = try OfflineAudio(silence: span, channels: Int(plan.channels))
        }
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: plan.settings)
        input.extendedLanguageTag = try await plan.track.load(.extendedLanguageTag)
        streams.append(Stream(output: .offline(audio), input: input))
      }
      try await write(
        streams, from: source.asset, interval: span, writer: writer, progress: progress)
      try Task.checkCancellation()
      try await picture.verify(file, span: span, sounds: sounds)
      try Task.checkCancellation()
      try FileManager.default.moveItem(at: file, to: url)
      return !sounds.isEmpty
    }
  }
#endif
