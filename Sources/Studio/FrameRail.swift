import SwiftUI

/// Shared coordinates for drawing and hit testing. V2 is above V1.
struct RailLayout: Equatable {
  let design: TimelineDesign
  let width: CGFloat
  let height: CGFloat
  var layerOverride: Bool? = nil
  var soundOverride: Bool? = nil
  var independent = false
  var audioExpanded = true
  var audioFocus: Int?
  var layered: Bool { layerOverride ?? design.startsLayered }
  var sound: Bool { soundOverride ?? design.startsWithSound }
  var phone: Bool { width < 650 }
  var ruler: CGFloat { design.isPaired ? (height < 115 ? 22 : 27) : (design == .theatre ? 21 : 32) }
  var splitAudio: Bool {
    design == .tandem ? audioExpanded : (independent && layered && restingLane >= 24)
  }
  var restingLane: CGFloat {
    if design == .tandem, sound {
      return min(audioExpanded ? 65 : 40, (height - ruler) * (audioExpanded ? 0.40 : 0.31))
    }
    if design.isPaired {
      return sound ? min(height * 0.27, design == .balance ? 57 : (layered ? 31 : 40)) : 0
    }
    return switch design {
    case .glide: 52
    case .tide: max(60, (height - ruler) * 0.62)
    case .slate: 36
    case .stagger: 12
    case .shuttle: 42
    case .navigator: 32
    default: 0
    }
  }
  // Only the hovered waveform grows. Its sibling stays at rest height so
  // the pointer stays over the same layer when the rows move.
  var lane: CGFloat {
    guard design == .tandem, sound, audioFocus != nil else { return restingLane }
    let available = height - ruler
    let cap = available - (layered ? 42 : 22)
    return max(restingLane, min(cap, available * (audioExpanded ? 0.62 : 0.53)))
  }
  var audioGap: CGFloat { design == .tandem ? min(6, restingLane * 0.12) : 6 }
  var videoEnd: CGFloat { height - lane }
  var audioStart: CGFloat { videoEnd + audioGap }
  var drawsAudio: Bool { sound || [.glide, .navigator, .tide].contains(design) }
  func audioRect(_ layer: Int) -> CGRect {
    let full = max(0, height - audioStart)
    guard splitAudio else { return CGRect(x: 0, y: audioStart, width: width, height: full) }
    let gap = design == .tandem ? CGFloat(3) : 1
    let rest = max(0, (restingLane - audioGap - gap) / 2)
    let rowH = rest + (audioFocus == layer ? lane - restingLane : 0)
    return CGRect(x: 0, y: layer == 1 ? audioStart : height - rowH, width: width, height: rowH)
  }
  func audioRow(at y: CGFloat) -> Int? {
    guard drawsAudio, y >= audioStart, y < height else { return nil }
    return splitAudio && y < audioRect(0).minY - 1.5 ? 1 : 0
  }
  func row(at y: CGFloat) -> TrackRow? {
    if let audio = audioRow(at: y) {
      return TrackRow(kind: .audio, layer: splitAudio ? audio : nil)
    }
    guard y >= ruler, y < videoEnd else { return nil }
    let video = layer(at: y)
    if layered, let video, !(top(1 - video)..<(top(1 - video) + imageH)).contains(y) { return nil }
    return TrackRow(kind: .video, layer: independent ? video : nil)
  }
  func rect(_ kind: TrackKind, _ layer: Int) -> CGRect {
    if kind == .audio { return audioRect(layer) }
    return CGRect(x: 0, y: top(1 - layer), width: width, height: imageH)
  }
  var imageH: CGFloat {
    let h = height - ruler - lane
    return max(12, layered ? (h - 8) / 2 : h)
  }
  func top(_ i: Int) -> CGFloat {
    ruler + (layered && i % 2 == 1 ? imageH + 8 : 0)
  }
  func top(_ s: ShotSpan) -> CGFloat {
    top(independent ? 1 - s.clip.layer : s.index)
  }
  func layer(at y: CGFloat) -> Int? {
    guard layered, y >= ruler, y < top(1) + imageH else { return nil }
    return y < top(1) - 4 ? 1 : 0
  }
  var minimum: CGFloat {
    if design.isPaired {
      return min(phone ? 71 : 115, max(phone ? 43 : 54, imageH * (layered ? 1.5 : 1.12)))
    }
    return min(
      phone ? 67 : 107,
      max(
        phone ? 43 : 60, imageH * [0.94, 1.03, 0.91, 1.25, 0.99, 1.22, 1.32, 1.23, 1.04][design.id])
    )
  }
  func handle(_ s: ShotSpan) -> CGPoint {
    .init(x: s.gripX(width), y: top(s) + min(12, imageH / 2))
  }
  func showsHandle(_ s: ShotSpan) -> Bool {
    min(width, s.right) - max(0, s.left) >= 30
  }
  func isHandle(_ p: CGPoint, spans: [ShotSpan]) -> Bool {
    guard row(at: p.y)?.kind == .video else { return false }
    return spans.contains { s in
      let h = handle(s)
      return showsHandle(s) && p.x >= s.left && p.x < s.right && abs(p.x - h.x) <= 21
        && abs(p.y - h.y) <= min(12, imageH * 0.28)
        && (!independent || !layered || layer(at: p.y) == s.clip.layer)
    }
  }
}

