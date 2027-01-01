import Combine
import Foundation

/// Device-local project history. Reading the menu never resolves bookmarks
/// or touches the file providers that own the projects.
@MainActor final class RecentProjects: ObservableObject {
  static let shared = RecentProjects()
  private static let key = "EdiJoon.recentProjects.v1"
  private static let limit = 12
  private let defaults: UserDefaults
  @Published private(set) var entries: [Entry] = []
  private(set) var revision = 0
  @Published private(set) var draftRevision = 0

  struct Entry: Identifiable, Equatable, Codable, Sendable {
    fileprivate(set) var id = UUID()
    fileprivate let location: URL
    fileprivate let bookmark: Data?
    fileprivate let document: String?
    private let fileVersion: String?
    let isDraft: Bool
    var isPortable: Bool { location.pathExtension.lowercased() == "edijoonbundle" }
    var title: String { location.deletingPathExtension().lastPathComponent }
    var detail: String {
      isDraft ? "On this device" : location.deletingLastPathComponent().lastPathComponent
    }

    fileprivate func matches(_ other: Self) -> Bool {
      location.path == other.location.path || (document != nil && document == other.document)
    }

    fileprivate static func supported(_ url: URL) -> Bool {
      url.isFileURL && (url.host?.isEmpty != false || url.host == "localhost")
        && ["edijoon", "edijoonbundle"].contains(url.pathExtension.lowercased())
    }

    fileprivate static func capture(_ url: URL, draft: Bool) async -> Self? {
      guard supported(url) else { return nil }
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      guard validItem(url) else { return nil }
      var fresh = url
      fresh.removeAllCachedResourceValues()
      let identity = identifiers(fresh)
      // Retain write permission for autosave. A full bookmark can follow a
      // rename. Keep the last path too, for providers without bookmark support.
      var bookmark: Data?
      #if os(macOS)
        bookmark = try? fresh.bookmarkData(
          options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
      #endif
      if bookmark == nil { bookmark = try? fresh.bookmarkData() }
      return Self(
        location: fresh.standardizedFileURL, bookmark: bookmark, document: identity.document,
        fileVersion: identity.version, isDraft: draft)
    }

    private static func identifiers(_ url: URL) -> (document: String?, version: String?) {
      var fresh = url
      fresh.removeAllCachedResourceValues()
      let keys: Set<URLResourceKey> = [
        .documentIdentifierKey, .volumeUUIDStringKey, .fileIdentifierKey, .creationDateKey,
      ]
      guard let values = try? fresh.resourceValues(forKeys: keys),
        let volume = values.volumeUUIDString
      else { return (nil, nil) }
      var version: String?
      if let file = values.fileIdentifier, let created = values.creationDate {
        version = "\(volume)/\(file)/\(created.timeIntervalSince1970)"
      }
      if let number = values.documentIdentifier, number > 0 {
        return ("\(volume)/\(number)", version)
      }
      return (version, version)
    }

    /// Opening by path is useful after a bookmark goes stale. Before a
    /// mutation, refuse to apply an old card's action to a replacement.
    func checkIdentity(at url: URL) throws {
      let current = Self.identifiers(url)
      if let fileVersion {
        guard fileVersion == current.version else { throw ProjectFiles.Failure.changed }
      } else if let document {
        guard document == current.document else { throw ProjectFiles.Failure.changed }
      }
    }

    private static func validItem(_ url: URL) -> Bool {
      var fresh = url
      fresh.removeAllCachedResourceValues()
      let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey]
      guard let info = try? fresh.resourceValues(forKeys: keys) else { return false }
      return url.pathExtension.lowercased() == "edijoonbundle"
        ? info.isDirectory == true : info.isRegularFile == true
    }

    private func bookmarkedURL() -> URL? {
      guard let bookmark else { return nil }
      var stale = false
      let options: URL.BookmarkResolutionOptions = [
        .withoutUI, .withoutMounting, .withoutImplicitStartAccessing,
      ]
      #if os(macOS)
        if let scoped = try? URL(
          resolvingBookmarkData: bookmark, options: options.union(.withSecurityScope),
          relativeTo: nil, bookmarkDataIsStale: &stale)
        {
          return scoped
        }
      #endif
      return try? URL(
        resolvingBookmarkData: bookmark, options: options, relativeTo: nil,
        bookmarkDataIsStale: &stale)
    }

