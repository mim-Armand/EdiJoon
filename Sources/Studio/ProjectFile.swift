import CoreMedia
import Foundation

/// Freeze the edit on the UI thread. File access, bookmark resolution and
/// serialization run on the generic executor before the workspace is replaced.
struct ProjectSnapshot: Sendable {
  let clips: [Clip]
  let format: VideoFormat?
  let playhead: Int
  let selected: Int
  let unmuteGains: [Double]
  var marks: [Int: Set<Int>] = [:]
  var thumbnailFrame: Int?
}

struct ProjectMetadata: Sendable, Equatable {
  let modified: Date?
  let duration: Double?
}

struct MissingMedia: LocalizedError {
  let id: Int
  let name: String
  var rejected: String? = nil
  var errorDescription: String? {
    if let rejected {
      return
        "“\(rejected)” couldn’t replace “\(name)”. Choose a readable file with the same audio and video tracks and at least the original duration."
    }
    return
      "Locate “\(name)” to reopen this project. Choose the original file or a compatible replacement."
  }
}

enum ProjectFile {
  private enum Failure: LocalizedError {
    case invalid, unsupportedVersion, tooLarge
    var errorDescription: String? {
      switch self {
      case .invalid: "This file doesn’t contain a valid EdiJoon edit."
      case .unsupportedVersion: "This version of EdiJoon can’t read that project version."
      case .tooLarge: "This project file exceeds the 64 MB limit."
      }
    }
  }

  private static let byteLimit = 64 * 1024 * 1024
  private static let firstSource = Studio.reel.count

  /// Saving stores one reference per source, even when an edit contains
  /// hundreds of cuts from it. A bookmark follows moves on the same device.
  private struct Reference: Codable, Equatable {
    let name: String
    let bookmark: Data?
    let photoImportID: UUID?
    let assetID: UUID?
    let bytes: Int?
    let frames: Int64
    let video: VideoFormat?
    let audio: Bool

    init(_ media: MediaSource, rate: FrameRate, asset: PortableProject.Asset?) {
      name = media.name
      assetID = asset?.id
      photoImportID = asset == nil ? PhotoImport.identifier(for: media.url) : nil
      bytes = asset?.bytes ?? (try? media.url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
      frames = media.frameCount(at: rate)
      video = media.format
      audio = media.hasAudio
      if asset != nil {
        // A portable document must not disclose local URLs or access grants.
        bookmark = nil
        return
      }
      #if os(macOS)
        let scoped = try? media.url.bookmarkData(
          options: [
            .withSecurityScope, .securityScopeAllowOnlyReadAccess,
          ], includingResourceValuesForKeys: nil, relativeTo: nil)
        bookmark = scoped ?? (try? media.url.bookmarkData())
      #else
        bookmark = try? media.url.bookmarkData(
          options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
      #endif
    }

    private func resolveBookmark() -> URL? {
      guard let bookmark else { return nil }
      var stale = false
      let options: URL.BookmarkResolutionOptions = [
        .withoutUI, .withoutMounting, .withoutImplicitStartAccessing,
      ]
      #if os(macOS)
        if let url = try? URL(
          resolvingBookmarkData: bookmark, options: options.union(.withSecurityScope),
          relativeTo: nil, bookmarkDataIsStale: &stale)
        {
          return url
        }
      #endif
      return try? URL(
        resolvingBookmarkData: bookmark, options: options, relativeTo: nil,
        bookmarkDataIsStale: &stale)
    }

    func open(
      in folder: URL?, id: Int, replacement: URL?, rate: FrameRate, package: FileAccess?,
      preview: Bool = false
    )
      async throws
      -> MediaSource
    {
      // Never accept an absolute path or directory traversal from the JSON.
      // A project and its original footage can travel in the same folder.
      let candidates: [URL]
      if let replacement {
        candidates = [replacement]
      } else if let assetID, let folder {
        candidates = try [PortableProject.embeddedFile(in: folder, id: assetID, name: name)]
          .compactMap { $0 }
      } else if let photoImportID {
        candidates = [PhotoImport.file(photoImportID, named: name), resolveBookmark()]
          .compactMap { $0 }
      } else {
        candidates = [resolveBookmark(), folder?.appendingPathComponent(name, isDirectory: false)]
          .compactMap { $0 }
      }
      for url in candidates where ProjectFile.isLocal(url) {
        try Task.checkCancellation()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if preview && !ProjectFile.availableForPreview(url) { continue }
        guard
          let info = try? url.resourceValues(
            forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .volumeIsLocalKey]),
          info.isRegularFile == true, info.isSymbolicLink != true,
          // Locate can explicitly select an imported file on a mounted network share.
          ProjectFile.acceptsVolume(
            isLocal: info.volumeIsLocal, explicitlyChosen: replacement != nil || assetID != nil)
        else { continue }
        // Don't silently substitute unrelated footage with a matching name.
        if replacement == nil, let bytes, info.fileSize != bytes { continue }
        guard let media = try? await MediaSource.open(url, package: package),
          media.hasAudio == audio, media.hasVideo == (video != nil),
          media.frameCount(at: rate) >= frames
        else { continue }
        if replacement == nil && (video != media.format || media.frameCount(at: rate) != frames) {
          continue
        }
        return media
      }
      try Task.checkCancellation()
      throw MissingMedia(id: id, name: name, rejected: replacement?.lastPathComponent)
    }
  }

