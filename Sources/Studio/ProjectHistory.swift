import CryptoKit
import Foundation

/// Recovery points keep manifests only. Linked projects keep using their
/// original bookmarks. Portable versions refer to the package's retained media.
/// Never write bookmarks inside a package or put the project in Recents on save.
struct ProjectHistory: Sendable {
  let folder: URL

  init(drafts: URL) {
    folder = drafts.deletingLastPathComponent().appendingPathComponent(
      "Project Versions", isDirectory: true)
  }

  enum Kind: String, Sendable {
    case automatic, manual, upgrade
    var label: String {
      switch self {
      case .automatic: "Autosave"
      case .manual: "Saved version"
      case .upgrade: "Before upgrade"
      }
    }
  }

  struct Entry: Identifiable, Sendable {
    let id: URL
    let date: Date
    let kind: Kind
    let size: Int
  }

  private func directory(_ url: URL) -> URL {
    // Stable when iOS moves the app's sandbox to a new container.
    let path = url.standardizedFileURL.path
    let home = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.path + "/"
    let key = path.hasPrefix(home) ? "~/" + String(path.dropFirst(home.count)) : path
    let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    return folder.appendingPathComponent(digest, isDirectory: true)
  }

  private func entries(_ project: URL) throws -> [Entry] {
    let root = directory(project)
    guard FileManager.default.fileExists(atPath: root.path) else { return [] }
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
    return try FileManager.default.contentsOfDirectory(
      at: root, includingPropertiesForKeys: Array(keys)
    )
    .compactMap { file -> Entry? in
      let fields = file.lastPathComponent.split(separator: ".")
      guard fields.count == 3, let ms = Int64(fields[0]),
        UUID(uuidString: String(fields[1])) != nil,
        let kind = Kind(rawValue: String(fields[2])),
        let info = try? file.resourceValues(forKeys: keys), info.isRegularFile == true,
        info.isSymbolicLink == false, let size = info.fileSize
      else { return nil }
      return Entry(
        id: file, date: Date(timeIntervalSince1970: Double(ms) / 1000), kind: kind, size: size)
    }.sorted { $0.date > $1.date }
  }

  func versions(for url: URL) async throws -> [Entry] {
    try Task.checkCancellation()
    return try entries(url)
  }

  /// A project renamed in the browser keeps its versions. The document move
  /// has already succeeded, so leave any inaccessible history in place.
  func renamed(from old: URL, to new: URL) async {
    let previous = directory(old)
    let updated = directory(new)
    let files = FileManager.default
    guard previous != updated, files.fileExists(atPath: previous.path) else { return }
    if !files.fileExists(atPath: updated.path) {
      try? files.moveItem(at: previous, to: updated)
    } else if let entries = try? entries(old) {
      for item in entries {
        try? files.moveItem(
          at: item.id, to: updated.appendingPathComponent(item.id.lastPathComponent))
      }
    }
  }

  /// Run before replacement. If an upgrade cannot be backed up, do not
  /// convert the user's original. Manual and upgrade copies never age out.
  func keep(_ data: Data, for url: URL, kind: Kind, now: Date = Date()) throws {
    try Task.checkCancellation()
    var automatic = [Entry]()
    if kind == .automatic {
      automatic = try entries(url).filter { $0.kind == .automatic }
      if let latest = automatic.first, now.timeIntervalSince(latest.date) < 300 { return }
    }
    try ProjectFile.validateManifest(data, portable: url.isPortableProject)
    let root = directory(url)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let filename =
      "\(Int64(now.timeIntervalSince1970 * 1000)).\(UUID().uuidString).\(kind.rawValue)"
    try data.write(to: root.appendingPathComponent(filename), options: .atomic)
    // Bounded automatic history, even when editing a very large cut.
    var bytes = data.count
    for (i, old) in automatic.enumerated() {
      bytes += old.size
      if i >= 29 || bytes > 128 * 1024 * 1024 {
        try? FileManager.default.removeItem(at: old.id)
      }
    }
  }

  func capture(_ data: Data, for url: URL) async throws {
    try keep(data, for: url, kind: .manual)
  }

  func beforeWrite(_ old: Data, replacingWith new: Data, at url: URL) throws {
    guard old != new else { return }
    let upgrade = try ProjectFile.version(old) < ProjectFile.version(new)
    try keep(old, for: url, kind: upgrade ? .upgrade : .automatic)
  }

  func preview(_ version: Entry, project: URL) async throws -> ProjectThumbnail {
    let session = try await ProjectFile.thumbnailSession(
      project, manifest: ProjectFile.manifestData(version.id))
    return try await session.preview(at: session.initialFrame)
  }

  /// Restore always creates a new document. A portable restore copies all
  /// needed originals into the new package, so it can be moved independently.
  func copy(_ version: Entry, project: URL, into drafts: URL) async throws -> URL {
    guard version.id.deletingLastPathComponent().standardizedFileURL.path == directory(project).path
    else { throw WorkspaceError.conflict }
    let data = try ProjectFile.manifestData(version.id)
    let snapshot = try await ProjectFile.readVersioned(
      project, allowOffline: true, recovery: data
    ).snapshot
    let name = String(project.deletingPathExtension().lastPathComponent.prefix(24))
    let ext = project.isPortableProject ? "edijoonbundle" : "edijoon"
    let file = drafts.appendingPathComponent(
      "\(name) • Restored \(UUID().uuidString.prefix(6)).\(ext)")
    try FileManager.default.createDirectory(at: drafts, withIntermediateDirectories: true)
    try Task.checkCancellation()
    if project.isPortableProject {
      // Keep placeholders intact if an original has gone offline since
      // capture. Restoring the edit is the first step toward relinking it.
      try await ProjectFile.savePortable(snapshot, to: file, updating: false, restoring: true)
    } else {
      // Refresh bookmarks for media located next to the old document.
      let refreshed = try await ProjectFile.encode(snapshot)
      try refreshed.write(to: file, options: .withoutOverwriting)
    }
    return file
  }
}