    fileprivate func resolve() async throws -> URL {
      try Task.checkCancellation()
      for url in [bookmarkedURL(), location].compactMap({ $0 }) where Self.supported(url) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if Self.validItem(url) { return url }
      }
      throw Unavailable(title: title)
    }
  }

  private struct Unavailable: LocalizedError {
    let title: String
    var errorDescription: String? {
      "“\(title)” is unavailable. Reconnect its drive or use Open Project to locate it."
    }
  }

  // File providers can finish in any order. Rank by the original request,
  // including across simultaneous saves in multiple editor windows.
  private var sequence = 0
  private var clearedThrough = 0
  private var rank: [UUID: Int] = [:]
  // Drafts outlive the bounded Recents list. Track their saved pixels
  // independently of display rank and the package directory's timestamp.
  private var draftCovers: [String: Int] = [:]

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    guard let data = defaults.data(forKey: Self.key),
      let stored = try? PropertyListDecoder().decode([Entry].self, from: data)
    else { return }
    for item in stored where Entry.supported(item.location) {
      guard !entries.contains(where: { $0.id == item.id || $0.matches(item) }) else { continue }
      entries.append(item)
      if entries.count == Self.limit { break }
    }
  }

  func record(_ url: URL, draft: Bool = false) async {
    sequence += 1
    let ticket = sequence
    if draft { draftCovers[url.standardizedFileURL.path] = ticket }
    defer { if draft { draftRevision &+= 1 } }
    let before = entries
    guard var item = await Entry.capture(url, draft: draft), ticket > clearedThrough else { return }
    if let existing = entries.first(where: { $0.matches(item) }) {
      guard rank[existing.id, default: 0] < ticket else { return }
      item.id = existing.id
    } else if before.contains(where: { $0.matches(item) }) {
      // The user removed this item while its file provider was busy.
      return
    }
    rank[item.id] = ticket
    var updated = entries.filter { !$0.matches(item) }
    let position = updated.firstIndex { rank[$0.id, default: 0] < ticket } ?? updated.endIndex
    updated.insert(item, at: position)
    publish(Array(updated.prefix(Self.limit)))
  }

  // A portable project can keep the same directory and bookmark across saves.
  func saveVersion(_ entry: Entry) -> Int { rank[entry.id] ?? 0 }

  func coverVersion(_ item: ProjectItem) -> Int {
    switch item {
    case .recent(let entry):
      return entry.isDraft ? draftCovers[entry.location.path] ?? 0 : saveVersion(entry)
    case .draft(let draft): return draftCovers[draft.url.standardizedFileURL.path] ?? 0
    }
  }

  func resolve(_ entry: Entry) async throws -> URL {
    // Refresh the bookmark only after the workspace successfully opens it
    // and calls record. A missing volume can return in a later session.
    try await entry.resolve()
  }

  /// A file operation is not an Open. Preserve ordering, and keep a draft
  /// that was removed from history accessible only through the Drafts tab.
  func update(_ item: ProjectItem, after change: ProjectOperation.Command, at url: URL?) async {
    if change == .duplicate, let url {
      await record(url, draft: item.isDraft)
      return
    }
    defer { if item.isDraft { draftRevision &+= 1 } }
    sequence += 1
    let ticket = sequence
    if item.isDraft {
      if change == .rename || change == .delete {
        switch item {
        case .recent(let entry): draftCovers[entry.location.path] = nil
        case .draft(let draft): draftCovers[draft.url.standardizedFileURL.path] = nil
        }
      }
      if let url { draftCovers[url.standardizedFileURL.path] = ticket }
    }
    let old: Entry?
    switch item {
    case .recent(let entry): old = entry
    case .draft(let draft):
      old = entries.first {
        $0.location.standardizedFileURL.path == draft.url.standardizedFileURL.path
      }
    }
    guard let old else { return }
    guard let url else {
      forget(old)
      return
    }

    guard var updated = await Entry.capture(url, draft: item.isDraft),
      let index = entries.firstIndex(where: { $0.id == old.id }),
      rank[old.id, default: 0] < ticket
    else { return }
    // A metadata-only update can leave the path, bookmark and document ID
    // unchanged. Give the card a fresh identity so it reloads its picture.
    if change == .rename { updated.id = old.id }
    rank[updated.id] = rank[old.id]
    var list = entries
    list[index] = updated
    publish(list.filter { $0.id == updated.id || !$0.matches(updated) })
  }

  func forget(_ entry: Entry) {
    publish(entries.filter { $0.id != entry.id })
  }

  func clear() {
    clearedThrough = sequence
    publish([])
  }

  private func publish(_ updated: [Entry]) {
    let ids = Set(updated.map(\.id))
    rank = rank.filter { ids.contains($0.key) }
    revision &+= 1
    entries = updated
    if updated.isEmpty {
      defaults.removeObject(forKey: Self.key)
    } else if let data = try? PropertyListEncoder().encode(updated) {
      defaults.set(data, forKey: Self.key)
    }
  }
}
