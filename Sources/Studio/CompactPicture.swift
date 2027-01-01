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
            || value(kCMFormatDescriptionExtension_Depth) as? Int == 32
        }
      guard hdr || alpha else { return nil }
      guard
        formats.allSatisfy({ PictureProfile($0) == color && $0.mediaSubType == first.mediaSubType })
      else { throw CompactPlan.CompactError.short }
      return Self(track: track, description: first, color: color, hdr: hdr, alpha: alpha)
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
      let (transform, scale) = try await track.load(.preferredTransform, .naturalTimeScale)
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
        let pixels: OSType
        if alpha && !hdr {
          settings[AVVideoCodecKey] = AVVideoCodecType.hevcWithAlpha
          settings[AVVideoCompressionPropertiesKey] = [
            kVTCompressionPropertyKey_TargetQualityForAlpha as String: 1.0
          ]
          if writer.canApply(outputSettings: settings, forMediaType: .video) {
            pixels = kCVPixelFormatType_32BGRA
          } else {
            settings[AVVideoCodecKey] = AVVideoCodecType.proRes4444
            settings[AVVideoCompressionPropertiesKey] = nil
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
            AVVideoAverageBitRateKey: MasterProfile.hlg.bitsPerSecond(size, fps: fps),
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

    func verify(_ url: URL, duration: CMTime, sound: CMTimeRange?) async throws {
      let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
      guard let result = try await Self.inspect(asset), result.alpha == alpha, result.hdr == hdr,
        !hdr
          || (result.color.transfer == color.transfer
            && (color.primaries.isEmpty || result.color.primaries == color.primaries)
            && (color.matrix.isEmpty || result.color.matrix == color.matrix)),
        abs(try await asset.load(.duration).seconds - duration.seconds) < 0.001
      else { throw CompactPlan.CompactError.short }
      if hdr && !result.intra {
        guard SpecialistHDR.isMain10(result.description) else {
          throw CompactPlan.CompactError.short
        }
      }
      if let sound {
        guard let audio = try await asset.loadTracks(withMediaType: .audio).first else {
          throw CompactPlan.CompactError.short
        }
        let time = try await audio.load(.timeRange)
        guard abs(time.start.seconds - sound.start.seconds) < 0.001,
          abs(time.end.seconds - sound.end.seconds) < 0.001
        else { throw CompactPlan.CompactError.short }
      }
    }
  }

  extension ExportWorker {
    func trim(
      _ source: MediaSource, picture: CompactPicture, span: CMTimeRange, sound: CMTimeRange?,
      to url: URL
    ) async throws {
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
      if let sound {
        guard let track = try await source.asset.loadTracks(withMediaType: .audio).first else {
          throw ExportFailure.format
        }
        // Both streams use the source clock. Empty audio edits before and
        // after a late microphone stay empty when the project is reopened.
        let audio = try await OfflineAudio(
          asset: source.asset, track: track, range: sound, channels: 2)
        let settings = ExportOptions(container: .mov).audioSettings
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        streams.append(Stream(output: .offline(audio), input: input))
      }
      try await write(streams, from: source.asset, interval: span, writer: writer) { _ in }
      try Task.checkCancellation()
      try await picture.verify(
        file, duration: span.duration,
        sound: sound.map {
          CMTimeRange(start: $0.start - span.start, duration: $0.duration)
        })
      try Task.checkCancellation()
      try FileManager.default.moveItem(at: file, to: url)
    }
  }
#endif
