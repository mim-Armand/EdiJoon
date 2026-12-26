import AVFoundation
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Retain the file grant for readers, preview jobs and undo history. Work
/// with original media in place, without copying it into the app or RAM.
final class FileAccess: @unchecked Sendable {
  let url: URL
  private let scoped: Bool
  init(_ url: URL) {
    self.url = url
    scoped = url.startAccessingSecurityScopedResource()
  }
  deinit {
    if scoped { url.stopAccessingSecurityScopedResource() }
  }
}

final class MediaSource: Hashable, @unchecked Sendable {
  let id = UUID()
  let previewID: String?
  let name: String
  let asset: AVURLAsset
  let format: VideoFormat?
  let isStill: Bool
  let offlineReference: Data?
  var isOffline: Bool { offlineReference != nil }
  var hasVideo: Bool { format != nil }
  let audioTimeRange: CMTimeRange?
  /// Cached for timeline drawing. Avoid Core Media conversions on each drag.
  let audioSeconds: Range<Double>
  var hasAudio: Bool { audioTimeRange != nil }
  let duration: Double
  let waveform = Waveform()
  private let access: FileAccess
  // Keep the enclosing package readable while a decoder or undo entry needs this file.
  private let package: FileAccess?
  var url: URL { access.url }
  var frames: Int64 { frameCount(at: format?.rate ?? .standard) }
  // Still handles can fill a day, but a new use should start at its display duration.
  func initialFrames(at rate: FrameRate) -> Int {
    isStill ? max(1, Int((duration * rate.fps).rounded())) : Int(frameCount(at: rate))
  }
  func frameCount(at rate: FrameRate) -> Int64 {
    if isStill { return Int64(rate.frameLimit) }
    return max(1, Int64(ceil(duration * rate.fps - 1e-7)))
  }

  static func == (lhs: MediaSource, rhs: MediaSource) -> Bool { lhs === rhs }
  func hash(into hasher: inout Hasher) { hasher.combine(id) }

  private init(
    _ asset: AVURLAsset, access: FileAccess, duration: Double, format: VideoFormat?,
    audio: CMTimeRange?,
    package: FileAccess? = nil, isStill: Bool = false, offlineReference: Data? = nil
  ) {
    self.previewID = offlineReference == nil ? MediaPreviewCache.fingerprint(access.url) : nil
    self.isStill = isStill
    self.offlineReference = offlineReference
    self.package = package
    self.asset = asset
    self.access = access
    self.name = access.url.lastPathComponent
    self.duration = duration
    self.format = format
    self.audioTimeRange = audio
    if let audio, audio.isValid, !audio.isEmpty, audio.start.isNumeric, audio.end.isNumeric {
      self.audioSeconds = audio.start.seconds..<audio.end.seconds
    } else {
      self.audioSeconds = 0..<0
    }
  }

  /// A byte-for-byte copy has the same tracks, clock and orientation.
  func relocated(to url: URL, in package: FileAccess) -> MediaSource {
    let access = FileAccess(url)
    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    return MediaSource(
      asset, access: access, duration: duration, format: format, audio: audioTimeRange,
      package: package, isStill: isStill, offlineReference: offlineReference)
  }

  static func offline(
    name: String, format: VideoFormat?, duration: Double, audio: Bool, reference: Data,
    still: Bool = false
  ) -> MediaSource {
    let url = URL(fileURLWithPath: "/EdiJoonMissing", isDirectory: true)
      .appendingPathComponent(UUID().uuidString).appendingPathComponent(name)
    let time = CMTime(seconds: duration, preferredTimescale: 48_000)
    return MediaSource(
      AVURLAsset(url: url), access: FileAccess(url), duration: duration,
      format: format, audio: audio ? CMTimeRange(start: .zero, duration: time) : nil,
      isStill: still, offlineReference: reference)
  }

  /// Decode at the requested size, apply the orientation tag once, and keep
  /// unflattened pixels for transparent PNG logos and other graphics.
  func stillImage(maximum: Int) -> CGImage? {
    guard isStill, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceThumbnailMaxPixelSize: max(1, min(8192, maximum)),
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
  }

