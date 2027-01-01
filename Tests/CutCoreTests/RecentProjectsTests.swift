import Foundation
import Testing

@testable import StudioApp

@MainActor
private func withHistory(
  _ exercise: (RecentProjects, UserDefaults, URL) async throws -> Void
) async throws {
  let name = "EdiJoon.Tests.Recent.\(UUID().uuidString)"
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let base =
    ProcessInfo.processInfo.environment["EDIJOON_SCRATCH"]
    .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
  let folder = base.appendingPathComponent(name, isDirectory: true)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: folder) }
  try await exercise(RecentProjects(defaults: defaults), defaults, folder)
}

@Test @MainActor func recentProjectsPersistInUseOrderAndClearWithoutDeletingFiles() async throws {
  try await withHistory { history, defaults, folder in
    let a = folder.appendingPathComponent("Cut one.edijoon")
    let b = folder.appendingPathComponent("Mix.edijoonbundle", isDirectory: true)
    try Data([1]).write(to: a)
    try FileManager.default.createDirectory(at: b, withIntermediateDirectories: false)
    await history.record(a, draft: true)
    let initial = try #require(history.entries.first)
    #expect(initial.isDraft && !initial.isPortable)
    #expect(initial.detail == "On this device")
    await history.record(b)
    #expect(history.entries.map(\.title) == ["Mix", "Cut one"])
    try Data([2]).write(to: a, options: .atomic)
    await history.record(a)
    let reopened = RecentProjects(defaults: defaults)
    #expect(reopened.entries.map(\.title) == ["Cut one", "Mix"])
    let first = try #require(reopened.entries.first)
    let last = try #require(reopened.entries.last)
    #expect(first.id == initial.id && !first.isDraft)
    #expect(last.isPortable && last.detail == folder.lastPathComponent)
    let linked = try await reopened.resolve(first)
    let portable = try await reopened.resolve(last)
    #expect(try Data(contentsOf: linked) == Data([2]))
    #expect(portable.lastPathComponent == b.lastPathComponent)
    reopened.forget(first)
    #expect(RecentProjects(defaults: defaults).entries.map(\.id) == [last.id])
    reopened.clear()
    #expect(RecentProjects(defaults: defaults).entries.isEmpty)
    #expect(FileManager.default.fileExists(atPath: a.path))
    #expect(FileManager.default.fileExists(atPath: b.path))
  }
}

