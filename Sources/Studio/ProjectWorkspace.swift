import SwiftUI
import UniformTypeIdentifiers

extension UTType {
  static let ediJoonProject = UTType(
    exportedAs: "com.github.mim-armand.edijoon.project", conformingTo: .json)
}

enum ProjectAction {
  case new, open, save, saveAs, export, settings
}

/// Project reads and writes use a fixed revision. The live workspace changes
/// only after the file, references and every edit have been validated.
@MainActor final class ProjectWorkspace: ObservableObject {
  enum Picker: Equatable {
    case media, project
    case replacement(Int)
    var types: [UTType] { self == .project ? [.ediJoonProject] : [.movie, .audio] }
  }
  enum Switch {
    case new
    case open(URL)
    case finish(() -> Void)
  }
  enum Page: String, Identifiable {
    case settings, export
    var id: String { rawValue }
  }

  struct Delivery: Identifiable {
    let id = UUID()
    let file: URL
    let isProject: Bool
    let revision: UInt64
    let marks: [Int: Set<Int>]

    func cleanup() { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
  }

  @Published var page: Page?
  @Published var picker: Picker = .media
  @Published var confirmSwitch = false
  @Published var missing: MissingMedia?
  @Published var delivery: Delivery?
  @Published var error: String?
  @Published private(set) var url: URL?
  @Published private(set) var operation: String?
  @Published private(set) var progress: Double?
  @Published private var savedRevision: UInt64? = 0
  private var savedMarks: [Int: Set<Int>] = [:]
  private var job: Task<Void, Never>?
  private var next: Switch?
  private var afterSave: Switch?
  private weak var savingSkim: Skimmer?
  private var opening: URL?
  private var replacements: [Int: URL] = [:]
  var busy: Bool { operation != nil || delivery != nil }
  var name: String? { url?.deletingPathExtension().lastPathComponent }

  func dirty(_ studio: Studio, _ skim: Skimmer) -> Bool {
    savedRevision != studio.revision || savedMarks != skim.keys
  }

  func cancel() { job?.cancel() }

