import Foundation
import Testing

@testable import StudioApp

@MainActor private func editingSession(
  _ action: (Studio, Skimmer, ProjectWorkspace, URL, UserDefaults) async throws -> Void
) async throws {
  let suite = "EdiJoon.Tests.Save." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let temp =
    ProcessInfo.processInfo.environment["EDIJOON_SCRATCH"]
    .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
  let root = temp.appendingPathComponent(suite, isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let workspace = ProjectWorkspace(
    recents: RecentProjects(defaults: defaults),
    draftFolder: root.appendingPathComponent("Drafts", isDirectory: true), delay: .milliseconds(55))
  let studio = Studio(motion: true, independent: true)
  let skim = Skimmer()
  defer { workspace.configureAutosave(false, studio: studio, skim: skim) }
  try await action(studio, skim, workspace, root, defaults)
}

@MainActor private func waitUntil(_ complete: @MainActor () -> Bool) async throws {
  let deadline = ContinuousClock.now + .seconds(8)
  while !complete() && ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(8))
  }
  try #require(complete())
}

@Test @MainActor func untitledDraftCoalescesEditsAndReopensThroughPersistentHistory() async throws {
  try await editingSession { studio, skim, workspace, _, defaults in
    workspace.edited(studio, skim: skim)
    await workspace.flush(studio, skim: skim)
    #expect(workspace.url == nil && workspace.recents.entries.isEmpty)
    try studio.importMedia([try await MediaFixtures.movie(), try await MediaFixtures.audio()])
    for step in 1...8 {
      studio.volume(Double(step) / 10)
      workspace.edited(studio, skim: skim)
    }
    #expect(!workspace.busy && workspace.url == nil)
    try await waitUntil { workspace.isDraft && !workspace.autosaving }
    let file = try #require(workspace.url)
    #expect(!workspace.dirty(studio, skim))
    #expect(
      try FileManager.default.contentsOfDirectory(atPath: workspace.draftFolder.path).count == 1)
    skim.keys = [studio.clips[0].art: [1, 9]]
    workspace.edited(studio, skim: skim)
    try await waitUntil { !workspace.autosaving && !workspace.dirty(studio, skim) }
    #expect(workspace.url == file && workspace.recents.entries.count == 1)
    let restored = ProjectWorkspace(
      recents: RecentProjects(defaults: defaults), draftFolder: workspace.draftFolder)
    let target = Studio(motion: true, independent: true)
    let marks = Skimmer()
    let draft = try #require(restored.recents.entries.first)
    #expect(draft.isDraft)
    restored.request(.recent(draft), studio: target, skim: marks)
    try await waitUntil { !restored.busy }
    #expect(restored.error == nil && restored.isDraft)
    #expect(target.clips[0].gain == 0.8 && target.clips.count == 2)
    #expect(marks.keys == skim.keys)
    restored.recents.clear()
    #expect(FileManager.default.fileExists(atPath: file.path))
  }
}

@Test @MainActor func disabledAutosaveAndProjectSwitchCannotPublishStaleTimers() async throws {
  try await editingSession { studio, skim, workspace, _, _ in
    studio.volume(0.28)
    workspace.edited(studio, skim: skim)
    workspace.configureAutosave(false, studio: studio, skim: skim)
    await workspace.flush(studio, skim: skim)
    #expect(workspace.url == nil && workspace.dirty(studio, skim))
    workspace.request(.new, studio: studio, skim: skim)
    try #require(workspace.confirmSwitch)
    workspace.confirmSwitch = false
    workspace.proceed(studio: studio, skim: skim)
    try await Task.sleep(for: .milliseconds(150))
    #expect(!workspace.dirty(studio, skim) && workspace.url == nil)
    #expect(!FileManager.default.fileExists(atPath: workspace.draftFolder.path))
  }
}