struct Thumb: Identifiable {
  let frame: Int
  let rect: CGRect
  var id: Int { frame }
}

extension ShotSpan {
  // Use source times, not sample ranks. A marked frame can be anywhere in a
  // clip, and a highly zoomed viewport may show only a few of its frames.
  func thumbnails(
    _ map: TimelineMap, minimum: CGFloat, playhead: Int, keys: Set<Int>, height: CGFloat
  ) -> [Thumb] {
    let points = keys.map { $0 - source }.sorted()
    let sample = TimeLens.samples(
      frames: clip.frames, width: width, minimum: minimum, current: playhead - start, keys: points)
    guard !sample.isEmpty else { return [] }
    var out: [Thumb] = []
    let usable = max(1, width - 3)
    func position(_ frame: Int) -> CGFloat {
      map.x(Double(start + frame) + 0.5) - left - 1.5
    }
    // Subdivide especially wide gaps inside an active lens. Use the same
    // temporal coordinates as the ticks, hairline and priority diamonds.
    var displayed: [Int] = []
    for v in sample {
      if let previous = displayed.last, map.lens.strength > 0 {
        let gap = position(v) - position(previous)
        let count = min(v - previous, max(1, Int(gap / minimum)))
        for j in 1..<count {
          displayed.append(previous + (v - previous) * j / count)
        }
      }
      displayed.append(v)
    }
    // A priority key one frame from a cut can push the endpoint entirely
    // into the inter-clip gutter. Give the endpoints first claim on space.
    let reserve = points.isEmpty ? 0 : min(minimum * 0.5, usable / CGFloat(displayed.count + 1))
    var a: CGFloat = 0
    for (i, v) in displayed.enumerated() {
      let b: CGFloat
      if i + 1 == displayed.count {
        b = usable
      } else {
        let next = displayed[i + 1]
        b = min(usable - reserve, max(reserve, a, (position(v) + position(next)) / 2))
      }
      defer { a = b }
      guard b > a, a + left + 1.5 < map.width, b + left + 1.5 > 0 else { continue }
      out.append(Thumb(frame: source + v, rect: CGRect(x: a, y: 0, width: b - a, height: height)))
    }
    return out
  }
}

struct Miniature: View, Equatable {
  let art: Int
  let frame: Int
  @MainActor static let cache: NSCache<NSNumber, ImageBox> = {
    let cache = NSCache<NSNumber, ImageBox>()
    cache.countLimit = 256
    return cache
  }()
  final class ImageBox: NSObject {
    let image: CGImage
    init(_ image: CGImage) { self.image = image }
  }
  @MainActor private func bitmap() -> CGImage? {
    let key = NSNumber(value: art * 1000 + frame)
    if let cached = Self.cache.object(forKey: key) { return cached.image }
    let renderer = ImageRenderer(
      content: MotionFrame(art: art, frame: frame).frame(width: 192, height: 108))
    renderer.scale = 1.5
    guard let image = renderer.cgImage else { return nil }
    Self.cache.setObject(ImageBox(image), forKey: key)
    return image
  }
  var body: some View {
    GeometryReader { geo in
      if let cg = bitmap() {
        Image(decorative: cg, scale: 1).resizable().scaledToFill()
          .frame(width: geo.size.width, height: geo.size.height).clipped()
      }
    }
  }
}

