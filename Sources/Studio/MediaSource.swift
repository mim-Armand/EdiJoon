import AVFoundation
import Foundation
import SwiftUI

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
  let name: String
  let asset: AVURLAsset
  let format: VideoFormat?
  var hasVideo: Bool { format != nil }
  let hasAudio: Bool
  let duration: Double
  let waveform = Waveform()
  private let access: FileAccess
  // Keep the enclosing package readable while a decoder or undo entry needs this file.
  private let package: FileAccess?
  var url: URL { access.url }
  var frames: Int64 { frameCount(at: format?.rate ?? .standard) }
  func frameCount(at rate: FrameRate) -> Int64 { max(1, Int64(ceil(duration * rate.fps - 1e-7))) }

  static func == (lhs: MediaSource, rhs: MediaSource) -> Bool { lhs === rhs }
  func hash(into hasher: inout Hasher) { hasher.combine(id) }

  private init(
    _ asset: AVURLAsset, access: FileAccess, duration: Double, format: VideoFormat?, audio: Bool,
    package: FileAccess? = nil
  ) {
    self.package = package
    self.asset = asset
    self.access = access
    self.name = access.url.lastPathComponent
    self.duration = duration
    self.format = format
    self.hasAudio = audio
  }

  /// A byte-for-byte copy has the same tracks, clock and orientation.
  func relocated(to url: URL, in package: FileAccess) -> MediaSource {
    let access = FileAccess(url)
    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    return MediaSource(
      asset, access: access, duration: duration, format: format, audio: hasAudio, package: package)
  }

  static func open(_ url: URL, package: FileAccess? = nil) async throws -> MediaSource {
    guard url.isFileURL else { throw ImportError.notLocal }
    let access = FileAccess(url)
    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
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
    var format: VideoFormat?
    if let track = video.first { format = try await VideoFormat.load(track) }
    return MediaSource(
      asset, access: access, duration: time.seconds, format: format, audio: !audio.isEmpty,
      package: package)
  }
}

enum ImportError: LocalizedError {
  case notLocal, protected, unsupported, tooLong, limit, changedRate
  var errorDescription: String? {
    switch self {
    case .notLocal: "Choose a local movie or audio file."
    case .protected: "Protected media can’t be edited."
    case .unsupported: "This file has no playable, editable audio or video."
    case .tooLong: "Choose a file shorter than 24 hours."
    case .changedRate:
      "The audio edits won’t fit at this video’s frame rate. Check for very short cuts or a timeline over 24 hours."
    case .limit: "The import would exceed the 24-hour or 4,096-clip project limit."
    }
  }
}

struct ImportBatch: Sendable {
  var sources: [MediaSource] = []
  var failures: [String] = []

  /// File providers and decoders have finite resources. Open at most
  /// three files concurrently and restore the user's chosen order.
  static func read(_ urls: [URL], progress: @escaping @Sendable (Int) async -> Void) async throws
    -> Self
  {
    guard urls.count <= 4096 else { throw ImportError.limit }
    typealias Entry = (Int, MediaSource?, String?)
    return try await withThrowingTaskGroup(of: Entry.self) { group in
      func probe(_ i: Int) async throws -> Entry {
        try Task.checkCancellation()
        do {
          let media = try await MediaSource.open(urls[i])
          return (i, media, nil)
        } catch is CancellationError {
          throw CancellationError()
        } catch {
          return (i, nil, "\(urls[i].lastPathComponent) — \(error.localizedDescription)")
        }
      }
      let parallelism = min(3, urls.count)
      for i in 0..<parallelism { group.addTask { try await probe(i) } }
      var results = [Entry]()
      while let result = try await group.next() {
        try Task.checkCancellation()
        results.append(result)
        await progress(results.count)
        let i = results.count + parallelism - 1
        if i < urls.count { group.addTask { try await probe(i) } }
      }
      results.sort { $0.0 < $1.0 }
      return Self(sources: results.compactMap(\.1), failures: results.compactMap(\.2))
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

  func load(_ urls: [URL], into studio: Studio, imported: @escaping () -> Void) {
    guard !busy, !urls.isEmpty else { return }
    total = urls.count
    completed = 0
    studio.playing = false
    let startingRevision = studio.revision
    work = Task { [weak self] in
      guard let self else { return }
      defer {
        if !Task.isCancelled {
          self.total = 0
          self.work = nil
        }
      }
      do {
        let batch = try await ImportBatch.read(urls) { [weak self] count in
          await self?.update(count)
        }
        try Task.checkCancellation()
        guard startingRevision == studio.revision else {
          problem = "The timeline changed during import. Please choose the files again."
          return
        }
        if !batch.sources.isEmpty {
          try studio.importMedia(batch.sources)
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