  /// Use integer frame boundaries throughout the archive. Fractional project
  /// rates therefore survive repeated save and reopen cycles without drift.
  private struct Edit: Codable {
    let id: Int
    let source: Int
    let start: Int
    let frames: Int
    let position: Int
    let layer: Int
    let look: Int32
    let gain: Double
    let unmuteGain: Double
    let fadeIn: Int?
    let fadeOut: Int?
    let crossfade: Int?

    var hasFades: Bool { fadeIn != nil || fadeOut != nil || crossfade != nil }
  }

  private struct Archive: Codable {
    let version: Int
    let format: VideoFormat?
    let playhead: Int
    let selected: Int
    let media: [Reference]
    let clips: [Edit]
    let marks: [Int: [Int]]
    var thumbnailFrame: Int?

    /// Use the last edit boundary across all tracks, including gaps and audio tails.
    var frameCount: Int { clips.reduce(0) { max($0, $1.position + $1.frames) } }

    private func length(of source: Int) throws -> Int {
      if media.isEmpty {
        guard Studio.reel.indices.contains(source) else { throw Failure.invalid }
        return 150
      }
      guard (firstSource..<(firstSource + media.count)).contains(source) else {
        throw Failure.invalid
      }
      return Int(media[source - firstSource].frames)
    }