private struct FilmClip: View, Equatable {
  let d: TimelineDesign
  let span: ShotSpan
  let layout: RailLayout
  let map: TimelineMap
  let keys: Set<Int>
  let frame: Int
  let active: Bool
  var body: some View {
    let w = max(1, span.width - 3)
    let h = layout.imageH
    let holes: CGFloat = d == .loupe ? 15 : 0
    let thumbs = span.thumbnails(
      map, minimum: layout.minimum, playhead: frame, keys: keys, height: h - 2 * holes)
    let visible = min(layout.width, span.right) - max(0, span.left)
    let origin = max(0, -span.left)
    ZStack(alignment: .topLeading) {
      ForEach(thumbs) { t in
        Miniature(art: span.clip.art, frame: t.frame).equatable()
          .frame(width: t.rect.width, height: t.rect.height)
          .overlay(alignment: .leading) { Rectangle().fill(.black.opacity(0.3)).frame(width: 0.7) }
          .offset(x: t.rect.minX, y: holes)
      }
      if d == .loupe {
        Canvas { c, size in
          let l = max(0, origin - 12)
          for i in stride(
            from: floor(l / 14) * 14 + 5, to: min(size.width - 6, origin + layout.width), by: 14)
          {
            for y in [CGFloat(4), size.height - 11] {
              c.fill(
                Path(roundedRect: CGRect(x: i, y: y, width: 7, height: 7), cornerRadius: 1.4),
                with: .color(d.surface))
            }
          }
        }
      }
      if visible > 82 && d != .slate && d != .theatre && d != .loupe && h > 53 {
        Text(span.clip.title).font(.system(size: 11, weight: .semibold)).lineLimit(1)
          .foregroundStyle(.white).padding(.horizontal, 6).frame(height: 19).background(
            .black.opacity(0.62), in: .rect(cornerRadius: 4)
          )
          .offset(x: origin + 7, y: h - 26)
      }
      ForEach(keys.sorted(), id: \.self) { key in
        let local = key - span.source
        if local >= 0 && local < span.clip.frames {
          Image(systemName: "diamond.fill").font(.system(size: 10)).foregroundStyle(.yellow)
            .shadow(radius: 2).offset(
              x: map.x(Double(span.start + local) + 0.5) - span.left - 5, y: 3)
        }
      }
      if layout.showsHandle(span) {
        HStack(spacing: 2) {
          ForEach(0..<4, id: \.self) { _ in
            Capsule().fill(.white.opacity(0.92)).frame(width: 1.5, height: 7)
          }
        }.frame(width: 26, height: 14).background(.black.opacity(0.69), in: .capsule)
          .overlay(Capsule().stroke(.white.opacity(0.28), lineWidth: 0.6))
          .offset(x: span.gripX(layout.width) - span.left - 13, y: min(5, h / 2 - 7))
      }
    }.frame(width: w, height: h, alignment: .topLeading).background(
      d == .loupe ? Color(hex: 0x232321) : .black
    )
    .clipShape(.rect(cornerRadius: d.radius))
    .overlay(
      RoundedRectangle(cornerRadius: d.radius).strokeBorder(
        active ? d.head : .clear, lineWidth: 2.3)
    )
    .opacity(active || d.light ? 1 : 0.88)
    .offset(x: span.left + 1.5, y: layout.top(span))
  }
}