  private static func audioExtent(of track: AVAssetTrack) async throws -> CMTimeRange {
    let time = try await track.load(.timeRange)
    // QuickTime edit lists can put an empty segment inside the advertised
    // track extent. Use the first and last samples on the asset clock.
    guard let segments = try? await track.load(.segments), !segments.isEmpty else { return time }
    guard let first = segments.first(where: { !$0.isEmpty }),
      let last = segments.last(where: { !$0.isEmpty })
    else { return .zero }
    let samples = CMTimeRange(
      start: first.timeMapping.target.start, end: last.timeMapping.target.end)
    guard samples.isValid, !samples.isEmpty else { return time }
    return time.intersection(samples)
  }

  static func open(_ url: URL, package: FileAccess? = nil) async throws -> MediaSource {
    guard url.isFileURL else { throw ImportError.notLocal }
    let access = FileAccess(url)
    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    if UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true {
      guard let image = CGImageSourceCreateWithURL(url as CFURL, nil),
        let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
        let width = properties[kCGImagePropertyPixelWidth] as? Int,
        let height = properties[kCGImagePropertyPixelHeight] as? Int,
        (1...32768).contains(width), (1...32768).contains(height)
      else { throw ImportError.unsupported }
      let swap = (properties[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
      let w = swap ? height : width
      let h = swap ? width : height
      // Encoders require even dimensions. Fit the full image without
      // stretching its content when a screenshot has an odd edge.
      let size = CGSize(width: w + w % 2, height: h + h % 2)
      let still = MediaSource(
        asset, access: access, duration: 5,
        format: VideoFormat(rate: .standard, size: size), audio: nil,
        package: package, isStill: true)
      guard still.stillImage(maximum: 64) != nil else { throw ImportError.unsupported }
      try Task.checkCancellation()
      return still
    }
    let (time, playable, composable, protected) = try await asset.load(
      .duration, .isPlayable, .isComposable, .hasProtectedContent)
    try Task.checkCancellation()
    guard !protected else { throw ImportError.protected }
    guard playable, composable, time.seconds.isFinite, time.seconds > 0 else {
      throw ImportError.unsupported
    }
    guard time.seconds <= 86400 else { throw ImportError.tooLong }
    let video = try await asset.loadTracks(withMediaType: .video)
    let audio = try await asset.loadTracks(withMediaType: .audio)
    guard !video.isEmpty || !audio.isEmpty else { throw ImportError.unsupported }
    // A movie's sound may start late or stop before the last video frame.
    // Keep the true bounds available to the editor without synchronous I/O.
    var audioTimeRange: CMTimeRange?
    if let track = audio.first { audioTimeRange = try await audioExtent(of: track) }
    var format: VideoFormat?
    if let track = video.first { format = try await VideoFormat.load(track) }
    return MediaSource(
      asset, access: access, duration: time.seconds, format: format, audio: audioTimeRange,
      package: package)
  }
}

enum ImportError: LocalizedError {
  case notLocal, protected, unsupported, tooLong, limit, changedRate, photoUnavailable, noTrack
  var errorDescription: String? {
    switch self {
    case .notLocal: String(localized: "Choose a local movie, image or audio file.")
    case .photoUnavailable:
      String(localized: "Photos couldn’t load this item. Check your connection and try again.")
    case .protected: String(localized: "Protected media can’t be edited.")
    case .unsupported: String(localized: "This file has no readable video, image or audio.")
    case .tooLong: String(localized: "Choose a file shorter than 24 hours.")
    case .changedRate:
      String(
        localized:
          "The audio edits won’t fit at this video’s frame rate. Check for very short cuts or a timeline over 24 hours."
      )
    case .noTrack:
      String(localized: "Add or unlock a compatible track before appending this media.")
    case .limit:
      String(localized: "The import would exceed the 24-hour or 4,096-clip project limit.")
    }
  }
}

struct ImportBatch: Sendable {
  enum Input: Sendable {
    case file(URL)
    case photo(@Sendable () async throws -> PhotoImport)

    func open() async throws -> (MediaSource, PhotoImport?) {
      switch self {
      case .file(let url):
        return (try await MediaSource.open(url), nil)
      case .photo(let receive):
        let copy = try await receive()
        try Task.checkCancellation()
        let media = try await MediaSource.open(copy.url)
        guard media.hasVideo else { throw ImportError.unsupported }
        return (media, copy)
      }
    }
  }

  let sources: [MediaSource]
  let failures: [String]
  private let copies: [PhotoImport]

  func publish(into studio: Studio, libraryOnly: Bool = false) throws {
    if libraryOnly {
      try studio.addMedia(sources, toLibraryOnly: true)
    } else {
      try studio.importMedia(sources)
    }
    for copy in copies { copy.commit() }
  }

  static func read(_ urls: [URL], progress: @escaping @Sendable (Int) async -> Void) async throws
    -> Self
  {
    try await read(inputs: urls.map(Input.file), progress: progress)
  }

  /// File providers and decoders have finite resources. Open at most
  /// three files concurrently and restore the user's chosen order.
  static func read(inputs: [Input], progress: @escaping @Sendable (Int) async -> Void)
    async throws -> Self
  {
    guard inputs.count <= 4096 else { throw ImportError.limit }
    typealias Entry = (Int, MediaSource?, String?, PhotoImport?)
    return try await withThrowingTaskGroup(of: Entry.self) { group in
      func probe(_ i: Int) async throws -> Entry {
        try Task.checkCancellation()
        do {
          let (media, copy) = try await inputs[i].open()
          return (i, media, nil, copy)
        } catch is CancellationError {
          throw CancellationError()
        } catch {
          let label: String
          switch inputs[i] {
          case .file(let url): label = url.lastPathComponent
          case .photo: label = "Photos item \(i + 1)"
          }
          return (i, nil, "\(label) — \(error.localizedDescription)", nil)
        }
      }
      let parallelism = min(3, inputs.count)
      for i in 0..<parallelism { group.addTask { try await probe(i) } }
      var results = [Entry]()
      while let result = try await group.next() {
        try Task.checkCancellation()
        results.append(result)
        await progress(results.count)
        let i = results.count + parallelism - 1
        if i < inputs.count { group.addTask { try await probe(i) } }
      }
      try Task.checkCancellation()
      results.sort { $0.0 < $1.0 }
      return Self(
        sources: results.compactMap(\.1), failures: results.compactMap(\.2),
        copies: results.compactMap(\.3))
    }
  }
}

@MainActor final class MediaImport: ObservableObject {
  @Published var choosing = false
  @Published private(set) var total = 0
  @Published private(set) var completed = 0
  @Published var problem: String?
  private var work: Task<Void, Never>?
  var busy: Bool { total > 0 }

  func cancel() {
    work?.cancel()
    work = nil
    total = 0
  }

  func load(
    _ urls: [URL], into studio: Studio, libraryOnly: Bool = false, imported: @escaping () -> Void
  ) {
    load(
      inputs: urls.map(ImportBatch.Input.file), into: studio, libraryOnly: libraryOnly,
      imported: imported)
  }

  func load(
    inputs: [ImportBatch.Input], into studio: Studio, libraryOnly: Bool = false,
    imported: @escaping () -> Void
  ) {
    guard !busy, !inputs.isEmpty else { return }
    total = inputs.count
    completed = 0
    studio.playing = false
    let startingRevision = studio.revision
    let startingProject = studio.projectID
    work = Task { [weak self] in
      guard let self else { return }
      defer {
        if !Task.isCancelled {
          self.total = 0
          self.work = nil
        }
      }
      do {
        let batch = try await ImportBatch.read(inputs: inputs) { [weak self] count in
          await self?.update(count)
        }
        try Task.checkCancellation()
        guard startingProject == studio.projectID, startingRevision == studio.revision else {
          problem = String(
            localized: "The timeline changed during import. Please choose the files again.")
          return
        }
        if !batch.sources.isEmpty {
          try batch.publish(into: studio, libraryOnly: libraryOnly)
          imported()
        }
        if !batch.failures.isEmpty {
          problem =
            batch.failures.prefix(6).joined(separator: "\n")
            + (batch.failures.count > 6 ? "\nAnd \(batch.failures.count - 6) more." : "")
        }
      } catch is CancellationError {
      } catch {
        if !Task.isCancelled { problem = error.localizedDescription }
      }
    }
  }

  private func update(_ count: Int) {
    if !Task.isCancelled { completed = count }
  }
}
