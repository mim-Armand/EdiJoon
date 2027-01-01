import AVFoundation
import CoreImage
import SwiftUI

struct PictureCorrection: Codable, Hashable, Sendable {
  var exposure = 0.0
  var contrast = 1.0
  var temperature = 6500.0
  var tint = 0.0
  var shadows = 0.0
  var highlights = 1.0
  var saturation = 1.0
  var bypass = false

  var isValid: Bool {
    (-4...4).contains(exposure) && (0...2).contains(contrast)
      && (2000...12000).contains(temperature) && (-100...100).contains(tint)
      && (0...1).contains(shadows) && (0...1).contains(highlights)
      && (0...2).contains(saturation)
  }

  func applying(to input: CIImage) -> CIImage {
    guard !bypass else { return input }
    var image = input
    if temperature != 6500 || tint != 0 {
      image = image.applyingFilter(
        "CITemperatureAndTint",
        parameters: [
          "inputNeutral": CIVector(x: 6500, y: 0),
          "inputTargetNeutral": CIVector(x: temperature, y: tint),
        ])
    }
    if exposure != 0 {
      image = image.applyingFilter("CIExposureAdjust", parameters: ["inputEV": exposure])
    }
    if shadows != 0 || highlights != 1 {
      image = image.clampedToExtent().applyingFilter(
        "CIHighlightShadowAdjust",
        parameters: [
          "inputHighlightAmount": highlights, "inputShadowAmount": shadows,
        ]
      ).cropped(to: input.extent)
    }
    if contrast != 1 || saturation != 1 {
      image = image.applyingFilter(
        "CIColorControls",
        parameters: [
          "inputContrast": contrast, "inputSaturation": saturation,
        ])
    }
    return image
  }
}

protocol PictureSample {
  var time: Double { get }
  var isValid: Bool { get }
}

extension Array where Element: PictureSample {
  fileprivate var isOrdered: Bool {
    indices.allSatisfy { i in
      let s = self[i]
      // A compact copy may retain a single leading interpolation anchor before frame zero.
      return ((i == 0 ? -86400.0 : 0)...86400).contains(s.time) && s.isValid
        && (i == 0 || self[i - 1].time < s.time)
    }
  }

  fileprivate func bracket(_ time: Double) -> (Element, Element, Double)? {
    guard let first, let last else { return nil }
    if time <= first.time { return (first, first, 0) }
    if time >= last.time { return (last, last, 0) }
    var lo = 0
    var hi = count - 1
    while lo + 1 < hi {
      let mid = (lo + hi) / 2
      if self[mid].time <= time { lo = mid } else { hi = mid }
    }
    let a = self[lo]
    let b = self[hi]
    return (a, b, (time - a.time) / (b.time - a.time))
  }
}

/// Transform offsets are relative to the clip's base framing. Anchor points
/// in source seconds so splits, moves and canvas-rate changes preserve motion.
struct PictureKeyframe: PictureSample, Codable, Hashable, Identifiable, Sendable {
  var id: Double { time }
  var time: Double
  var x = 0.0
  var y = 0.0
  var scale = 1.0
  var rotation = 0.0
  var opacity = 1.0
  var strength = 1.0
  var eased = false

  var isValid: Bool {
    (-1...1).contains(x) && (-1...1).contains(y)
      && (0.05...8).contains(scale) && (-720...720).contains(rotation)
      && (0...1).contains(opacity) && (0...1).contains(strength)
  }
}

struct PictureStability: Codable, Hashable, Sendable {
  struct Offset: PictureSample, Codable, Hashable, Sendable {
    var time: Double
    var x: Double
    var y: Double
    var isValid: Bool { abs(x) <= 0.15 && abs(y) <= 0.15 }
  }

  var angle = 0.0
  var amount = 0.75
  var offsets: [Offset] = []
  var margin = 0.0
  var isValid: Bool {
    (-15...15).contains(angle) && (0...1).contains(amount)
      && (0...0.15).contains(margin) && offsets.count <= 8192 && offsets.isOrdered
      && offsets.allSatisfy { max(abs($0.x), abs($0.y)) <= margin }
  }

  func zoom(for size: CGSize) -> Double {
    guard size.width > 0, size.height > 0 else { return 1 }
    let ratio = max(size.width / size.height, size.height / size.width)
    let radians = abs(angle) * .pi / 180
    return (cos(radians) + ratio * sin(radians)) / (1 - 2 * margin * amount)
  }

  func correction(at time: Double) -> CGPoint {
    guard let (a, b, t) = offsets.bracket(time) else { return .zero }
    return CGPoint(x: amount * (a.x + (b.x - a.x) * t), y: amount * (a.y + (b.y - a.y) * t))
  }
}

struct AnimatedPicture {
  let settings: PictureSettings
  let strength: Double
  func graded(_ input: CIImage, look: VideoLook) -> CIImage {
    guard strength > 0 else { return input }
    let style = look.applying(to: input)
    let grade = settings.correction?.applying(to: style) ?? style
    guard strength < 1 && (look != .original || settings.correction != nil) else { return grade }
    return input.applyingFilter(
      "CIDissolveTransition",
      parameters: [
        kCIInputTargetImageKey: grade, kCIInputTimeKey: strength,
      ]
    ).cropped(to: input.extent)
  }
}

extension PictureSettings {
  var validCreatorEdits: Bool {
    guard correction?.isValid != false, stability?.isValid != false else { return false }
    if let keyframes { return keyframes.count <= 2048 && keyframes.isOrdered }
    return true
  }