private struct Ticks: View {
  let map: TimelineMap
  let d: TimelineDesign
  let head: CGFloat
  var body: some View {
    Canvas { ctx, size in
      let first = map.frame(at: 0)
      let last = map.frame(at: size.width)
      let density = size.width / CGFloat(max(1, last - first + 1))
      let step =
        density < 0.1 ? max(30, Int(0.1 / density) * 30) : density < 1 ? 15 : density < 4 ? 5 : 1
      var previous: CGFloat = -100
      var oldTick: CGFloat = -10
      for f in stride(from: first / step * step, through: last + 1, by: step) {
        let x = map.x(Double(f))
        let block = density > 14 ? 5 : 30
        let major = f % block == 0
        let labelX = x < 18 ? x + 15 : x
        if x >= 0 && major && x >= previous + 56 && x <= size.width - 16 && abs(labelX - head) > 22
        {
          let value =
            f % 30 == 0
            ? String(format: "%02d:%02d", f / 1800, f / 30 % 60) : String(format: "+%02df", f % 30)
          let label = Text(value).font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundColor(d.ink.opacity(0.78))
          ctx.draw(label, at: .init(x: x, y: 6), anchor: x < 18 ? .leading : .center)
          previous = x
        }
        if x - oldTick > 4 || major {
          let h: CGFloat = major ? 9 : 4
          ctx.fill(
            Path(CGRect(x: x, y: size.height - h - 3, width: 1, height: h)),
            with: .color(d.ink.opacity(major ? 0.52 : 0.28)))
          oldTick = x
        }
      }
    }.accessibilityHidden(true)
  }
}

extension ShotSpan {
  // Keep the same envelope through splits and trims of the six 5 s sources.
  private static let envelopes = Studio.reel.indices.map { Studio.wave(600, seed: 11 + $0) }
  var audioBins: ArraySlice<Double> {
    Self.envelopes[clip.art][source * 4..<(source + clip.frames) * 4]
  }
}

/// One sample at each screen column. Project source bin centers forward through
/// the lens, avoiding an inverse search for every bar. The first and last
/// visible bins have one neighbor for interpolation during a close zoom.
struct AudioDrawing {
  let pitch: CGFloat
  private(set) var levels: [Double]

  init(map: TimelineMap, shots: [ShotSpan], mixed: Bool) {
    let count = Int(min(8192, max(1, map.width / 2)))
    pitch = max(1, map.width) / CGFloat(count)
    levels = Array(repeating: 0, count: count)
    for shot in shots where shot.clip.gain > 0 {
      let columns = self.columns(for: shot)
      guard !columns.isEmpty else { continue }
      let bins = shot.audioBins
      let visible = Self.visibleBins(shot, map: map)
      var column = columns.lowerBound
      var previousX = shot.left
      var previousLevel = bins[bins.startIndex + visible.lowerBound]
      for bin in visible {
        let x = map.x(Double(shot.start) + (Double(bin) + 0.5) / 4)
        let level = bins[bins.startIndex + bin]
        while column < columns.upperBound && center(column) < x {
          let t = (center(column) - previousX) / max(0.0001, x - previousX)
          let value = previousLevel + (level - previousLevel) * t
          add(value * shot.clip.gain, at: column, mixed: mixed)
          column += 1
        }
        if column == columns.upperBound { break }
        previousX = x
        previousLevel = level
      }
      while column < columns.upperBound {
        add(previousLevel * shot.clip.gain, at: column, mixed: mixed)
        column += 1
      }
    }
  }

  static func visibleBins(_ shot: ShotSpan, map: TimelineMap) -> Range<Int> {
    // The lens leaves the viewport endpoints fixed.
    let first = Double(map.frames) * map.viewport.offset
    let last = first + Double(map.frames) / map.viewport.zoom
    let count = shot.clip.frames * 4
    let lo = max(0, min(count - 1, Int(floor((first - Double(shot.start)) * 4)) - 1))
    let hi = min(count, max(lo + 1, Int(ceil((last - Double(shot.start)) * 4)) + 1))
    return lo..<hi
  }

  func center(_ column: Int) -> CGFloat { (CGFloat(column) + 0.5) * pitch }

  func columns(for shot: ShotSpan) -> Range<Int> {
    func edge(_ x: CGFloat) -> Int {
      min(levels.count, max(0, Int(ceil(x / pitch - 0.5))))
    }
    return edge(shot.left)..<edge(shot.right)
  }

  private mutating func add(_ value: Double, at column: Int, mixed: Bool) {
    // These are unsigned display envelopes. Combine their energy once per
    // column, so an overlapping pair never draws competing sets of bars.
    let level = mixed && levels[column] > 0 ? hypot(levels[column], value) : value
    levels[column] = min(1, level)
  }
}

