import CoreImage
import SwiftUI

/// A bounded, display-referred Rec. 709 sample, independent of source size.
/// Binning is performed off the main actor, only while scopes are visible.
enum PictureScope: String, CaseIterable, Sendable {
  case waveform = "Waveform"
  case vector = "Vectorscope"
  case parade = "RGB parade"

  static func chroma(_ r: Double, _ g: Double, _ b: Double) -> CGPoint {
    let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
    return CGPoint(x: 0.5 + (b - y) / 1.8556, y: 0.5 - (r - y) / 1.5748)
  }

  func plot(_ image: CGImage) -> CGImage? {
    let w = 256
    let h = 144
    let width = self == .parade ? 384 : 256
    let height = self == .vector ? 256 : 144
    let input = CIImage(cgImage: image).transformed(
      by: CGAffineTransform(
        scaleX: CGFloat(w) / CGFloat(image.width), y: CGFloat(h) / CGFloat(image.height)),
      highQualityDownsample: true)
    var pixels = [UInt8](repeating: 0, count: w * h * 4)
    let context =
      StillRenderer().forceCPU ? StillRenderer.cpu : StillRenderer.metal ?? StillRenderer.cpu
    context.render(
      input, toBitmap: &pixels, rowBytes: w * 4,
      bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8,
      colorSpace: CGColorSpace(name: CGColorSpace.itur_709))
    var bins = [UInt16](repeating: 0, count: width * height)
    func bin(_ x: Int, _ y: Double) {
      let row = min(height - 1, max(0, Int((y * Double(height - 1)).rounded())))
      bins[row * width + min(width - 1, max(0, x))] += 1
    }
    for pixel in 0..<(w * h) {
      let i = pixel * 4
      if pixels[i + 3] == 0 { continue }
      let x = pixel % w
      let r = Double(pixels[i]) / 255
      let g = Double(pixels[i + 1]) / 255
      let b = Double(pixels[i + 2]) / 255
      switch self {
      case .waveform: bin(x, 1 - (0.2126 * r + 0.7152 * g + 0.0722 * b))
      case .vector:
        let point = Self.chroma(r, g, b)
        bin(Int((point.x * 255).rounded()), point.y)
      case .parade:
        bin(x / 2, 1 - r)
        bin(128 + x / 2, 1 - g)
        bin(256 + x / 2, 1 - b)
      }
    }
    var display = [UInt8](repeating: 0, count: width * height * 4)
    for i in bins.indices where bins[i] > 0 {
      let intensity = UInt8(min(255, 85 + 51 * log2(Double(bins[i]))))
      let channel = (i % width) / 128
      display[4 * i] = self == .parade ? (channel == 0 ? intensity : intensity / 3) : intensity / 2
      display[4 * i + 1] = self == .parade && channel != 1 ? intensity / 3 : intensity
      display[4 * i + 2] = self == .parade && channel != 2 ? intensity / 3 : intensity
      display[4 * i + 3] = 255
    }
    guard let provider = CGDataProvider(data: Data(display) as CFData) else { return nil }
    return CGImage(
      width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
  }
}

struct SpecialistPictureFrame: Equatable, Sendable {
  let media: MediaSource
  let rate: FrameRate
  let frame: Int
  let seconds: Double
  let settings: PictureSettings
  let look: VideoLook
  let edits: SpecialistPicture
  let original: Bool
  let scope: PictureScope?

  struct Output: Sendable {
    let id: UUID
    let image: CGImage
    let scope: CGImage?
  }

  func render() async -> Output? {
    guard
      let raw = await SpecialistPicture.sourceImage(
        media, frame: frame, rate: rate, edits: original ? nil : edits),
      !Task.isCancelled
    else { return nil }
    let animated = settings.animated(at: seconds)
    let image: CGImage
    if original {
      image = raw
    } else {
      let source = CIImage(cgImage: raw)
      let input = edits.apply(source, at: seconds) { animated.graded($0, look: look) }
      let context =
        StillRenderer().forceCPU ? StillRenderer.cpu : StillRenderer.metal ?? StillRenderer.cpu
      guard
        let made = context.createCGImage(
          input, from: source.extent, format: .RGBA8,
          colorSpace: CGColorSpace(name: CGColorSpace.sRGB), deferred: false)
      else { return nil }
      image = made
    }
    guard !Task.isCancelled else { return nil }
    return Output(id: media.id, image: image, scope: scope?.plot(image))
  }
}

struct PictureScopeView: View {
  let scope: PictureScope
  let image: CGImage?

  var body: some View {
    VStack(spacing: 4) {
      ZStack {
        Color.black
        if let image {
          Image(decorative: image, scale: 1).resizable().interpolation(.none)
        }
        Canvas { context, size in
          let w = size.width
          let h = size.height
          var grid = Path()
          for i in 0...4 {
            let x = w * CGFloat(i) / 4
            let y = h * CGFloat(i) / 4
            grid.move(to: CGPoint(x: 0, y: y))
            grid.addLine(to: CGPoint(x: w, y: y))
            if scope != .parade {
              grid.move(to: CGPoint(x: x, y: 0))
              grid.addLine(to: CGPoint(x: x, y: h))
            }
          }
          if scope == .parade {
            for i in 1...2 {
              grid.move(to: CGPoint(x: w * CGFloat(i) / 3, y: 0))
              grid.addLine(to: CGPoint(x: w * CGFloat(i) / 3, y: h))
            }
          }
          if scope == .vector {
            grid.addEllipse(in: CGRect(x: 0, y: 0, width: w, height: h))
            let targets: [(Double, Double, Double, Color)] = [
              (1, 0, 0, .red), (0, 1, 0, .green), (0, 0, 1, .blue),
              (1, 1, 0, .yellow), (1, 0, 1, .pink), (0, 1, 1, .cyan),
            ]
            for (r, g, b, color) in targets {
              let p = PictureScope.chroma(r * 0.75, g * 0.75, b * 0.75)
              let box = CGRect(x: p.x * w - 3, y: p.y * h - 3, width: 6, height: 6)
              context.stroke(Path(box), with: .color(color), lineWidth: 1)
            }
          }
          context.stroke(grid, with: .color(.white.opacity(0.3)), lineWidth: 0.6)
        }
      }
      .aspectRatio(scope == .vector ? 1 : 2.05, contentMode: .fit)
      .frame(maxWidth: .infinity, maxHeight: 175)
      Text(scope == .vector ? "Rec. 709 • 75% targets" : "Rec. 709 • 0–100 IRE")
        .font(.caption).foregroundStyle(.secondary)
    }
    .accessibilityElement(children: .combine).accessibilityLabel(
      Text(LocalizedStringKey(scope.rawValue)))
  }
}
