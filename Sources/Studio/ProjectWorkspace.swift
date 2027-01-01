import SwiftUI
import UniformTypeIdentifiers

extension UTType {
  static let ediJoonBundle = UTType(
    exportedAs: "com.github.mim-armand.edijoon.bundle", conformingTo: .package)
  static let ediJoonProject = UTType(
    exportedAs: "com.github.mim-armand.edijoon.project", conformingTo: .json)
}

enum ProjectAction: Equatable {
  case welcome, new, sample, open, recents, save, saveAs, portable, export, settings
  case recent(RecentProjects.Entry)
}

extension URL {
  var isPortableProject: Bool { pathExtension.lowercased() == "edijoonbundle" }
  var isEdiJoonProject: Bool { isPortableProject || pathExtension.lowercased() == "edijoon" }
}

/// Project reads and writes use a fixed revision. The live workspace changes
/// only after the file, references and every edit have been validated.
@MainActor final class ProjectWorkspace: ObservableObject {
  enum Picker: Equatable {
    case media, project
    case replacement(Int)
    var types: [UTType] {
      self == .project ? [.ediJoonProject, .ediJoonBundle] : [.movie, .audio, .image]
    }
  }
  struct FileRequest {
    let id = UUID()
    let project: UUID
    let picker: Picker
    let libraryOnly: Bool
  }
  @Published private(set) var fileRequest: FileRequest?
  @Published var choosingFile = false

  func choose(_ picker: Picker, for studio: Studio, libraryOnly: Bool = false) {
    guard !busy, !confirmSwitch else { return }
    fileRequest = FileRequest(project: studio.projectID, picker: picker, libraryOnly: libraryOnly)
    choosingFile = true
  }

  func dismissPicker() {
    choosingFile = false
    fileRequest = nil
  }

  // SwiftUI dismisses the picker before delivering the URLs. A project switch
  // or a second picker can intervene, even when the clip IDs look the same.
  func finishPicker(_ request: FileRequest?, for studio: Studio) -> FileRequest? {
    guard let request, request.id == fileRequest?.id else { return nil }
    dismissPicker()
    return request.project == studio.projectID && !busy && !confirmSwitch ? request : nil
  }
  enum Screen: Equatable { case welcome, empty, timeline }
  @Published private var newProject = false
  func screen(for studio: Studio) -> Screen {
    if !studio.clips.isEmpty { return .timeline }
    return newProject || url != nil || studio.canUndo || studio.editing.hasChanges
      || studio.imported
      ? .empty : .welcome
  }

  enum Switch {
    case welcome, new, sample
    case open(URL)
    case recent(RecentProjects.Entry)
    case finish(() -> Void)
  }
  enum Page: String, Identifiable {
    case settings, export, portable, recents
    var id: String { rawValue }
  }

  struct Delivery: Identifiable {
    let id = UUID()
    let file: URL
    enum Kind {
      case project(Data, UInt64, ProjectSnapshot)
      case portableCopy, media
    }
    let kind: Kind

    func cleanup() { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
  }

  let recents: RecentProjects
  let draftFolder: URL
  private let delay: Duration
  private var manifest: Data?
  var history: ProjectHistory { ProjectHistory(drafts: draftFolder) }
  func keepVersion() async throws {
    guard let manifest, let url, !busy, !autosaving else { throw WorkspaceError.changed }
    try await history.capture(manifest, for: url)
  }
  @Published private(set) var isDraft = false
  @Published private(set) var collectionProgress: Double?
  @Published private(set) var autosaving = false
  @Published private(set) var autosaveIssue: String?
  @Published private var switching = false
  private var enabled = true
  private var pending: Task<Void, Never>?
  private var writer: Task<Void, Never>?
  private var firstEdit: ContinuousClock.Instant?

  init(recents: RecentProjects? = nil, draftFolder: URL? = nil, delay: Duration = .seconds(2)) {
    self.recents = recents ?? .shared
    self.delay = delay
    self.draftFolder =
      draftFolder
      ?? URL.applicationSupportDirectory
      .appendingPathComponent(Bundle.main.bundleIdentifier ?? "EdiJoon", isDirectory: true)
      .appendingPathComponent("Drafts", isDirectory: true)
  }