    /// Validate the entire edit before opening referenced files or handing
    /// values to the C++ timeline. Subtract before comparing to avoid overflow.
    func validate(portable: Bool) throws {
      let baseVersion = portable ? 2 : 1
      guard version == baseVersion || version == baseVersion + 2 else {
        throw Failure.unsupportedVersion
      }
      guard (1...4096).contains(clips.count), media.count <= clips.count,
        selected == -1 || clips.indices.contains(selected),
        format?.isValid != false, !media.isEmpty || format == nil
      else { throw Failure.invalid }
      let rate = format?.rate ?? .standard
      let limit = rate.frameLimit
      var assets = [UUID: Reference]()
      for file in media {
        guard (file.assetID != nil) == portable,
          !portable || (file.bookmark == nil && file.photoImportID == nil && (file.bytes ?? 0) > 0),
          !file.name.isEmpty, file.name.utf8.count <= 1024,
          ![".", ".."].contains(file.name), !file.name.contains("/"), !file.name.contains("\0"),
          file.frames > 0, file.frames <= Int64(limit),
          file.video?.isValid != false, file.video == nil || format != nil,
          file.video != nil || file.audio
        else { throw Failure.invalid }
        if let id = file.assetID {
          // Several timeline sources may share one asset, but never claim
          // different filenames or track metadata for the same identity.
          if let original = assets[id], original != file { throw Failure.invalid }
          assets[id] = file
        }
      }
      var ids = Set<Int>()
      var used = Set<Int>()
      var ends = [0, 0]
      var incoming = [0, 0]
      var tails = [0, 0]
      for edit in clips.sorted(by: { $0.position < $1.position }) {
        guard (1...Int(UInt32.max)).contains(edit.id), ids.insert(edit.id).inserted,
          VideoLook(rawValue: edit.look) != nil, (0...2).contains(edit.gain),
          edit.unmuteGain > 0, edit.unmuteGain <= 2, ends.indices.contains(edit.layer),
          edit.frames > 0, edit.frames <= limit, edit.position >= ends[edit.layer],
          edit.position <= limit - edit.frames, edit.start >= 0
        else { throw Failure.invalid }
        let sourceFrames = try length(of: edit.source)
        used.insert(edit.source)
        guard edit.start <= sourceFrames - edit.frames else { throw Failure.invalid }
        let layer = edit.layer
        let fadeIn = edit.fadeIn ?? 0
        let fadeOut = edit.fadeOut ?? 0
        let crossfade = edit.crossfade ?? 0
        if edit.hasFades || incoming[layer] > 0 {
          let valid = 0...edit.frames
          guard version > baseVersion, media.isEmpty || media[edit.source - firstSource].audio,
            valid.contains(fadeIn), valid.contains(fadeOut), valid.contains(crossfade),
            fadeIn + fadeOut + crossfade + incoming[layer] <= edit.frames,
            crossfade == 0 || fadeOut == 0,
            incoming[layer] == 0
              || (fadeIn == 0 && ends[layer] == edit.position
                && incoming[layer] <= tails[layer] + edit.start)
          else { throw Failure.invalid }
        }
        incoming[layer] = crossfade
        tails[layer] = sourceFrames - edit.start - edit.frames
        ends[edit.layer] = edit.position + edit.frames
      }
      guard incoming.allSatisfy({ $0 == 0 }), media.isEmpty || used.count == media.count, playhead >= 0,
        playhead < max(ends[0], ends[1])
      else { throw Failure.invalid }
      if let thumbnailFrame, !(0..<max(ends[0], ends[1])).contains(thumbnailFrame) {
        throw Failure.invalid
      }
      var markCount = 0
      for (source, frames) in marks {
        let sourceFrames = try length(of: source)
        markCount += frames.count
        guard used.contains(source), markCount <= 1_000_000, frames.count <= sourceFrames,
          frames.allSatisfy({ (0..<sourceFrames).contains($0) }),
          Set(frames).count == frames.count
        else { throw Failure.invalid }
      }
    }
  }

  static func encode(_ snapshot: ProjectSnapshot) async throws -> Data {
    try encode(snapshot, assets: nil)
  }

