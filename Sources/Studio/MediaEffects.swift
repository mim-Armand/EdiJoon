import AVFoundation
import CoreImage

private final class LookInstruction: NSObject, AVVideoCompositionInstructionProtocol {
  let edit: MediaVideoInstruction
  init(_ edit: MediaVideoInstruction) { self.edit = edit }
  var timeRange: CMTimeRange { edit.timeRange }
  let enablePostProcessing = false
  var containsTweening: Bool { edit.scene != nil }
  let passthroughTrackID = kCMPersistentTrackID_Invalid
  var requiredSourceTrackIDs: [NSValue]? {
    var result = edit.scene?.layers.compactMap { $0.track.map { NSNumber(value: $0) } } ?? []
    if let trackID = edit.trackID { result.append(NSNumber(value: trackID)) }
    return result
  }
}

/// Unmodified programs use AVFoundation's built-in compositor. Install this
/// worker for color effects, layered pictures, transitions or burned-in text.
class MediaEffects: NSObject, AVVideoCompositing, @unchecked Sendable {
  static func configure(_ video: AVMutableVideoComposition, instructions: [MediaVideoInstruction]) {
    let managed = instructions.contains { instruction in
      instruction.scene?.layers.contains { $0.settings.specialist?.needsWideInput == true } == true
    }
    video.customVideoCompositorClass = managed ? ColorManagedEffects.self : MediaEffects.self
    video.instructions = instructions.map(LookInstruction.init)
  }

  private let queue = DispatchQueue(label: "EdiJoon.picture", qos: .userInitiated)
  private let lock = NSLock()
  private var revision = 0
  private let renderer = StillRenderer()
  private let layers = PictureRender()
  // AVFoundation selects the source conversion before the first request.
  // Preserve highlights until the explicit tone-mapping step.
  var hdr: Bool { false }
  var wideInput: Bool { hdr }
  var supportsWideColorSourceFrames: Bool { wideInput }
  var supportsHDRSourceFrames: Bool { wideInput }
  var sourcePixelBufferAttributes: [String: any Sendable]? {
    var attributes = requiredPixelBufferAttributesForRenderContext
    if wideInput {
      attributes[kCVPixelBufferPixelFormatTypeKey as String] = [
        kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
        kCVPixelFormatType_64RGBAHalf,
        kCVPixelFormatType_32BGRA,
      ]
    }
    return attributes
  }
  var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
    [
      kCVPixelBufferPixelFormatTypeKey as String: hdr
        ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_32BGRA,
      kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: any Sendable],
    ]
  }

  func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}
  func cancelAllPendingVideoCompositionRequests() {
    // AVFoundation requires every earlier request to have finished before
    // cancellation returns. Enqueue the fence under the admission lock,
    // then release it before waiting so workers can check their token.
    let fence = DispatchSemaphore(value: 0)
    lock.withLock {
      revision &+= 1
      queue.async { fence.signal() }
    }
    fence.wait()
  }
  func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
    lock.withLock {
      let token = revision
      queue.async { [self] in
        autoreleasepool {
          guard lock.withLock({ revision == token }) else {
            request.finishCancelledRequest()
            return
          }
          do {
            let output = try compose(request)
            if lock.withLock({ revision == token }) {
              request.finish(withComposedVideoFrame: output)
            } else {
              request.finishCancelledRequest()
            }
          } catch { request.finish(with: error) }
        }
      }
    }
  }

  private func compose(_ request: AVAsynchronousVideoCompositionRequest) throws -> CVPixelBuffer {
    guard let output = request.renderContext.newPixelBuffer(),
      let instruction = request.videoCompositionInstruction as? LookInstruction
    else { throw ImportError.unsupported }
    let edit = instruction.edit
    let rect = CGRect(origin: .zero, size: request.renderContext.size)
    var image = CIImage(color: .black).cropped(to: rect)
    if let scene = edit.scene {
      image = try layers.composite(scene, in: rect, request: request)
    } else if let id = edit.trackID, let buffer = request.sourceFrame(byTrackID: id) {
      let source = CIImage(cvPixelBuffer: buffer)
      // AV uses a top-left origin. Core Image transforms use bottom-left.
      let transform = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: source.extent.height)
        .concatenating(edit.transform)
        .concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: rect.height))
      let fitted = source.transformed(by: transform)
      image = edit.look.applying(to: fitted).composited(over: image).cropped(to: rect)
    }
    func draw(_ context: CIContext) throws {
      if hdr { SpecialistHDR.tag(output) }
      let destination = CIRenderDestination(pixelBuffer: output)
      if hdr { destination.colorSpace = CGColorSpace(name: CGColorSpace.itur_2100_HLG) }
      let task = try context.startTask(toRender: image, to: destination)
      _ = try task.waitUntilCompleted()
    }
    if !renderer.forceCPU, let gpu = StillRenderer.metal {
      do {
        try draw(gpu)
        return output
      } catch {
        // Retry this frame in software.
      }
    }
    try draw(StillRenderer.cpu)
    return output
  }
}

extension VideoLook {
  func applying(to image: CIImage) -> CIImage {
    switch self {
    case .original: return image
    case .mono, .vivid:
      return image.applyingFilter(
        "CIColorControls",
        parameters: [
          kCIInputSaturationKey: self == .mono ? 0 : 1.6,
          kCIInputContrastKey: self == .mono ? 1.13 : 1.16,
        ])
    case .warm, .cool:
      let warm = self == .warm
      return image.applyingFilter(
        "CIColorMatrix",
        parameters: [
          "inputRVector": CIVector(x: warm ? 1 : 0.66, y: 0, z: 0, w: 0),
          "inputGVector": CIVector(x: 0, y: warm ? 0.87 : 0.88, z: 0, w: 0),
          "inputBVector": CIVector(x: 0, y: 0, z: warm ? 0.67 : 1, w: 0),
          "inputBiasVector": CIVector(x: 0.04, y: 0.04, z: 0.04, w: 0),
        ])
    }
  }
}
