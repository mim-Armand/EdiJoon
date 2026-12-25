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
    workspace.configureAutosave(true, studio: studio, skim: skim)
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
