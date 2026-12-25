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
    case nil: break
    }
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

  func save(_ studio: Studio, skim: Skimmer, asCopy: Bool) {
    guard !busy else { return }
    let suggested = (name ?? "Untitled") + ".edijoon"
    var destination = asCopy ? nil : url
    #if os(macOS)
      if destination == nil {
        guard let chosen = Self.destination(suggested, type: .ediJoonProject) else { return }
        destination = chosen
      }
    #endif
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
    let format = studio.format
    let version = studio.revision
    run(movie ? "Exporting movie" : "Exporting audio") { [self] in
      let temp = try ProjectStorage.scratchFile(suggested, beside: destination)
      defer {
        if delivery == nil {
          try? FileManager.default.removeItem(at: temp.deletingLastPathComponent())
        }
      }
      if let destination { try ProjectStorage.validateExport(destination, clips: clips) }
      try await MediaExport.write(clips, format: format, to: temp) { [weak self] value in
        await self?.report(value)
      }
      try Task.checkCancellation()
      if let destination {
        try await ProjectStorage.publish(temp, at: destination)
        complete(destination, project: false, version: version, marks: [:], studio: studio)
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
    let base = destination?.deletingLastPathComponent() ?? FileManager.default.temporaryDirectory
    let folder = base.appendingPathComponent(".EdiJoon-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    return folder.appendingPathComponent(name)
  }

  static func validateExport(_ url: URL, clips: [Clip]) throws {
    let target = url.standardizedFileURL.resolvingSymlinksInPath()
    guard
      !clips.contains(where: {
        $0.media?.url.standardizedFileURL.resolvingSymlinksInPath() == target
      })
    else { throw WorkspaceError.original }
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

  static func publish(_ temp: URL, at destination: URL) async throws {
    try Task.checkCancellation()
    if FileManager.default.fileExists(atPath: destination.path) {
      _ = try FileManager.default.replaceItemAt(destination, withItemAt: temp)
    } else {
      try FileManager.default.moveItem(at: temp, to: destination)
    }
  }
}
