import CryptoKit
import Foundation

/// Publication is cooperative. Each editor works on a private portable copy,
/// and a revision becomes visible only when its small record is committed.
struct TeamPolicy: Codable, Equatable, Sendable {
  let room: UUID
  let owner: UUID
  var editors: Set<UUID> = []
  var holder: UUID
  var sequence: UUID
  var name: String
  func canEdit(_ id: UUID) -> Bool { owner == id || editors.contains(id) }
  var valid: Bool { canEdit(holder) && editors.count <= 128 && name.count <= 100 }
}
struct SharedVersion: Codable, Identifiable, Equatable, Sendable {
  let id: UUID
  let room: UUID
  let parents: Set<UUID>
  let author: UUID
  let date: Date
  let label: String
  let sequence: UUID
  var manifestDigest = Data()
  var proxies = [Int: Data]()
  var base: ExchangeBase { ExchangeBase(room: room, version: id) }
}
struct RoomStatus: Equatable, Sendable {
  var team: TeamPolicy
  var versions: [SharedVersion]
  var heads: Set<UUID> {
    Set(versions.map(\.id)).subtracting(versions.flatMap(\.parents))
  }
  func conflict(_ origin: ExchangeBase?) -> Bool {
    if versions.isEmpty { return false }
    guard let origin, origin.room == team.room else { return true }
    return heads != [origin.version]
  }
  func allow(_ who: UUID, sequence: UUID, base: ExchangeBase?, resolve: Bool) throws {
    guard who == team.holder, team.sequence == sequence, team.canEdit(who) else {
      throw ExchangeError.locked
    }
    guard
      versions.isEmpty
        || (base?.room == team.room && versions.contains(where: { $0.id == base?.version }))
    else { throw ExchangeError.unrelated }
    guard resolve || !conflict(base) else { throw ExchangeError.changed }
  }
}
enum ExchangeError: LocalizedError {
  case locked, changed, unrelated, invalid, partial, published
  var errorDescription: String? {
    switch self {
    case .published:
      String(localized: "This is a published version. Open an offline copy in Sync & handoff.")
    case .locked:
      String(
        localized:
          "Only the editor holding the lock on this sequence can publish. Request a handoff or switch the lock."
      )
    case .changed:
      String(
        localized: "Shared versions or permissions changed. Refresh and review before publishing.")
    case .unrelated:
      String(
        localized: "Open a shared version first. Use a separate folder for a different project.")
    case .invalid:
      String(localized: "Check the shared folder and wait for all version files to finish syncing.")
    case .partial:
      String(
        localized: "Some revisions have not arrived yet. Wait for the folder to sync, then refresh."
      )
    }
  }
}

