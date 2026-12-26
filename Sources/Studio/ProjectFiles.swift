import Darwin
import Foundation

/// Hold the file grant and the exact revision the user saw until the action
/// finishes. A URL from Recent can point at a different document by then.
struct ProjectFiles: Sendable {
  let url: URL
  var title: String { url.deletingPathExtension().lastPathComponent }
  let manifest: Data
  private let identity: Identity
  private let stamp: ProjectStorage.FileStamp
  private let access: FileAccess

  enum Failure: LocalizedError {
    case invalid, changed, invalidName, tooLong, existing, wrongFolder

    var errorDescription: String? {
      switch self {
      case .invalid: "Choose a valid EdiJoon project or project with media."
      case .changed: "This project changed or moved. Open it again before making changes."
      case .invalidName: "Use a name without slashes, colons, or a leading period."
      case .tooLong: "Use a shorter project name."
      case .existing: "A file with that name already exists. Choose another name."
      case .wrongFolder: "Select the folder containing this project."
      }
    }
  }

  private struct Identity: Equatable, Sendable {
    let device: UInt64
    let inode: UInt64

    init(_ root: URL) throws {
      let info = try FileManager.default.attributesOfItem(atPath: root.path)
      guard
        info[.type] as? FileAttributeType
          == (root.isPortableProject ? .typeDirectory : .typeRegular),
        let device = info[.systemNumber] as? NSNumber,
        let inode = info[.systemFileNumber] as? NSNumber
      else { throw Failure.invalid }
      self.device = device.uint64Value
      self.inode = inode.uint64Value
    }
  }

