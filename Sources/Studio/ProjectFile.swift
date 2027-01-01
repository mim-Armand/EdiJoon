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
  var editing = EditingState()
  var library: [Int: MediaSource] = [:]

  var allMedia: [Int: MediaSource] {
    clips.reduce(into: library) { result, clip in
      if let media = clip.media { result[clip.art] = media }
    }
  }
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
    case invalid, unsupportedVersion, tooLarge, incompletePackage, emptyTimeline, durationMismatch
    var errorDescription: String? {
      switch self {
      case .invalid: String(localized: "This file doesn’t contain a valid EdiJoon edit.")
      case .unsupportedVersion:
        String(
          localized:
            "This project uses features this version of EdiJoon can’t read. Open it in a newer version. Your original is unchanged."
        )
      case .incompletePackage:
        String(
          localized: "Relink missing files before collecting media into a new portable project.")
      case .emptyTimeline: String(localized: "Add a clip before choosing a project thumbnail.")
      case .durationMismatch:
        String(
          localized:
            "Choose a file with the same duration as the offline original so trims and sync stay in place."
        )
      case .tooLarge: String(localized: "This project file exceeds the 64 MB limit.")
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
    var frames: Int64
    // Preserve the fractional last frame so changing an offline project's
    // frame rate still yields the same source bounds as the original file.
    let seconds: Double?
    let video: VideoFormat?
    let audio: Bool
    let still: Bool?

    init(_ media: MediaSource, rate: FrameRate, asset: PortableProject.Asset?) {
      name = media.name
      assetID = asset?.id
      photoImportID = asset == nil ? PhotoImport.identifier(for: media.url) : nil
      bytes = asset?.bytes ?? (try? media.url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
      frames = media.frameCount(at: rate)
      seconds = media.duration
      video = media.format
      audio = media.hasAudio
      still = media.isStill ? true : nil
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

    func resolveBookmark() -> URL? {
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
      preview: Bool = false, required: [FrameRate: Int] = [:]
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
          media.isStill == (still == true),
          media.frameCount(at: rate) >= frames,
          required.allSatisfy({ media.frameCount(at: $0.key) >= $0.value })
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
    var editing: EditingState?
    private(set) var colorTables: [PictureCube]? = nil

    // Keep a single copy of each LUT across cuts, including after repeated splits.
    // Packing is confined to this disposable archive. In memory each clip owns
    // normal value settings sharing the Data storage of its table.
    mutating func mapTables(_ action: (inout SpecialistPicture) throws -> Void) throws {
      func map(_ items: inout [Int: ClipOptions]) throws {
        for key in items.keys.sorted() {
          guard var value = items[key]?.picture.specialist else { continue }
          try action(&value)
          items[key]?.picture.specialist = value
        }
      }
      guard editing != nil else { return }
      try map(&editing!.items)
      if let count = editing?.sequences?.count {
        for i in 0..<count { try map(&editing!.sequences![i].items) }
      }
    }
    mutating func packTables() throws {
      var ids = [PictureCube: Int]()
      var records = [PictureCube]()
      var total = 0
      try mapTables { settings in
        guard let table = settings.lut else { return }
        if ids[table] == nil {
          total += table.samples.count
          guard total <= byteLimit * 3 / 4 else { throw Failure.tooLarge }
          ids[table] = records.count
          records.append(table)
        }
        settings.lutIndex = ids[table]
        settings.lut = nil
      }
      colorTables = records.isEmpty ? nil : records
    }
    mutating func resolveTables() throws {
      let records = colorTables ?? []
      guard records.allSatisfy(\.isValid), records.isEmpty || version == 9 || version == 10 else {
        throw Failure.invalid
      }
      var used = Set<Int>()
      try mapTables { settings in
        if let i = settings.lutIndex {
          guard settings.lut == nil, records.indices.contains(i) else { throw Failure.invalid }
          settings.lut = records[i]
          settings.lutIndex = nil
          used.insert(i)
        }
      }
      guard used.count == records.count else { throw Failure.invalid }
      colorTables = nil
    }

    /// Use the last edit boundary across all tracks, including gaps and audio tails.
    var frameCount: Int { clips.reduce(0) { max($0, $1.position + $1.frames) } }

    func recording(_ source: Int) throws -> Reference {
      guard (firstSource..<(firstSource + media.count)).contains(source) else {
        throw Failure.invalid
      }
      return media[source - firstSource]
    }

    private func length(of source: Int) throws -> Int {
      if media.isEmpty {
        guard Studio.reel.indices.contains(source) else { throw Failure.invalid }
        return Int(ceil(5 * (format?.rate ?? .standard).fps - 1e-7))
      }
      return Int(try recording(source).frames)
    }

    /// Validate the entire edit before opening referenced files or handing
    /// values to the C++ timeline. Subtract before comparing to avoid overflow.
    func validate(portable: Bool) throws {
      let baseVersion = portable ? 2 : 1
      let extended =
        version == baseVersion + 4 || version == baseVersion + 6 || version == baseVersion + 8
      guard version == baseVersion || version == baseVersion + 2 || extended else {
        throw Failure.unsupportedVersion
      }
      guard (editing != nil) == extended, clips.count <= 4096,
        extended || (!clips.isEmpty && media.count <= clips.count), media.count <= 4096,
        selected == -1 || clips.indices.contains(selected),
        format?.isValid != false, extended || !media.isEmpty || format == nil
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
          file.video?.isValid != false, file.video == nil || format != nil || extended,
          file.still == nil || (extended && file.video != nil && !file.audio),
          file.video != nil || file.audio
        else { throw Failure.invalid }
        if let seconds = file.seconds {
          guard seconds > 0, seconds <= 86_400,
            file.still == true || max(1, Int64(ceil(seconds * rate.fps - 1e-7))) == file.frames
          else { throw Failure.invalid }
        }
        if let id = file.assetID {
          // Several timeline sources may share one asset, but never claim
          // different filenames or track metadata for the same identity.
          if let original = assets[id], original != file { throw Failure.invalid }
          assets[id] = file
        }
      }
      var ids = Set<Int>()
      var used = Set<Int>()
      var ends = Array(repeating: 0, count: extended ? 32 : 2)
      var incoming = ends
      var tails = ends
      if let library = editing?.library {
        guard library.count <= media.count else { throw Failure.invalid }
        for source in library {
          guard !media.isEmpty, used.insert(source).inserted else { throw Failure.invalid }
          _ = try length(of: source)
        }
      }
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
        if let editing {
          guard
            editing.accepts(
              id: edit.id, layer: layer,
              video: media.isEmpty || media[edit.source - firstSource].video != nil,
              audio: media.isEmpty || media[edit.source - firstSource].audio,
              requiresAudio: fadeIn != 0 || fadeOut != 0 || crossfade != 0 || incoming[layer] > 0)
          else { throw Failure.invalid }
        }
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
      if let editing, editing.usesCreatorFeatures || editing.needsSpecialistReader {
        guard version == baseVersion + (editing.needsSpecialistReader ? 8 : 6),
          editing.hasValidLinks(active: clips.map(\.source)),
          editing.workshop.links.allSatisfy({ used.contains($0.art) }),
          Set(editing.catalog.cards.keys).isSubset(of: used),
          (editing.notes ?? []).allSatisfy({ $0.clipID.map(ids.contains) ?? true })
        else { throw Failure.invalid }
      }
      try editing?.validateMetadata(ids: ids, rate: rate)
      for cut in editing?.sequences ?? [] {
        let clock = cut.format?.rate ?? .standard
        let cutIDs = Set(cut.clips.map(\.id))
        guard (cut.notes ?? []).allSatisfy({ $0.clipID.map(cutIDs.contains) ?? true }) else {
          throw Failure.invalid
        }
        var options = EditingState()
        cut.fill(&options)
        for c in cut.clips {
          guard used.contains(c.art) else { throw Failure.invalid }
          let file = try recording(c.art)
          let available =
            file.still == true
            ? clock.frameLimit
            : file.seconds.map { max(1, Int(ceil($0 * clock.fps - 1e-7))) } ?? Int(file.frames)
          guard c.offset <= available - c.length,
            options.accepts(
              id: c.id, layer: c.layer, video: file.video != nil, audio: file.audio,
              requiresAudio: c.fadeIn + c.fadeOut + c.crossfade > 0)
          else { throw Failure.invalid }
        }
      }
      let end = ends.max() ?? 0
      guard incoming.allSatisfy({ $0 == 0 }), media.isEmpty || used.count == media.count,
        playhead >= 0,
        playhead < max(1, end)
      else { throw Failure.invalid }
      if let thumbnailFrame, !(0..<end).contains(thumbnailFrame) {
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
      snapshot.clips.count <= 4096, snapshot.format?.isValid != false
    else { throw Failure.invalid }
    let rate = snapshot.format?.rate ?? .standard
    var ids: [Int: Int] = [:]
    var originals: [Int: MediaSource] = [:]
    var references: [Reference] = []
    var edits: [Edit] = []
    func register(_ source: MediaSource, as art: Int) throws {
      guard originals[art] == nil || originals[art] === source, art >= firstSource else {
        throw Failure.invalid
      }
      guard ids[art] == nil else { return }
      originals[art] = source
      ids[art] = firstSource + references.count
      if let serialized = source.offlineReference {
        // An offline edit must retain the original grant, media identity and
        // duration. Never replace the original bookmark with a placeholder URL.
        var reference = try JSONDecoder().decode(Reference.self, from: serialized)
        guard (assets == nil) == (reference.assetID == nil) else {
          throw Failure.incompletePackage
        }
        reference.frames = source.frameCount(at: rate)
        references.append(reference)
      } else {
        let asset = assets?[source.id]
        guard assets == nil || asset != nil else { throw Failure.invalid }
        references.append(Reference(source, rate: rate, asset: asset))
      }
    }
    for (i, clip) in snapshot.clips.enumerated() {
      try Task.checkCancellation()
      guard clip.rate == rate, (clip.media == nil) == (snapshot.clips.first?.media == nil),
        clip.duration.isFinite, clip.duration > 0, clip.duration <= 86400 + 1 / rate.fps,
        clip.sourceStart.isFinite, (0...86400).contains(clip.sourceStart)
      else { throw Failure.invalid }
      if let source = clip.media {
        try register(source, as: clip.art)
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
    var editing = snapshot.editing
    let timelineSources = Set(ids.keys)
    var retained = Set(editing.library)
    for (art, source) in snapshot.library.sorted(by: { $0.key < $1.key }) {
      try register(source, as: art)
      if !timelineSources.contains(art) && retained.insert(art).inserted {
        editing.library.append(art)
      }
    }
    try editing.validate(clips: snapshot.clips, rate: rate)
    editing.library = try editing.library.map {
      guard let index = ids[$0] else { throw Failure.invalid }
      return index
    }
    try editing.remapCreatorMedia(ids)
    var marks = [Int: [Int]]()
    for (source, positions) in snapshot.marks where !positions.isEmpty {
      if let id = ids[source] { marks[id] = positions.sorted() }
    }
    // Keep plain edits compatible. Older apps must reject documents with
    // ramps instead of silently discarding them on the next autosave.
    let extended =
      editing.hasChanges || !editing.library.isEmpty || edits.isEmpty
      || edits.contains { $0.layer > 1 } || references.contains { $0.still == true }
      || (snapshot.format != nil && references.isEmpty)
    let version =
      (assets == nil ? 1 : 2)
      + (editing.needsSpecialistReader
        ? 8
        : editing.usesCreatorFeatures
          ? 6 : extended ? 4 : edits.contains(where: \.hasFades) ? 2 : 0)
    var archive = Archive(
      version: version, format: snapshot.format, playhead: snapshot.playhead,
      selected: snapshot.selected,
      media: references, clips: edits, marks: marks, editing: extended ? editing : nil)
    try archive.validate(portable: assets != nil)
    if let frame = snapshot.thumbnailFrame, !edits.isEmpty {
      // Edits can shorten the project or leave a gap at a previously chosen time.
      archive.thumbnailFrame = ThumbnailIndex(archive).pick(frame).frame
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    try archive.packTables()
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

  private struct Header: Decodable { let version: Int }
  static func version(_ data: Data) throws -> Int {
    guard data.count <= byteLimit else { throw Failure.tooLarge }
    return try JSONDecoder().decode(Header.self, from: data).version
  }
  private static func decode(_ data: Data, portable: Bool) throws -> Archive {
    guard data.count <= byteLimit else { throw Failure.tooLarge }
    guard var archive = try? JSONDecoder().decode(Archive.self, from: data) else {
      if let number = try? version(data), number > 10 { throw Failure.unsupportedVersion }
      throw Failure.invalid
    }
    try archive.resolveTables()
    try archive.validate(portable: portable)
    return archive
  }

  static func validateManifest(_ data: Data, portable: Bool, editingAt url: URL? = nil) throws {
    let archive = try decode(data, portable: portable)
    if let url { try ensurePrivateCopy(archive, at: url) }
  }
  private static func ensurePrivateCopy(_ archive: Archive, at url: URL) throws {
    if let version = archive.editing?.workshop.origin?.version,
      UUID(uuidString: url.deletingPathExtension().lastPathComponent) == version
    {
      throw ExchangeError.published
    }
  }

  static func manifestURL(_ url: URL) -> URL {
    PortableProject.isPackage(url)
      ? url.appendingPathComponent("Project.json", isDirectory: false) : url
  }

  @discardableResult
  static func savePortable(
    _ snapshot: ProjectSnapshot, to url: URL, updating: Bool, expectedManifest: Data? = nil,
    history: ProjectHistory? = nil, restoring: Bool = false,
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
      try validateManifest(current, portable: true, editingAt: url)
      previous = current
    } else {
      try PortableProject.validateNewDestination(url)
      previous = nil
    }
    if !updating && !restoring && snapshot.allMedia.values.contains(where: \.isOffline) {
      throw Failure.incompletePackage
    }
    let plan = try PortableProject(snapshot, updating: updating ? url : nil)
    let data = try encode(snapshot, assets: plan.assets)
    if let previous { try history?.beforeWrite(previous, replacingWith: data, at: url) }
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
      snapshot.allMedia.values.filter {
        !$0.isOffline
          && $0.url.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.path
            != mediaPath
      })
    guard !external.isEmpty else { return [:] }
    let access = FileAccess(root)
    try PortableProject.validateLayout(root)
    let archive = try decode(manifest, portable: true)
    var result = [UUID: MediaSource]()
    var files = [UUID: MediaSource]()
    // Register clip sources first, then library-only entries in stable art order,
    // exactly as the encoder does. A library item may share a timeline source.
    let sources = snapshot.allMedia
    var seen = Set<Int>()
    let order = (snapshot.clips.map(\.art) + snapshot.library.keys.sorted()).filter {
      sources[$0] != nil && seen.insert($0).inserted
    }
    guard order.count == archive.media.count else { throw Failure.invalid }
    for (art, reference) in zip(order, archive.media) {
      guard let source = sources[art], external.contains(source), result[source.id] == nil else {
        continue
      }
      guard let id = reference.assetID, source.name == reference.name else { throw Failure.invalid }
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
      let video = archive.clips.filter { edit in
        if let settings = archive.editing {
          guard settings.tracks.indices.contains(edit.layer), !settings.tracks[edit.layer].hidden,
            settings.items[edit.id]?.content != .sound
          else { return false }
        }
        return sample || archive.media[edit.source - firstSource].video != nil
      }
      kind = sample ? .sample : video.isEmpty ? .audio : .video
      let candidates = video.isEmpty ? archive.clips : video
      lanes = Dictionary(grouping: candidates, by: \.layer).values.map { lane in
        lane.sorted { $0.position < $1.position }
      }
    }

    /// Prefer the highest visible layer at overlaps. A frame step favors the next cut in the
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
      guard !archive.clips.isEmpty else { throw Failure.emptyTimeline }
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
      let stale = archive.editing?.workshop.links.contains { $0.art == edit.source && $0.stale }
      let media = kind == .sample || stale == true ? nil : try await recording(edit.source)
      try Task.checkCancellation()
      return ProjectThumbnail.Input(
        kind: kind, duration: rate.time(frameCount).seconds, art: edit.source,
        frame: edit.start + frame - edit.position,
        range: edit.start..<(edit.start + edit.frames),
        rate: rate, look: VideoLook(rawValue: edit.look) ?? .original,
        picture: archive.editing?.items[edit.id]?.picture ?? PictureSettings(), media: media,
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

  static func readVersioned(
    _ url: URL, replacements: [Int: URL] = [:], allowOffline: Bool = false,
    recovery: Data? = nil, checkout: ExchangeBase? = nil
  ) async throws
    -> (snapshot: ProjectSnapshot, manifest: Data)
  {
    try Task.checkCancellation()
    guard isLocal(url) else { throw Failure.invalid }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let portable = PortableProject.isPackage(url)
    let package = portable ? FileAccess(url) : nil
    if portable { try PortableProject.validateLayout(url) }
    let manifest = try recovery ?? manifestData(manifestURL(url))
    let archive = try decode(manifest, portable: portable)
    if let checkout {
      guard archive.editing?.workshop.origin == checkout else { throw ExchangeError.invalid }
    } else {
      try ensurePrivateCopy(archive, at: url)
      if recovery != nil && portable {
        try validateManifest(manifestData(manifestURL(url)), portable: true, editingAt: url)
      }
    }
    let rate = archive.format?.rate ?? .standard
    // Equal-duration recordings can have identical metadata and file sizes.
    // When several sources share a name, only bookmarks or Locate can disambiguate.
    let folder = url.deletingLastPathComponent()
    let nameCounts = archive.media.reduce(into: [String: Int]()) { counts, reference in
      counts[reference.name.lowercased(), default: 0] += 1
    }
    var media: [Int: MediaSource] = [:]
    var embedded: [UUID: MediaSource] = [:]
    var replaced = Set<Int>()
    var replacedAssets = Set<UUID>()
    // A match on the active grid can still be one frame short in a faster
    // alternate cut. Portable aliases share a single opened recording.
    var canonical = [UUID: Int]()
    for (index, file) in archive.media.enumerated() {
      if let id = file.assetID, canonical[id] == nil { canonical[id] = firstSource + index }
    }
    var requirements = [Int: [FrameRate: Int]]()
    for cut in archive.editing?.sequences ?? [] {
      let clock = cut.format?.rate ?? .standard
      for part in cut.clips {
        let end = part.offset + part.length
        let asset = try archive.recording(part.art).assetID
        let source = asset.flatMap { canonical[$0] } ?? part.art
        if end > (requirements[source]?[clock] ?? 0) {
          requirements[source, default: [:]][clock] = end
        }
      }
    }
    for (index, reference) in archive.media.enumerated() {
      try Task.checkCancellation()
      let id = firstSource + index
      if let assetID = reference.assetID, let opened = embedded[assetID] {
        media[id] = opened
        if replacedAssets.contains(assetID) { replaced.insert(id) }
        continue
      }
      let uniqueName = nameCounts[reference.name.lowercased()] == 1
      let directory = portable ? url : (uniqueName ? folder : nil)
      let opened: MediaSource
      do {
        opened = try await reference.open(
          in: directory, id: id, replacement: replacements[id], rate: rate, package: package,
          required: requirements[id] ?? [:])
        if replacements[id] != nil {
          replaced.insert(id)
          if let assetID = reference.assetID { replacedAssets.insert(assetID) }
        }
      } catch is MissingMedia where allowOffline {
        opened = MediaSource.offline(
          name: reference.name, format: reference.video,
          duration: reference.seconds ?? min(86400, Double(reference.frames) / rate.fps),
          audio: reference.audio,
          reference: try JSONEncoder().encode(reference), still: reference.still == true)
      }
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
        sourceFrames: source?.frameCount(at: rate) ?? Int64(ceil(5 * rate.fps - 1e-7)),
        media: source, rate: rate,
        fadeIn: edit.fadeIn ?? 0, fadeOut: edit.fadeOut ?? 0, crossfade: edit.crossfade ?? 0,
        mutedGain: edit.gain == 0 ? edit.unmuteGain : nil)
    }
    var editing = archive.editing ?? EditingState()
    editing.invalidateSceneSources(replaced, active: clips)
    try editing.validate(clips: clips, rate: rate)
    let retained = Set(editing.library)
    let snapshot = ProjectSnapshot(
      clips: clips, format: archive.format, playhead: archive.playhead, selected: archive.selected,
      unmuteGains: archive.clips.map(\.unmuteGain), marks: archive.marks.mapValues { Set($0) },
      thumbnailFrame: archive.thumbnailFrame, editing: editing,
      library: media.filter { retained.contains($0.key) })
    return (snapshot, manifest)
  }
}

extension ProjectFile {
  static func photoIDs(in manifest: Data, portable: Bool) throws -> Set<UUID> {
    let archive = try decode(manifest, portable: portable)
    return Set(
      archive.media.compactMap { file in
        if let id = file.photoImportID { return id }
        // Older linked documents can contain only a bookmark.
        return file.resolveBookmark().flatMap { PhotoImport.identifier(for: $0) }
      })
  }

  static func needsOriginalDuration(_ source: MediaSource) -> Bool {
    guard let data = source.offlineReference else { return false }
    return (try? JSONDecoder().decode(Reference.self, from: data))?.seconds == nil
  }

  static func replacement(
    for source: MediaSource, at url: URL, rate: FrameRate, folder: FileAccess? = nil,
    exact: Bool = false
  ) async throws -> MediaSource {
    guard let data = source.offlineReference else { throw WorkspaceError.changed }
    var reference = try JSONDecoder().decode(Reference.self, from: data)
    reference.frames = source.frameCount(at: rate)
    let candidate = try await reference.open(
      in: nil, id: 0, replacement: url, rate: rate, package: folder)
    guard candidate.frameCount(at: rate) == reference.frames else { throw Failure.durationMismatch }
    if exact {
      let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
      guard reference.bytes == nil || size == reference.bytes, candidate.format == reference.video
      else { throw MissingMedia(id: 0, name: source.name, rejected: url.lastPathComponent) }
    }
    return candidate
  }
}