@Test @MainActor func backgroundSavesInPlaceAndRefusesConflictingChanges() async throws {
  try await editingSession { studio, skim, workspace, root, _ in
    let file = root.appendingPathComponent("Linked.edijoon")
    try await ProjectStorage.save(ProjectFile.encode(studio.snapshotForSaving()), to: file)
    workspace.request(.open(file), studio: studio, skim: skim)
    try await waitUntil { !workspace.busy }
    studio.select(0)
    studio.volume(0.4)
    workspace.edited(studio, skim: skim)
    workspace.background(studio, skim: skim)
    try await waitUntil { !workspace.autosaving && !workspace.dirty(studio, skim) }
    #expect(try await ProjectFile.read(file).clips[0].gain == 0.4)
    #expect(!workspace.isDraft && workspace.recents.entries.count == 1)
    let external = Studio(motion: true, independent: true)
    external.select(0)
    external.volume(0.7)
    let changed = try await ProjectFile.encode(external.snapshotForSaving())
    try changed.write(to: file, options: .atomic)
    studio.volume(0.2)
    await workspace.flush(studio, skim: skim)
    #expect(workspace.autosaveIssue != nil && workspace.dirty(studio, skim))
    #expect(try Data(contentsOf: file) == changed)
    #expect(studio.clips[0].gain == 0.2)
  }
}

@Test @MainActor func autosaveInsideAnOpenedBundleRetainsTheEntireCut() async throws {
  try await editingSession { studio, skim, workspace, root, _ in
    let original = Studio(motion: true, independent: true)
    try original.importMedia([try await MediaFixtures.movie()])
    let file = root.appendingPathComponent("Travel.edijoonbundle", isDirectory: true)
    try await ProjectFile.savePortable(original.snapshotForSaving(), to: file, updating: false)
    workspace.request(.open(file), studio: studio, skim: skim)
    try await waitUntil { !workspace.busy }
    try #require(workspace.portable)
    try studio.importMedia([try await MediaFixtures.audio()])
    await workspace.flush(studio, skim: skim)
    try #require(workspace.autosaveIssue == nil)
    studio.select(0)
    studio.seek(0.5)
    studio.split()
    await workspace.flush(studio, skim: skim)
    let actual = try await ProjectFile.read(file)
    #expect(actual.clips.count == 3)
    #expect(actual.clips.allSatisfy { $0.media?.url.path.hasPrefix(file.path + "/Media/") == true })
    #expect(
      workspace.recents.entries.count == 1 && workspace.recents.entries.first?.isPortable == true)
  }
}

@Test @MainActor func cancelledFilesPickerRearmsPendingDraft() async throws {
  try await editingSession { studio, skim, workspace, root, _ in
    studio.select(0)
    studio.volume(0.6)
    let staged = root.appendingPathComponent("delivery", isDirectory: true)
    try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: false)
    let item = ProjectWorkspace.Delivery(
      file: staged.appendingPathComponent("temporary.edijoon"),
      kind: .project(Data(), studio.revision, studio.snapshotForSaving()))
    workspace.delivery = item
    await workspace.flush(studio, skim: skim)
    #expect(workspace.url == nil)
    workspace.finishDelivery(item, to: nil, studio: studio, skim: skim)
    try await waitUntil { workspace.url != nil && !workspace.autosaving }
    let saved = try #require(workspace.url)
    #expect(try await ProjectFile.read(saved).clips[0].gain == 0.6)
    #expect(workspace.isDraft)
  }
}

@Test @MainActor func navigatingAwayBeforeDebounceFinishesPreservesTheDraft() async throws {
  try await editingSession { studio, skim, workspace, _, _ in
    studio.select(0)
    studio.volume(0.6)
    workspace.edited(studio, skim: skim)
    workspace.request(.new, studio: studio, skim: skim)
    try await waitUntil { !workspace.busy && !workspace.autosaving }
    #expect(workspace.url == nil && !workspace.confirmSwitch)
    let draft = try #require(workspace.recents.entries.first)
    let saved = try await workspace.recents.resolve(draft)
    #expect(try await ProjectFile.read(saved).clips[0].gain == 0.6)
    #expect(studio.clips.isEmpty && workspace.screen(for: studio) == .empty)
  }
}