  static func inspect(_ url: URL, matching card: ProjectItem? = nil) async throws -> Self {
    guard url.isFileURL, url.host?.isEmpty != false || url.host == "localhost",
      url.isEdiJoonProject
    else { throw Failure.invalid }
    let access = FileAccess(url)
    try Task.checkCancellation()
    var problem: NSError?
    var result: Result<Self, Error>?
    NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &problem) {
      root in
      result = Result {
        guard root.path == url.path else { throw Failure.changed }
        let identity = try Identity(root)
        let stamp = try currentStamp(root)
        switch card {
        case .recent(let entry): try entry.checkIdentity(at: root)
        case .draft(let draft):
          var fresh = root
          fresh.removeAllCachedResourceValues()
          guard
            try fresh.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
              == draft.modified
          else { throw Failure.changed }
        case nil: break
        }
        let data = try ProjectFile.manifestData(ProjectFile.manifestURL(root))
        try ProjectFile.validateManifest(data, portable: root.isPortableProject, editingAt: root)
        return Self(url: url, manifest: data, identity: identity, stamp: stamp, access: access)
      }
    }
    if let problem { throw problem }
    guard let result else { throw Failure.invalid }
    return try result.get()
  }

  /// Some Files providers grant access to just the document. If the user
  /// selects its parent, keep the new folder grant alive for sibling writes.
  func authorized(in folder: URL) async throws -> Self {
    guard folder.isFileURL else { throw Failure.wrongFolder }
    let grant = FileAccess(folder)
    guard
      folder.standardizedFileURL.resolvingSymlinksInPath().path
        == url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path
    else { throw Failure.wrongFolder }
    let source = folder.appendingPathComponent(
      url.lastPathComponent, isDirectory: url.isPortableProject)
    let project = Self(
      url: source, manifest: manifest, identity: identity, stamp: stamp, access: grant)
    try project.verifyUnchanged()
    return project
  }

  private static func currentStamp(_ root: URL) throws -> ProjectStorage.FileStamp {
    let parent = root.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
    guard !parent.pathComponents.contains(where: { $0.lowercased().hasSuffix(".edijoonbundle") })
    else { throw Failure.invalid }
    if root.isPortableProject { try PortableProject.validateLayout(root) }
    guard let stamp = try ProjectStorage.FileStamp(ProjectFile.manifestURL(root))
    else { throw Failure.changed }
    return stamp
  }

  func verifyUnchanged() throws {
    try Task.checkCancellation()
    guard try Identity(url) == identity, try Self.currentStamp(url) == stamp,
      try ProjectFile.manifestData(ProjectFile.manifestURL(url)) == manifest
    else { throw Failure.changed }
  }

  private func sibling(_ name: String) -> URL {
    url.deletingLastPathComponent().appendingPathComponent(
      name + "." + url.pathExtension, isDirectory: url.isPortableProject)
  }

  private func destination(_ name: String) throws -> URL {
    var base = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if base != title, base.lowercased().hasSuffix("." + url.pathExtension.lowercased()) {
      base.removeLast(url.pathExtension.count + 1)
      base = base.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    // Check scalars, since a combining mark can make a path separator
    // part of a longer Swift Character.
    let separators = CharacterSet(charactersIn: "/:\\")
    guard !base.isEmpty, base.unicodeScalars.first != ".",
      !base.unicodeScalars.contains(where: {
        separators.contains($0) || $0.properties.generalCategory == .control
      })
    else { throw Failure.invalidName }
    guard base.utf8.count + 1 + url.pathExtension.utf8.count <= 255 else { throw Failure.tooLong }
    return sibling(base)
  }

  /// Inspect the directory entry itself, including dangling symbolic links.
  private func exists(_ target: URL) throws -> Bool {
    do {
      _ = try FileManager.default.attributesOfItem(atPath: target.path)
      return true
    } catch let error as CocoaError
      where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile
    {
      return false
    }
  }

  func rename(to name: String) async throws -> URL {
    let target = try destination(name)
    if target.path == url.path {
      try verifyUnchanged()
      return url
    }
    try Task.checkCancellation()
    let caseOnly = try exists(target)
    if caseOnly {
      guard url.lastPathComponent.caseInsensitiveCompare(target.lastPathComponent) == .orderedSame,
        try url.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
          .volumeSupportsCaseSensitiveNames == false,
        try Identity(target) == identity
      else { throw Failure.existing }
    }
    let coordinator = NSFileCoordinator()
    var problem: NSError?
    var result: Result<Void, Error>?
    coordinator.coordinate(
      writingItemAt: url, options: .forMoving, writingItemAt: target,
      options: .forReplacing, error: &problem
    ) { from, to in
      result = Result {
        guard from.path == url.path, to.path == target.path else { throw Failure.changed }
        try verifyUnchanged()
        coordinator.item(at: from, willMoveTo: to)
        try Self.move(from, to: target, caseOnly: caseOnly)
        coordinator.item(at: from, didMoveTo: target)
      }
    }
    if let problem { throw problem }
    guard let result else { throw Failure.changed }
    try result.get()
    return target
  }

  /// Publish without replacing an entry created by another app between name
  /// selection and the move. A case-only rename on a case-insensitive disk
  /// addresses one directory entry under both spellings.
  private static func move(_ source: URL, to destination: URL, caseOnly: Bool = false) throws {
    let flags: UInt32 = caseOnly ? 0 : UInt32(RENAME_EXCL)
    guard renamex_np(source.path, destination.path, flags) != 0 else { return }
    let code = errno
    switch code {
    case EEXIST: throw Failure.existing
    case EACCES, EPERM: throw CocoaError(.fileWriteNoPermission)
    case ENOTSUP, EINVAL:
      // Some file providers lack Darwin's exclusive-rename capability.
      try FileManager.default.moveItem(at: source, to: destination)
    default: throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
  }

  func suggestedCopyName() async throws -> String {
    var number = 1
    while true {
      try Task.checkCancellation()
      let suffix = number == 1 ? " copy" : " copy \(number)"
      var base = title
      while base.utf8.count + suffix.utf8.count + 1 + url.pathExtension.utf8.count > 255 {
        base.removeLast()
      }
      let candidate = base + suffix
      if try !exists(sibling(candidate)) { return candidate }
      number += 1
    }
  }

  // A portable copy can involve gigabytes of synchronous provider I/O.
  // Keep that work off both the UI and Swift's cooperative executor.
  private static let copyQueue = DispatchQueue(label: "EdiJoon.projectCopy", qos: .userInitiated)

  func duplicate(named name: String) async throws -> URL {
    try Task.checkCancellation()
    let target = try destination(name)
    return try await withCheckedThrowingContinuation { continuation in
      Self.copyQueue.async {
        continuation.resume(with: Result { try copyProject(to: target) })
      }
    }
  }

  private func copyProject(to target: URL) throws -> URL {
    guard try !exists(target) else { throw Failure.existing }
    let staged = try ProjectStorage.scratchFile("Copy." + url.pathExtension, beside: target)
    defer { try? FileManager.default.removeItem(at: staged.deletingLastPathComponent()) }
    var problem: NSError?
    var result: Result<Void, Error>?
    NSFileCoordinator().coordinate(
      readingItemAt: url, options: .withoutChanges, writingItemAt: target,
      options: [], error: &problem
    ) { from, to in
      result = Result {
        guard from.path == url.path, to.path == target.path else { throw Failure.changed }
        try verifyUnchanged()
        // Copy the whole package, including any retained embedded originals.
        // A linked project copies just its manifest without opening any media.
        if from.isPortableProject { try Self.validateContents(of: from) }
        try FileManager.default.copyItem(at: from, to: staged)
        // Local drafts are sorted by modification date. A new copy belongs
        // at the top even if the original was last edited months ago.
        try FileManager.default.setAttributes(
          [.modificationDate: Date()], ofItemAtPath: staged.path)
        try verifyUnchanged()
        try Self.move(staged, to: to)
      }
    }
    if let problem { throw problem }
    guard let result else { throw Failure.changed }
    try result.get()
    return target
  }

  /// Never reproduce links out of a package or attempt to copy special files.
  private static func validateContents(of package: URL) throws {
    let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
    var problem: Error?
    guard
      let entries = FileManager.default.enumerator(
        at: package, includingPropertiesForKeys: Array(keys),
        errorHandler: { _, error in
          problem = error
          return false
        })
    else { throw Failure.invalid }
    for case let file as URL in entries {
      try Task.checkCancellation()
      let info = try file.resourceValues(forKeys: keys)
      guard info.isSymbolicLink == false, info.isDirectory == true || info.isRegularFile == true
      else { throw Failure.invalid }
    }
    if let problem { throw problem }
  }

  func trash() async throws {
    try await trash { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
  }

  func trash(using moveToTrash: @Sendable (URL) throws -> Void) async throws {
    try write(options: .forDeleting, moveToTrash)
  }

  func saveThumbnail(_ data: Data) async throws {
    try ProjectFile.validateManifest(data, portable: url.isPortableProject)
    try write(options: url.isPortableProject ? [] : .forReplacing) { root in
      try data.write(to: ProjectFile.manifestURL(root), options: .atomic)
    }
  }

  private func write(options: NSFileCoordinator.WritingOptions, _ action: (URL) throws -> Void)
    throws
  {
    try Task.checkCancellation()
    var problem: NSError?
    var result: Result<Void, Error>?
    NSFileCoordinator().coordinate(writingItemAt: url, options: options, error: &problem) { root in
      result = Result {
        guard root.path == url.path else { throw Failure.changed }
        try verifyUnchanged()
        try action(root)
      }
    }
    if let problem { throw problem }
    guard let result else { throw Failure.changed }
    try result.get()
  }
}