  private static func encode(_ snapshot: ProjectSnapshot, assets: [UUID: PortableProject.Asset]?)
    throws -> Data
  {
    guard snapshot.clips.count == snapshot.unmuteGains.count,
      (1...4096).contains(snapshot.clips.count), snapshot.format?.isValid != false
    else { throw Failure.invalid }
    let rate = snapshot.format?.rate ?? .standard
    var ids: [Int: Int] = [:]
    var originals: [Int: MediaSource] = [:]
    var references: [Reference] = []
    var edits: [Edit] = []
    for (i, clip) in snapshot.clips.enumerated() {
      try Task.checkCancellation()
      guard clip.rate == rate, (clip.media == nil) == (snapshot.clips.first?.media == nil),
        clip.duration.isFinite, clip.duration > 0, clip.duration <= 86400 + 1 / rate.fps,
        clip.sourceStart.isFinite, (0...86400).contains(clip.sourceStart)
      else { throw Failure.invalid }
      if let source = clip.media {
        guard originals[clip.art] == nil || originals[clip.art] === source else {
          throw Failure.invalid
        }
        // Compact historical IDs so a file cannot force sparse allocations
        // in the registry used by undo and clipboard retention.
        if ids[clip.art] == nil {
          originals[clip.art] = source
          ids[clip.art] = firstSource + references.count
          let asset = assets?[source.id]
          guard assets == nil || asset != nil else { throw Failure.invalid }
          references.append(Reference(source, rate: rate, asset: asset))
        }
      } else {
        ids[clip.art] = clip.art
      }
      edits.append(
        Edit(
          id: clip.id, source: ids[clip.art] ?? clip.art, start: clip.sourceOffset,
          frames: clip.frames, position: clip.position, layer: clip.layer, look: clip.look.rawValue,
          gain: clip.gain, unmuteGain: snapshot.unmuteGains[i],
          fadeIn: clip.fadeIn == 0 ? nil : clip.fadeIn,
          fadeOut: clip.fadeOut == 0 ? nil : clip.fadeOut,
          crossfade: clip.crossfade == 0 ? nil : clip.crossfade))
    }
    var marks = [Int: [Int]]()
    for (source, positions) in snapshot.marks where !positions.isEmpty {
      if let id = ids[source] { marks[id] = positions.sorted() }
    }
    // Keep plain edits compatible. Older apps must reject documents with
    // ramps instead of silently discarding them on the next autosave.
    let version = (assets == nil ? 1 : 2) + (edits.contains(where: \.hasFades) ? 2 : 0)
    var archive = Archive(
      version: version, format: snapshot.format, playhead: snapshot.playhead,
      selected: snapshot.selected,
      media: references, clips: edits, marks: marks)
    try archive.validate(portable: assets != nil)
    if let frame = snapshot.thumbnailFrame {
      // Edits can shorten the project or leave a gap at a previously chosen time.
      archive.thumbnailFrame = ThumbnailIndex(archive).pick(frame).frame
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(archive)
    guard data.count <= byteLimit else { throw Failure.tooLarge }
    return data
  }

  static func acceptsVolume(isLocal: Bool?, explicitlyChosen: Bool) -> Bool {
    explicitlyChosen || isLocal != false
  }

  private static func isLocal(_ url: URL) -> Bool {
    url.isFileURL && (url.host?.isEmpty != false || url.host == "localhost")
  }

  static func manifestData(_ url: URL) throws -> Data {
    // Reusing a URL after an atomic save can return the previous file's cached size.
    var fresh = url
    fresh.removeAllCachedResourceValues()
    let info = try fresh.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
    guard info.isRegularFile == true else { throw Failure.invalid }
    guard (info.fileSize ?? 0) <= byteLimit else { throw Failure.tooLarge }
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    let data = try handle.read(upToCount: min(byteLimit, info.fileSize ?? byteLimit) + 1) ?? Data()
    guard data.count <= byteLimit else { throw Failure.tooLarge }
    return data
  }

  private static func decode(_ data: Data, portable: Bool) throws -> Archive {
    guard data.count <= byteLimit else { throw Failure.tooLarge }
    guard let archive = try? JSONDecoder().decode(Archive.self, from: data) else {
      throw Failure.invalid
    }
    try archive.validate(portable: portable)
    return archive
  }

  static func validateManifest(_ data: Data, portable: Bool) throws {
    _ = try decode(data, portable: portable)
  }

  static func manifestURL(_ url: URL) -> URL {
    PortableProject.isPackage(url)
      ? url.appendingPathComponent("Project.json", isDirectory: false) : url
  }

  @discardableResult
  static func savePortable(
    _ snapshot: ProjectSnapshot, to url: URL, updating: Bool, expectedManifest: Data? = nil,
    progress: @escaping @Sendable (Double) async -> Void = { _ in }
  ) async throws -> Data {
    try Task.checkCancellation()
    guard isLocal(url), PortableProject.isPackage(url) else { throw Failure.invalid }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    // Keep the source file grants alive until the last original has been copied.
    defer { withExtendedLifetime(snapshot) {} }
    let previous: Data?
    if updating {
      try PortableProject.validateLayout(url)
      let current = try manifestData(manifestURL(url))
      guard expectedManifest == nil || current == expectedManifest else {
        throw PortableProject.Failure.changed
      }
      _ = try decode(current, portable: true)
      previous = current
    } else {
      try PortableProject.validateNewDestination(url)
      previous = nil
    }
    let plan = try PortableProject(snapshot, updating: updating ? url : nil)
    let data = try encode(snapshot, assets: plan.assets)
    try await plan.write(data, to: url, replacing: previous, progress: progress)
    return data
  }

  /// Rebind only newly collected sources. The original edit IDs, the C++
  /// history, and any further edits during the background copy stay intact.
  static func relocations(_ snapshot: ProjectSnapshot, manifest: Data, to root: URL) async throws
    -> [UUID: MediaSource]
  {
    guard root.isPortableProject else { return [:] }
    let mediaPath = root.appendingPathComponent("Media").standardizedFileURL.path
    let external = Set(
      snapshot.clips.compactMap(\.media).filter {
        $0.url.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.path
          != mediaPath
      })
    guard !external.isEmpty else { return [:] }
    let access = FileAccess(root)
    try PortableProject.validateLayout(root)
    let archive = try decode(manifest, portable: true)
    var result = [UUID: MediaSource]()
    var files = [UUID: MediaSource]()
    for (old, edit) in zip(snapshot.clips, archive.clips) {
      guard let source = old.media, external.contains(source), result[source.id] == nil else {
        continue
      }
      let reference = archive.media[edit.source - firstSource]
      guard edit.id == old.id, let id = reference.assetID else { throw Failure.invalid }
      if let shared = files[id] {
        result[source.id] = shared
        continue
      }
      guard let file = try PortableProject.embeddedFile(in: root, id: id, name: reference.name)
      else {
        throw Failure.invalid
      }
      let local = source.relocated(to: file, in: access)
      result[source.id] = local
      files[id] = local
    }
    return result
  }

  static func read(_ url: URL, replacements: [Int: URL] = [:]) async throws -> ProjectSnapshot {
    try await readVersioned(url, replacements: replacements).snapshot
  }

  // A tile must never request a cloud download just because it scrolled into view.
  private static func availableForPreview(_ url: URL) -> Bool {
    guard
      let info = try? url.resourceValues(forKeys: [
        .volumeIsLocalKey, .ubiquitousItemDownloadingStatusKey,
      ])
    else { return false }
    return info.volumeIsLocal != false && info.ubiquitousItemDownloadingStatus != .notDownloaded
  }

  /// Edits on a layer never overlap. Search just the two neighbors on each
  /// layer while dragging, including when the requested frame lies in a gap.
  private struct ThumbnailIndex: Sendable {
    let kind: ProjectThumbnail.Kind
    let frameCount: Int
    private let lanes: [[Edit]]

    init(_ archive: Archive) {
      frameCount = archive.frameCount
      let sample = archive.media.isEmpty
      let video = archive.clips.filter {
        sample || archive.media[$0.source - firstSource].video != nil
      }
      kind = sample ? .sample : video.isEmpty ? .audio : .video
      let candidates = video.isEmpty ? archive.clips : video
      lanes = (0...1).map { layer in
        candidates.filter { $0.layer == layer }.sorted { $0.position < $1.position }
      }
    }

    /// Prefer V2 at overlaps. A frame step favors the next cut in the
    /// requested direction, so either side of a gap can be reached in one tap.
    func pick(_ requested: Int, direction: Int = 0) -> (edit: Edit, frame: Int) {
      let target = max(0, min(requested, frameCount - 1))
      var best: (edit: Edit, frame: Int)?
      var rank = (Int.max, Int.max, Int.max)
      for lane in lanes {
        var lo = 0
        var hi = lane.count
        while lo < hi {
          let mid = (lo + hi) / 2
          if lane[mid].position <= target { lo = mid + 1 } else { hi = mid }
        }
        for i in (lo - 1)...lo where lane.indices.contains(i) {
          let edit = lane[i]
          let frame = min(max(target, edit.position), edit.position + edit.frames - 1)
          let behind = direction > 0 && frame < target || direction < 0 && frame > target
          let score = (behind ? 1 : 0, abs(target - frame), -edit.layer)
          if score < rank {
            best = (edit, frame)
            rank = score
          }
        }
      }
      // Only validated archives reach this index, with at least one eligible cut.
      return best!
    }
  }

  /// The gallery and picker share exact frame selection and rendering. Keep
  /// a small working set of recordings while scrubbing, with one open request
  /// per source even when several filmstrip tiles arrive together.
  actor ThumbnailSession {
    private let manifest: Data
    private let archive: Archive
    private let access: FileAccess
    private let portable: Bool
    private nonisolated let index: ThumbnailIndex
    private let audio = ProjectThumbnail.AudioReader()
    private var recordings: [(id: Int, source: MediaSource?)] = []
    private var opening = Set<Int>()
    private var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]

    nonisolated let rate: FrameRate
    nonisolated let automaticFrame: Int
    nonisolated let customFrame: Int?
    nonisolated var frameCount: Int { index.frameCount }
    nonisolated var kind: ProjectThumbnail.Kind { index.kind }
    nonisolated var initialFrame: Int { customFrame ?? automaticFrame }

    fileprivate init(access: FileAccess, manifest: Data) throws {
      let portable = PortableProject.isPackage(access.url)
      if portable { try PortableProject.validateLayout(access.url) }
      let archive = try decode(manifest, portable: portable)
      let index = ThumbnailIndex(archive)
      self.access = access
      self.portable = portable
      self.manifest = manifest
      self.archive = archive
      self.index = index
      rate = archive.format?.rate ?? .standard
      automaticFrame = index.pick(archive.playhead).frame
      customFrame = archive.thumbnailFrame.map { index.pick($0).frame }
    }

    nonisolated func nearestFrame(_ frame: Int) -> Int { index.pick(frame).frame }

    nonisolated func step(from frame: Int, by delta: Int) -> Int {
      let target = nearestFrame(frame) + min(frameCount, max(-frameCount, delta))
      return index.pick(target, direction: delta).frame
    }

    private func cancelWait(_ token: UUID) {
      waiting.removeValue(forKey: token)?.resume()
    }

    private func recording(_ id: Int) async throws -> MediaSource? {
      // Decode one filmstrip source alongside one live scrub. The caller's
      // structured task owns the open, so leaving the picker cancels it.
      while true {
        try Task.checkCancellation()
        if let cached = recordings.first(where: { $0.id == id }) { return cached.source }
        if opening.count < 2 && opening.insert(id).inserted { break }
        let token = UUID()
        await withTaskCancellationHandler {
          await withCheckedContinuation { waiting[token] = $0 }
        } onCancel: {
          Task { await self.cancelWait(token) }
        }
      }
      defer {
        opening.remove(id)
        let blocked = waiting.values
        waiting.removeAll()
        for turn in blocked { turn.resume() }
      }
      let reference = archive.media[id - firstSource]
      let matches = archive.media.lazy.filter {
        $0.name.lowercased() == reference.name.lowercased()
      }
      let sibling = matches.prefix(2).count == 1 ? access.url.deletingLastPathComponent() : nil
      let folder = portable ? access.url : sibling
      let source: MediaSource?
      do {
        source = try await reference.open(
          in: folder, id: id, replacement: nil, rate: rate,
          package: portable ? access : nil, preview: true)
      } catch is MissingMedia {
        source = nil
      }
      try Task.checkCancellation()
      if recordings.count == 8 { recordings.removeFirst() }
      recordings.append((id, source))
      return source
    }

    fileprivate func input(at target: Int, markPosition: Bool) async throws
      -> ProjectThumbnail.Input
    {
      try Task.checkCancellation()
      let (edit, frame) = index.pick(target)
      let media = kind == .sample ? nil : try await recording(edit.source)
      try Task.checkCancellation()
      return ProjectThumbnail.Input(
        kind: kind, duration: rate.time(frameCount).seconds, art: edit.source,
        frame: edit.start + frame - edit.position,
        range: edit.start..<(edit.start + edit.frames),
        rate: rate, look: VideoLook(rawValue: edit.look) ?? .original, media: media,
        markPosition: markPosition)
    }

    func preview(at frame: Int, markPosition: Bool = true) async throws -> ProjectThumbnail {
      let source = try await input(at: frame, markPosition: markPosition)
      return try await ProjectThumbnail.render(source, audio: audio)
    }

    /// Patch only the chosen frame. Do not regenerate bookmarks, move the
    /// playhead, repackage footage, or drop fields added by newer versions.
    func data(selecting frame: Int?) async throws -> Data {
      try Task.checkCancellation()
      let selected = frame.map(nearestFrame)
      if selected == archive.thumbnailFrame { return manifest }
      guard var fields = try JSONSerialization.jsonObject(with: manifest) as? [String: Any] else {
        throw Failure.invalid
      }
      if let selected {
        fields["thumbnailFrame"] = selected
      } else {
        fields.removeValue(forKey: "thumbnailFrame")
      }
      let updated = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
      try Task.checkCancellation()
      try validateManifest(updated, portable: portable)
      return updated
    }
  }