  @Published var page: Page?
  @Published var management: ProjectOperation?
  @Published var confirmSwitch = false
  @Published var missing: MissingMedia?
  @Published var delivery: Delivery?
  @Published var error: String?
  @Published private(set) var url: URL? {
    didSet {
      // Hide the generated timestamp in the editor, but keep any name that
      // the user gave a draft for both the title and the next Save dialog.
      let title = url?.deletingPathExtension().lastPathComponent
      generatedName =
        title?.range(
          of: #"^Draft \d{4}-\d{2}-\d{2} \d{2}\.\d{2}\.\d{2} · [A-F0-9]{6}$"#,
          options: .regularExpression) != nil
    }
  }
  private var generatedName = false
  @Published private(set) var operation: String?
  @Published private(set) var progress: Double?
  @Published private(set) var savingToPhotos = false
  @Published private var savedRevision: UInt64? = 0
  private var savedMarks: [Int: Set<Int>] = [:]
  private var job: Task<Void, Never>?
  private var next: Switch?
  private var afterSave: Switch?
  private weak var savingSkim: Skimmer?
  private var opening: URL?
  private var replacements: [Int: URL] = [:]
  var busy: Bool { management != nil || operation != nil || delivery != nil || switching }
  var name: String? {
    isDraft && generatedName ? nil : url?.deletingPathExtension().lastPathComponent
  }
  var portable: Bool { url?.isPortableProject == true }

  func status(_ studio: Studio, _ skim: Skimmer) -> String {
    if autosaveIssue != nil { return "Autosave failed · Save As to keep your edits" }
    if autosaving { return "Saving…" }
    if dirty(studio, skim) { return enabled ? "Autosave pending" : "Edited" }
    if isDraft { return "Draft saved on this device" }
    if portable { return "Saved with media" }
    return url == nil ? "New project" : "Saved"
  }

  func dirty(_ studio: Studio, _ skim: Skimmer) -> Bool {
    savedRevision != studio.revision || savedMarks != skim.keys
  }

  func cancel() {
    // A PhotoKit transaction can't be rolled back once submitted.
    if !savingToPhotos { job?.cancel() }
  }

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
      await writer?.value
      do {
        try Task.checkCancellation()
        try await work()
      } catch let unresolved as MissingMedia {
        if !Task.isCancelled { missing = unresolved }
      } catch {
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }

  func request(_ action: Switch, studio: Studio, skim: Skimmer) {
    guard !busy, !confirmSwitch else { return }
    dismissPicker()
    studio.playing = false
    stopPending()
    checkpoint(studio, skim: skim)
    if let writer {
      switching = true
      Task {
        await writer.value
        switching = false
        request(action, studio: studio, skim: skim)
      }
      return
    }
    next = action
    if dirty(studio, skim) { confirmSwitch = true } else { proceed(studio: studio, skim: skim) }
  }

