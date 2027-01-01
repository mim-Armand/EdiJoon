import Foundation

/// The scan holds the user-selected directory grant through disambiguation.
/// A file chosen by name alone is insufficient. Never match two offline IDs
/// automatically to one original, even when the names differ only by case.
struct RelinkScan: Sendable {
  let access: FileAccess
  let compatible: [Int: MediaSource]
  let choices: [Int: [URL]]

  static func scan(_ sources: [Int: MediaSource], in folder: URL, rate: FrameRate) async throws
    -> Self
  {
    guard folder.isFileURL else { throw ImportError.notLocal }
    let access = FileAccess(folder)
    let missing = sources.filter { $0.value.isOffline }
    let names = Dictionary(grouping: missing.keys, by: { missing[$0]!.name.lowercased() })
    let candidates = try filenames(in: folder, matching: Set(names.keys))
    var compatible = [Int: MediaSource]()
    var choices = [Int: [URL]]()
    for (name, ids) in names {
      try Task.checkCancellation()
      guard let urls = candidates[name] else { continue }
      if ids.count == 1, urls.count == 1, let id = ids.first, let source = missing[id],
        let match = try? await ProjectFile.replacement(
          for: source, at: urls[0], rate: rate, folder: access, exact: true)
      {
        compatible[id] = match
      } else {
        // Present candidate paths even for a single matching name if its
        // metadata changed. The user's choice still goes through validation.
        let ordered = urls.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        for id in ids { choices[id] = ordered }
      }
    }
    try Task.checkCancellation()
    return Self(access: access, compatible: compatible, choices: choices)
  }

  private static func filenames(in folder: URL, matching names: Set<String>) throws -> [String:
    [URL]]
  {
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey]
    guard
      let files = FileManager.default.enumerator(
        at: folder, includingPropertiesForKeys: Array(keys),
        options: [.skipsHiddenFiles, .skipsPackageDescendants])
    else { throw CocoaError(.fileReadNoPermission) }
    var candidates: [String: [URL]] = [:]
    for case let file as URL in files {
      try Task.checkCancellation()
      guard let info = try? file.resourceValues(forKeys: keys), info.isSymbolicLink == false else {
        files.skipDescendants()
        continue
      }
      let name = file.lastPathComponent.lowercased()
      if info.isRegularFile == true && names.contains(name) {
        candidates[name, default: []].append(file)
      }
    }
    return candidates
  }
}

struct ProjectStorageReport: Sendable {
  struct LocalCopy: Identifiable, Sendable {
    let id: UUID
    let url: URL
    let stamp: ProjectStorage.FileStamp
    let uses: [String]
    let archived: Bool
    var bytes: Int64 { Int64(clamping: stamp.size) }
  }

  struct Media: Identifiable, Sendable {
    let id: URL
    let bytes: Int64?
    let count: Int
    let name: String
  }

  let media: [Media]
  let copies: [LocalCopy]
  let unknown: Int
  let versionBytes: Int64

