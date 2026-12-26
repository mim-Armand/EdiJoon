import AVFoundation
import CryptoKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Keep exact edit and export data separate from evictable preview data.
/// Files are opaque names under a private cache root, never source paths.
actor MediaPreviewCache {
  static let shared: MediaPreviewCache = {
    let scratch = ProcessInfo.processInfo.environment["EDIJOON_SCRATCH"].map {
      URL(fileURLWithPath: $0, isDirectory: true)
    }
    let root =
      scratch
      ?? URL.cachesDirectory.appendingPathComponent(
        Bundle.main.bundleIdentifier ?? "EdiJoon", isDirectory: true)
    return MediaPreviewCache(root: root.appendingPathComponent("Playback-v1", isDirectory: true))
  }()
  static let preference = "creator.cacheMiB"
  static let playbackPreference = "creator.previewPolicy"
  static let megabyte = 1_048_576
  enum Policy: String, CaseIterable {
    case automatic = "Automatic"
    case originals = "Originals"
    case proxies = "Prefer proxies"
  }
  enum Kind: String {
    case peaks
    case still = "png"
    case proxy = "mov"
  }
  struct Summary: Sendable {
    var bytes = 0
    var proxies = 0
    var waveforms = 0
    var images = 0
    var playing = 0
  }
  private struct File {
    var bytes: Int
    var touched: Date
    let kind: Kind
  }
  private let root: URL
  private var files = [URL: File]()
  private var bytes = 0
  private var budget: Int
  private var indexed = false
  private var leases = [URL: Int]()
  private var generating = Set<URL>()
  private var purgeOnRelease = Set<URL>()
  private var generation = 0
  private var pendingImages = 0

  init(root: URL, budget: Int? = nil) {
    self.root = root
    let setting = UserDefaults.standard.object(forKey: Self.preference) as? Int ?? 512
    self.budget = max(0, budget ?? min(4096, max(0, setting)) * Self.megabyte)
  }

  /// Refuse to reuse a cache when the file provider supplies no change stamp.
  /// The process-local UUID still protects the in-memory decoders.
  nonisolated static func fingerprint(_ url: URL) -> String? {
    guard
      let values = try? url.resourceValues(forKeys: [
        .fileSizeKey, .contentModificationDateKey, .fileResourceIdentifierKey,
      ]),
      let size = values.fileSize, size > 0, let stamp = values.contentModificationDate
    else { return nil }
    let resource = values.fileResourceIdentifier.map { String(describing: $0) } ?? ""
    return digest(
      "\(url.standardizedFileURL.path)|\(resource)|\(size)|\(stamp.timeIntervalSinceReferenceDate.bitPattern)"
    )
  }
  nonisolated private static func digest(_ key: String) -> String {
    SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  private func file(_ key: String, kind: Kind) -> URL {
    root.appendingPathComponent(Self.digest(key)).appendingPathExtension(kind.rawValue)
  }
  private func index() {
    guard !indexed else { return }
    indexed = true
    let keys: Set<URLResourceKey> = [
      .fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey,
    ]
    guard
      let entries = try? FileManager.default.contentsOfDirectory(
        at: root, includingPropertiesForKeys: Array(keys))
    else { return }
    for item in entries {
      let name = item.deletingPathExtension().lastPathComponent
      if item.pathExtension == "mov", name.first == ".",
        UUID(uuidString: String(name.dropFirst())) != nil,
        let props = try? item.resourceValues(forKeys: keys), props.isRegularFile == true,
        props.isSymbolicLink == false
      {
        // Only abandoned proxy exports use hidden UUID names. Index runs before the first writer.
        try? FileManager.default.removeItem(at: item)
        continue
      }
      guard name.count == 64, name.allSatisfy(\.isHexDigit),
        let kind = Kind(rawValue: item.pathExtension),
        let values = try? item.resourceValues(forKeys: keys), values.isRegularFile == true,
        values.isSymbolicLink != true, let size = values.fileSize
      else { continue }
      files[item] = File(
        bytes: size, touched: values.contentModificationDate ?? .distantPast, kind: kind)
      bytes += size
    }
    evict()
  }

  private func remove(_ url: URL) {
    guard leases[url] == nil, let record = files[url] else { return }
    do { try FileManager.default.removeItem(at: url) } catch {
      if FileManager.default.fileExists(atPath: url.path) { return }
    }
    bytes -= record.bytes
    files[url] = nil
  }

  private func evict(keeping newest: URL? = nil) {
    guard bytes > budget else { return }
    let goal = budget - budget / 16
    for (url, _) in files.sorted(by: { $0.value.touched < $1.value.touched }) {
      if bytes <= goal { break }
      if url != newest { remove(url) }
    }
    if bytes > budget, let newest { remove(newest) }
  }

  func resize(to bytes: Int) {
    budget = max(0, bytes)
    index()
    evict()
  }

  func clear() -> Summary {
    generation &+= 1
    index()
    purgeOnRelease.formUnion(leases.keys)
    for url in Array(files.keys) { remove(url) }
    return summary()
  }

  func summary() -> Summary {
    index()
    var result = Summary()
    result.bytes = bytes
    result.playing = leases.count
    for item in files.values {
      switch item.kind {
      case .peaks: result.waveforms += 1
      case .proxy: result.proxies += 1
      case .still: result.images += 1
      }
    }
    return result
  }

  private func read(_ key: String, kind: Kind) -> Data? {
    guard budget > 0 else { return nil }
    index()
    let url = file(key, kind: kind)
    guard let record = files[url], record.bytes > 0, record.bytes <= 4 * Self.megabyte else {
      return nil
    }
    guard let data = try? Data(contentsOf: url), data.count == record.bytes else {
      remove(url)
      return nil
    }
    files[url]?.touched = .now
    return data
  }
  private func store(_ data: Data, key: String, kind: Kind) {
    guard data.count <= min(budget, 4 * Self.megabyte), !data.isEmpty else { return }
    index()
    let url = file(key, kind: kind)
    if files[url] != nil { return }
    do {
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      try data.write(to: url, options: .atomic)
      files[url] = File(bytes: data.count, touched: .now, kind: kind)
      bytes += data.count
      evict(keeping: url)
    } catch {
      // A cache miss always falls back to the original file.
    }
  }

  func envelope(_ key: String, duration: Double) -> AudioEnvelope? {
    guard duration.isFinite, duration > 0, let data = read(key, kind: .peaks) else { return nil }
    let count = max(1, Int(min(Double(AudioEnvelope.maxBins), ceil(duration * 120))))
    guard data.count == count * MemoryLayout<Float>.stride else {
      remove(file(key, kind: .peaks))
      return nil
    }
    var peaks = [Float](repeating: 0, count: count)
    _ = peaks.withUnsafeMutableBytes { data.copyBytes(to: $0) }
    guard peaks.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
      remove(file(key, kind: .peaks))
      return nil
    }
    return AudioEnvelope(peaks: peaks, binsPerSecond: min(120, Double(count) / duration))
  }
  func save(_ envelope: AudioEnvelope, key: String) {
    store(envelope.rawPeaks, key: key, kind: .peaks)
  }

  func image(_ key: String) async -> CGImage? {
    guard budget > 0, !Task.isCancelled else { return nil }
    index()
    let url = file(key, kind: .still)
    guard let record = files[url], record.bytes > 0, record.bytes <= 4 * Self.megabyte else {
      return nil
    }
    let token = generation
    files[url]?.touched = .now
    let image = await Self.decode(url, bytes: record.bytes)
    guard token == generation, !Task.isCancelled else { return nil }
    if image == nil, files[url]?.bytes == record.bytes { remove(url) }
    return image
  }

  /// File reads and PNG decompression share the existing bounded decoder
  /// slots in StillFrames, leaving the cache actor free for other requests.
  nonisolated private static func decode(_ url: URL, bytes: Int) async -> CGImage? {
    guard !Task.isCancelled, let data = try? Data(contentsOf: url), data.count == bytes else {
      return nil
    }
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...720).contains(width),
      let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...720).contains(height),
      let image = CGImageSourceCreateImageAtIndex(
        source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    else { return nil }
    return image
  }

  nonisolated private static func compress(_ image: CGImage) -> Data? {
    guard image.width <= 720, image.height <= 720 else { return nil }
    let data = NSMutableData()
    guard
      let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(dest, image, nil)
    return CGImageDestinationFinalize(dest) ? data as Data : nil
  }

  func save(_ image: CGImage, key: String) async {
    let token = generation
    guard budget > 0,
      let data = await Task.detached(priority: .utility, operation: { Self.compress(image) }).value,
      generation == token
    else { return }
    store(data, key: key, kind: .still)
  }

  /// Never make a scrub wait for PNG compression. Drop optional disk writes
  /// under pressure so decoded pixels cannot build up behind a slow volume.
  func schedule(_ image: CGImage, key: String) {
    guard pendingImages < 4, budget > 0 else { return }
    pendingImages += 1
    let token = generation
    Task(priority: .utility) {
      defer { pendingImages -= 1 }
      if generation == token { await save(image, key: key) }
    }
  }

  func hasProxy(_ source: MediaSource) -> Bool {
    guard let id = source.previewID, budget > 0 else { return false }
    index()
    let url = file(id, kind: .proxy)
    guard files[url] != nil, !purgeOnRelease.contains(url) else { return false }
    guard FileManager.default.fileExists(atPath: url.path) else {
      remove(url)
      return false
    }
    return true
  }

  // Synchronized proxies are optional. Stage into the private cache before
  // opening and keep originals authoritative for audio, edits, and export.
  func importPreview(_ url: URL, for source: MediaSource, expected: Data) async throws {
    guard !hasProxy(source), let id = source.previewID, source.hasVideo, !source.isStill,
      !source.isOffline
    else { return }
    let info = try url.resourceValues(forKeys: [
      .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey,
    ])
    guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize,
      size > 0, size <= budget
    else { throw CacheFailure.space }
    let target = file(id, kind: .proxy)
    guard leases[target] == nil, generating.insert(target).inserted else {
      throw CacheFailure.running
    }
    defer { generating.remove(target) }
    let token = generation
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let staging = root.appendingPathComponent(".\(UUID()).mov")
    defer { try? FileManager.default.removeItem(at: staging) }
    try FileManager.default.copyItem(at: url, to: staging)
    let attrs = try FileManager.default.attributesOfItem(atPath: staging.path)
    guard attrs[.type] as? FileAttributeType == .typeRegular, attrs[.size] as? Int == size else {
      throw CacheFailure.space
    }
    guard try ProjectExchange.digest(staging) == expected else { throw CacheFailure.timing }
    let asset = AVURLAsset(url: staging)
    guard let output = try await asset.loadTracks(withMediaType: .video).first,
      let original = try await source.asset.loadTracks(withMediaType: .video).first
    else { throw ImportError.unsupported }
    let (time, dimensions) = try await output.load(.timeRange, .naturalSize)
    let extent = try await original.load(.timeRange)
    guard time.start == .zero, extent.start == .zero,
      max(dimensions.width, dimensions.height) <= 1280,
      abs((time.duration - extent.duration).seconds) < 1 / (source.format?.rate.fps ?? 30)
    else { throw CacheFailure.timing }
    try Task.checkCancellation()
    guard generation == token else { throw CancellationError() }
    try FileManager.default.moveItem(at: staging, to: target)
    files[target] = File(bytes: size, touched: .now, kind: .proxy)
    bytes += size
    evict(keeping: target)
  }

  func createProxy(_ source: MediaSource) async throws {
    guard let id = source.previewID, source.hasVideo, !source.isStill, !source.isOffline else {
      throw ImportError.unsupported
    }
    guard budget > 0 else { throw CacheFailure.space }
    index()
    let target = file(id, kind: .proxy)
    if hasProxy(source) { return }
    guard leases[target] == nil else { throw CacheFailure.running }
    guard generating.insert(target).inserted else { throw CacheFailure.running }
    defer { generating.remove(target) }
    let token = generation
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let staging = root.appendingPathComponent(".\(UUID()).mov")
    defer { try? FileManager.default.removeItem(at: staging) }
    // Only picture is transcoded. The composition always reads its audio from
    // the original, including separate language tracks and late microphone starts.
    let asset = AVMutableComposition()
    guard let original = try await source.asset.loadTracks(withMediaType: .video).first,
      let track = asset.addMutableTrack(
        withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
    else { throw ImportError.unsupported }
    let (time, transform) = try await original.load(.timeRange, .preferredTransform)
    guard time.start == .zero else { throw CacheFailure.timing }
    try track.insertTimeRange(time, of: original, at: time.start)
    track.preferredTransform = transform
    guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset1280x720)
    else { throw ImportError.unsupported }
    session.fileLengthLimit = Int64(budget)
    try Task.checkCancellation()
    try await session.export(to: staging, as: .mov)
    try Task.checkCancellation()
    guard let output = try await AVURLAsset(url: staging).loadTracks(withMediaType: .video).first
    else { throw ImportError.unsupported }
    let actual = try await output.load(.timeRange)
    guard abs((actual.duration - time.duration).seconds) < 1 / (source.format?.rate.fps ?? 30)
    else { throw CacheFailure.timing }
    let size = try staging.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    guard token == generation else { throw CancellationError() }
    guard size > 0, size <= budget else { throw CacheFailure.space }
    try FileManager.default.moveItem(at: staging, to: target)
    files[target] = File(bytes: size, touched: .now, kind: .proxy)
    bytes += size
    evict(keeping: target)
    guard files[target] != nil else { throw CacheFailure.space }
  }

  // Never remove an open AVComposition's media. A lease is retained until
  // playback is rebuilt, including when several editor windows are open.
  func proxy(_ id: String) -> PreviewLease? {
    guard budget > 0 else { return nil }
    index()
    let url = file(id, kind: .proxy)
    guard files[url] != nil, !purgeOnRelease.contains(url) else { return nil }
    guard FileManager.default.fileExists(atPath: url.path) else {
      remove(url)
      return nil
    }
    leases[url, default: 0] += 1
    files[url]?.touched = .now
    return PreviewLease(file: url, owner: self)
  }
  fileprivate func release(_ file: URL) {
    if let count = leases[file], count > 1 { leases[file] = count - 1 } else { leases[file] = nil }
    if leases[file] == nil, purgeOnRelease.remove(file) != nil { remove(file) }
    evict()
  }
}

final class PreviewLease: @unchecked Sendable {
  let file: URL
  private let owner: MediaPreviewCache
  fileprivate init(file: URL, owner: MediaPreviewCache) {
    self.file = file
    self.owner = owner
  }
  deinit {
    let url = file
    let cache = owner
    Task { await cache.release(url) }
  }
}

private enum CacheFailure: LocalizedError {
  case space, running, timing
  var errorDescription: String? {
    switch self {
    case .space: String(localized: "Choose a larger preview budget or free up space.")
    case .running: String(localized: "A proxy is already being made for this recording.")
    case .timing: String(localized: "This recording needs the original to maintain frame accuracy.")
    }
  }
}