  func proceed(studio: Studio, skim: Skimmer) {
    let action = next
    next = nil
    replacements = [:]
    switch action {
    case .recent(let entry):
      load(studio: studio, skim: skim, recent: entry)
    case .open(let url):
      opening = url
      load(studio: studio, skim: skim)
    case .welcome, .new, .sample:
      if case .sample = action {
        do {
          let sample = Studio(motion: true, independent: true)
          try studio.restore(sample.snapshotForSaving())
        } catch {
          self.error = error.localizedDescription
          return
        }
      } else if !studio.startEmptyProject() {
        error = WorkspaceError.changed.localizedDescription
        return
      }
      if case .new = action { newProject = true } else { newProject = false }
      skim.loadMarks([:], at: studio.rate)
      savedMarks = [:]
      url = nil
      opening = nil
      isDraft = false
      manifest = nil
      autosaveIssue = nil
      savedRevision = studio.revision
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

  func openOffline(studio: Studio, skim: Skimmer) {
    load(studio: studio, skim: skim, allowOffline: true)
  }

  private func load(
    studio: Studio, skim: Skimmer, recent: RecentProjects.Entry? = nil, allowOffline: Bool = false
  ) {
    let version = studio.revision
    run("Opening project") { [self] in
      if let recent { opening = try await recents.resolve(recent) }
      guard let source = opening else { return }
      let (snapshot, data) = try await ProjectFile.readVersioned(
        source, replacements: replacements, allowOffline: allowOffline)
      try Task.checkCancellation()
      guard version == studio.revision else { throw WorkspaceError.changed }
      try studio.restore(snapshot)
      newProject = false
      skim.loadMarks(snapshot.marks, at: studio.rate)
      savedMarks = snapshot.marks
      url = source
      isDraft =
        source.deletingLastPathComponent().standardizedFileURL.path
        == draftFolder.standardizedFileURL.path
      manifest = data
      autosaveIssue = nil
      savedRevision = replacements.isEmpty ? studio.revision : nil
      replacements = [:]
      opening = nil
      await recents.record(source, draft: isDraft)
      let offline = snapshot.allMedia.values.filter(\.isOffline).count
      studio.announce(
        offline > 0
          ? "\(offline) offline · Use Relink to locate media" : "Opened \(source.lastPathComponent)"
      )
    }
  }

  func save(_ studio: Studio, skim: Skimmer, asCopy: Bool, then continuation: Switch? = nil) {
    guard screen(for: studio) != .welcome, !busy else { return }
    let bundle = portable
    let suggested = (name ?? "Untitled") + (bundle ? ".edijoonbundle" : ".edijoon")
    var destination = asCopy || isDraft ? nil : url
    #if os(macOS)
      if destination == nil {
        guard
          let chosen = Self.destination(suggested, type: bundle ? .ediJoonBundle : .ediJoonProject)
        else {
          edited(studio, skim: skim)
          return
        }
        destination = chosen
      }
    #endif
    stopPending()
    afterSave = continuation
    savingSkim = skim
    run("Saving project") { [self] in
      let version = studio.revision
      let snapshot = studio.snapshotForSaving(marks: skim.marks(for: studio))
      let file = try destination ?? ProjectStorage.scratchFile(suggested)
      let inPlace = !asCopy && !isDraft && file == url
      do {
        let data = try await ProjectStorage.write(
          snapshot, to: file, expected: inPlace ? manifest : nil, history: history
        ) { [weak self] value in
          await self?.report(value)
        }
        let kind = Delivery.Kind.project(data, version, snapshot)
        if destination != nil {
          try await complete(file, kind: kind, studio: studio)
        } else {
          delivery = Delivery(file: file, kind: kind)
        }
      } catch {
        if destination == nil {
          try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        }
        throw error
      }
    }
  }

  /// A portable copy is a deliverable. Keep the active project, undo stack,
  /// and autosave destination intact while writing it.
  func copyWithMedia(_ studio: Studio, skim: Skimmer, filename: String) {
    guard !busy else { return }
    let suggested = filename + ".edijoonbundle"
    var destination: URL?
    #if os(macOS)
      guard let chosen = Self.destination(suggested, type: .ediJoonBundle) else { return }
      destination = chosen
    #endif
    checkpoint(studio, skim: skim)
    run("Collecting media") { [self] in
      // A pending package save can replace external URLs with their local copies.
      let snapshot = studio.snapshotForSaving(marks: skim.marks(for: studio))
      let file = try destination ?? ProjectStorage.scratchFile(suggested)
      do {
        try await ProjectFile.savePortable(snapshot, to: file, updating: false) {
          [weak self] value in
          await self?.report(value)
        }
        if destination != nil {
          try await complete(file, kind: .portableCopy, studio: studio)
        } else {
          delivery = Delivery(file: file, kind: .portableCopy)
        }
      } catch {
        if destination == nil {
          try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        }
        throw error
      }
    }
  }

  func export(
    _ studio: Studio, skim: Skimmer, filename: String, photos: PhotoExport? = nil,
    options requested: ExportOptions? = nil, range: Range<Int>? = nil
  ) {
    guard studio.imported, !studio.clips.isEmpty, !busy else { return }
    let options = requested ?? .defaults(studio.clips)
    let movie = options.container.movie
    guard movie || photos == nil else { return }
    let ext = options.container.rawValue
    let suggested = filename + "." + ext
    var destination: URL?
    #if os(macOS)
      if photos == nil {
        guard let chosen = Self.destination(suggested, type: options.container.type) else { return }
        guard chosen.pathExtension.lowercased() == ext else {
          error = "Use the .\(ext) extension for this export or choose a different format."
          return
        }
        destination = chosen
      }
    #endif
    checkpoint(studio, skim: skim)
    run(movie ? "Exporting movie" : "Exporting audio") { [self] in
      let clips = studio.clips
      let protected = studio.retainedMediaURLs
      let format = studio.format
      if let photos {
        operation = "Checking Photos access"
        try await photos.authorize()
        try Task.checkCancellation()
        operation = "Exporting movie"
      }
      let target = try await ProjectStorage.prepareExport(destination, protecting: protected)
      let temp = try ProjectStorage.scratchFile(suggested, beside: destination)
      defer {
        if delivery == nil {
          try? FileManager.default.removeItem(at: temp.deletingLastPathComponent())
        }
      }
      try await MediaExport.write(clips, format: format, to: temp, options: options, range: range) {
        [weak self] value in
        await self?.report(value)
      }
      try Task.checkCancellation()
      if let photos {
        savingToPhotos = true
        defer { savingToPhotos = false }
        progress = nil
        operation = "Saving to Photos"
        try await photos.save(temp)
        studio.announce("Saved to Photos")
      } else if let target {
        try await ProjectStorage.publish(temp, to: target)
        try await complete(target.url, kind: .media, studio: studio)
      } else {
        delivery = Delivery(file: temp, kind: .media)
      }
    }
  }

  private func report(_ value: Double) { progress = value }

  func finishDelivery(_ item: Delivery, to destination: URL?, studio: Studio, skim: Skimmer) {
    guard delivery?.id == item.id else { return }
    item.cleanup()
    delivery = nil
    if let destination {
      run("Finishing save") { [self] in
        try await complete(destination, kind: item.kind, studio: studio)
      }
    } else {
      edited(studio, skim: skim)
    }
  }

  private func complete(_ destination: URL, kind: Delivery.Kind, studio: Studio) async throws {
    switch kind {
    case .project(let data, let version, let snapshot):
      let local = try await ProjectFile.relocations(snapshot, manifest: data, to: destination)
      studio.relocateMedia(local)
      url = destination
      isDraft = false
      manifest = data
      savedMarks = snapshot.marks
      savedRevision = version
      autosaveIssue = nil
      await recents.record(destination)
      if let continuation = afterSave, let skim = savingSkim {
        afterSave = nil
        Task { @MainActor in
          guard !self.dirty(studio, skim), !self.busy else { return }
          self.next = continuation
          self.proceed(studio: studio, skim: skim)
        }
      }
      studio.announce("Saved \(destination.lastPathComponent)")
    case .portableCopy:
      await recents.record(destination)
      studio.announce("Saved a copy with media · \(destination.lastPathComponent)")
    case .media: studio.announce("Exported \(destination.lastPathComponent)")
    }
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
  case changed, original, projectExtension, conflict
  var errorDescription: String? {
    switch self {
    case .changed: "The timeline changed while opening the file. Please reopen it."
    case .original: "Choose a different name. This file is part of your timeline."
    case .conflict:
      "The project changed outside EdiJoon or is unavailable. Use Save Project As to keep both versions."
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
  struct FileStamp: Equatable, Sendable {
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
    guard url.isFileURL, ExportOptions.Container(rawValue: url.pathExtension.lowercased()) != nil
    else {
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

  static func write(
    _ snapshot: ProjectSnapshot, to url: URL, expected: Data?, history: ProjectHistory? = nil,
    progress: @escaping @Sendable (Double) async -> Void = { _ in }
  ) async throws -> Data {
    if url.isPortableProject {
      return try await ProjectFile.savePortable(
        snapshot, to: url, updating: expected != nil,
        expectedManifest: expected, history: history, progress: progress)
    }
    let data = try await ProjectFile.encode(snapshot)
    try await save(data, to: url, expected: expected, history: history)
    return data
  }

  static func save(_ data: Data, to url: URL, expected: Data? = nil, history: ProjectHistory? = nil)
    async throws
  {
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
      do {
        try Task.checkCancellation()
        if let expected, (try? ProjectFile.manifestData(output)) != expected {
          throw WorkspaceError.conflict
        }
        if let history, FileManager.default.fileExists(atPath: output.path) {
          let current = try expected ?? ProjectFile.manifestData(output)
          if !current.isEmpty { try history.beforeWrite(current, replacingWith: data, at: url) }
        }
        try data.write(to: output, options: .atomic)
      } catch { failure = error }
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

// Delay small bursts of edits, but checkpoint continuous editing at least
// every ten seconds when the previous write has finished.
extension ProjectWorkspace {
  static let autosaveKey = "EdiJoon.autosave"

  func configureAutosave(_ value: Bool, studio: Studio, skim: Skimmer) {
    enabled = value
    if value {
      edited(studio, skim: skim)
    } else {
      stopPending()
    }
  }

  private func stopPending() {
    pending?.cancel()
    pending = nil
    firstEdit = nil
  }

  func edited(_ studio: Studio, skim: Skimmer) {
    skim.marks(for: studio)
    pending?.cancel()
    guard enabled, autosaveIssue == nil, !switching, !confirmSwitch,
      dirty(studio, skim) || autosaving
    else {
      firstEdit = nil
      return
    }
    let now = ContinuousClock.now
    let first = firstEdit ?? now
    firstEdit = first
    let deadline = min(now + delay, first + .seconds(10))
    pending = Task { [weak self, weak studio, weak skim] in
      do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
      guard let self, let studio, let skim else { return }
      await self.flush(studio, skim: skim)
    }
  }

  /// Only one write can be in flight. Never publish the current revision
  /// as saved if the user edited further while the old snapshot was on disk.
  func flush(_ studio: Studio, skim: Skimmer) async {
    if let writer { await writer.value }
    if let job { await job.value }
    guard !Task.isCancelled else { return }
    checkpoint(studio, skim: skim)
    await writer?.value
  }

  /// Start a checkpoint before a long export, project switch or app suspension.
  /// Explicit operations wait for it, while normal editing can continue.
  private func checkpoint(_ studio: Studio, skim: Skimmer) {
    guard screen(for: studio) != .welcome, enabled, autosaveIssue == nil, !confirmSwitch, !busy,
      writer == nil,
      dirty(studio, skim)
    else { return }
    firstEdit = nil
    let version = studio.revision
    let snapshot = studio.snapshotForSaving(marks: skim.marks(for: studio))
    let existing = url
    let expected = manifest
    let draft = isDraft || existing == nil
    let folder = draftFolder
    autosaving = true
    let task = Task { @MainActor in
      defer {
        writer = nil
        collectionProgress = nil
        autosaving = false
      }
      do {
        let destination: URL
        if let existing {
          destination = existing
        } else {
          destination = try await ProjectStorage.newDraft(in: folder)
        }
        let data = try await ProjectStorage.write(
          snapshot, to: destination, expected: expected, history: history
        ) {
          [weak workspace = self] value in
          await workspace?.showCollectionProgress(value)
        }
        let local = try await ProjectFile.relocations(snapshot, manifest: data, to: destination)
        studio.relocateMedia(local)
        url = destination
        isDraft = draft
        manifest = data
        savedRevision = version
        savedMarks = snapshot.marks
        autosaveIssue = nil
        await recents.record(destination, draft: draft)
        if existing == nil { studio.announce("Draft saved on this device · Open Recent") }
      } catch {
        if !Task.isCancelled {
          autosaveIssue = error.localizedDescription
          studio.announce("Autosave failed. Use Save Project As to keep your changes.")
        }
      }
    }
    writer = task
  }

  private func showCollectionProgress(_ value: Double) {
    collectionProgress = value
  }

  func background(_ studio: Studio, skim: Skimmer) {
    guard enabled, dirty(studio, skim) || autosaving else { return }
    stopPending()
    checkpoint(studio, skim: skim)
    guard let active = writer else { return }
    #if os(iOS)
      let lease = BackgroundSave()
      lease.begin(active)
    #endif
    Task {
      await active.value
      #if os(iOS)
        lease.finish()
      #endif
      if !active.isCancelled, dirty(studio, skim), !busy, autosaveIssue == nil, enabled {
        background(studio, skim: skim)
      }
    }
  }
}

#if os(iOS)
  /// Tie expiration to the specific checkpoint and end the system task
  /// immediately, even if a file provider is slow to acknowledge cancellation.
  @MainActor private final class BackgroundSave {
    private var token: UIBackgroundTaskIdentifier = .invalid

    func begin(_ task: Task<Void, Never>) {
      token = UIApplication.shared.beginBackgroundTask(withName: "Save EdiJoon project") {
        [weak self] in
        task.cancel()
        self?.finish()
      }
    }

    func finish() {
      guard token != .invalid else { return }
      let current = token
      token = .invalid
      UIApplication.shared.endBackgroundTask(current)
    }
  }
#endif

extension ProjectStorage {
  static func newDraft(in folder: URL) async throws -> URL {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
    let stamp = formatter.string(from: Date())
    let name = "Draft \(stamp) · \(UUID().uuidString.prefix(6)).edijoon"
    return folder.appendingPathComponent(name, isDirectory: false)
  }
}
