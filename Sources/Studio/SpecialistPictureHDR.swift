import AVFoundation
import VideoToolbox

struct PictureProfile: Equatable, Sendable {
  let primaries: String
  let transfer: String
  let matrix: String

  static func inspect(_ media: MediaSource) async -> String {
    if media.isStill {
      guard let image = media.stillImage(maximum: 128), let name = image.colorSpace?.name
      else { return "Untagged still" }
      return (name as String).replacingOccurrences(of: "kCGColorSpace", with: "")
    }
    guard let track = try? await media.asset.loadTracks(withMediaType: .video).first,
      let description = try? await track.load(.formatDescriptions).first
    else { return "Unavailable" }
    return PictureProfile(description).summary
  }

  init(_ description: CMFormatDescription) {
    func read(_ key: CFString) -> String {
      CMFormatDescriptionGetExtension(description, extensionKey: key) as? String ?? ""
    }
    primaries = read(kCMFormatDescriptionExtension_ColorPrimaries)
    transfer = read(kCMFormatDescriptionExtension_TransferFunction)
    matrix = read(kCMFormatDescriptionExtension_YCbCrMatrix)
  }

  var summary: String {
    let gamut: String
    switch primaries {
    case AVVideoColorPrimaries_ITU_R_709_2: gamut = "Rec. 709"
    case AVVideoColorPrimaries_ITU_R_2020: gamut = "Rec. 2020"
    case AVVideoColorPrimaries_P3_D65: gamut = "P3 D65"
    case "": gamut = "Untagged primaries"
    default: gamut = primaries
    }
    let tone: String
    switch transfer {
    case AVVideoTransferFunction_ITU_R_2100_HLG: tone = "HDR • HLG"
    case AVVideoTransferFunction_SMPTE_ST_2084_PQ: tone = "HDR • PQ"
    case AVVideoTransferFunction_ITU_R_709_2: tone = "SDR • Rec. 709"
    case "": tone = "Untagged transfer"
    default: tone = transfer
    }
    return "\(gamut) • \(tone)"
  }
}

private final class HDRPictureEffects: MediaEffects, @unchecked Sendable {
  override var hdr: Bool { true }
}

/// Keep the whole timeline, including text, sound, privacy regions and edits.
/// The standard preview and SDR exports keep their existing 8-bit fast path.
enum SpecialistHDR {
  static func prepare(_ cut: MediaComposition) throws -> MediaComposition {
    guard let video = cut.videoComposition?.mutableCopy() as? AVMutableVideoComposition
    else { throw CreatorPictureError.incompatible }
    if video.customVideoCompositorClass != nil {
      video.customVideoCompositorClass = HDRPictureEffects.self
    }
    video.colorPrimaries = AVVideoColorPrimaries_ITU_R_2020
    video.colorTransferFunction = AVVideoTransferFunction_ITU_R_2100_HLG
    video.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_2020
    return MediaComposition(
      asset: cut.asset, videoComposition: video, audioMix: cut.audioMix, audioPlan: cut.audioPlan)
  }

  static func tag(_ pixel: CVPixelBuffer) {
    CVBufferSetAttachment(
      pixel, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020,
      .shouldPropagate)
    CVBufferSetAttachment(
      pixel, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_2100_HLG,
      .shouldPropagate)
    CVBufferSetAttachment(
      pixel, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
  }

  static func configure(_ settings: inout [String: Any], fps: Double, bitrate: Int) {
    settings[AVVideoCompressionPropertiesKey] =
      [
        AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String,
        AVVideoAverageBitRateKey: bitrate, AVVideoExpectedSourceFrameRateKey: fps,
      ] as [String: Any]
    settings[AVVideoColorPropertiesKey] = [
      AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
      AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
      AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
    ]
  }

  static func verify(_ track: AVAssetTrack) async throws -> Bool {
    let descriptions = try await track.load(.formatDescriptions)
    return !descriptions.isEmpty
      && descriptions.allSatisfy { description in
        let profile = PictureProfile(description)
        return profile.primaries == AVVideoColorPrimaries_ITU_R_2020
          && profile.transfer == AVVideoTransferFunction_ITU_R_2100_HLG
          && profile.matrix == AVVideoYCbCrMatrix_ITU_R_2020
          && isMain10(description)
      }
  }

  static func isMain10(_ description: CMFormatDescription) -> Bool {
    guard CMFormatDescriptionGetMediaSubType(description) == kCMVideoCodecType_HEVC,
      let atoms = CMFormatDescriptionGetExtension(
        description,
        extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms)
        as? [String: Any],
      let config = atoms["hvcC"] as? Data, config.count >= 19
    else { return false }
    // HEVCDecoderConfigurationRecord carries bitDepthLumaMinus8 and
    // bitDepthChromaMinus8. A tag alone does not prove a 10-bit encode.
    return config[17] & 7 == 2 && config[18] & 7 == 2
  }
}

final class ColorManagedEffects: MediaEffects, @unchecked Sendable {
  override var wideInput: Bool { true }
}

extension SpecialistPicture {
  var needsWideInput: Bool { input != .automatic || headroom > 1 }

  /// The ordinary thumbnail cache is display-referred. A tone curve needs
  /// the original highlight values, so cache a few bounded wide frames instead.
  private static let wideFrames: NSCache<NSString, CGImage> = {
    let cache = NSCache<NSString, CGImage>()
    cache.totalCostLimit = 12 * 1024 * 1024
    cache.countLimit = 5
    return cache
  }()

  static func sourceImage(
    _ media: MediaSource, frame: Int, rate: FrameRate,
    edits: SpecialistPicture?
  ) async -> CGImage? {
    guard edits?.needsWideInput == true else {
      return await StillFrames.shared.image(
        source: media, frame: frame, quality: .preview, rate: rate)
    }
    let key =
      "\(media.id)-\(media.isStill ? 0 : frame)-\(rate.numerator)-\(rate.denominator)" as NSString
    if let cached = wideFrames.object(forKey: key) { return cached }
    let size = StillQuality.preview.longestSide
    let result: CGImage?
    if media.isStill {
      result = media.stillImage(maximum: size)
    } else {
      let generator = AVAssetImageGenerator(asset: media.asset)
      generator.appliesPreferredTrackTransform = true
      generator.maximumSize = CGSize(width: size, height: size)
      generator.dynamicRangePolicy = .matchSource
      generator.requestedTimeToleranceBefore = .zero
      generator.requestedTimeToleranceAfter = .zero
      result = try? await generator.image(at: rate.time(frame)).image
    }
    if let result, !Task.isCancelled {
      wideFrames.setObject(result, forKey: key, cost: result.height * result.bytesPerRow)
    }
    return result
  }
}