private struct SoundLane: View, Equatable {
  let map: TimelineMap
  let d: TimelineDesign
  let shots: [ShotSpan]
  var mixed = false

  /// The normalized paths survive height-only changes during hover expansion.
  private func paths() -> [(shot: ShotSpan, bars: Path)] {
    let drawing = AudioDrawing(map: map, shots: shots, mixed: mixed)
    let visible: [ShotSpan]
    if mixed {
      let clips = shots.map(\.clip)
      visible = map.spans(clips, program: clips.programSpans)
    } else {
      visible = shots
    }
    return visible.map { shot in
      var bars = Path()
      for i in drawing.columns(for: shot) {
        let x = drawing.center(i)
        guard x >= shot.left + 1.5, x <= shot.right - 1.5 else { continue }
        let amplitude = max(0.012, drawing.levels[i]) * 0.44
        bars.move(to: CGPoint(x: x, y: 0.5 - amplitude))
        bars.addLine(to: CGPoint(x: x, y: 0.5 + amplitude))
      }
      return (shot, bars)
    }
  }

  var body: some View {
    let segments = paths()
    return Canvas { ctx, size in
      if d == .tandem {
        let track = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 5)
        ctx.fill(track, with: .color(d.ink.opacity(0.038)))
      }
      let scale = CGAffineTransform(scaleX: 1, y: size.height)
      for (s, bars) in segments {
        let l = max(0, s.left)
        let r = min(size.width, s.right)
        guard r > l else { continue }
        let gutter = min(1, (r - l) / 4)
        let lane = CGRect(x: l + gutter, y: 0, width: r - l - 2 * gutter, height: size.height)
        let color = d == .tide && s.index % 2 == 1 ? Color(hex: 0x8ca8ff) : d.focus
        let box = Path(roundedRect: lane, cornerRadius: min(5, size.height * 0.22))
        ctx.fill(box, with: .color(color.opacity(d == .tandem ? 0.13 : 0.105)))
        if d == .tandem {
          ctx.stroke(box, with: .color(color.opacity(0.22)), lineWidth: 0.75)
        }
        ctx.stroke(
          bars.applying(scale), with: .color(color.opacity(0.94)),
          style: StrokeStyle(lineWidth: 1.35, lineCap: .round))
      }
    }.accessibilityHidden(true)
  }
}

/// Render the full duration on the actual destination row while dragging.
/// The original stays dimmed until the placement is committed.
private struct PlacementPreview: View {
  let drag: ClipDrag
  let drop: LayerDrop
  let clip: Clip
  let layout: RailLayout
  let map: TimelineMap
  var body: some View {
    let color = drop.allowed ? layout.design.focus : Color(hex: 0xff685f)
    let left = map.x(Double(drop.position))
    let right = map.x(Double(drop.position + clip.frames))
    let y = layout.top(1 - drop.layer)
    let w = max(3, right - left)
    let h = layout.imageH
    let shape = RoundedRectangle(cornerRadius: layout.design.radius)
    let text = drop.allowed ? stamp(Double(drop.position) / Studio.fps) : "Occupied"
    let position = max(62, min(layout.width - 62, drag.point.x))
    ZStack(alignment: .topLeading) {
      Miniature(
        art: clip.art, frame: Int((clip.sourceStart * Studio.fps).rounded()) + drag.grabOffset
      )
      .frame(width: w, height: h).clipShape(shape)
      .overlay(shape.fill(color.opacity(drop.allowed ? 0.16 : 0.45)))
      .overlay(shape.strokeBorder(color, lineWidth: 2.5))
      .opacity(drop.allowed ? 0.95 : 0.62).offset(x: left, y: y)
      Rectangle().fill(color).frame(width: 1.5, height: layout.height - 4).offset(x: left, y: 2)
      HStack(spacing: 5) {
        Image(systemName: drop.allowed ? "arrow.left.and.right" : "nosign")
        Text("V\(drop.layer + 1)  \(text)")
      }
      .font(.system(size: 11, weight: .semibold, design: .monospaced))
      .foregroundStyle(color).padding(.horizontal, 9).frame(height: 21)
      .background(.black.opacity(0.92), in: .capsule)
      .overlay(Capsule().strokeBorder(color, lineWidth: 1))
      .position(x: position, y: y - 12)
    }.allowsHitTesting(false)
  }
}

