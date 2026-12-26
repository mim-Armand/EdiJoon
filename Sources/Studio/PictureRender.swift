import AVFoundation
import CoreImage

/// A timing track is needed when the entire edit consists of pictures,
/// captions or offline media. The single opaque sample is never displayed.
/// The compositor samples the original image, retaining its alpha channel.
enum PictureClock {
  // Temporary files can be reclaimed while an iPhone is suspended. Reuse
  // one timing sample across windows, regenerating it after eviction.
  private actor Cache {
    var plate: Task<URL, Error>?
    func url() async throws -> URL {
      if let plate, let url = try? await plate.value,
        FileManager.default.isReadableFile(atPath: url.path)
      {
        return url
      }
      let task = Task { try await PictureClock.write() }
      plate = task
      return try await task.value
    }
  }
  private static let cache = Cache()

  private static func write() async throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("EdiJoon-plate-\(UUID()).mov")
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    defer {
      if writer.status != .completed {
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: url)
      }
    }
    let input = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 32, AVVideoHeightKey: 32,
      ])
    let adapter = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: input,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: 32, kCVPixelBufferHeightKey as String: 32,
      ])
    guard writer.canAdd(input) else { throw ImportError.unsupported }
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? ImportError.unsupported }
    writer.startSession(atSourceTime: .zero)
    var pixel: CVPixelBuffer?
    guard let pool = adapter.pixelBufferPool,
      CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixel) == kCVReturnSuccess,
      let pixel, CVPixelBufferLockBaseAddress(pixel, []) == kCVReturnSuccess
    else { throw ImportError.unsupported }
    if let bytes = CVPixelBufferGetBaseAddress(pixel) {
      memset(bytes, 0, CVPixelBufferGetBytesPerRow(pixel) * CVPixelBufferGetHeight(pixel))
    }
    CVPixelBufferUnlockBaseAddress(pixel, [])
    guard adapter.append(pixel, withPresentationTime: .zero) else {
      throw writer.error ?? ImportError.unsupported
    }
    input.markAsFinished()
    writer.endSession(atSourceTime: CMTime(value: 1, timescale: 1))
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? ImportError.unsupported }
    return url
  }

  static func add(to composition: AVMutableComposition, end: CMTime) async throws
    -> CMPersistentTrackID
  {
    let url = try await cache.url()
    try Task.checkCancellation()
    let asset = AVURLAsset(url: url)
    guard let source = try await asset.loadTracks(withMediaType: .video).first,
      let target = composition.addMutableTrack(
        withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
    else { throw ImportError.unsupported }
    target.naturalTimeScale = max(1, 48_000 / end.timescale) * end.timescale
    target.segments = [
      AVCompositionTrackSegment(
        url: url, trackID: source.trackID,
        sourceTimeRange: try await source.load(.timeRange),
        targetTimeRange: CMTimeRange(start: .zero, end: end))
    ]
    return target.trackID
  }
}

struct PictureLayer: Sendable {
  let lane: Int
  let start: Int
  let end: Int
  let settings: PictureSettings
  let look: VideoLook
  let incoming: PictureTransition?
  let outgoing: PictureTransition?
  let still: MediaSource?
  let transform: CGAffineTransform
  var track: CMPersistentTrackID?
  var sourceStart: Double = 0
  var peakZoom: Double = 1

  func colorMix(at frame: Int) -> (PictureColor, Double)? {
    if let incoming, incoming.style == .fade, incoming.frames.contains(frame) {
      let remaining = Double(incoming.frames.upperBound - frame)
      return (
        incoming.color, min(1, remaining / Double(max(1, incoming.frames.upperBound - start)))
      )
    }
    if let outgoing, outgoing.style == .fade, outgoing.frames.contains(frame) {
      let elapsed = Double(frame - outgoing.frames.lowerBound + 1)
      return (outgoing.color, min(1, elapsed / Double(max(1, end - outgoing.frames.lowerBound))))
    }
    return nil
  }
}

struct PictureScene: Sendable {
  var layers: [PictureLayer]
  let text: CaptionTrack
  let rate: FrameRate
  var transparent = false
}

/// Used only from the serial compositor. Bound both the static art cache
/// and the rasterized type cache; an edit with thousands of cues keeps only
/// the plates that fit in this working set.
final class PictureRender {
  private let stills = NSCache<NSString, CGImage>()
  private final class Raster: NSObject {
    let stamp: TextStamp
    init(_ stamp: TextStamp) { self.stamp = stamp }
  }
  private let titles = NSCache<NSString, Raster>()

  init() {
    stills.totalCostLimit = 96 * 1024 * 1024
    titles.totalCostLimit = 24 * 1024 * 1024
    titles.countLimit = 64
  }

  private func still(_ media: MediaSource, limit: Int) throws -> CIImage {
    let key = "\(media.id.uuidString)-\(limit)" as NSString
    if let image = stills.object(forKey: key) { return CIImage(cgImage: image) }
    guard let image = media.stillImage(maximum: limit) else { throw ImportError.unsupported }
    stills.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
    return CIImage(cgImage: image)
  }

