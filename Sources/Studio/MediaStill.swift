import AVFoundation
import CoreImage
import Metal
import SwiftUI
import Synchronization

enum StillQuality: Int, Sendable {
  case thumbnail, preview, viewer

  var longestSide: Int {
    switch self {
    case .thumbnail: 288
    case .preview: 720
    case .viewer: 2560
    }
  }

  var priority: TaskPriority { self == .thumbnail ? .utility : .userInitiated }
}

/// Decode at a bounded size, then downsample small previews once, before caching.
/// CIContext is thread-safe. The lazy shared contexts keep shader compilation,
/// device discovery and pixel conversion out of SwiftUI's layout path.
struct StillRenderer: Sendable {
  static let metal = MTLCreateSystemDefaultDevice().map {
    CIContext(mtlDevice: $0, options: [.cacheIntermediates: false])
  }
  static let cpu = CIContext(options: [
    .useSoftwareRenderer: true, .cacheIntermediates: false,
  ])
  let forceCPU: Bool

  init(forceCPU: Bool = ProcessInfo.processInfo.environment["EDIJOON_FORCE_CPU"] == "1") {
    self.forceCPU = forceCPU
  }

  func render(_ image: CGImage, quality: StillQuality, look: VideoLook = .original) -> CGImage {
    let longest = max(image.width, image.height)
    guard longest > quality.longestSide || look != .original else { return image }
    let factor = min(1, CGFloat(quality.longestSide) / CGFloat(longest))
    let width = max(1, (CGFloat(image.width) * factor).rounded())
    let height = max(1, (CGFloat(image.height) * factor).rounded())
    let transform = CGAffineTransform(
      scaleX: width / CGFloat(image.width), y: height / CGFloat(image.height))
    let scaled = CIImage(cgImage: image).transformed(by: transform, highQualityDownsample: true)
    let bounds = CGRect(x: 0, y: 0, width: width, height: height)
    func draw(_ context: CIContext) -> CGImage? {
      context.createCGImage(
        look.applying(to: scaled), from: bounds, format: .RGBA8,
        colorSpace: CGColorSpace(name: CGColorSpace.sRGB), deferred: false)
    }
    if !forceCPU, let device = Self.metal, let output = draw(device) { return output }
    return draw(Self.cpu) ?? image
  }
}

/// Key by original media time so a trim, move or split reuses
/// existing pixels. A re-import at the same URL gets a fresh source UUID.
private struct StillKey: Hashable, Sendable {
  let source: UUID
  let frame: Int
  let quality: StillQuality
  let look: VideoLook
  let rate: FrameRate
  var cacheKey: NSString {
    "\(source.uuidString):\(frame):\(quality.rawValue):\(look.rawValue):\(rate.numerator)/\(rate.denominator)"
      as NSString
  }
  var time: CMTime { rate.time(frame) }
  func diskKey(for media: MediaSource) -> String? {
    guard quality != .viewer, let id = media.previewID else { return nil }
    return
      "\(id)|\(frame)|\(quality.rawValue)|\(look.rawValue)|\(rate.numerator)/\(rate.denominator)"
  }
}