  static func thumbnailSession(_ url: URL, manifest: Data) async throws -> ThumbnailSession {
    try Task.checkCancellation()
    guard isLocal(url) else { throw Failure.invalid }
    return try ThumbnailSession(access: FileAccess(url), manifest: manifest)
  }

  private static func previewManifest(_ root: URL) throws -> URL {
    var url = root
    url.removeAllCachedResourceValues()
    guard availableForPreview(url) else { throw Failure.invalid }
    let manifest = manifestURL(url)
    if PortableProject.isPackage(url) {
      try PortableProject.validateLayout(url)
      guard availableForPreview(manifest) else { throw Failure.invalid }
    }
    return manifest
  }

  /// Sorting must never resolve media bookmarks, open recordings or download media.
  /// A damaged edit can still be sorted by its manifest's modification date.
  static func metadata(_ url: URL, includeDuration: Bool) async throws -> ProjectMetadata {
    try Task.checkCancellation()
    guard isLocal(url), url.isEdiJoonProject else { throw Failure.invalid }
    let access = FileAccess(url)
    defer { withExtendedLifetime(access) {} }
    let manifest = try previewManifest(url)
    let attributes = try FileManager.default.attributesOfItem(atPath: manifest.path)
    guard attributes[.type] as? FileAttributeType == .typeRegular else { throw Failure.invalid }
    let modified = attributes[.modificationDate] as? Date
    try Task.checkCancellation()
    var duration: Double?
    if includeDuration,
      let archive = try? decode(manifestData(manifest), portable: PortableProject.isPackage(url))
    {
      duration = (archive.format?.rate ?? .standard).time(archive.frameCount).seconds
    }
    try Task.checkCancellation()
    return ProjectMetadata(modified: modified, duration: duration)
  }

