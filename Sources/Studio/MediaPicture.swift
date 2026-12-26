import SwiftUI

struct MediaPicture: View {
  let frame: ReelFrame
  var quality: StillQuality = .preview
  var trackingEdge = false
  var transparent = false

  var body: some View {
    if let media = frame.media {
      if media.isOffline {
        Label("Offline · " + media.name, systemImage: "externaldrive.badge.exclamationmark")
          .font(.callout).foregroundStyle(.orange).lineLimit(2).padding()
          .frame(maxWidth: .infinity, maxHeight: .infinity).background(.black)
      } else if frame.hasVideo {
        MediaStill(
          source: media, frame: frame.frame, quality: quality, look: frame.look, rate: frame.rate,
          trackingEdge: trackingEdge, transparent: transparent)
      } else {
        AudioPicture(source: media, frame: frame.frame, rate: frame.rate)
      }
    } else if frame.art >= 0 && frame.hasVideo {
      MotionFrame(
        art: frame.art, frame: min(149, Int(Double(frame.frame) * Studio.fps / frame.rate.fps))
      ).videoLook(frame.look)
    } else {
      Color.black
    }
  }
}

private struct AudioPicture: View {
  let source: MediaSource
  let frame: Int
  let rate: FrameRate
  private let mint = Color(hex: 0x60e5cd)

  var body: some View {
    GeometryReader { geo in
      let w = geo.size.width
      let h = geo.size.height
      let large = h > 155 && w > 145
      let progress = CGFloat(frame) / max(1, CGFloat(source.frameCount(at: rate) - 1))
      ZStack {
        Color(hex: 0x0b191b)
        VStack(spacing: large ? 14 : 2) {
          if large {
            Label(source.name, systemImage: "waveform").font(.callout.weight(.medium))
              .lineLimit(1).truncationMode(.middle).foregroundStyle(.white)
          }
          if let envelope = source.waveform.envelope {
            Canvas { context, size in
              let bars = max(1, Int(size.width / 3))
              let stride = source.duration / Double(bars)
              var path = Path()
              for i in 0..<bars {
                let level = envelope.peak(from: Double(i) * stride, to: Double(i + 1) * stride)
                let half = max(1, (log1p(99 * level) / log(100.0)) * size.height / 2)
                let x = (CGFloat(i) + 0.5) * size.width / CGFloat(bars)
                path.move(to: CGPoint(x: x, y: size.height / 2 - half))
                path.addLine(to: CGPoint(x: x, y: size.height / 2 + half))
              }
              context.stroke(path, with: .color(mint), lineWidth: 1.7)
            }
            .overlay(alignment: .leading) {
              Rectangle().fill(.white).frame(width: 1.5).offset(x: w * 0.8 * progress)
            }
            .frame(width: w * 0.8, height: h * 0.32)
          } else {
            Image(systemName: "waveform").foregroundStyle(mint)
          }
        }.frame(maxWidth: w * 0.88)
      }
    }.task(id: source.id) { source.waveform.start(source) }
  }
}