@Test @MainActor func livePackageUsesTheCopiedMediaAfterAnExternalDriveDisconnects() async throws {
  try await editingSession { studio, skim, workspace, root, _ in
    let package = root.appendingPathComponent("Cut.edijoonbundle", isDirectory: true)
    let builder = Studio(motion: true, independent: true)
    try builder.importMedia([try await MediaFixtures.movie()])
    try await ProjectFile.savePortable(builder.snapshotForSaving(), to: package, updating: false)
    workspace.request(.open(package), studio: studio, skim: skim)
    try await waitUntil { !workspace.busy }
    let source = root.appendingPathComponent("Drive.wav")
    let audio = try await MediaFixtures.audio()
    try FileManager.default.copyItem(at: audio.url, to: source)
    try studio.importMedia([try await MediaSource.open(source), try await MediaSource.open(source)])
    let version = studio.revision
    let ids = studio.clips.map(\.id)
    await workspace.flush(studio, skim: skim)
    try #require(workspace.autosaveIssue == nil)
    #expect(studio.revision == version && studio.clips.map(\.id) == ids)
    try FileManager.default.removeItem(at: source)
    #expect(
      studio.clips.allSatisfy { $0.media?.url.path.hasPrefix(package.path + "/Media/") == true })
    #expect(studio.clips[1].media === studio.clips[2].media)
    studio.select(1)
    studio.remove()
    await workspace.flush(studio, skim: skim)
    #expect(workspace.autosaveIssue == nil)
    studio.undo()
    #expect(studio.clips.map(\.id) == ids)
    try await MediaExport.write(
      studio.clips, format: studio.format,
      to: root.appendingPathComponent("Mixed.mov")
    ) { _ in }
    let newFile = root.appendingPathComponent("Second.edijoonbundle", isDirectory: true)
    let snapshot = studio.snapshotForSaving()
    let data = try await ProjectFile.savePortable(snapshot, to: newFile, updating: false)
    let staging = root.appendingPathComponent("staged", isDirectory: true)
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
    let item = ProjectWorkspace.Delivery(
      file: staging.appendingPathComponent("Temp.edijoonbundle"),
      kind: .project(data, studio.revision, snapshot))
    workspace.delivery = item
    workspace.finishDelivery(item, to: newFile, studio: studio, skim: skim)
    try await waitUntil { !workspace.busy }
    try FileManager.default.removeItem(at: package)
    #expect(
      workspace.url == newFile
        && studio.clips.allSatisfy {
          $0.media?.url.path.hasPrefix(newFile.path + "/Media/") == true
        })
    try await MediaExport.write(
      studio.clips, format: studio.format,
      to: root.appendingPathComponent("From second.mov")
    ) { _ in }
  }
}

@Test @MainActor func welcomeCreatesNoFilesAndSampleIsOptIn() async throws {
  try await editingSession { _, skim, workspace, _, _ in
    let studio = Studio(motion: true, independent: true, empty: true)
    #expect(workspace.screen(for: studio) == .welcome)
    #expect(!workspace.dirty(studio, skim))
    workspace.request(.new, studio: studio, skim: skim)
    #expect(workspace.screen(for: studio) == .empty)
    #expect(!studio.canUndo && !studio.canRedo)
    workspace.edited(studio, skim: skim)
    await workspace.flush(studio, skim: skim)
    workspace.request(.welcome, studio: studio, skim: skim)
    #expect(workspace.screen(for: studio) == .welcome)
    #expect(!FileManager.default.fileExists(atPath: workspace.draftFolder.path))
    workspace.request(.sample, studio: studio, skim: skim)
    #expect(workspace.screen(for: studio) == .timeline)
    #expect(!studio.imported && !studio.clips.isEmpty && !studio.canUndo)
    #expect(workspace.recents.entries.isEmpty)
    workspace.configureAutosave(false, studio: studio, skim: skim)
    studio.volume(0.45)
    workspace.request(.welcome, studio: studio, skim: skim)
    #expect(workspace.confirmSwitch && workspace.screen(for: studio) == .timeline)
    workspace.cancelSwitch()
    workspace.confirmSwitch = false
    #expect(workspace.dirty(studio, skim))
  }
}

