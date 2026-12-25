import Foundation
import Testing

@testable import StudioApp

private func withProjectFiles(
  _ test: (URL, ProjectFiles) async throws -> Void
) async throws {
  let temp =
    ProcessInfo.processInfo.environment["EDIJOON_SCRATCH"]
    .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
  let folder = temp.appendingPathComponent("Files-\(UUID())", isDirectory: true)
  let files = FileManager.default
  try files.createDirectory(at: folder, withIntermediateDirectories: false)
  defer { try? files.removeItem(at: folder) }
  let source = folder.appendingPathComponent("Interview.wav")
  let url = folder.appendingPathComponent("Documentary.edijoon")
  try files.copyItem(at: try await MediaFixtures.audio().url, to: source)
  let studio = Studio(motion: true, independent: true, empty: true)
  try studio.importMedia([try await MediaSource.open(source)])
  try await ProjectFile.encode(studio.snapshotForSaving()).write(to: url)
  try await test(folder, ProjectFiles.inspect(url))
}

@Test func welcomeRenameAndDuplicatePreserveTheLinkedProjectAndOriginalRecording() async throws {
  try await withProjectFiles { folder, project in
    let files = FileManager.default
    let media = folder.appendingPathComponent("Interview.wav")
    let original = try Data(contentsOf: media)
    let first = try await project.suggestedCopyName()
    #expect(first == "Documentary copy")
    let copy = try await project.duplicate(named: first)
    #expect(try await project.suggestedCopyName() == "Documentary copy 2")
    #expect(copy.lastPathComponent == "Documentary copy.edijoon")
    #expect(try Data(contentsOf: copy) == project.manifest)
    let renamed = try await project.rename(to: "  Part 1. Final.edijoon  ")
    #expect(renamed.lastPathComponent == "Part 1. Final.edijoon")
    #expect(!files.fileExists(atPath: project.url.path))
    #expect(try Data(contentsOf: renamed) == project.manifest)

    // Use a private directory in the test sandbox instead of the system Trash.
    let trash = folder.appendingPathComponent("Moved.edijoon")
    let item = try await ProjectFiles.inspect(renamed)
    try await item.trash { try FileManager.default.moveItem(at: $0, to: trash) }
    #expect(!files.fileExists(atPath: renamed.path))
    #expect(try Data(contentsOf: trash) == project.manifest)
    #expect(try Data(contentsOf: media) == original)
    #expect(try await ProjectFile.read(copy).clips.first?.title == "Interview.wav")
  }
}

@Test func welcomeDuplicateCopiesAPortableProjectIncludingItsMedia() async throws {
  try await withProjectFiles { folder, project in
    let bundle = folder.appendingPathComponent("Film.edijoonbundle", isDirectory: true)
    try await ProjectFile.savePortable(ProjectFile.read(project.url), to: bundle, updating: false)
    let item = try await ProjectFiles.inspect(bundle)
    let copy = try await item.duplicate(named: "Trailer")
    #expect(copy.lastPathComponent == "Trailer.edijoonbundle")
    let renamed = try await item.rename(to: "Feature")
    #expect(renamed.lastPathComponent == "Feature.edijoonbundle")
    let original = try await ProjectFiles.inspect(renamed)
    let trash = folder.appendingPathComponent("Trash.edijoonbundle", isDirectory: true)
    try await original.trash { try FileManager.default.moveItem(at: $0, to: trash) }
    let reopened = try await ProjectFile.readVersioned(copy)
    #expect(reopened.manifest == item.manifest)
    let local = try #require(reopened.snapshot.clips.first?.media?.url)
    #expect(local.path.hasPrefix(copy.path + "/Media/"))
    #expect(
      try Data(contentsOf: local)
        == Data(contentsOf: folder.appendingPathComponent("Interview.wav")))

    let link = copy.appendingPathComponent("Media/Redirected")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
    let altered = try await ProjectFiles.inspect(copy)
    await #expect(throws: ProjectFiles.Failure.invalid) {
      try await altered.duplicate(named: "Another")
    }
    #expect(
      !FileManager.default.fileExists(
        atPath: folder.appendingPathComponent("Another.edijoonbundle").path))
  }
}