  private func run(_ label: String, work: @escaping @MainActor () async throws -> Void) {
    guard !busy else { return }
    operation = label
    progress = nil
    job = Task {
      defer {
        operation = nil
        progress = nil
        job = nil
      }
      do { try await work() } catch let unresolved as MissingMedia {
        if !Task.isCancelled { missing = unresolved }
      } catch {
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }

  func request(_ action: Switch, studio: Studio, skim: Skimmer) {
    guard !busy, !confirmSwitch else { return }
    studio.playing = false
    next = action
    if dirty(studio, skim) { confirmSwitch = true } else { proceed(studio: studio, skim: skim) }
  }

  func proceed(studio: Studio, skim: Skimmer) {
    let action = next
    next = nil
    replacements = [:]
    switch action {
    case .open(let url):
      opening = url
      load(studio: studio, skim: skim)
    case .new:
      let sample = Studio(motion: true, independent: true)
      do {
        try studio.restore(sample.snapshotForSaving())
        skim.keys = [:]
        savedMarks = [:]
        url = nil
        savedRevision = studio.revision
      } catch { self.error = error.localizedDescription }
    case .finish(let finish): finish()
    case nil: break
    }
  }

  func cancelSwitch() { next = nil }

  func saveAndProceed(studio: Studio, skim: Skimmer) {
    let continuation = next
    next = nil
    save(studio, skim: skim, asCopy: false, then: continuation)
  }

  func replace(_ file: URL, id: Int, studio: Studio, skim: Skimmer) {
    replacements[id] = file
    load(studio: studio, skim: skim)
  }

  private func load(studio: Studio, skim: Skimmer) {
    guard let source = opening else { return }
    let version = studio.revision
    run("Opening project") { [self] in
      let snapshot = try await ProjectFile.read(source, replacements: replacements)
      try Task.checkCancellation()
      guard version == studio.revision else { throw WorkspaceError.changed }
      try studio.restore(snapshot)
      skim.keys = snapshot.marks
      savedMarks = snapshot.marks
      url = source
      savedRevision = replacements.isEmpty ? studio.revision : nil
      replacements = [:]
      opening = nil
      studio.announce("Opened \(source.lastPathComponent)")
    }
  }

  func save(_ studio: Studio, skim: Skimmer, asCopy: Bool, then continuation: Switch? = nil) {
    guard !busy else { return }
    let suggested = (name ?? "Untitled") + ".edijoon"
    var destination = asCopy ? nil : url
    #if os(macOS)
      if destination == nil {
        guard let chosen = Self.destination(suggested, type: .ediJoonProject) else { return }
        destination = chosen
      }
    #endif
    afterSave = continuation
    savingSkim = skim
    let version = studio.revision
    let snapshot = studio.snapshotForSaving(marks: skim.keys)
    run("Saving project") { [self] in
      let data = try await ProjectFile.encode(snapshot)
      try Task.checkCancellation()
      if let destination {
        try await ProjectStorage.save(data, to: destination)
        complete(
          destination, project: true, version: version, marks: snapshot.marks, studio: studio)
      } else {
        let temp = try ProjectStorage.scratchFile(suggested)
        do {
          try await ProjectStorage.save(data, to: temp)
          delivery = Delivery(file: temp, isProject: true, revision: version, marks: snapshot.marks)
        } catch {
          try? FileManager.default.removeItem(at: temp.deletingLastPathComponent())
          throw error
        }
      }
    }
  }

  func export(_ studio: Studio, filename: String) {
    guard studio.imported, !busy else { return }
    let movie = studio.clips.contains(where: \.hasVideo)
    let ext = movie ? "mov" : "m4a"
    let suggested = filename + "." + ext
    var destination: URL?
    #if os(macOS)
      guard let chosen = Self.destination(suggested, type: movie ? .quickTimeMovie : .mpeg4Audio)
      else { return }
      destination = chosen
    #endif
    let clips = studio.clips
    let protected = studio.retainedMediaURLs
    let format = studio.format
    let version = studio.revision
    run(movie ? "Exporting movie" : "Exporting audio") { [self] in
      let target = try await ProjectStorage.prepareExport(destination, protecting: protected)
      let temp = try ProjectStorage.scratchFile(suggested, beside: destination)
      defer {
        if delivery == nil {
          try? FileManager.default.removeItem(at: temp.deletingLastPathComponent())
        }
      }
      try await MediaExport.write(clips, format: format, to: temp) { [weak self] value in
        await self?.report(value)
      }
      try Task.checkCancellation()
      if let target {
        try await ProjectStorage.publish(temp, to: target)
        complete(target.url, project: false, version: version, marks: [:], studio: studio)
      } else {
        delivery = Delivery(file: temp, isProject: false, revision: version, marks: [:])
      }
    }
  }

  private func report(_ value: Double) { progress = value }

  func finishDelivery(_ item: Delivery, to destination: URL?, studio: Studio) {
    guard delivery?.id == item.id else { return }
    if let destination {
      complete(
        destination, project: item.isProject, version: item.revision, marks: item.marks,
        studio: studio)
    }
    item.cleanup()
    delivery = nil
  }

  private func complete(
    _ destination: URL, project: Bool, version: UInt64, marks: [Int: Set<Int>], studio: Studio
  ) {
    if project {
      url = destination
      savedMarks = marks
      savedRevision = version
      if let continuation = afterSave, let skim = savingSkim {
        // Start the next operation after this save and the Files picker have unwound.
        afterSave = nil
        Task { @MainActor in
          guard !self.dirty(studio, skim), !self.busy else { return }
          self.next = continuation
          self.proceed(studio: studio, skim: skim)
        }
      }
    }
    studio.announce((project ? "Saved " : "Exported ") + destination.lastPathComponent)
  }

  #if os(macOS)
    private static func destination(_ name: String, type: UTType) -> URL? {
      let panel = NSSavePanel()
      panel.allowedContentTypes = [type]
      panel.canCreateDirectories = true
      panel.nameFieldStringValue = name
      panel.isExtensionHidden = false
      return panel.runModal() == .OK ? panel.url : nil
    }
  #endif
}

enum WorkspaceError: LocalizedError {
  case changed, original, projectExtension
  var errorDescription: String? {
    switch self {
    case .changed: "The timeline changed while opening the file. Please reopen it."
    case .original: "Choose a different name. This file is part of your timeline."
    case .projectExtension: "Choose a project file ending in .edijoon."
    }
  }
}

enum ProjectStorage {
  /// Use a unique directory, never the final file, for an in-progress encode.
  static func scratchFile(_ name: String, beside destination: URL? = nil) throws -> URL {
    guard !name.isEmpty, !name.contains("/"), !name.contains("\0"), name != ".", name != ".."
    else { throw CocoaError(.fileWriteInvalidFileName) }
    if let destination {
      // A save panel can grant access to just the destination. Ask the OS
      // for a writable staging directory on the same volume for atomic delivery.
      let directory = try FileManager.default.url(
        for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination,
        create: true)
      return directory.appendingPathComponent(name)
    }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
      ".EdiJoon-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    return folder.appendingPathComponent(name)
  }

  struct ExportTarget: Sendable {
    let url: URL
    fileprivate let previous: FileStamp?
    fileprivate let protected: [URL]
  }

  /// Only replace the same file that was approved in the save panel. A long
  /// encode gives another app time to create or modify the destination.
  fileprivate struct FileStamp: Equatable, Sendable {
    let volume: UInt64
    let number: UInt64
    let size: UInt64
    let modified: Date

    init?(_ url: URL) throws {
      let files = FileManager.default
      guard files.fileExists(atPath: url.path) else { return nil }
      let attributes = try files.attributesOfItem(atPath: url.path)
      guard attributes[.type] as? FileAttributeType == .typeRegular,
        let volume = attributes[.systemNumber] as? NSNumber,
        let number = attributes[.systemFileNumber] as? NSNumber,
        let size = attributes[.size] as? NSNumber,
        let modified = attributes[.modificationDate] as? Date
      else { throw CocoaError(.fileWriteFileExists) }
      self.volume = volume.uint64Value
      self.number = number.uint64Value
      self.size = size.uint64Value
      self.modified = modified
    }
  }

  static func prepareExport(_ destination: URL?, protecting sources: [URL]) async throws
    -> ExportTarget?
  {
    guard let url = destination else { return nil }
    guard url.isFileURL, ["mov", "m4a"].contains(url.pathExtension.lowercased()) else {
      throw CocoaError(.fileWriteInvalidFileName)
    }
    try ensureSeparate(url, from: sources)
    return try ExportTarget(url: url, previous: FileStamp(url), protected: sources)
  }

  // Compare resolved paths as well as file identities. Different spellings
  // and hard links can point to one file on the destination volume.
  private static func ensureSeparate(_ url: URL, from sources: [URL]) throws {
    let target = url.standardizedFileURL.resolvingSymlinksInPath()
    let identity = try? target.resourceValues(forKeys: [.fileResourceIdentifierKey])
      .fileResourceIdentifier
    for source in sources {
      try Task.checkCancellation()
      let original = source.standardizedFileURL.resolvingSymlinksInPath()
      if original.path == target.path { throw WorkspaceError.original }
      if let identity,
        let other = try? original.resourceValues(forKeys: [.fileResourceIdentifierKey])
          .fileResourceIdentifier,
        identity.isEqual(other)
      {
        throw WorkspaceError.original
      }
    }
  }

  static func save(_ data: Data, to url: URL) async throws {
    guard url.isFileURL, url.pathExtension.lowercased() == "edijoon" else {
      throw WorkspaceError.projectExtension
    }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    try Task.checkCancellation()
    var coordination: NSError?
    var failure: Error?
    NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordination)
    { output in
      do { try data.write(to: output, options: .atomic) } catch { failure = error }
    }
    if let problem = coordination ?? failure { throw problem }
  }

  static func publish(_ temp: URL, to target: ExportTarget) async throws {
    try Task.checkCancellation()
    let destination = target.url
    try ensureSeparate(destination, from: target.protected)
    guard temp.pathExtension.lowercased() == destination.pathExtension.lowercased() else {
      throw CocoaError(.fileWriteInvalidFileName)
    }
    if let previous = target.previous {
      guard try FileStamp(destination) == previous else { throw CocoaError(.fileWriteFileExists) }
      _ = try FileManager.default.replaceItemAt(destination, withItemAt: temp)
    } else {
      try FileManager.default.moveItem(at: temp, to: destination)
    }
  }
}