@Test @MainActor func welcomeCheckpointsAndReopensFromGalleryOrDrafts() async throws {
  try await editingSession { _, skim, workspace, _, _ in
    let studio = Studio(motion: true, independent: true, empty: true)
    workspace.request(.new, studio: studio, skim: skim)
    try studio.importMedia([try await MediaFixtures.audio()])
    #expect(workspace.screen(for: studio) == .timeline)
    studio.volume(0.37)
    skim.keys = [studio.clips[0].art: [1]]
    workspace.request(.welcome, studio: studio, skim: skim)
    try await waitUntil { !workspace.busy && !workspace.autosaving }
    #expect(workspace.screen(for: studio) == .welcome)
    #expect(!workspace.dirty(studio, skim) && skim.keys.isEmpty && workspace.url == nil)
    let item = try #require(workspace.recents.entries.first)
    workspace.request(.recent(item), studio: studio, skim: skim)
    try await waitUntil { !workspace.busy }
    #expect(workspace.screen(for: studio) == .timeline && workspace.isDraft)
    #expect(studio.clips.first?.gain == 0.37 && !skim.keys.isEmpty)
    workspace.request(.welcome, studio: studio, skim: skim)
    workspace.recents.clear()
    let drafts = try await LocalDraft.list(in: workspace.draftFolder)
    let draft = try #require(drafts.first)
    workspace.request(.open(draft.url), studio: studio, skim: skim)
    try await waitUntil { !workspace.busy }
    #expect(workspace.screen(for: studio) == .timeline && workspace.isDraft)
    #expect(studio.clips.first?.gain == 0.37)
  }
}

@Test @MainActor func failedOpenLeavesWelcomeReadyToRetry() async throws {
  try await editingSession { _, skim, workspace, root, _ in
    let studio = Studio(motion: true, independent: true, empty: true)
    let url = root.appendingPathComponent("Direct.edijoon")
    workspace.request(.open(url), studio: studio, skim: skim)
    try await waitUntil { !workspace.busy }
    #expect(workspace.error != nil && workspace.screen(for: studio) == .welcome)
    #expect(workspace.recents.entries.isEmpty)
    workspace.error = nil
    let original = Studio(motion: true, independent: true)
    try await ProjectStorage.save(ProjectFile.encode(original.snapshotForSaving()), to: url)
    workspace.request(.open(url), studio: studio, skim: skim)
    try await waitUntil { !workspace.busy }
    #expect(workspace.error == nil && workspace.screen(for: studio) == .timeline)
    #expect(workspace.recents.entries.first?.title == "Direct")
  }
}

@Test @MainActor func namedDraftKeepsItsTitleWhenOpenedAndAutosaved() async throws {
  try await editingSession { studio, skim, workspace, _, _ in
    studio.volume(0.4)
    await workspace.flush(studio, skim: skim)
    #expect(workspace.isDraft && workspace.name == nil)
    workspace.request(.welcome, studio: studio, skim: skim)
    let entry = try #require(workspace.recents.entries.first)
    let item = ProjectItem.recent(entry)
    let file = try await ProjectFiles.inspect(item.resolve(in: workspace.recents), matching: item)
    try await ProjectOperation(item, .rename)
      .apply(to: file, in: workspace.recents, name: "Morning Ferry")
    let renamed = try #require(workspace.recents.entries.first)
    workspace.request(.recent(renamed), studio: studio, skim: skim)
    try await waitUntil { !workspace.busy }
    #expect(workspace.isDraft && workspace.name == "Morning Ferry")
    studio.volume(0.88)
    await workspace.flush(studio, skim: skim)
    #expect(workspace.url?.lastPathComponent == "Morning Ferry.edijoon")
    #expect(workspace.name == "Morning Ferry")
  }
}