  static func thumbnailInput(_ url: URL) async throws -> ProjectThumbnail.Input {
    try Task.checkCancellation()
    guard isLocal(url) else { throw Failure.invalid }
    let access = FileAccess(url)
    let manifest = try previewManifest(url)
    let session = try ThumbnailSession(access: access, manifest: manifestData(manifest))
    return try await session.input(
      at: session.initialFrame, markPosition: session.customFrame != nil)
  }

  static func readVersioned(_ url: URL, replacements: [Int: URL] = [:]) async throws
    -> (snapshot: ProjectSnapshot, manifest: Data)
  {
    try Task.checkCancellation()
    guard isLocal(url) else { throw Failure.invalid }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let portable = PortableProject.isPackage(url)
    let package = portable ? FileAccess(url) : nil
    if portable { try PortableProject.validateLayout(url) }
    let manifest = try manifestData(manifestURL(url))
    let archive = try decode(manifest, portable: portable)
    let rate = archive.format?.rate ?? .standard
    // Equal-duration recordings can have identical metadata and file sizes.
    // When several sources share a name, only bookmarks or Locate can disambiguate.
    let folder = url.deletingLastPathComponent()
    let nameCounts = archive.media.reduce(into: [String: Int]()) { counts, reference in
      counts[reference.name.lowercased(), default: 0] += 1
    }
    var media: [Int: MediaSource] = [:]
    var embedded: [UUID: MediaSource] = [:]
    for (index, reference) in archive.media.enumerated() {
      try Task.checkCancellation()
      let id = firstSource + index
      if let assetID = reference.assetID, let opened = embedded[assetID] {
        media[id] = opened
        continue
      }
      let uniqueName = nameCounts[reference.name.lowercased()] == 1
      let directory = portable ? url : (uniqueName ? folder : nil)
      let opened = try await reference.open(
        in: directory, id: id, replacement: replacements[id], rate: rate, package: package)
      media[id] = opened
      if let assetID = reference.assetID { embedded[assetID] = opened }
    }
    try Task.checkCancellation()
    let clips = archive.clips.map { edit in
      let source = media[edit.source]
      return Clip(
        id: edit.id, art: edit.source, title: source?.name ?? Studio.reel[edit.source],
        duration: Double(edit.frames) / rate.fps, gain: edit.gain,
        sourceStart: Double(edit.start) / rate.fps, position: edit.position, layer: edit.layer,
        look: VideoLook(rawValue: edit.look) ?? .original,
        sourceFrames: source?.frameCount(at: rate) ?? 150, media: source, rate: rate,
        fadeIn: edit.fadeIn ?? 0, fadeOut: edit.fadeOut ?? 0, crossfade: edit.crossfade ?? 0)
    }
    let snapshot = ProjectSnapshot(
      clips: clips, format: archive.format, playhead: archive.playhead, selected: archive.selected,
      unmuteGains: archive.clips.map(\.unmuteGain), marks: archive.marks.mapValues { Set($0) },
      thumbnailFrame: archive.thumbnailFrame)
    return (snapshot, manifest)
  }
}
