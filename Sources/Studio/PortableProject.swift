import Foundation

/// A document package stores the original bytes once per file. The manifest
/// contains only opaque IDs and leaf names, never paths to the sending Mac.
struct PortableProject {
  enum Failure: LocalizedError {
    case invalid, existing, changed, sourceChanged

    var errorDescription: String? {
      switch self {
      case .invalid: "The portable project contains an invalid folder or file."
      case .existing: "Choose a new name outside any other EdiJoon project."
      case .changed: "This project changed on disk. Reopen it or save a separate copy."
      case .sourceChanged: "An original file changed while saving. Check your media and try again."
      }
    }
  }

  struct Asset {
    let id: UUID
    let source: URL
    let stamp: ProjectStorage.FileStamp
    var bytes: Int { Int(stamp.size) }

    init(id: UUID, source: URL) throws {
      guard let stamp = try ProjectStorage.FileStamp(source),
        stamp.size > 0, stamp.size <= UInt64(Int.max)
      else { throw Failure.sourceChanged }
      self.id = id
      self.source = source
      self.stamp = stamp
    }

    func directory(in root: URL) -> URL {
      PortableProject.media(root).appendingPathComponent(id.uuidString, isDirectory: true)
    }
  }

  let assets: [UUID: Asset]
  private let copies: [Asset]

  static func isPackage(_ url: URL) -> Bool {
    url.pathExtension.lowercased() == "edijoonbundle"
  }

  private static func media(_ root: URL) -> URL {
    root.appendingPathComponent("Media", isDirectory: true)
  }

  // attributesOfItem inspects the directory entry itself, including a
  // dangling symlink. Never follow a link supplied by a received package.
  private static func attributes(_ url: URL) throws -> [FileAttributeKey: Any]? {
    do {
      return try FileManager.default.attributesOfItem(atPath: url.path)
    } catch let error as CocoaError
      where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile
    {
      return nil
    }
  }

  private static func exists(_ url: URL, as kind: FileAttributeType) throws -> Bool {
    guard let attributes = try attributes(url) else { return false }
    guard attributes[.type] as? FileAttributeType == kind else { throw Failure.invalid }
    return true
  }

  static func validateNewDestination(_ root: URL) throws {
    let ancestors = root.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
    guard
      !ancestors.pathComponents.contains(where: { $0.lowercased().hasSuffix(".edijoonbundle") }),
      try attributes(root) == nil
    else { throw Failure.existing }
  }

  static func validateLayout(_ root: URL) throws {
    guard try exists(root, as: .typeDirectory), try exists(media(root), as: .typeDirectory),
      try exists(ProjectFile.manifestURL(root), as: .typeRegular)
    else { throw Failure.invalid }
  }

  /// The leaf name has already passed archive validation. An absent source
  /// permits Locate, while redirected entries are always rejected.
  static func embeddedFile(in root: URL, id: UUID, name: String) throws -> URL? {
    let folder = media(root).appendingPathComponent(id.uuidString, isDirectory: true)
    guard try exists(folder, as: .typeDirectory) else { return nil }
    let file = folder.appendingPathComponent(name, isDirectory: false)
    return try exists(file, as: .typeRegular) ? file : nil
  }

  init(_ snapshot: ProjectSnapshot, updating root: URL?) throws {
    let sources = Set(snapshot.allMedia.values.filter { !$0.isOffline })
    let groups = Dictionary(grouping: sources) { $0.url.standardizedFileURL.path }
    var assets = [UUID: Asset]()
    var copies = [Asset]()
    for group in groups.values {
      try Task.checkCancellation()
      guard let first = group.first else { continue }
      // Assets opened inside a package use their existing directory. Newly
      // added external sources keep their process-local UUID across autosaves.
      var embedded: Asset?
      if let root {
        let directory = first.url.deletingLastPathComponent()
        var candidates = group.map(\.id)
        if directory.deletingLastPathComponent().standardizedFileURL.path
          == Self.media(root).standardizedFileURL.path,
          let id = UUID(uuidString: directory.lastPathComponent)
        {
          candidates.insert(id, at: 0)
        }
        for id in candidates {
          if let file = try Self.embeddedFile(in: root, id: id, name: first.name) {
            embedded = try Asset(id: id, source: file)
            break
          }
        }
      }
      let asset: Asset
      if let embedded {
        asset = embedded
      } else {
        asset = try Asset(id: first.id, source: first.url)
        copies.append(asset)
      }
      for source in group { assets[source.id] = asset }
    }
    self.assets = assets
    self.copies = copies
  }