/// The actor owns scheduling and cache bookkeeping. AVFoundation decodes
/// concurrent, ordered batches off the main actor, leaving a slot for scrubs
/// even when a full filmstrip is being repopulated.
actor StillFrames {
  static let shared = StillFrames()
  private let renderer: StillRenderer
  // NSCache may evict entries on any thread. Count the cached pixels for as
  // long as the cache holds them, independent of views displaying the image.
  private final class Footprint: Sendable {
    let bytes = Mutex(0)
  }

  private final class Entry {
    let image: CGImage
    let size: Int
    let footprint: Footprint

    init(_ image: CGImage, _ footprint: Footprint) {
      self.image = image
      self.footprint = footprint
      size = image.bytesPerRow * image.height
      footprint.bytes.withLock { $0 += size }
    }

    deinit { footprint.bytes.withLock { $0 -= size } }
  }

  private var footprint = Footprint()
  private let cache = NSCache<NSString, Entry>()
  var cachedBytes: Int { footprint.bytes.withLock { $0 } }
  private struct Request {
    let source: MediaSource
    var listeners: [UUID: CheckedContinuation<CGImage?, Never>]
    var batch: UUID?
  }
  private var requests: [StillKey: Request] = [:]
  private var pending: [StillKey] = []
  private var running: [UUID: Task<Void, Never>] = [:]
  private var scheduled = false

  init(renderer: StillRenderer = StillRenderer()) {
    self.renderer = renderer
    cache.countLimit = 384
    cache.totalCostLimit = 80 * 1024 * 1024
  }

  func clearCachedImages() {
    cache.removeAllObjects()
    // Entries returned by NSCache may outlive eviction in an autorelease pool.
    // Account for subsequent insertions independently of those late releases.
    footprint = Footprint()
  }

  func image(
    source: MediaSource, frame: Int, quality: StillQuality, look: VideoLook = .original,
    rate: FrameRate? = nil
  )
    async -> CGImage?
  {
    let rate = rate ?? source.format?.rate ?? .standard
    guard !Task.isCancelled, !source.isOffline, source.hasVideo, frame >= 0,
      frame < source.frameCount(at: rate)
    else { return nil }
    let key = StillKey(
      source: source.id, frame: source.isStill ? 0 : frame, quality: quality, look: look, rate: rate
    )
    if let cached = cache.object(forKey: key.cacheKey) { return cached.image }
    // Leave room for interactive work. Back off in the calling view's existing,
    // cancellable task instead of dropping visible frames or queuing more work.
    let limit = 192 + quality.rawValue * 8
    while requests[key] == nil && pending.count >= limit {
      do { try await Task.sleep(for: .milliseconds(150)) } catch { return nil }
      if let cached = cache.object(forKey: key.cacheKey) { return cached.image }
    }
    let token = UUID()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        if requests[key] != nil {
          requests[key]?.listeners[token] = continuation
          return
        }
        requests[key] = Request(source: source, listeners: [token: continuation])
        pending.append(key)
        guard !scheduled else { return }
        scheduled = true
        Task {
          await Task.yield()
          scheduled = false
          schedule()
        }
      }
    } onCancel: {
      Task { await self.cancel(key, token: token) }
    }
  }

  private func cancel(_ key: StillKey, token: UUID) {
    guard let waiter = requests[key]?.listeners.removeValue(forKey: token) else { return }
    waiter.resume(returning: nil)
    guard requests[key]?.listeners.isEmpty == true,
      let request = requests.removeValue(forKey: key)
    else { return }
    if let batch = request.batch {
      if !requests.values.contains(where: { $0.batch == batch }) { running[batch]?.cancel() }
    } else {
      pending.removeAll { $0 == key }
    }
  }

  private func resolve(_ key: StillKey, image: CGImage?) {
    guard let request = requests.removeValue(forKey: key) else { return }
    if let image {
      let entry = Entry(image, footprint)
      cache.setObject(entry, forKey: key.cacheKey, cost: entry.size)
    }
    for listener in request.listeners.values { listener.resume(returning: image) }
  }

  private func schedule() {
    while running.count < 3,
      let first = pending.max(by: { $0.quality.rawValue < $1.quality.rawValue }),
      let source = requests[first]?.source
    {
      if first.quality == .thumbnail && running.count >= 2 { return }
      let batch = UUID()
      let keys = pending.lazy.filter {
        $0.source == first.source && $0.quality == first.quality && $0.look == first.look
          && $0.rate == first.rate
      }
      .prefix(8).sorted { $0.frame < $1.frame }
      for key in keys { requests[key]?.batch = batch }
      pending.removeAll { requests[$0]?.batch == batch }
      running[batch] = Task.detached(priority: first.quality.priority) { [renderer] in
        // Keep the security scope alive even if the last view cancels mid-read.
        defer { withExtendedLifetime(source) {} }
        var missing = [StillKey]()
        for key in keys {
          if Task.isCancelled { break }
          if let id = key.diskKey(for: source), let image = await MediaPreviewCache.shared.image(id)
          {
            await self.deliver(key, batch: batch, image: image)
          } else {
            missing.append(key)
          }
        }
        guard !missing.isEmpty, !Task.isCancelled else {
          await self.finish(batch, keys: keys)
          return
        }
        if source.isStill {
          if !Task.isCancelled, let image = source.stillImage(maximum: first.quality.longestSide) {
            let result = renderer.render(image, quality: first.quality, look: first.look)
            await self.deliver(first, batch: batch, image: result)
            if let id = first.diskKey(for: source) {
              await MediaPreviewCache.shared.schedule(result, key: id)
            }
          }
          await self.finish(batch, keys: keys)
          return
        }
        let generator = AVAssetImageGenerator(asset: source.asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let cap = CGFloat(min(2560, first.quality.longestSide * 2))
        generator.maximumSize = CGSize(width: cap, height: cap)
        await withTaskCancellationHandler {
          guard !Task.isCancelled else { return }
          for await result in generator.images(for: missing.map(\.time)) {
            guard !Task.isCancelled else { break }
            guard let key = keys.first(where: { $0.time == result.requestedTime }),
              let decoded = try? result.image
            else { continue }
            let image = renderer.render(decoded, quality: first.quality, look: first.look)
            await self.deliver(key, batch: batch, image: image)
            if let id = key.diskKey(for: source) {
              await MediaPreviewCache.shared.schedule(image, key: id)
            }
          }
        } onCancel: {
          generator.cancelAllCGImageGeneration()
        }
        await self.finish(batch, keys: keys)
      }
    }
  }

  private func deliver(_ key: StillKey, batch: UUID, image: CGImage) {
    // A cancelled and reissued frame may now belong to a different batch.
    guard requests[key]?.batch == batch else { return }
    resolve(key, image: image)
  }

  private func finish(_ batch: UUID, keys: [StillKey]) {
    running.removeValue(forKey: batch)
    for key in keys where requests[key]?.batch == batch { resolve(key, image: nil) }
    schedule()
  }
}