  private func stamp(_ cue: TextOverlay, size: CGSize) throws -> TextStamp {
    let key = "\(cue.id.uuidString)-\(cue.hashValue)-\(size.width)x\(size.height)" as NSString
    if let cached = titles.object(forKey: key) { return cached.stamp }
    guard let stamp = TextStamp(cue, canvas: size) else { throw ImportError.unsupported }
    titles.setObject(Raster(stamp), forKey: key, cost: stamp.image.bytesPerRow * stamp.image.height)
    return stamp
  }

  private func layer(
    _ layer: PictureLayer, at frame: Int, rate: FrameRate, in bounds: CGRect,
    request: AVAsynchronousVideoCompositionRequest
  ) throws -> CIImage {
    let source: CIImage
    let time = layer.sourceStart + Double(frame - layer.start) / rate.fps
    let animated = layer.settings.animated(at: time)
    if let media = layer.still {
      // Keep one decoded still through a zoom, rather than loading a new
      // image at every intermediate scale.
      let magnification =
        layer.settings.magnification(media.format!.size, in: bounds.size) * layer.peakZoom
      let longest = max(media.format!.size.width, media.format!.size.height)
      source = try still(media, limit: min(8192, Int(ceil(longest * min(1, magnification)))))
    } else if let track = layer.track, let buffer = request.sourceFrame(byTrackID: track) {
      source = CIImage(cvPixelBuffer: buffer)
    } else {
      return CIImage(color: .clear).cropped(to: bounds)
    }
    // Convert AVFoundation's top-left orientation to Core Image's bottom-left
    // coordinates, normalizing any nonzero origins before the user's crop.
    let size = source.extent.size
    let rect = source.extent.applying(layer.transform)
    let oriented = source.transformed(
      by:
        CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height)
        .concatenating(layer.transform)
        .concatenating(CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
        .concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: rect.height)))
    let p = animated.settings.stabilized(at: time, input: rect.size, canvas: bounds.size)
    let crop = p.crop(rect.size)
    let input = oriented.cropped(
      to: CGRect(x: crop.minX, y: rect.height - crop.maxY, width: crop.width, height: crop.height))
    let transform = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: rect.height)
      .concatenating(p.transform(rect.size, in: bounds.size))
      .concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: bounds.height))
    let graded: CIImage
    if let edits = p.specialist {
      let regionTime = SpecialistPicture.regionTime(
        frame: frame, start: layer.start, end: layer.end, source: layer.sourceStart, rate: rate)
      graded = edits.apply(oriented, at: regionTime) { animated.graded($0, look: layer.look) }
        .cropped(
          to: input.extent)
    } else {
      graded = animated.graded(input, look: layer.look)
    }
    var picture = graded.transformed(by: transform).cropped(to: bounds)
    if p.opacity < 1 {
      picture = picture.applyingFilter(
        "CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: p.opacity)])
    }
    if let (color, amount) = layer.colorMix(at: frame) {
      let solid = CIImage(color: CIColor(cgColor: color.cg)).cropped(to: bounds)
      picture = picture.applyingFilter(
        "CIDissolveTransition",
        parameters: [
          kCIInputTargetImageKey: solid, kCIInputTimeKey: amount,
        ]
      ).cropped(to: bounds)
    }
    return picture
  }

  func composite(
    _ scene: PictureScene, in bounds: CGRect, request: AVAsynchronousVideoCompositionRequest
  ) throws -> CIImage {
    let frame = scene.rate.frame(at: request.compositionTime)
    var output = CIImage(color: scene.transparent ? .clear : .black).cropped(to: bounds)
    var i = 0
    while i < scene.layers.count {
      let left = scene.layers[i]
      var picture = try layer(left, at: frame, rate: scene.rate, in: bounds, request: request)
      i += 1
      if let window = left.outgoing, window.style == .dissolve, window.frames.contains(frame),
        i < scene.layers.count, scene.layers[i].lane == left.lane
      {
        let right = try layer(
          scene.layers[i], at: frame, rate: scene.rate, in: bounds, request: request)
        picture = picture.applyingFilter(
          "CIDissolveTransition",
          parameters: [
            kCIInputTargetImageKey: right, kCIInputTimeKey: window.progress(frame),
          ]
        ).cropped(to: bounds)
        i += 1
      }
      output = picture.composited(over: output).cropped(to: bounds)
    }
    for cue in scene.text.visible(at: frame) {
      let plate = try stamp(cue, size: bounds.size)
      output = CIImage(cgImage: plate.image)
        .transformed(
          by: CGAffineTransform(translationX: plate.rect.minX, y: bounds.height - plate.rect.maxY)
        )
        .composited(over: output).cropped(to: bounds)
    }
    return output
  }
}