  func motion(at seconds: Double) -> PictureKeyframe {
    guard let (left, right, progress) = keyframes?.bracket(seconds) else {
      return PictureKeyframe(time: seconds)
    }
    let t = left.eased ? progress * progress * (3 - 2 * progress) : progress
    func interpolate(_ key: KeyPath<PictureKeyframe, Double>) -> Double {
      let a = left[keyPath: key]
      return a + (right[keyPath: key] - a) * t
    }
    return PictureKeyframe(
      time: seconds, x: interpolate(\.x), y: interpolate(\.y),
      scale: interpolate(\.scale), rotation: interpolate(\.rotation),
      opacity: interpolate(\.opacity),
      strength: interpolate(\.strength), eased: left.eased)
  }
  func animated(at seconds: Double) -> AnimatedPicture {
    guard keyframes != nil else { return AnimatedPicture(settings: self, strength: 1) }
    let sample = motion(at: seconds)
    var result = self
    result.x += sample.x
    result.y += sample.y
    result.scale *= sample.scale
    result.rotation += sample.rotation
    result.opacity *= sample.opacity
    return AnimatedPicture(settings: result, strength: sample.strength)
  }

  func stabilized(at seconds: Double, input: CGSize, canvas: CGSize) -> Self {
    guard let stability, canvas.width > 0, canvas.height > 0 else { return self }
    var result = self
    let crop = crop(input)
    result.scale *= stability.zoom(for: crop.size)
    result.rotation += stability.angle
    let offset = stability.correction(at: seconds)
    let mag = result.magnification(input, in: canvas)
    let displacement = CGPoint(
      x: offset.x * crop.width * mag * (flipX ? -1 : 1),
      y: offset.y * crop.height * mag * (flipY ? -1 : 1)
    ).applying(CGAffineTransform(rotationAngle: result.rotation * .pi / 180))
    result.x += displacement.x / canvas.width
    result.y += displacement.y / canvas.height
    return result
  }
}

/// Keep the ordinary viewer path free of extra processing. While dragging a
/// color slider, reuse the source image and grade only the latest request.
struct CreatorPreview: View {
  let frame: ReelFrame
  let correction: PictureCorrection?
  let strength: Double
  var specialist: SpecialistPicture?
  var seconds: Double = 0

  struct Request: Equatable, Sendable {
    let source: MediaSource
    let frame: Int
    let rate: FrameRate
    let look: VideoLook
    let correction: PictureCorrection?
    let strength: Double
    let specialist: SpecialistPicture?
    let seconds: Double

    // A previous graded frame can bridge a slow decode during a scrub, but
    // never carry unmasked pixels across a mask change or blur boundary.
    func canDisplay(_ previous: Request) -> Bool {
      guard source === previous.source else { return false }
      guard let edit = specialist, !edit.regions.isEmpty || !edit.mask.isEmpty || edit.keyGreen
      else { return true }
      guard previous.specialist == edit else { return false }
      return edit.regions.allSatisfy { region in
        !region.contains(seconds) || region.contains(previous.seconds)
      }
    }

    func render() async -> CGImage? {
      guard
        let input = await SpecialistPicture.sourceImage(
          source, frame: frame, rate: rate, edits: specialist),
        !Task.isCancelled
      else { return nil }
      let p = AnimatedPicture(settings: PictureSettings(correction: correction), strength: strength)
      let raw = CIImage(cgImage: input)
      let image =
        specialist?.apply(raw, at: seconds) { p.graded($0, look: look) }
        ?? p.graded(raw, look: look)
      let renderer = StillRenderer()
      let context =
        renderer.forceCPU ? StillRenderer.cpu : (StillRenderer.metal ?? StillRenderer.cpu)
      return context.createCGImage(
        image, from: image.extent, format: .RGBA8,
        colorSpace: CGColorSpace(name: CGColorSpace.sRGB), deferred: false)
    }
  }

  @State private var output: (Request, CGImage)?
  @State private var updates: AsyncStream<Request>.Continuation?

  var body: some View {
    if let media = frame.media, !media.isOffline, frame.hasVideo,
      specialist != nil || correction != nil || (strength < 1 && frame.look != .original)
    {
      let request = Request(
        source: media, frame: media.isStill ? 0 : frame.frame, rate: frame.rate,
        look: frame.look, correction: correction, strength: strength, specialist: specialist,
        seconds: specialist?.regions.isEmpty == false ? seconds : 0)
      ZStack {
        if let output, request.canDisplay(output.0) {
          Image(decorative: output.1, scale: 1).resizable().scaledToFit()
        } else {
          ProgressView()
        }
      }
      .onChange(of: request) { updates?.yield(request) }
      .task(id: media.id) {
        let (stream, sink) = AsyncStream<Request>.makeStream(bufferingPolicy: .bufferingNewest(1))
        updates = sink
        sink.yield(request)
        for await next in stream {
          guard !Task.isCancelled else { return }
          let result = await next.render()
          if !Task.isCancelled { output = result.map { (next, $0) } }
        }
      }
    } else if frame.media == nil && frame.art >= 0, let correction, !correction.bypass {
      // Passages is vector art. Approximate the grade in the practice viewer.
      let warmth = (correction.temperature - 6500) / 12000
      MediaPicture(frame: frame, quality: .preview, trackingEdge: true, transparent: true)
        .saturation(1 + (correction.saturation - 1) * strength)
        .contrast(1 + (correction.contrast - 1) * strength)
        .colorMultiply(
          Color(
            red: 1 + min(0, warmth), green: 1 - abs(correction.tint) / 300, blue: 1 - max(0, warmth)
          )
        )
        .brightness(
          (correction.exposure * 0.13 + correction.shadows * 0.2 + (correction.highlights - 1)
            * 0.16)
            * strength)
    } else {
      MediaPicture(frame: frame, quality: .preview, trackingEdge: true, transparent: true)
    }
  }
}