actor ProjectExchange {
  enum Change {
    case grant(UUID)
    case revoke(UUID)
    case handoff(UUID)
    case lock(UUID, String)
  }
  let root: FileAccess
  let me: UUID
  init(_ folder: URL, device: UUID) {
    root = FileAccess(folder)
    me = device
  }
  static let policy = "EdiJoon.team.json"
  static func package(_ id: UUID, in folder: URL) -> URL {
    folder.appendingPathComponent(id.uuidString + ".edijoonbundle", isDirectory: true)
  }
  static func previews(_ id: UUID, in folder: URL) -> URL {
    folder.appendingPathComponent(id.uuidString + ".previews", isDirectory: true)
  }
  static func record(_ id: UUID, in folder: URL) -> URL {
    folder.appendingPathComponent(id.uuidString + ".revision.json")
  }
  static func digest(_ file: URL) throws -> Data {
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    var digest = SHA256()
    while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
      try Task.checkCancellation()
      digest.update(data: data)
    }
    return Data(digest.finalize())
  }
  private static func decode<T: Decodable>(_ url: URL) throws -> T {
    let attr = try FileManager.default.attributesOfItem(atPath: url.path)
    guard attr[.type] as? FileAttributeType == .typeRegular,
      (attr[.size] as? Int ?? Int.max) <= 512 * 1024
    else { throw ExchangeError.invalid }
    return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
  }
  private static func status(_ folder: URL) throws -> RoomStatus? {
    let items = try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil)
    let records = items.filter { $0.lastPathComponent.hasSuffix(".revision.json") }
    guard items.contains(where: { $0.lastPathComponent == policy }) else {
      guard records.isEmpty else { throw ExchangeError.partial }
      return nil
    }
    let team: TeamPolicy = try decode(folder.appendingPathComponent(policy))
    guard team.valid, records.count <= 4096 else { throw ExchangeError.invalid }
    var versions = [SharedVersion]()
    for file in records {
      let v: SharedVersion = try decode(file)
      guard file.lastPathComponent == record(v.id, in: folder).lastPathComponent,
        v.room == team.room, v.label.count <= 100,
        v.parents.count <= 4096, v.proxies.count <= 4096, v.manifestDigest.count == 32,
        v.proxies.values.allSatisfy({ $0.count == 32 }), !v.parents.contains(v.id)
      else { throw ExchangeError.invalid }
      versions.append(v)
    }
    let set = Set(versions.map(\.id))
    guard versions.allSatisfy({ $0.parents.isSubset(of: set) }) else { throw ExchangeError.partial }
    let result = RoomStatus(
      team: team,
      versions: versions.sorted {
        $0.date == $1.date ? $0.id.uuidString > $1.id.uuidString : $0.date > $1.date
      })
    guard versions.isEmpty || !result.heads.isEmpty else { throw ExchangeError.invalid }
    return result
  }
  // Coordinate only small metadata transactions. Never hold a provider's
  // write lock during a render, original-media copy or preview validation.
  private func transaction<T>(_ edit: (URL, RoomStatus?) throws -> T) throws -> T {
    var err: NSError?
    var outcome: Result<T, Error>?
    NSFileCoordinator().coordinate(writingItemAt: root.url, options: .forMerging, error: &err) {
      url in
      outcome = Result { try edit(url, Self.status(url)) }
    }
    if let err { throw err }
    guard let outcome else { throw ExchangeError.invalid }
    return try outcome.get()
  }
  func read() throws -> RoomStatus? {
    var err: NSError?
    var outcome: Result<RoomStatus?, Error>?
    NSFileCoordinator().coordinate(readingItemAt: root.url, options: [], error: &err) { url in
      outcome = Result { try Self.status(url) }
    }
    if let err { throw err }
    guard let outcome else { throw ExchangeError.invalid }
    return try outcome.get()
  }
  func create(sequence: UUID, name: String) throws -> RoomStatus {
    try transaction { folder, old in
      guard old == nil else { throw ExchangeError.changed }
      let team = TeamPolicy(room: UUID(), owner: me, holder: me, sequence: sequence, name: name)
      guard team.valid else { throw ExchangeError.invalid }
      try JSONEncoder().encode(team).write(
        to: folder.appendingPathComponent(Self.policy), options: .withoutOverwriting)
      return RoomStatus(team: team, versions: [])
    }
  }
  func update(_ change: Change, from prior: RoomStatus) throws -> RoomStatus {
    try transaction { folder, current in
      guard var current, current == prior else { throw ExchangeError.changed }
      var team = current.team
      switch change {
      case .grant(let id):
        guard me == team.owner, id != me else { throw ExchangeError.locked }
        team.editors.insert(id)
      case .revoke(let id):
        guard me == team.owner, id != me else { throw ExchangeError.locked }
        team.editors.remove(id)
        if team.holder == id { team.holder = me }
      case .handoff(let to):
        guard me == team.holder || me == team.owner, team.canEdit(to) else {
          throw ExchangeError.locked
        }
        team.holder = to
      case .lock(let sequence, let name):
        guard me == team.holder else { throw ExchangeError.locked }
        team.sequence = sequence
        team.name = name
      }
      guard team.valid else { throw ExchangeError.invalid }
      try JSONEncoder().encode(team).write(
        to: folder.appendingPathComponent(Self.policy), options: .atomic)
      current.team = team
      return current
    }
  }
  func publish(
    _ original: ProjectSnapshot, label: String, expected: RoomStatus, resolve: Bool, proxies: Bool,
    progress: @escaping @Sendable (Double) async -> Void = { _ in }
  ) async throws -> SharedVersion {
    guard let sequence = original.editing.sequenceID, !label.isEmpty, label.count <= 100 else {
      throw ExchangeError.invalid
    }
    guard !original.editing.workshop.links.contains(where: \.stale) else {
      throw WorkshopError.sceneRefresh
    }
    let base = original.editing.workshop.origin
    try expected.allow(me, sequence: sequence, base: base, resolve: resolve)
    guard try read() == expected else { throw ExchangeError.changed }
    var revision = SharedVersion(
      id: UUID(), room: expected.team.room, parents: expected.heads, author: me, date: .now,
      label: label, sequence: sequence)
    var snap = original
    snap.editing.workshop.origin = revision.base
    let package = Self.package(revision.id, in: root.url)
    let previews = Self.previews(revision.id, in: root.url)
    var installed = false
    var collected = false
    var madeFolder = false
    defer {
      if !installed && collected { try? FileManager.default.removeItem(at: package) }
      if !installed && madeFolder { try? FileManager.default.removeItem(at: previews) }
    }
    let manifest = try await ProjectFile.savePortable(
      snap, to: package, updating: false, progress: progress)
    collected = true
    revision.manifestDigest = Data(SHA256.hash(data: manifest))
    if proxies {
      let media = snap.allMedia
      var seen = Set<Int>()
      // Match the archive's first-use source numbering, including bin-only media.
      for art in snap.clips.map(\.art) + snap.library.keys.sorted() where seen.insert(art).inserted
      {
        try Task.checkCancellation()
        guard let id = media[art]?.previewID, let lease = await MediaPreviewCache.shared.proxy(id)
        else { continue }
        if !madeFolder {
          try FileManager.default.createDirectory(at: previews, withIntermediateDirectories: false)
          madeFolder = true
        }
        let index = Studio.reel.count + seen.count - 1
        try withExtendedLifetime(lease) {
          try FileManager.default.copyItem(
            at: lease.file, to: previews.appendingPathComponent("\(index).mov"))
        }
        revision.proxies[index] = try Self.digest(previews.appendingPathComponent("\(index).mov"))
      }
    }
    try Task.checkCancellation()
    try transaction { folder, current in
      guard let current, current == expected else { throw ExchangeError.changed }
      guard current.versions.count < 4096 else { throw ExchangeError.invalid }
      try current.allow(me, sequence: sequence, base: base, resolve: resolve)
      try Task.checkCancellation()
      try JSONEncoder().encode(revision).write(
        to: Self.record(revision.id, in: folder), options: .withoutOverwriting)
      installed = true
    }
    return revision
  }

  func checkout(
    _ revision: SharedVersion, under local: URL, proxies: Bool,
    progress: @escaping @Sendable (Double) async -> Void = { _ in }
  ) async throws -> URL {
    guard try read()?.versions.contains(revision) == true else { throw ExchangeError.changed }
    let shared = Self.package(revision.id, in: root.url)
    let opened = try await ProjectFile.readVersioned(shared, checkout: revision.base)
    guard Data(SHA256.hash(data: opened.manifest)) == revision.manifestDigest else {
      throw ExchangeError.partial
    }
    let snap = opened.snapshot
    guard snap.editing.workshop.origin == revision.base,
      snap.editing.sequenceID == revision.sequence
    else { throw ExchangeError.invalid }
    try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
    let destination = Self.package(UUID(), in: local)
    // Recollect only validated originals, never arbitrary sibling files.
    _ = try await ProjectFile.savePortable(
      snap, to: destination, updating: false, progress: progress)
    do {
      let copy = try await ProjectFile.read(destination)
      if proxies, !revision.proxies.isEmpty {
        let folder = Self.previews(revision.id, in: root.url)
        if (try? FileManager.default.attributesOfItem(atPath: folder.path)[.type]
          as? FileAttributeType) == .typeDirectory
        {
          let media = copy.allMedia
          for (art, digest) in revision.proxies {
            try Task.checkCancellation()
            guard let source = media[art] else { continue }
            try? await MediaPreviewCache.shared.importPreview(
              folder.appendingPathComponent("\(art).mov"), for: source, expected: digest)
          }
        }
      }
      try Task.checkCancellation()
      return destination
    } catch {
      try? FileManager.default.removeItem(at: destination)
      throw error
    }
  }
}