/// One disclosure per media group, with labels centered on its actual rows.
struct TrackHeaders: View {
  let layout: RailLayout
  let width: CGFloat
  let video: () -> Void
  let audio: () -> Void

  var body: some View {
    ZStack(alignment: .topLeading) {
      disclosure(.video, expanded: layout.layered, action: video)
      disclosure(.audio, expanded: layout.splitAudio, action: audio)
    }.frame(width: width, height: layout.height, alignment: .topLeading)
  }

  func disclosure(_ kind: TrackKind, expanded: Bool, action: @escaping () -> Void) -> some View {
    let sound = kind == .audio
    let start = sound ? layout.audioStart : layout.ruler
    let end = sound ? layout.height : layout.videoEnd
    let h = max(1, end - start)
    let w = width - 5
    let name = sound ? "audio" : "video"
    let title = (expanded ? "Collapse " : "Expand ") + name + " layers"
    let label = sound ? "A" : "V"
    let color = sound ? layout.design.focus : layout.design.ink
    return Button(action: action) {
      ZStack(alignment: .leading) {
        RoundedRectangle(cornerRadius: 6).fill(color.opacity(sound ? 0.095 : 0.065))
        Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold))
          .rotationEffect(.degrees(expanded ? 90 : 0)).padding(.leading, w > 32 ? 6 : 3)
        ForEach(0..<(expanded ? 2 : 1), id: \.self) { layer in
          Text(expanded ? label + String(layer + 1) : label)
            .font(.system(size: w > 32 ? 11 : 10, weight: .semibold, design: .monospaced))
            .position(x: w * 0.65, y: layout.rect(kind, layer).midY - start)
        }
      }
      .foregroundStyle(color.opacity(0.92)).frame(width: w, height: h)
      .contentShape(.rect)
    }.buttonStyle(.plain).offset(y: start)
      .help(title).accessibilityLabel(title)
      .accessibilityValue(expanded ? "Two rows" : "One row")
      .keyboardShortcut(sound ? nil : KeyboardShortcut("l", modifiers: []))
  }
}

private struct RangeHighlight: View {
  @ObservedObject var selection: RangeSelection
  let layout: RailLayout
  let map: TimelineMap
  let spans: [ShotSpan]
  let audio: [ShotSpan]

  var body: some View {
    Canvas { context, _ in
      guard let range = selection.value else { return }
      let row = layout.rect(range.kind, range.layer)
      let color = Color(hex: 0xffd765)
      for span in (range.kind == .audio ? audio : spans) where span.id == range.id {
        let first = max(span.start, range.frames.lowerBound)
        let end = min(span.start + span.clip.frames, range.frames.upperBound)
        guard first < end else { continue }
        let a = map.x(Double(first))
        let b = map.x(Double(end))
        let box = CGRect(x: a, y: row.minY, width: max(2, b - a), height: row.height)
        let contour = Path(roundedRect: box, cornerRadius: min(4, box.width / 2))
        context.fill(contour, with: .color(color.opacity(0.25)))
        context.stroke(contour, with: .color(color), lineWidth: 2)
        for x in [a, b] {
          let handle = CGRect(x: x - 2, y: row.minY, width: 4, height: row.height)
          context.fill(Path(roundedRect: handle, cornerRadius: 2), with: .color(color))
          if row.height > 16 && b - a > 14 {
            let notch = CGRect(x: x - 0.75, y: row.midY - 4, width: 1.5, height: 8)
            context.fill(
              Path(roundedRect: notch, cornerRadius: 0.75), with: .color(.black.opacity(0.58)))
          }
        }
      }
    }.allowsHitTesting(false).accessibilityHidden(true)
  }
}

