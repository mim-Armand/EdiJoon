import Foundation
import Testing

@testable import StudioApp

private func storageFolder() throws -> URL {
  let temp =
    ProcessInfo.processInfo.environment["EDIJOON_SCRATCH"]
    .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
  let folder = temp.appendingPathComponent(UUID().uuidString, isDirectory: true)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  return folder
}

@Test @MainActor func explicitSaveFinishesBeforeLeavingTheProject() async throws {
  let folder = try storageFolder()
  defer { try? FileManager.default.removeItem(at: folder) }
  let file = folder.appendingPathComponent("A cut.edijoon")
  let studio = Studio(motion: true, independent: true)
  let skim = Skimmer()
  let suite = "EdiJoon.Tests." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let workspace = ProjectWorkspace(
    recents: RecentProjects(defaults: defaults),
    draftFolder: folder.appendingPathComponent("Drafts"))
  workspace.configureAutosave(false, studio: studio, skim: skim)
  #expect(!workspace.dirty(studio, skim))
  try await ProjectStorage.save(ProjectFile.encode(studio.snapshotForSaving()), to: file)
  workspace.request(.open(file), studio: studio, skim: skim)
  let clock = ContinuousClock()
  let limit = clock.now.advanced(by: .seconds(8))
  while workspace.busy && clock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
  try #require(workspace.url == file)
  #expect(!workspace.dirty(studio, skim))
  skim.keys = [0: [12]]
  #expect(workspace.dirty(studio, skim))
  var left = false
  workspace.request(.finish { left = true }, studio: studio, skim: skim)
  #expect(workspace.confirmSwitch && !left)
  workspace.confirmSwitch = false
  workspace.cancelSwitch()
  #expect(!left && workspace.dirty(studio, skim))
  studio.select(0)
  studio.volume(0.25)
  workspace.request(.finish { left = true }, studio: studio, skim: skim)
  workspace.confirmSwitch = false
  workspace.saveAndProceed(studio: studio, skim: skim)
  #expect(!left)
  while !left && clock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
  #expect(left && !workspace.dirty(studio, skim))
  let restored = try await ProjectFile.read(file)
  #expect(restored.clips[0].gain == 0.25)
  #expect(restored.marks == skim.keys)
}

@Test func exportProtectsOriginalsThroughHistoryAndFileAliases() async throws {
  let folder = try storageFolder()
  defer { try? FileManager.default.removeItem(at: folder) }
  let files = FileManager.default
  let original = folder.appendingPathComponent("source.mov")
  let fixture = try await MediaFixtures.movie()
  try files.copyItem(at: fixture.url, to: original)
  let video = try await MediaSource.open(original)
  let audio = try await MediaFixtures.audio()
  let studio = Studio(motion: true, independent: true)
  try studio.importMedia([video, audio])
  studio.select(0)
  studio.remove()
  try #require(studio.clips.count == 1 && studio.clips.first?.hasVideo == false)
  let protected = studio.retainedMediaURLs
  #expect(protected.contains(original))
  let symlink = folder.appendingPathComponent("alias.mov")
  try files.createSymbolicLink(at: symlink, withDestinationURL: original)
  let hardLink = folder.appendingPathComponent("other.mov")
  try files.linkItem(at: original, to: hardLink)
  for destination in [original, symlink, hardLink] {
    await #expect(throws: WorkspaceError.original) {
      try await ProjectStorage.prepareExport(destination, protecting: protected)
    }
  }
  let staged = folder.appendingPathComponent("staged.mov")
  try Data([1, 2, 3]).write(to: staged)
  let path = folder.appendingPathComponent("later.mov")
  let planned = try await ProjectStorage.prepareExport(path, protecting: protected)
  let target = try #require(planned)
  try files.createSymbolicLink(at: path, withDestinationURL: original)
  await #expect(throws: WorkspaceError.original) {
    try await ProjectStorage.publish(staged, to: target)
  }
  studio.undo()
  #expect(studio.clips[0].media?.url == original)
  #expect(try Data(contentsOf: original) == Data(contentsOf: fixture.url))
}

@Test func deliverMovieReplacesOnlyAfterSuccessfulEncoding() async throws {
  let folder = try storageFolder()
  defer { try? FileManager.default.removeItem(at: folder) }
  let file = folder.appendingPathComponent("Output.mov")
  await #expect(throws: WorkspaceError.projectExtension) {
    try await ProjectStorage.save(Data(), to: file)
  }
  for value in [Data([1]), Data([2])] {
    let temp = try ProjectStorage.scratchFile("edit.mov", beside: file)
    defer { try? FileManager.default.removeItem(at: temp.deletingLastPathComponent()) }
    try value.write(to: temp)
    let planned = try await ProjectStorage.prepareExport(file, protecting: [])
    try await ProjectStorage.publish(temp, to: #require(planned))
    #expect(try Data(contentsOf: file) == value)
  }
  #expect(throws: CocoaError.self) { try ProjectStorage.scratchFile("../elsewhere.mov") }
}

@Test func movieCannotReplaceAFileCreatedOrChangedWhileRendering() async throws {
  let folder = try storageFolder()
  defer { try? FileManager.default.removeItem(at: folder) }
  let file = folder.appendingPathComponent("Output.mov")
  let temp = folder.appendingPathComponent("staged.mov")
  try Data([0]).write(to: temp)
  for value in [Data([1]), Data([1, 2])] {
    let planned = try await ProjectStorage.prepareExport(file, protecting: [])
    let target = try #require(planned)
    try value.write(to: file)
    await #expect(throws: CocoaError.self) {
      try await ProjectStorage.publish(temp, to: target)
    }
    #expect(try Data(contentsOf: file) == value)
  }
}