  private static func scanCopy(_ directory: URL) throws -> (URL, ProjectStorage.FileStamp) {
    let info = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    guard info.isDirectory == true, info.isSymbolicLink == false else {
      throw ProjectFiles.Failure.invalid
    }
    let children = try FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: nil)
    guard children.count == 1, let file = children.first,
      let stamp = try ProjectStorage.FileStamp(file)
    else { throw ProjectFiles.Failure.invalid }
    return (file, stamp)
  }

  static func inspect(
    _ snapshot: ProjectSnapshot, retained: [URL], documents: Set<URL>,
    unavailable: Int, history: ProjectHistory, library: URL = PhotoImport.library
  ) async throws -> Self {
    try inventory(
      snapshot, retained: retained, documents: documents,
      unavailable: unavailable, history: history, library: library)
  }

  private static func inventory(
    _ snapshot: ProjectSnapshot, retained: [URL], documents: Set<URL>,
    unavailable: Int, history: ProjectHistory, library: URL
  ) throws -> Self {
    var uses = [UUID: Set<String>]()
    var unknown = unavailable
    var versionBytes: Int64 = 0
    for file in retained {
      if let id = PhotoImport.identifier(for: file, in: library)
        ?? PhotoImport.identifier(for: file, in: archive(library))
      {
        uses[id, default: []].insert("This project or its undo history")
      }
    }
    func record(_ document: URL) throws {
      let access = FileAccess(document)
      defer { withExtendedLifetime(access) {} }
      if document.isPortableProject { try PortableProject.validateLayout(document) }
      let manifest = try ProjectFile.manifestData(ProjectFile.manifestURL(document))
      let label = document.deletingPathExtension().lastPathComponent
      for id in try ProjectFile.photoIDs(in: manifest, portable: document.isPortableProject) {
        uses[id, default: []].insert(label)
      }
    }
    for document in documents {
      try Task.checkCancellation()
      do { try record(document) } catch { unknown += 1 }
    }
    // Scan all device-local recovery points. They can outlive the Recents list.
    if let records = FileManager.default.enumerator(
      at: history.folder, includingPropertiesForKeys: nil)
    {
      for case let file as URL in records
      where ProjectHistory.Kind(rawValue: file.pathExtension) != nil {
        try Task.checkCancellation()
        do {
          guard let stamp = try ProjectStorage.FileStamp(file) else {
            throw ProjectFiles.Failure.invalid
          }
          versionBytes += Int64(clamping: stamp.size)
          let manifest = try ProjectFile.manifestData(file)
          let portable = try ProjectFile.version(manifest).isMultiple(of: 2)
          for id in try ProjectFile.photoIDs(in: manifest, portable: portable) {
            uses[id, default: []].insert("Saved version")
          }
        } catch { unknown += 1 }
      }
    }
    var copies: [LocalCopy] = []
    for archived in [false, true] {
      let root = archived ? archive(library) : library
      guard FileManager.default.fileExists(atPath: root.path) else { continue }
      let folders = try FileManager.default.contentsOfDirectory(
        at: root, includingPropertiesForKeys: nil)
      for folder in folders {
        try Task.checkCancellation()
        guard let id = UUID(uuidString: folder.lastPathComponent) else { continue }
        guard let (file, stamp) = try? scanCopy(folder) else {
          unknown += 1
          continue
        }
        copies.append(
          LocalCopy(
            id: id, url: file, stamp: stamp,
            uses: uses[id]?.sorted() ?? [], archived: archived))
      }
    }
    let sources = snapshot.allMedia
    var counts = [URL: Int]()
    for (art, count) in snapshot.editing.sourceUseCounts(in: snapshot.clips) {
      if let url = sources[art]?.url { counts[url, default: 0] += count }
    }
    let unique = Dictionary(grouping: sources.values, by: \.url)
    let media = unique.compactMap { url, grouped -> Media? in
      guard let source = grouped.first else { return nil }
      let size = source.isOffline ? nil : try? ProjectStorage.FileStamp(url)?.size
      return Media(
        id: url, bytes: size.map { Int64(clamping: $0) }, count: counts[url] ?? 0,
        name: source.name)
    }
    return Self(
      media: media.sorted { $0.name < $1.name },
      copies: copies.sorted { $0.bytes > $1.bytes }, unknown: unknown, versionBytes: versionBytes)
  }

  private static func archive(_ library: URL) -> URL {
    library.deletingLastPathComponent().appendingPathComponent(
      "Recoverable Photo Imports", isDirectory: true)
  }

  /// Quarantine only our own UUID directories. Never touch a PhotoKit
  /// original, an imported Files URL or media embedded inside a project.
  static func move(_ copy: LocalCopy, retained: [URL], library: URL = PhotoImport.library)
    async throws
  {
    let storage = archive(library)
    let from = copy.archived ? storage : library
    let to = copy.archived ? library : storage
    let folder = from.appendingPathComponent(copy.id.uuidString, isDirectory: true)
    let destination = to.appendingPathComponent(copy.id.uuidString, isDirectory: true)
    let manager = FileManager.default
    try manager.createDirectory(at: to, withIntermediateDirectories: true)
    for parent in [to, from] {
      let info = try parent.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
      guard info.isSymbolicLink == false, info.isDirectory == true else {
        throw ProjectFiles.Failure.invalid
      }
    }
    let (file, stamp) = try scanCopy(folder)
    guard copy.archived || copy.uses.isEmpty,
      !retained.contains(where: {
        PhotoImport.identifier(for: $0, in: from) == copy.id
      }), stamp == copy.stamp, file.standardizedFileURL.path == copy.url.standardizedFileURL.path,
      !manager.fileExists(atPath: destination.path)
    else { throw ProjectFiles.Failure.changed }
    try Task.checkCancellation()
    try manager.moveItem(at: folder, to: destination)
  }
}