@Test @MainActor func savingOnePortableDraftInvalidatesOnlyItsOwnCovers() async throws {
  try await withHistory { history, _, folder in
    let first = folder.appendingPathComponent("First.edijoonbundle", isDirectory: true)
    let other = folder.appendingPathComponent("Other.edijoonbundle", isDirectory: true)
    for url in [first, other] {
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
      await history.record(url, draft: true)
    }
    let drafts = try await LocalDraft.list(in: folder)
    let draft = ProjectItem.draft(try #require(drafts.first { $0.url == first }))
    let untouched = ProjectItem.draft(try #require(drafts.first { $0.url == other }))
    let recent = ProjectItem.recent(try #require(history.entries.last))
    let initial = history.coverVersion(draft)
    let unchanged = history.coverVersion(untouched)
    #expect(initial == history.coverVersion(recent) && initial > 0)
    await history.record(first, draft: true)
    #expect(history.coverVersion(draft) > initial)
    #expect(history.coverVersion(recent) == history.coverVersion(draft))
    #expect(history.coverVersion(untouched) == unchanged)
  }
}

@Test @MainActor func choosingThumbnailRefreshesAPortableDraftEvenAfterForgettingIt() async throws {
  try await withHistory { history, _, folder in
    let url = folder.appendingPathComponent("Draft.edijoonbundle", isDirectory: true)
    let studio = Studio(motion: true, independent: true)
    try await ProjectFile.savePortable(studio.snapshotForSaving(), to: url, updating: false)
    await history.record(url, draft: true)
    // Reuse the same directory metadata, as a provider may do after a manifest-only save.
    let draft = ProjectItem.draft(try #require(try await LocalDraft.list(in: folder).first))
    for frame in [8, 19] {
      if frame == 19 { history.clear() }
      let oldVersion = history.coverVersion(draft)
      let file = try await ProjectFiles.inspect(url)
      let session = try await ProjectFile.thumbnailSession(url, manifest: file.manifest)
      try await ProjectOperation(draft, .thumbnail)
        .apply(to: file, in: history, session: session, frame: frame)
      #expect(history.coverVersion(draft) > oldVersion)
      if frame == 8 {
        let entry = try #require(history.entries.first)
        #expect(history.coverVersion(.recent(entry)) == history.coverVersion(draft))
      } else {
        #expect(history.entries.isEmpty)
      }
    }
  }
}

@Test @MainActor func recentsHandleRenamesAndDisconnectedProjects() async throws {
  try await withHistory { history, defaults, folder in
    let file = folder.appendingPathComponent("Original.edijoon")
    let moved = folder.appendingPathComponent("Renamed.edijoon")
    try Data([1]).write(to: file)
    await history.record(file)
    try FileManager.default.moveItem(at: file, to: moved)
    let reopened = RecentProjects(defaults: defaults)
    let entry = try #require(reopened.entries.first)
    let target = try await reopened.resolve(entry)
    #expect(target.lastPathComponent == moved.lastPathComponent)
    await reopened.record(target)
    #expect(reopened.entries.map(\.title) == ["Renamed"])
    let renamed = try #require(reopened.entries.first)
    try FileManager.default.removeItem(at: moved)
    await #expect(throws: (any Error).self) { try await reopened.resolve(renamed) }
    #expect(RecentProjects(defaults: defaults).entries.map(\.id) == [renamed.id])
  }
}

@Test @MainActor func historyCapsAtTwelveAndKeepsDistinctProjectsWithOneName() async throws {
  try await withHistory { history, defaults, folder in
    for i in 0..<13 {
      let parent = folder.appendingPathComponent("Folder \(i)", isDirectory: true)
      try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
      let file = parent.appendingPathComponent("Interview.edijoon")
      try Data().write(to: file)
      await history.record(file)
    }
    let movie = folder.appendingPathComponent("source.mov")
    try Data().write(to: movie)
    await history.record(movie)
    await history.record(folder.appendingPathComponent("unknown.edijoon"))
    let restored = RecentProjects(defaults: defaults)
    #expect(restored.entries.map(\.detail) == (1...12).reversed().map { "Folder \($0)" })
  }
}

@Test @MainActor func concurrentRecentProjectRequestsPreserveUseOrder() async throws {
  try await withHistory { history, defaults, folder in
    let names = ["One", "Two", "Three", "One", "Four", "Two"]
    for name in Set(names) {
      try Data().write(to: folder.appendingPathComponent(name + ".edijoon"))
    }
    var requested: [String] = []
    let requests = names.map { name in
      Task { @MainActor in
        requested.removeAll { $0 == name }
        requested.insert(name, at: 0)
        await history.record(folder.appendingPathComponent(name + ".edijoon"))
      }
    }
    for request in requests { await request.value }
    #expect(RecentProjects(defaults: defaults).entries.map(\.title) == requested)
  }
}

@Test @MainActor func welcomeEditsProjectFilesAndPreservesHistoryOrder() async throws {
  try await withHistory { recents, defaults, folder in
    let studio = Studio(motion: true, independent: true)
    studio.seek(2)
    let original = try await ProjectFile.encode(studio.snapshotForSaving())
    let url = folder.appendingPathComponent("Ferry.edijoon")
    let other = folder.appendingPathComponent("Sunrise.edijoon")
    try original.write(to: url)
    try original.write(to: other)
    await recents.record(url)
    await recents.record(other)
    let first = try #require(recents.entries.last)
    let item = ProjectItem.recent(first)
    let file = try await ProjectFiles.inspect(item.resolve(in: recents), matching: item)
    let rename = ProjectOperation(item, .rename)
    await #expect(throws: (any Error).self) {
      try await rename.apply(to: file, in: recents, name: "Sunrise")
    }
    #expect(recents.entries.map(\.title) == ["Sunrise", "Ferry"])
    try await rename.apply(to: file, in: recents, name: "Island")
    #expect(recents.entries.map(\.title) == ["Sunrise", "Island"])
    let renamed = try #require(RecentProjects(defaults: defaults).entries.last)
    let fresh = ProjectItem.recent(renamed)
    let moved = try await ProjectFiles.inspect(fresh.resolve(in: recents))
    #expect(moved.title == "Island" && !FileManager.default.fileExists(atPath: url.path))
    let picker = try await ProjectFile.thumbnailSession(moved.url, manifest: moved.manifest)
    try await ProjectOperation(fresh, .thumbnail)
      .apply(to: moved, in: recents, session: picker, frame: 220)
    let updated = try #require(recents.entries.last)
    #expect(updated != renamed && updated.title == "Island")
    let source = ProjectItem.recent(updated)
    let changed = try await ProjectFiles.inspect(source.resolve(in: recents))
    let newName = try await changed.suggestedCopyName()
    try await ProjectOperation(source, .duplicate)
      .apply(to: changed, in: recents, name: newName)
    let reopened = RecentProjects(defaults: defaults)
    #expect(reopened.entries.map(\.title) == ["Island copy", "Sunrise", "Island"])
    let copy = try #require(reopened.entries.first)
    let result = try await ProjectFile.read(reopened.resolve(copy))
    #expect(result.thumbnailFrame == 220 && result.playhead == studio.playheadFrame)
    #expect(try Data(contentsOf: other) == original)
  }
}

@Test @MainActor func managingADraftKeepsBothViewsConsistentAfterClearingHistory() async throws {
  try await withHistory { recents, defaults, folder in
    let draft = folder.appendingPathComponent("Untitled.edijoon")
    let studio = Studio(motion: true, independent: true)
    try await ProjectFile.encode(studio.snapshotForSaving()).write(to: draft)
    await recents.record(draft, draft: true)
    let before = recents.draftRevision
    let item = ProjectItem.draft(try #require(try await LocalDraft.list(in: folder).first))
    try await ProjectOperation(item, .rename)
      .apply(to: ProjectFiles.inspect(draft, matching: item), in: recents, name: "Night train")
    #expect(recents.draftRevision > before && recents.entries.first?.title == "Night train")
    let entry = try #require(recents.entries.first)
    let saved = try await ProjectFiles.inspect(recents.resolve(entry))
    recents.clear()
    let next = ProjectItem.draft(try #require(try await LocalDraft.list(in: folder).first))
    let session = try await ProjectFile.thumbnailSession(saved.url, manifest: saved.manifest)
    try await ProjectOperation(next, .thumbnail)
      .apply(to: saved, in: recents, session: session, frame: 6)
    #expect(recents.entries.isEmpty)
    let refresh = try await ProjectFiles.inspect(saved.url)
    try await ProjectOperation(next, .duplicate)
      .apply(to: refresh, in: recents, name: "Outtakes")
    let duplicate = try #require(recents.entries.first)
    #expect(duplicate.isDraft && duplicate.title == "Outtakes")
    let outtakes = try await ProjectFiles.inspect(recents.resolve(duplicate))
    let removed = folder.appendingPathComponent("removed")
    try await outtakes.trash { try FileManager.default.moveItem(at: $0, to: removed) }
    await recents.update(.recent(duplicate), after: .delete, at: nil)
    #expect(RecentProjects(defaults: defaults).entries.isEmpty)
    #expect(try await LocalDraft.list(in: folder).map(\.url) == [saved.url])
    #expect(try await ProjectFile.read(saved.url).thumbnailFrame == 6)
  }
}

@Test @MainActor func choosingAPortableCoverDoesNotRewriteMediaOrClobberAnotherEdit() async throws {
  try await withHistory { recents, _, folder in
    let url = folder.appendingPathComponent("Transfer.edijoonbundle", isDirectory: true)
    let studio = Studio(motion: true, independent: true, empty: true)
    try studio.importMedia([try await MediaFixtures.movie()])
    try await ProjectFile.savePortable(studio.snapshotForSaving(), to: url, updating: false)
    await recents.record(url)
    let entry = try #require(recents.entries.first)
    let file = try await ProjectFiles.inspect(url, matching: .recent(entry))
    let session = try await ProjectFile.thumbnailSession(url, manifest: file.manifest)
    let change = ProjectOperation(.recent(entry), .thumbnail)
    let before = try await ProjectFile.read(url)
    let media = try #require(before.clips.first?.media?.url)
    let stamp = try #require(try ProjectStorage.FileStamp(media))
    try await change.apply(to: file, in: recents, session: session, frame: 19)
    #expect(try ProjectStorage.FileStamp(media) == stamp)
    await #expect(throws: (any Error).self) {
      try await change.apply(to: file, in: recents, session: session, frame: 45)
    }
    let restored = try await ProjectFile.read(url)
    #expect(restored.thumbnailFrame == 19 && restored.playhead == before.playhead)
    #expect(recents.entries.count == 1 && recents.entries[0].isPortable)
  }
}

@Test @MainActor func managementRejectsAReplacementAtTheSamePathBeforeConfirmation() async throws {
  try await withHistory { recents, defaults, folder in
    let url = folder.appendingPathComponent("Mountain.edijoon")
    let studio = Studio(motion: true, independent: true)
    try await ProjectFile.encode(studio.snapshotForSaving()).write(to: url)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1_234_567_890)],
      ofItemAtPath: url.path)
    await recents.record(url, draft: true)
    let old = RecentProjects(defaults: defaults)
    let recent = ProjectItem.recent(try #require(old.entries.first))
    let draft = ProjectItem.draft(try #require(try await LocalDraft.list(in: folder).first))
    _ = try await ProjectFiles.inspect(url, matching: recent)
    _ = try await ProjectFiles.inspect(url, matching: draft)
    studio.seek(9)
    let replacement = try await ProjectFile.encode(studio.snapshotForSaving())
    try replacement.write(to: url, options: .atomic)
    for card in [recent, draft] {
      await #expect(throws: ProjectFiles.Failure.changed) {
        try await ProjectFiles.inspect(url, matching: card)
      }
    }
    #expect(try Data(contentsOf: url) == replacement)
    await recents.record(url, draft: true)
    let refreshed = try #require(recents.entries.first)
    _ = try await ProjectFiles.inspect(url, matching: .recent(refreshed))
  }
}
