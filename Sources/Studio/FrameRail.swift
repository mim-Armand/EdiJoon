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
  var pictureRows = [0, 1]
  var soundRows = [0, 1]
  var lockedRows = Set<Int>()
  var layered: Bool { layerOverride ?? true }
  var sound: Bool { soundOverride ?? true }
  var phone: Bool { width < 650 }
  var ruler: CGFloat { height < 115 ? 22 : 27 }
  var splitAudio: Bool { audioExpanded }
  var restingLane: CGFloat {
    guard sound else { return 0 }
    if audioExpanded, soundRows.count > 2 {
      return min(CGFloat(soundRows.count) * 34, (height - ruler) * 0.51)
    }
    return min(audioExpanded ? 65 : 40, (height - ruler) * (audioExpanded ? 0.40 : 0.31))
  }
  // Only the hovered waveform grows. Its sibling stays at rest height so
  // the pointer stays over the same layer when the rows move.
  var lane: CGFloat {
    guard sound, audioFocus != nil else { return restingLane }
    let available = height - ruler
    let cap = available - (layered ? 42 : 22)
    return max(restingLane, min(cap, available * (audioExpanded ? 0.62 : 0.53)))
  }
  var audioGap: CGFloat { min(6, restingLane * 0.12) }
  var videoEnd: CGFloat { height - lane }
  var audioStart: CGFloat { videoEnd + audioGap }
  var drawsAudio: Bool { sound }
  func audioRect(_ layer: Int) -> CGRect {
    let full = max(0, height - audioStart)
    guard splitAudio else { return CGRect(x: 0, y: audioStart, width: width, height: full) }
    let gap = CGFloat(3)
    let count = CGFloat(soundRows.count)
    let rest = max(0, (restingLane - audioGap - gap * (count - 1)) / count)
    let rowH = rest + (audioFocus == layer ? lane - restingLane : 0)
    let slot = soundRows.firstIndex(of: layer) ?? 0
    let growth =
      (audioFocus.flatMap { soundRows.firstIndex(of: $0) } ?? Int.max) < slot
      ? lane - restingLane : 0
    return CGRect(
      x: 0, y: height - (rest + gap) * CGFloat(slot) - rowH - growth, width: width, height: rowH)
  }
  func audioRow(at y: CGFloat) -> Int? {
    guard drawsAudio, y >= audioStart, y < height else { return nil }
    return splitAudio
      ? soundRows.first(where: { y >= audioRect($0).minY - 1.5 }) ?? soundRows.last
      : soundRows.first
  }
  func row(at y: CGFloat) -> TrackRow? {
    if let audio = audioRow(at: y) {
      return TrackRow(kind: .audio, layer: splitAudio ? audio : nil)
    }
    guard y >= ruler, y < videoEnd else { return nil }
    let video = layer(at: y)
    if layered, let video, !rect(.video, video).contains(CGPoint(x: 1, y: y)) { return nil }
    return TrackRow(kind: .video, layer: independent ? video : nil)
  }
  func rect(_ kind: TrackKind, _ layer: Int) -> CGRect {
    if kind == .audio { return audioRect(layer) }
    return CGRect(
      x: 0, y: top(max(0, pictureRows.count - 1 - (pictureRows.firstIndex(of: layer) ?? 0))),
      width: width, height: imageH)
  }
  // A covered clip can disappear from the folded picture. Its selected
  // interval is still a single continuous range in project time.
  func selectionBox(_ range: ClipRange, map: TimelineMap) -> CGRect {
    let row = rect(range.kind, range.layer)
    let start = map.x(Double(range.frames.lowerBound))
    let end = map.x(Double(range.frames.upperBound))
    return CGRect(x: start, y: row.minY, width: max(2, end - start), height: row.height)
  }
  var imageH: CGFloat {
    let h = height - ruler - lane
    return max(
      8, layered ? (h - 8 * CGFloat(pictureRows.count - 1)) / CGFloat(pictureRows.count) : h)
  }
  func top(_ i: Int) -> CGFloat {
    ruler + (layered ? CGFloat(independent ? i : i % 2) * (imageH + 8) : 0)
  }
  func top(_ s: ShotSpan) -> CGFloat {
    independent ? rect(.video, s.clip.layer).minY : top(s.index)
  }
  func layer(at y: CGFloat) -> Int? {
    guard layered, y >= ruler, y < videoEnd else { return nil }
    let i = min(pictureRows.count - 1, Int((y - ruler + 4) / (imageH + 8)))
    return pictureRows[pictureRows.count - 1 - i]
  }
  var minimum: CGFloat {
    min(phone ? 71 : 115, max(phone ? 43 : 54, imageH * (layered ? 1.5 : 1.12)))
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
    // At 48× zoom almost the entire strip may be offscreen. Keep the
    // neighbors on both sides that define the visible cells' boundaries.
    func lowerBound(_ x: CGFloat) -> Int {
      var low = 0
      var high = sample.count
      while low < high {
        let mid = (low + high) / 2
        if position(sample[mid]) < x { low = mid + 1 } else { high = mid }
      }
      return low
    }
    let magnifying = map.lens.strength > 0
    let margin = minimum + 2
    let endsHidden = left < -margin && right > map.width + margin
    var visible = sample.indices
    // Marked endpoints under a lens need the exact expanded cell count
    // for their reserve, unless both ends are outside the viewport.
    if sample.count > 64 && (points.isEmpty || !magnifying || endsHidden) {
      let first = left < -margin ? max(0, lowerBound(-left - 1.5) - 2) : 0
      let last =
        right > map.width + margin
        ? min(sample.count, lowerBound(map.width - left - 1.5) + 2) : sample.count
      visible = first..<last
    }
    // Subdivide especially wide gaps inside an active lens. Use the same
    // temporal coordinates as the ticks, hairline and priority diamonds.
    var displayed: [Int] = []
    displayed.reserveCapacity(visible.count)
    for v in sample[visible] {
      if let previous = displayed.last, magnifying {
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
    let cells = magnifying ? displayed.count : sample.count
    let reserve = points.isEmpty ? 0 : min(minimum * 0.5, usable / CGFloat(cells + 1))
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
  var media: MediaSource?
  var rate: FrameRate = .standard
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
    let frame = min(149, Int(Double(self.frame) * Studio.fps / rate.fps))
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
      if let media {
        MediaStill(source: media, frame: frame, quality: .thumbnail, rate: rate)
      } else if let cg = bitmap() {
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
    let thumbs = span.thumbnails(
      map, minimum: layout.minimum, playhead: frame, keys: keys, height: h)
    let visible = min(layout.width, span.right) - max(0, span.left)
    let origin = max(0, -span.left)
    ZStack(alignment: .topLeading) {
      ForEach(thumbs) { t in
        Miniature(art: span.clip.art, frame: t.frame, media: span.clip.media, rate: span.clip.rate)
          .equatable()
          .frame(width: t.rect.width, height: t.rect.height)
          .overlay(alignment: .leading) { Rectangle().fill(.black.opacity(0.3)).frame(width: 0.7) }
          .videoLook(span.clip.look).offset(x: t.rect.minX)
      }
      if visible > 82 && h > 53 {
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
    }.frame(width: w, height: h, alignment: .topLeading).background(.black)
      .clipShape(.rect(cornerRadius: d.radius))
      .overlay(
        RoundedRectangle(cornerRadius: d.radius).strokeBorder(
          active ? d.head : .clear, lineWidth: 2.3)
      )
      .opacity(active ? 1 : 0.88)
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
      let fps = map.rate.fps
      let step =
        density < 0.1
        ? max(1, Int(4 / density)) : density < 1 ? max(1, Int(fps / 2)) : density < 4 ? 5 : 1
      var previous: CGFloat = -100
      var oldTick: CGFloat = -10
      for f in stride(from: first / step * step, through: last + 1, by: step) {
        let seconds = Int(floor(Double(f) / fps + 1e-8))
        let boundary = Int(ceil(Double(seconds) * fps - 1e-8))
        let whole = boundary > f - step
        let x = map.x(Double(whole ? boundary : f))
        let major = whole || (density > 14 && (f - boundary) % 5 == 0)
        let labelX = x < 18 ? x + 15 : x
        if x >= 0 && major && x >= previous + 56 && x <= size.width - 16 && abs(labelX - head) > 22
        {
          let value =
            whole
            ? String(format: "%02d:%02d", seconds / 60, seconds % 60)
            : String(format: "+%02df", f - boundary)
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
    if clip.media == nil, Self.envelopes.indices.contains(clip.art), clip.rate != .standard,
      source >= 0, source + clip.frames <= Int(clip.sourceFrames)
    {
      let table = Self.envelopes[clip.art]
      return (0..<clip.frames * 4).map { i in
        table[min(table.count - 1, Int(Double(source * 4 + i) * Studio.fps / clip.rate.fps))]
      }[...]
    }
    guard clip.media == nil, Self.envelopes.indices.contains(clip.art),
      source >= 0, source + clip.frames <= Self.envelopes[clip.art].count / 4
    else { return [] }
    return Self.envelopes[clip.art][source * 4..<(source + clip.frames) * 4]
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
    var edges: [Double] = []
    for shot in shots where shot.clip.hasAudio && shot.clip.mixGain > 0 {
      let columns = self.columns(for: shot)
      guard !columns.isEmpty else { continue }
      if let media = shot.clip.media {
        guard let envelope = media.waveform.envelope else { continue }
        if edges.isEmpty { edges = Self.columnTimes(map, count: count) }
        let audio = shot.clip.audio
        let start = shot.clip.sourceStart - audio.delaySeconds
        let lower = max(start, media.audioSeconds.lowerBound, audio.precision?.lower ?? 0)
        let end = start + shot.clip.duration
        let upper = min(end, media.audioSeconds.upperBound, audio.precision?.upper ?? 86400)
        guard lower < upper else { continue }
        let offset = start - Double(shot.start) / map.rate.fps
        // Find the first visible mute once, then sweep the sorted spans
        // alongside the columns. A wide bar may contain several audible parts.
        let muted = audio.redactedRanges
        let visible = max(lower, edges[columns.lowerBound] + offset)
        var cursor = 0
        var high = muted.count
        while cursor < high {
          let mid = (cursor + high) / 2
          if muted[mid].upperBound <= visible { cursor = mid + 1 } else { high = mid }
        }
        for i in columns {
          var from = max(lower, edges[i] + offset)
          let to = min(upper, edges[i + 1] + offset)
          // Ignore sub-nanosecond residue at shared frame/sample edges.
          guard to - from > 1e-9 else { continue }
          var peak = 0.0
          while cursor < muted.count, muted[cursor].lowerBound < to {
            let mute = muted[cursor]
            if mute.lowerBound - from > 1e-9 {
              peak = max(peak, envelope.peak(from: from, to: mute.lowerBound))
            }
            from = max(from, mute.upperBound)
            if from > to { break }
            cursor += 1
          }
          if to - from > 1e-9 { peak = max(peak, envelope.peak(from: from, to: to)) }
          add(peak * shot.clip.mixGain, at: i, mixed: mixed)
        }
        continue
      }
      let bins = shot.audioBins
      guard !bins.isEmpty else { continue }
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
          add(value * shot.clip.mixGain, at: column, mixed: mixed)
          column += 1
        }
        if column == columns.upperBound { break }
        previousX = x
        previousLevel = level
      }
      while column < columns.upperBound {
        add(previousLevel * shot.clip.mixGain, at: column, mixed: mixed)
        column += 1
      }
    }
  }

  /// Sweep the forward lens once at display resolution. Inverting the lens
  /// independently for every bar would require 48 evaluations per edge.
  static func columnTimes(_ map: TimelineMap, count: Int) -> [Double] {
    let duration = Double(map.frames) / map.rate.fps
    let start = map.viewport.offset * duration
    let delta = duration / map.viewport.zoom / Double(count)
    let pitch = map.width / CGFloat(count)
    var times = [Double](repeating: start, count: count + 1)
    var left: CGFloat = 0
    var edge = 1
    for i in 1...count {
      let right = i == count ? map.width : map.lens.warp(CGFloat(i) * pitch)
      while edge <= count && CGFloat(edge) * pitch <= right {
        let part = (CGFloat(edge) * pitch - left) / max(0.000001, right - left)
        times[edge] = start + (Double(i - 1) + part) * delta
        edge += 1
      }
      left = right
    }
    times[count] = start + Double(count) * delta
    return times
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
    columns(left: shot.left, right: shot.right)
  }

  func columns(left: CGFloat, right: CGFloat) -> Range<Int> {
    func edge(_ x: CGFloat) -> Int {
      min(levels.count, max(0, Int(ceil(x / pitch - 0.5))))
    }
    return edge(left)..<edge(right)
  }

  private mutating func add(_ value: Double, at column: Int, mixed: Bool) {
    // These are unsigned display envelopes. Combine their energy once per
    // column, so an overlapping pair never draws competing sets of bars.
    let level = mixed && levels[column] > 0 ? hypot(levels[column], value) : value
    levels[column] = min(1, level)
  }

  struct Region {
    let left: CGFloat
    var right: CGFloat
    var label: String?
  }

  /// Audio can continue under a silent video or across a black frame.
  /// Join overlapping regions in the mix, leaving butt edits and gaps intact.
  static func regions(_ shots: [ShotSpan], mixed: Bool) -> [Region] {
    var regions: [Region] = []
    for shot in (mixed ? shots.sorted { $0.left < $1.left } : shots) where shot.clip.hasAudio {
      var label: String?
      if let media = shot.clip.media {
        if media.isOffline {
          label = "Offline"
        } else if media.waveform.failed {
          label = "Waveform unavailable"
        } else if media.waveform.envelope == nil {
          label = "Reading audio…"
        } else if !shot.clip.hasVideo {
          label = media.name
        }
      }
      if mixed, let last = regions.indices.last, shot.left < regions[last].right {
        regions[last].right = max(shot.right, regions[last].right)
        if regions[last].label == nil { regions[last].label = label }
      } else {
        regions.append(Region(left: shot.left, right: shot.right, label: label))
      }
    }
    return regions
  }
}

struct SoundLane: View, Equatable {
  let map: TimelineMap
  let d: TimelineDesign
  let shots: [ShotSpan]
  var mixed = false

  /// The normalized paths survive height-only changes during hover expansion.
  private func paths() -> [(region: AudioDrawing.Region, bars: Path)] {
    let drawing = AudioDrawing(map: map, shots: shots, mixed: mixed)
    let useLogScale = shots.contains { $0.clip.media != nil }
    return AudioDrawing.regions(shots, mixed: mixed).map { shot in
      var bars = Path()
      for i in drawing.columns(left: shot.left, right: shot.right) {
        let x = drawing.center(i)
        guard x >= shot.left + 1.5, x <= shot.right - 1.5 else { continue }
        let level = drawing.levels[i]
        let display = useLogScale ? log1p(99 * level) / log(100.0) : level
        let amplitude = max(0.012, display) * 0.44
        bars.move(to: CGPoint(x: x, y: 0.5 - amplitude))
        bars.addLine(to: CGPoint(x: x, y: 0.5 + amplitude))
      }
      return (shot, bars)
    }
  }

  var body: some View {
    let segments = paths()
    let sources = Set(shots.compactMap { $0.clip.media })
    return Canvas { ctx, size in
      let track = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 5)
      ctx.fill(track, with: .color(d.ink.opacity(0.038)))
      let scale = CGAffineTransform(scaleX: 1, y: size.height)
      for (s, bars) in segments {
        let l = max(0, s.left)
        let r = min(size.width, s.right)
        guard r > l else { continue }
        let gutter = min(1, (r - l) / 4)
        let lane = CGRect(x: l + gutter, y: 0, width: r - l - 2 * gutter, height: size.height)
        let color = d.focus
        let box = Path(roundedRect: lane, cornerRadius: min(5, size.height * 0.22))
        ctx.fill(box, with: .color(color.opacity(0.13)))
        ctx.stroke(box, with: .color(color.opacity(0.22)), lineWidth: 0.75)
        ctx.stroke(
          bars.applying(scale), with: .color(color.opacity(0.94)),
          style: StrokeStyle(lineWidth: 1.35, lineCap: .round))
        if let label = s.label, lane.width > 90, lane.height >= 23 {
          let text = ctx.resolve(
            Text(label).font(.system(size: 10, weight: .semibold)).foregroundStyle(d.ink))
          let bounds = CGRect(
            x: lane.minX + 5, y: 3,
            width: min(lane.width - 10, text.measure(in: size).width + 10), height: 16)
          ctx.fill(
            Path(roundedRect: bounds, cornerRadius: 4), with: .color(d.surface.opacity(0.84)))
          ctx.draw(text, in: bounds.insetBy(dx: 5, dy: 1))
        }
      }
    }
    .task(id: sources) {
      for source in sources { source.waveform.start(source) }
    }
    .accessibilityHidden(true)
  }
}

/// Render the full duration on the actual destination row while dragging.
/// The original stays dimmed until the placement is committed.
private struct PlacementPreview: View {
  @ObservedObject var motion: ClipMotion
  let clip: Clip
  let layout: RailLayout
  let map: TimelineMap
  var body: some View {
    if let drag = motion.value, let drop = drag.drop {
      preview(drag, drop)
    }
  }

  private func preview(_ drag: ClipDrag, _ drop: LayerDrop) -> some View {
    let color = drop.allowed ? layout.design.focus : Color(hex: 0xff685f)
    let left = map.x(Double(drop.position))
    let right = map.x(Double(drop.position + clip.frames))
    let row = layout.rect(clip.hasVideo ? .video : .audio, drop.layer)
    let y = row.minY
    let w = max(3, right - left)
    let h = row.height
    let shape = RoundedRectangle(cornerRadius: layout.design.radius)
    let text =
      drop.allowed ? stamp(Double(drop.position) / map.rate.fps, rate: map.rate) : "Occupied"
    let position = max(62, min(layout.width - 62, drag.point.x))
    return ZStack(alignment: .topLeading) {
      Group {
        if clip.hasVideo {
          Miniature(
            art: clip.art, frame: clip.sourceOffset + drag.grabOffset,
            media: clip.media, rate: clip.rate
          ).videoLook(clip.look)
        } else {
          Color(hex: 0x173533).overlay {
            Image(systemName: "waveform").foregroundStyle(color)
          }
        }
      }
      .frame(width: w, height: h).clipShape(shape)
      .overlay(shape.fill(color.opacity(drop.allowed ? 0.16 : 0.45)))
      .overlay(shape.strokeBorder(color, lineWidth: 2.5))
      .opacity(drop.allowed ? 0.95 : 0.62).offset(x: left, y: y)
      if let guide = drop.guide {
        SnapGuide(frame: guide, map: map, height: layout.height)
      } else {
        Rectangle().fill(color).frame(width: 1.5, height: layout.height - 4).offset(x: left, y: 2)
      }
      HStack(spacing: 5) {
        Image(systemName: drop.allowed ? "arrow.left.and.right" : "nosign")
        Text("\(clip.hasVideo ? "V" : "A")\(drop.layer + 1)  \(text)")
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
        ForEach(expanded ? (sound ? layout.soundRows : layout.pictureRows) : [0], id: \.self) {
          layer in
          Text(
            expanded
              ? (layout.lockedRows.contains(layer) ? "•" : "") + label + String(layer + 1) : label
          )
          .lineLimit(1).minimumScaleFactor(0.65)
          .font(.system(size: w > 32 ? 11 : 10, weight: .semibold, design: .monospaced))
          .position(x: w * 0.65, y: layout.rect(kind, layer).midY - start)
        }
      }
      .foregroundStyle(color.opacity(0.92)).frame(width: w, height: h)
      .contentShape(.rect)
    }.buttonStyle(.plain).offset(y: start)
      .help(title).accessibilityLabel(title)
      .accessibilityValue(
        expanded ? "\(sound ? layout.soundRows.count : layout.pictureRows.count) rows" : "One row"
      )
      .keyboardShortcut(sound ? nil : KeyboardShortcut("l", modifiers: []))
  }
}

/// Shared drawing and hit targets. A dense one-frame selection still has
/// two separate grips, even when it touches an edge of the viewport.
struct SelectionHandles {
  let box: CGRect
  let start: CGFloat?
  let end: CGFloat?

  init(range: ClipRange, layout: RailLayout, map: TimelineMap) {
    box = layout.selectionBox(range, map: map)
    let left = box.minX
    let right = map.x(Double(range.frames.upperBound))
    let width = map.width
    let center = min(width - 16, max(16, (left + right) / 2))
    let both = left >= -0.001 && right <= width + 0.001
    start =
      left >= -0.001 && left < width
      ? max(6, min(left, both ? center - 10 : width - 6)) : nil
    end =
      right > 0 && right <= width + 0.001
      ? min(width - 6, max(right, both ? center + 10 : 6)) : nil
  }

  func hit(_ point: CGPoint, mouse: Bool) -> RangeEdge? {
    guard point.y >= box.minY - 2, point.y <= box.maxY + 2 else { return nil }
    let left = start.map { abs(point.x - $0) } ?? .infinity
    let right = end.map { abs(point.x - $0) } ?? .infinity
    guard min(left, right) <= (mouse ? 11 : 22) else { return nil }
    return left <= right ? .start : .end
  }
}

private struct RangeHighlight: View {
  @ObservedObject var selection: RangeSelection
  let layout: RailLayout
  let map: TimelineMap

  var body: some View {
    Canvas { context, _ in
      guard let range = selection.value else { return }
      let handles = SelectionHandles(range: range, layout: layout, map: map)
      let box = handles.box
      let color = Color(hex: 0xffd765)
      let contour = Path(roundedRect: box, cornerRadius: min(4, box.width / 2))
      context.fill(contour, with: .color(color.opacity(0.20)))
      context.stroke(contour, with: .color(color), lineWidth: 2)
      for edge in [RangeEdge.start, .end] {
        guard let x = edge == .start ? handles.start : handles.end else { continue }
        let boundary = edge == .start ? box.minX : box.maxX
        let stem = CGRect(x: min(x, boundary), y: box.midY - 1, width: abs(x - boundary), height: 2)
        context.fill(Path(stem), with: .color(color))
        let active = selection.activeEdge == edge
        let h = min(box.height, active ? 36 : 28)
        let grip = CGRect(x: x - 5.5, y: box.midY - h / 2, width: 11, height: h)
        let knob = Path(roundedRect: grip, cornerRadius: 4)
        context.stroke(knob, with: .color(.black.opacity(0.38)), lineWidth: 2)
        context.fill(knob, with: .color(active ? .white : color))
        let notch = CGRect(x: x - 1, y: box.midY - h / 4, width: 2, height: h / 2)
        context.fill(Path(roundedRect: notch, cornerRadius: 1), with: .color(.black.opacity(0.72)))
      }
    }.allowsHitTesting(false).accessibilityHidden(true)
  }
}

/// Geometry depends on the cut, viewport and lens. Playback changes none
/// of those until the viewport follows the playhead across its edge.
private final class RailProjection {
  private struct Key: Equatable {
    let project: UUID
    let playback: Studio.PlaybackKey
    let map: TimelineMap
    let pictures: [Int]?
    let sounds: [Int]?
  }
  private var previous: Key?
  private(set) var video: [ShotSpan] = []
  private(set) var audio: [ShotSpan] = []
  private(set) var lanes: [[ShotSpan]] = [[], []]
  private(set) var ramps: [AudioRamp] = []

  func update(_ studio: Studio, _ map: TimelineMap, layout: RailLayout) -> RailProjection {
    let key = Key(
      project: studio.projectID, playback: studio.playbackKey, map: map,
      pictures: layout.layered ? layout.pictureRows : nil,
      sounds: layout.splitAudio ? layout.soundRows : nil)
    if let previous, previous == key { return self }
    previous = key
    let layers = key.sounds.flatMap { sounds in
      layout.layered || studio.independent ? Set(sounds + (key.pictures ?? [])) : nil
    }
    let indices = studio.lookup.visibleIndices(
      in: studio.clips, layers: layers, frames: map.visibleFrames)
    let all = map.spans(studio.clips, indices: indices)
    let pictures =
      studio.independent && !layout.layered
      ? map.spans(studio.clips, program: studio.program) : all
    video = pictures.filter { $0.clip.hasVideo && key.pictures?.contains($0.clip.layer) != false }
    audio = all.filter { $0.clip.hasAudio }
    lanes = [[ShotSpan]](repeating: [], count: 32)
    for span in audio { lanes[span.clip.layer].append(span) }
    ramps = AudioRamp.visible(in: studio, map: map)
    return self
  }
}

struct FrameRail: View {
  @State private var projection = RailProjection()
  @ObservedObject var studio: Studio
  @ObservedObject var skim: Skimmer
  let d: TimelineDesign
  let layout: RailLayout
  let map: TimelineMap
  let preview: ReelFrame?
  var body: some View {
    let tracks = projection.update(studio, map, layout: layout)
    let spans = tracks.video
    let w = layout.width
    let h = layout.height
    let head = map.x(Double(studio.playheadFrame) + 0.5)
    ZStack(alignment: .topLeading) {
      Ticks(map: map, d: d, head: head).frame(width: w, height: layout.ruler)
      if layout.layered {
        ForEach(layout.pictureRows, id: \.self) { lane in
          let highlighted =
            skim.drag.map {
              $0.drop?.layer == lane && studio.clips.indices.contains($0.origin)
                && studio.clips[$0.origin].hasVideo
            } ?? false
          RoundedRectangle(cornerRadius: 6).fill(
            highlighted ? d.focus.opacity(0.15) : d.ink.opacity(0.05)
          )
          .frame(width: w, height: layout.imageH).offset(y: layout.rect(.video, lane).minY)
        }

      }
      ForEach(spans, id: \.renderID) { s in
        if s.width < 4 {
          Rectangle().fill(d.ink.opacity(0.2))
            .frame(width: s.width, height: layout.imageH).offset(x: s.left, y: layout.top(s))
        } else {
          let last = s.start + s.clip.frames - 1
          let atEnd =
            s.width < layout.minimum * 2 && studio.playheadFrame - s.start > (s.clip.frames - 1) / 2
          FilmClip(
            d: d, span: s, layout: layout, map: map, keys: skim.keys[s.clip.art] ?? [],
            frame: atEnd ? last : s.start,
            active: s.index == studio.selected && !skim.hasRange
          ).equatable()
            .opacity(s.id == skim.drag?.id ? 0.28 : 1)
        }
      }
      if layout.drawsAudio {
        let audio = tracks.audio
        if layout.splitAudio {
          ForEach(layout.soundRows, id: \.self) { layer in
            let row = layout.audioRect(layer)
            SoundLane(map: map, d: d, shots: tracks.lanes[layer]).equatable()
              .frame(width: w, height: row.height).offset(y: row.minY)
          }
        } else {
          let row = layout.audioRect(0)
          SoundLane(map: map, d: d, shots: audio, mixed: studio.independent).equatable()
            .frame(width: w, height: row.height).offset(y: row.minY)
        }
      }
      if !tracks.ramps.isEmpty && layout.drawsAudio {
        let ramps = tracks.ramps
        Canvas { context, _ in
          for ramp in ramps where !layout.splitAudio || layout.soundRows.contains(ramp.layer) {
            let area = layout.audioRect(ramp.layer).insetBy(dx: 0, dy: 2)
            let rect = CGRect(
              x: ramp.start, y: area.minY, width: ramp.end - ramp.start, height: area.height)
            context.fill(Path(rect), with: .color(d.surface.opacity(0.54)))
            context.stroke(
              AudioRamp.path(in: rect, rising: ramp.rising, cross: ramp.cross),
              with: .color(d.focus), lineWidth: 1.7)
          }
        }.allowsHitTesting(false).accessibilityHidden(true)
      }
      if let notes = studio.editing.notes, !notes.isEmpty {
        Canvas { context, size in
          for note in notes {
            let x = map.x(Double(note.frame) + 0.5)
            guard x >= 0 && x <= size.width else { continue }
            let color: Color = note.kind == .chapter ? .yellow : note.kind == .clip ? .cyan : .mint
            let flag = CGRect(x: x - 3, y: size.height - 8, width: 7, height: 7)
            context.fill(
              note.kind == .chapter ? Path(flag) : Path(ellipseIn: flag), with: .color(color))
          }
        }.frame(width: w, height: layout.ruler).allowsHitTesting(false).accessibilityHidden(true)
      }
      if head >= 0 && head <= w {
        Rectangle().fill(d.head).frame(width: 2, height: h).offset(x: head - 1)
        Image(systemName: "bookmark.fill").font(.system(size: 16)).foregroundStyle(d.head).offset(
          x: head - 6, y: -1)
      }
      if skim.hasRange {
        RangeHighlight(selection: skim.selection, layout: layout, map: map)
          .frame(width: w, height: h)
      }
      if preview != nil, let x = skim.pointer {
        Rectangle().fill(d.focus).frame(width: 1, height: h)
          .shadow(color: .black.opacity(0.7), radius: 1).offset(x: x - 0.5)
        Circle().fill(d.focus).frame(width: 6, height: 6).offset(x: x - 3, y: h - 6)
      }
      if let drag = skim.drag, drag.drop != nil, studio.clips.indices.contains(drag.origin) {
        PlacementPreview(
          motion: skim.motion, clip: studio.clips[drag.origin], layout: layout, map: map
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
          rangeHandle: { point, mouse in
            guard let range = skim.selection.value, range.valid(in: studio) else { return nil }
            return SelectionHandles(range: range, layout: layout, map: map).hit(point, mouse: mouse)
          },
          canSelect: { point in
            guard studio.independent, let row = layout.row(at: point.y) else { return false }
            return studio.lookup.target(row, at: map.frame(at: point.x), in: studio.clips) != nil
          },
          canMove: { point in
            guard let row = layout.row(at: point.y),
              let i = studio.lookup.target(row, at: map.frame(at: point.x), in: studio.clips)
            else { return false }
            return studio.unlocked(studio.clips[i].layer)
              && (row.kind == .video || !studio.clips[i].hasVideo)
          }
        ) {
          event in
          skim.handle(
            event, studio: studio, design: d, size: .init(width: w, height: h), layout: layout)
        }
        .accessibilityElement().accessibilityLabel(selectionTitle)
        .accessibilityValue(stamp(studio.frameTime, rate: studio.rate))
        .accessibilityAdjustableAction {
          studio.playing = false
          skim.stop()
          studio.stepFrame($0 == .increment ? 1 : -1)
        }
        .accessibilityActions {
          if skim.hasRange {
            Button("Move selection start one frame earlier") {
              skim.selection.nudge(.start, by: -1, studio: studio)
            }
            Button("Move selection start one frame later") {
              skim.selection.nudge(.start, by: 1, studio: studio)
            }
            Button("Move selection end one frame earlier") {
              skim.selection.nudge(.end, by: -1, studio: studio)
            }
            Button("Move selection end one frame later") {
              skim.selection.nudge(.end, by: 1, studio: studio)
            }
          } else if let clip = studio.selectedClip {
            Button(studio.independent ? "Nudge one frame earlier" : "Move earlier") {
              studio.move(-1)
            }
            Button(studio.independent ? "Nudge one frame later" : "Move later") { studio.move(1) }
            if studio.independent {
              ForEach(studio.editing.tracks) { track in
                if studio.canPlace(id: clip.id, layer: track.layer, at: clip.position) {
                  Button("Move to track \(track.layer + 1) · \(track.name)") {
                    studio.playing = false
                    skim.stop()
                    studio.place(id: clip.id, layer: track.layer, at: clip.position)
                  }
                }
              }
            }
          }
        }
      }
      .overlay(alignment: .topLeading) {
        if !studio.independent, let drag = skim.drag,
          let clip = studio.clips.first(where: { $0.id == drag.id })
        {
          Miniature(
            art: clip.art, frame: clip.sourceOffset + clip.frames / 2,
            media: clip.media, rate: clip.rate
          )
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
    let kind = studio.clip.hasVideo ? "Video" : "Audio"
    return "\(kind) timeline, \(studio.clip.title), \(studio.clip.track)"
  }
}