  func write(
    _ data: Data, to url: URL, replacing previous: Data?,
    progress: @escaping @Sendable (Double) async -> Void
  ) async throws {
    try Task.checkCancellation()
    if previous != nil && copies.isEmpty {
      try publish(data, to: url, replacing: previous, staged: nil)
      return
    }

    await progress(0)
    try Task.checkCancellation()
    let staged = try ProjectStorage.scratchFile("Copy.edijoonbundle", beside: url)
    let files = FileManager.default
    defer { try? files.removeItem(at: staged.deletingLastPathComponent()) }
    try files.createDirectory(at: Self.media(staged), withIntermediateDirectories: true)
    let total = copies.reduce(0.0) { $0 + Double($1.bytes) }
    var copied = 0.0
    var last = ContinuousClock.now
    for asset in copies {
      try Task.checkCancellation()
      let folder = asset.directory(in: staged)
      try files.createDirectory(at: folder, withIntermediateDirectories: false)
      let destination = folder.appendingPathComponent(asset.source.lastPathComponent)
      guard files.createFile(atPath: destination.path, contents: nil) else {
        throw CocoaError(.fileWriteUnknown)
      }
      let input = try FileHandle(forReadingFrom: asset.source)
      defer { try? input.close() }
      let output = try FileHandle(forWritingTo: destination)
      defer { try? output.close() }
      var remaining = asset.bytes
      while remaining > 0 {
        try Task.checkCancellation()
        let count = try autoreleasepool {
          guard let chunk = try input.read(upToCount: min(remaining, 2 * 1024 * 1024)),
            !chunk.isEmpty
          else { throw Failure.sourceChanged }
          try output.write(contentsOf: chunk)
          return chunk.count
        }
        remaining -= count
        copied += Double(count)
        if last.duration(to: .now) >= .milliseconds(120) {
          await progress(min(0.99, copied / total))
          last = .now
        }
      }
      try output.close()
      guard try ProjectStorage.FileStamp(asset.source) == asset.stamp
      else { throw Failure.sourceChanged }
    }
    if previous == nil {
      try data.write(to: ProjectFile.manifestURL(staged), options: .atomic)
    }
    try Task.checkCancellation()
    try publish(data, to: url, replacing: previous, staged: staged)
    await progress(1)
  }

  /// Coordinate only the final move or manifest swap. A large transfer
  /// shouldn't block other readers of the previous revision.
  private func publish(_ data: Data, to url: URL, replacing previous: Data?, staged: URL?) throws {
    var coordination: NSError?
    var failure: Error?
    NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: &coordination) { root in
      do {
        try Task.checkCancellation()
        let files = FileManager.default
        guard let previous else {
          guard let staged else { throw Failure.invalid }
          try Self.validateNewDestination(root)
          try files.moveItem(at: staged, to: root)
          return
        }
        try Self.validateLayout(root)
        let manifest = ProjectFile.manifestURL(root)
        guard try ProjectFile.manifestData(manifest) == previous else { throw Failure.changed }
        var added = [URL]()
        do {
          if let staged {
            for asset in copies {
              try Task.checkCancellation()
              let folder = asset.directory(in: root)
              try files.moveItem(at: asset.directory(in: staged), to: folder)
              added.append(folder)
            }
          }
          try Task.checkCancellation()
          try data.write(to: manifest, options: .atomic)
        } catch {
          for folder in added { try? files.removeItem(at: folder) }
          throw error
        }
      } catch { failure = error }
    }
    if let problem = coordination ?? failure { throw problem }
  }
}
