import SwiftUI

extension Studio {
  var needsCompositing: Bool { lookup.layeredPictures }
  var pictureCanvas: CGSize { format?.size ?? CGSize(width: 1920, height: 1080) }

  func pictureNeighbor(_ clip: Clip, after: Bool) -> Int? {
    guard let i = lookup.hit(after ? clip.end : clip.position - 1, in: clips, layer: clip.layer),
      clips[i].hasVideo, !clips[i].trackHidden
    else { return nil }
    return i
  }
}

/// Keep image requests on the existing throttled, shared still cache. Changes
/// in the inspector are local proposals until the user chooses Apply.
struct CompositePreview: View {
  let studio: Studio
  let frame: Int
  var editingIndex: Int?
  var proposal: PictureSettings?
  var text: TextOverlay?
  var guides = false
  var bypassLook = false

  private func proposed(_ i: Int) -> Clip {
    var c = studio.clips[i]
    if i == editingIndex, let proposal { c.picture = proposal }
    if i == editingIndex, bypassLook { c.look = .original }
    return c
  }

  private struct Piece: Identifiable {
    let clip: Clip
    let index: Int
    var dissolve: (Clip, Int, Double)?
    var fade: (PictureColor, Double)?
    var id: Int { clip.id }
  }

  private var layers: [Piece] {
    var result: [Piece] = []
    for track in studio.editing.tracks where !track.hidden {
      guard let i = studio.lookup.hit(frame, in: studio.clips, layer: track.layer) else { continue }
      let c = proposed(i)
      guard c.hasVideo else { continue }
      let before = studio.pictureNeighbor(c, after: false)
      let after = studio.pictureNeighbor(c, after: true)
      let incoming = before.flatMap { PictureTransition(proposed($0), c) }
      let outgoing = PictureTransition(c, after.map(proposed))
      if let incoming, let before, incoming.style == .dissolve, incoming.frames.contains(frame) {
        result.append(
          Piece(clip: proposed(before), index: before, dissolve: (c, i, incoming.progress(frame))))
      } else if let after, let outgoing, outgoing.style == .dissolve,
        outgoing.frames.contains(frame)
      {
        result.append(
          Piece(clip: c, index: i, dissolve: (proposed(after), after, outgoing.progress(frame))))
      } else {
        let layer = PictureLayer(
          lane: c.layer, start: c.position, end: c.end, settings: c.picture, look: c.look,
          incoming: incoming, outgoing: outgoing, still: nil, transform: .identity)
        result.append(Piece(clip: c, index: i, fade: layer.colorMix(at: frame)))
      }
    }
    return result
  }

  private var visibleText: [TextOverlay] {
    var result = studio.lookup.text.visible(at: frame).filter { $0.id != text?.id }
    if let text, text.isValid { result.append(text) }
    return result
  }

  var body: some View {
    GeometryReader { geo in
      let canvas = geo.size
      ZStack {
        Color.black
        ForEach(layers) { piece in
          if let (next, index, amount) = piece.dissolve {
            // Interpolate both premultiplied images as one layer. A simple
            // fade-in over an opaque outgoing shot hides alpha in the logo.
            ZStack {
              picture(piece.clip, index: piece.index, canvas: canvas).opacity(1 - amount)
              picture(next, index: index, canvas: canvas).opacity(amount).blendMode(.plusLighter)
            }
            .frame(width: canvas.width, height: canvas.height).clipped()
            .compositingGroup()
          } else {
            picture(piece.clip, index: piece.index, canvas: canvas)
            if let (color, alpha) = piece.fade { Color(hex: color.hex).opacity(alpha) }
          }
        }
        ForEach(visibleText) { item in
          CaptionPreview(item: item, size: canvas)
        }
        if guides {
          Rectangle().strokeBorder(
            .white.opacity(0.75), style: StrokeStyle(lineWidth: 1, dash: [5, 4])
          )
          .padding(.horizontal, canvas.width * (text?.margin ?? 0.06))
          .padding(.vertical, canvas.height * (text?.margin ?? 0.06))
          Rectangle().frame(width: 1).foregroundStyle(.white.opacity(0.35))
          Rectangle().frame(height: 1).foregroundStyle(.white.opacity(0.35))
        }
      }.frame(width: canvas.width, height: canvas.height).clipped()
    }.environment(\.layoutDirection, .leftToRight).aspectRatio(
      studio.pictureCanvas, contentMode: .fit
    )
    .accessibilityElement(children: .combine)
  }

  private func picture(_ c: Clip, index: Int, canvas: CGSize) -> some View {
    let time = c.sourceStart + Double(frame - c.position) / c.rate.fps
    let animated = c.picture.animated(at: time)
    let size = c.media?.format?.size ?? CGSize(width: 1024, height: 576)
    let p = animated.settings.stabilized(at: time, input: size, canvas: canvas)
    let crop = p.crop(size)
    let scale = p.magnification(size, in: canvas)
    let sample = ReelFrame(edge: c, index: index, time: frame)
    return CreatorPreview(
      frame: sample, correction: p.correction, strength: animated.strength,
      specialist: p.specialist,
      seconds: SpecialistPicture.regionTime(
        frame: frame, start: c.position, end: c.end, source: c.sourceStart, rate: c.rate)
    )
    .frame(width: size.width * scale, height: size.height * scale)
    .offset(x: (size.width / 2 - crop.midX) * scale, y: (size.height / 2 - crop.midY) * scale)
    .frame(width: crop.width * scale, height: crop.height * scale).clipped()
    .scaleEffect(x: p.flipX ? -1 : 1, y: p.flipY ? -1 : 1)
    .rotationEffect(.degrees(p.rotation))
    .offset(x: p.x * canvas.width, y: p.y * canvas.height)
    .opacity(p.opacity)
  }
}

private struct CaptionPreview: View {
  let item: TextOverlay
  let size: CGSize
  @State private var stamp: TextStamp?
  private struct Key: Equatable {
    let item: TextOverlay
    let size: CGSize
  }

  var body: some View {
    let key = Key(item: item, size: size)
    Color.clear.overlay {
      if let stamp {
        Image(decorative: stamp.image, scale: 2).resizable()
          .frame(width: stamp.rect.width / 2, height: stamp.rect.height / 2)
          .position(x: stamp.rect.midX / 2, y: stamp.rect.midY / 2)
      }
    }
    .task(id: key) {
      let result = await Task.detached(priority: .userInitiated) {
        TextStamp(key.item, canvas: CGSize(width: key.size.width * 2, height: key.size.height * 2))
      }.value
      if !Task.isCancelled { stamp = result }
    }
    .accessibilityLabel(item.text)
  }
}