struct FrameRail: View {
  @ObservedObject var studio: Studio
  @ObservedObject var skim: Skimmer
  let d: TimelineDesign
  let layout: RailLayout
  let map: TimelineMap
  let preview: ReelFrame?
  var body: some View {
    let all = map.spans(studio.clips)
    let spans =
      studio.independent && !layout.layered
      ? map.spans(studio.clips, program: studio.program) : all
    let w = layout.width
    let h = layout.height
    let head = map.x(Double(studio.playheadFrame) + 0.5)
    ZStack(alignment: .topLeading) {
      Ticks(map: map, d: d, head: head).frame(width: w, height: layout.ruler)
      if layout.layered {
        if d.isPaired || studio.independent {
          ForEach(0..<2, id: \.self) { lane in
            let highlighted = skim.drag?.drop?.layer == 1 - lane
            RoundedRectangle(cornerRadius: 6).fill(
              highlighted ? d.focus.opacity(0.15) : d.ink.opacity(0.05)
            )
            .frame(width: w, height: layout.imageH).offset(y: layout.top(lane))
          }
        }
        if !studio.independent { bridges(spans) }
      }
      ForEach(spans, id: \.renderID) { s in
        FilmClip(
          d: d, span: s, layout: layout, map: map, keys: skim.keys[s.clip.art] ?? [],
          frame: s.width < layout.minimum * 2 ? studio.playheadFrame : s.start,
          active: s.index == studio.selected && !skim.hasRange
        ).equatable()
          .opacity(s.id == skim.drag?.id ? 0.28 : 1)
        if d == .slate && min(w, s.right) - max(0, s.left) > 78 {
          HStack(spacing: 6) {
            Text(String(format: "%02d", s.index + 1)).foregroundStyle(d.focus)
            Text(s.clip.title).lineLimit(1)
          }.font(.system(size: 12, weight: .semibold))
            .frame(width: max(1, min(w, s.right) - max(0, s.left) - 10), alignment: .leading)
            .offset(x: max(0, s.left) + 5, y: h - 28)
        }
      }
      if layout.drawsAudio {
        if layout.splitAudio {
          ForEach(0..<2, id: \.self) { layer in
            let row = layout.audioRect(layer)
            SoundLane(map: map, d: d, shots: all.filter { $0.clip.layer == layer }).equatable()
              .frame(width: w, height: row.height).offset(y: row.minY)
          }
        } else {
          let row = layout.audioRect(0)
          SoundLane(map: map, d: d, shots: all, mixed: studio.independent).equatable()
            .frame(width: w, height: row.height).offset(y: row.minY)
        }
      }
      if skim.hasRange {
        RangeHighlight(
          selection: skim.selection, layout: layout, map: map, spans: spans, audio: all
        )
        .frame(width: w, height: h)
      }
      if d == .shuttle { vernier(w, h) }
      if head >= 0 && head <= w {
        Rectangle().fill(d.head).frame(width: 2, height: h).offset(x: head - 1)
        Image(systemName: "bookmark.fill").font(.system(size: 16)).foregroundStyle(d.head).offset(
          x: head - 6, y: -1)
      }
      if preview != nil, let x = skim.pointer {
        Rectangle().fill(d.focus).frame(width: 1, height: h)
          .shadow(color: .black.opacity(0.7), radius: 1).offset(x: x - 0.5)
        Circle().fill(d.focus).frame(width: 6, height: 6).offset(x: x - 3, y: h - 6)
      }
      if let drag = skim.drag, let drop = drag.drop, studio.clips.indices.contains(drag.origin) {
        PlacementPreview(
          drag: drag, drop: drop, clip: studio.clips[drag.origin], layout: layout, map: map
        )
        .frame(width: w, height: h, alignment: .topLeading)
      } else if !studio.independent, let drag = skim.drag,
        let target = spans.first(where: { $0.index == drag.target })
      {
        let x = drag.target > drag.origin ? target.right : target.left
        Rectangle().fill(d.focus).frame(width: 4, height: h - layout.ruler).offset(
          x: x - 2, y: layout.ruler)
      }
    }.frame(width: w, height: h, alignment: .topLeading).clipped().contentShape(.rect)
      .overlay {
        TimelineInput(
          moveTool: skim.moveTool, isHandle: { layout.isHandle($0, spans: spans) },
          canSelect: { point in
            guard studio.independent, let row = layout.row(at: point.y) else { return false }
            return studio.clips.shot(at: map.frame(at: point.x), layer: row.layer) != nil
          },
          canMove: { point in
            guard let row = layout.row(at: point.y), row.kind == .video else { return false }
            return studio.clips.shot(at: map.frame(at: point.x), layer: row.layer) != nil
          }
        ) {
          event in
          skim.handle(
            event, studio: studio, design: d, size: .init(width: w, height: h), layout: layout)
        }
        .accessibilityElement().accessibilityLabel(selectionTitle)
        .accessibilityValue(stamp(studio.frameTime))
        .accessibilityAdjustableAction {
          studio.playing = false
          skim.stop()
          studio.stepFrame($0 == .increment ? 1 : -1)
        }
        .accessibilityActions {
          if let clip = studio.selectedClip {
            Button(studio.independent ? "Nudge one frame earlier" : "Move earlier") {
              studio.move(-1)
            }
            Button(studio.independent ? "Nudge one frame later" : "Move later") { studio.move(1) }
            if studio.independent {
              Button("Move to V\(2 - clip.layer)") {
                if !studio.place(id: clip.id, layer: 1 - clip.layer, at: clip.position) {
                  studio.announce("The other layer is occupied")
                }
              }
            }
          }
        }
      }
      .overlay(alignment: .topLeading) {
        if d != .tandem && layout.layered && studio.independent {
          ForEach(0..<2, id: \.self) { layer in
            Text("V\(layer + 1)").font(.system(size: 10, weight: .semibold, design: .monospaced))
              .foregroundStyle(
                (skim.drag?.drop?.layer ?? (studio.hasSelection ? studio.clip.layer : -1)) == layer
                  ? d.focus : d.ink.opacity(0.62)
              )
              .frame(width: 20, height: layout.imageH)
              .offset(x: layout.phone ? -20 : -22, y: layout.top(1 - layer))
              .accessibilityHidden(true)
          }
        }
        if !studio.independent, let drag = skim.drag,
          let clip = studio.clips.first(where: { $0.id == drag.id })
        {
          Miniature(art: clip.art, frame: Int((clip.sourceStart * 30).rounded()) + clip.frames / 2)
            .frame(width: 134, height: 76).clipShape(.rect(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(d.focus, lineWidth: 2))
            .overlay(alignment: .bottom) {
              Text(clip.title).foregroundStyle(.white).font(.caption.bold()).padding(5).background(
                .black.opacity(0.6), in: .capsule
              ).padding(4)
            }
            .rotationEffect(.degrees(-4)).shadow(color: .black.opacity(0.4), radius: 12, y: 5)
            .position(x: max(68, min(w - 68, drag.point.x)), y: drag.point.y - 44).allowsHitTesting(
              false)
        }
      }
  }
  private var selectionTitle: String {
    guard studio.hasSelection else { return "Video timeline, gap" }
    return "Video timeline, \(studio.clip.title), V\(studio.clip.layer + 1)"
  }
  private func bridges(_ spans: [ShotSpan]) -> some View {
    Canvas { ctx, size in
      for s in spans {
        let x = s.right
        var p = Path()
        let y = layout.top(s.index) + layout.imageH / 2
        let end = layout.top(s.index + 1) + layout.imageH / 2
        p.move(to: .init(x: x - 1, y: y))
        p.addLine(to: .init(x: x, y: end))
        ctx.stroke(
          p, with: .color(d.focus.opacity(0.7)), style: StrokeStyle(lineWidth: 1.4, dash: [3, 3]))
      }
    }
  }
  private func vernier(_ w: CGFloat, _ h: CGFloat) -> some View {
    Canvas { ctx, size in
      let start = map.frame(at: 0)
      let end = map.frame(at: w)
      var previous: CGFloat = -3
      for f in stride(
        from: start, through: max(start, end), by: max(1, (end - start) / Int(max(1, w))))
      {
        let x = map.x(Double(f))
        if x - previous < 2.4 { continue }
        let length: CGFloat = f % 15 == 0 ? 30 : f % 5 == 0 ? 18 : 8
        ctx.fill(
          Path(CGRect(x: x, y: h - length, width: 1, height: length)),
          with: .color(d.focus.opacity(0.65)))
        previous = x
      }
    }
  }
}