struct MediaStill: View {
  let source: MediaSource
  let frame: Int
  let quality: StillQuality
  var fill = false
  var look: VideoLook = .original
  var rate: FrameRate = .standard
  var trackingEdge = false
  var transparent = false
  @State private var loaded: (key: StillKey, image: CGImage)?
  @State private var requests: AsyncStream<StillKey>.Continuation?

  var body: some View {
    let key = StillKey(
      source: source.id, frame: source.isStill ? 0 : frame, quality: quality, look: look, rate: rate
    )
    // A drag owns one decoder request and one pending frame per monitor. Drop
    // intermediate positions, never cancel a slow decode on every pointer move.
    let session =
      trackingEdge
      ? StillKey(source: source.id, frame: -1, quality: quality, look: look, rate: rate) : key
    GeometryReader { geo in
      ZStack {
        if !transparent { Color.black }
        if source.isOffline {
          Label("Offline", systemImage: "externaldrive.badge.exclamationmark")
            .font(.caption).foregroundStyle(.orange).lineLimit(1)
        }
        if let loaded,
          loaded.key == key
            || (trackingEdge && loaded.key.source == key.source
              && loaded.key.look == key.look && loaded.key.rate == key.rate)
        {
          Image(decorative: loaded.image, scale: 1).resizable()
            .aspectRatio(contentMode: fill || quality == .thumbnail ? .fill : .fit)
            .frame(width: geo.size.width, height: geo.size.height)
          if loaded.key != key {
            Image(systemName: "clock").font(.caption).padding(6)
              .background(.black.opacity(0.6), in: .circle).padding(8)
              .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
              .accessibilityLabel("Updating frame")
          }
        } else if !source.hasVideo {
          Image(systemName: "waveform").foregroundStyle(.secondary)
        }
      }.clipped()
    }
    .onChange(of: key) { if trackingEdge { requests?.yield(key) } }
    .task(id: session, priority: quality.priority) {
      guard source.hasVideo, !source.isOffline else { return }
      if !trackingEdge {
        await decode(key)
        return
      }
      let (frames, sink) = AsyncStream<StillKey>.makeStream(bufferingPolicy: .bufferingNewest(1))
      requests = sink
      sink.yield(key)
      for await next in frames {
        guard !Task.isCancelled else { return }
        guard next.source == key.source, next.look == key.look, next.rate == key.rate else {
          continue
        }
        await decode(next)
      }
    }
  }

  private func decode(_ key: StillKey) async {
    guard loaded?.key != key else { return }
    let image = await StillFrames.shared.image(
      source: source, frame: key.frame, quality: key.quality, look: key.look, rate: key.rate)
    guard !Task.isCancelled else { return }
    loaded = image.map { (key, $0) }
  }
}
