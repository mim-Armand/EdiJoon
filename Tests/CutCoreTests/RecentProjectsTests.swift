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