@Test func welcomeActionsRespectCaseOnlyChangesAndSelectedFolderPermissions() async throws {
  try await withProjectFiles { folder, project in
    await #expect(throws: ProjectFiles.Failure.wrongFolder) {
      try await project.authorized(in: folder.deletingLastPathComponent())
    }
    let granted = try await project.authorized(in: folder)
    let lower = try await granted.rename(to: "documentary")
    #expect(
      try FileManager.default.contentsOfDirectory(atPath: folder.path).contains(
        "documentary.edijoon"))
    let refreshed = try await ProjectFiles.inspect(lower)
    #expect(try await refreshed.rename(to: "documentary") == lower)
    #expect(refreshed.manifest == project.manifest)
  }
}

@Test func welcomeActionsRejectUnsafeNamesAndNeverOverwriteExistingEntries() async throws {
  try await withProjectFiles { folder, project in
    let files = FileManager.default
    for name in ["", " \n ", "a/b", "a/\u{301}b", "../escape", ".hidden", "x:y", "x\0y", "x\\y"] {
      await #expect(throws: ProjectFiles.Failure.invalidName) { try await project.rename(to: name) }
      await #expect(throws: ProjectFiles.Failure.invalidName) {
        try await project.duplicate(named: name)
      }
    }
    let existing = folder.appendingPathComponent("Existing.edijoon")
    let dangling = folder.appendingPathComponent("Dangling.edijoon")
    let missing = folder.appendingPathComponent("Missing.edijoon")
    try Data([7, 9]).write(to: existing)
    try files.createSymbolicLink(at: dangling, withDestinationURL: missing)
    for name in ["Existing", "Dangling"] {
      await #expect(throws: ProjectFiles.Failure.existing) { try await project.rename(to: name) }
      await #expect(throws: ProjectFiles.Failure.existing) {
        try await project.duplicate(named: name)
      }
    }
    #expect(try Data(contentsOf: existing) == Data([7, 9]))
    #expect(try files.destinationOfSymbolicLink(atPath: dangling.path) == missing.path)
    #expect(!files.fileExists(atPath: missing.path))
    #expect(try Data(contentsOf: project.url) == project.manifest)
  }
}

@Test func welcomeActionsRejectChangedOrReplacedProjectsAndNeverFallBackToDeleting() async throws {
  try await withProjectFiles { folder, project in
    let files = FileManager.default
    await #expect(throws: CocoaError.self) {
      try await project.trash { _ in throw CocoaError(.fileWriteNoPermission) }
    }
    #expect(try Data(contentsOf: project.url) == project.manifest)
    // A newly supplied file at the old path can even have identical contents.
    try files.moveItem(at: project.url, to: folder.appendingPathComponent("Backup.edijoon"))
    try project.manifest.write(to: project.url)
    await #expect(throws: ProjectFiles.Failure.changed) { try await project.rename(to: "Other") }
    await #expect(throws: ProjectFiles.Failure.changed) {
      try await project.duplicate(named: "Cut")
    }
    await #expect(throws: ProjectFiles.Failure.changed) {
      try await project.trash { _ in Issue.record("Should not trash a different document") }
    }
    #expect(!files.fileExists(atPath: folder.appendingPathComponent("Cut.edijoon").path))
    #expect(try Data(contentsOf: project.url) == project.manifest)
    let beforeEdit = try await ProjectFiles.inspect(project.url)
    try Data([3, 4, 5]).write(to: project.url)
    #expect(throws: ProjectFiles.Failure.changed) { try beforeEdit.verifyUnchanged() }
    await #expect(throws: (any Error).self) { try await ProjectFiles.inspect(project.url) }
  }
}

@Test func welcomeNeverFollowsProjectSymlinksOrManipulatesPackageContentsAsProjects() async throws {
  try await withProjectFiles { folder, project in
    let files = FileManager.default
    let alias = folder.appendingPathComponent("Alias.edijoon")
    try files.createSymbolicLink(at: alias, withDestinationURL: project.url)
    await #expect(throws: (any Error).self) { try await ProjectFiles.inspect(alias) }
    let bundle = folder.appendingPathComponent("Edit.edijoonbundle", isDirectory: true)
    try files.createDirectory(at: bundle, withIntermediateDirectories: false)
    let nested = bundle.appendingPathComponent("Nested.edijoon")
    try files.copyItem(at: project.url, to: nested)
    await #expect(throws: ProjectFiles.Failure.invalid) { try await ProjectFiles.inspect(nested) }
    #expect(try Data(contentsOf: project.url) == project.manifest)
  }
}
