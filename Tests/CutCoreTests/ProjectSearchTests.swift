import Foundation
import Testing

@testable import StudioApp

private func searchRow(_ name: String, modified: Double = 0, duration: Double? = nil) -> ProjectRow
{
  let draft = LocalDraft(
    url: URL(fileURLWithPath: "/Projects/\(name).edijoon"),
    modified: Date(timeIntervalSince1970: modified))
  var row = ProjectRow(.draft(draft))
  row.duration = duration
  return row
}

@Test func projectSearchMatchesWordsInAnyOrderIgnoringCaseAndAccents() {
  let rows = [searchRow("Café du matin"), searchRow("Cafe at night"), searchRow("First Light")]
  #expect(ProjectRow.filtered(rows, query: "  MAT\t cafe  ").map(\.title) == ["Café du matin"])
  #expect(ProjectRow.filtered(rows, query: "café").count == 2)
  #expect(ProjectRow.filtered(rows, query: "  \n ").map(\.id) == rows.map(\.id))
  #expect(ProjectRow.filtered(rows, query: "projects").isEmpty)
  #expect(ProjectRow.filtered(rows, query: "edijoon").isEmpty)
}

@Test func projectNamesUseNaturalNumbersAndPreserveOriginalOrderWhenCleared() {
  let rows = [searchRow("Take 10"), searchRow("B roll"), searchRow("Take 2")]
  let ascending = ProjectRow.sorted(rows, by: .nameAZ)
  #expect(ascending.map(\.title) == ["B roll", "Take 2", "Take 10"])
  #expect(ProjectRow.filtered(ascending, query: "take").map(\.title) == ["Take 2", "Take 10"])
  #expect(ProjectRow.sorted(rows, by: .nameZA).map(\.id) == Array(ascending.reversed().map(\.id)))
  #expect(ProjectRow.sorted(rows, by: .recent).map(\.id) == rows.map(\.id))
}

@Test func projectSortKeepsTiesStableAndUnknownValuesLastInBothDirections() {
  var unknown = searchRow("Offline")
  unknown.modified = nil
  let rows = [
    unknown, searchRow("B", modified: 10, duration: 1.04),
    searchRow("A", modified: 10, duration: 1.04), searchRow("C", modified: 11, duration: 1.03),
  ]
  for order in [ProjectOrder.oldest, .longest] {
    #expect(ProjectRow.sorted(rows, by: order).map(\.title) == ["B", "A", "C", "Offline"])
  }
  for order in [ProjectOrder.newest, .shortest] {
    #expect(ProjectRow.sorted(rows, by: order).map(\.title) == ["C", "B", "A", "Offline"])
  }
  #expect(rows[1].detail(.shortest, compact: true).hasPrefix("00:01"))
  #expect(unknown.detail(.longest).hasPrefix("Unknown duration"))
}

@Test @MainActor func projectIndexReadsOnlyRequestedMetadataAndPreservesHistory() async throws {
  let name = "EdiJoon.Tests.Search.\(UUID().uuidString)"
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let history = RecentProjects(defaults: defaults)
  let root =
    ProcessInfo.processInfo.environment["EDIJOON_SCRATCH"]
    .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
  let folder = root.appendingPathComponent(name, isDirectory: true)
  let files = FileManager.default
  try files.createDirectory(at: folder, withIntermediateDirectories: false)
  defer { try? files.removeItem(at: folder) }
  let studio = Studio(motion: true, independent: true)
  let data = try await ProjectFile.encode(studio.snapshotForSaving())
  let project = folder.appendingPathComponent("First Light.edijoon")
  let invalid = folder.appendingPathComponent("Unknown length.edijoon")
  let missing = folder.appendingPathComponent("Missing.edijoon")
  for url in [project, invalid, missing] {
    try (url == project ? data : Data()).write(to: url)
    await history.record(url)
  }
  try files.setAttributes(
    [.modificationDate: Date(timeIntervalSince1970: 1_650_000_000)],
    ofItemAtPath: project.path)
  try files.removeItem(at: missing)
  let original = history.entries
  let revision = history.revision
  var index = ProjectIndex(original.map(ProjectItem.recent), saveVersion: history.saveVersion)
  try await index.prepare(for: .nameAZ, in: history)
  #expect(index.rows.allSatisfy { $0.modified == nil && $0.duration == nil })
  try await index.prepare(for: .oldest, in: history)
  #expect(index.rows.allSatisfy { $0.duration == nil })
  let byDate = await index.ordered(by: .oldest)
  #expect(byDate.map(\.title) == ["First Light", "Unknown length", "Missing"])
  let updated = Date().addingTimeInterval(300)
  try files.setAttributes([.modificationDate: updated], ofItemAtPath: project.path)
  try await index.prepare(for: .longest, in: history)
  let newest = await index.ordered(by: .newest)
  #expect(newest.map(\.title) == ["First Light", "Unknown length", "Missing"])
  let byDuration = await index.ordered(by: .longest)
  #expect(byDuration.map(\.title) == ["First Light", "Missing", "Unknown length"])
  #expect(byDuration.first?.duration != nil)
  let savedAgain = ProjectIndex(
    original.map(ProjectItem.recent), reusing: index,
    saveVersion: { history.saveVersion($0) + 1 })
  #expect(savedAgain.rows.allSatisfy { $0.duration == nil && $0.modified == nil })
  try data.write(to: missing)
  var reconnected = ProjectIndex(
    original.map(ProjectItem.recent), reusing: index,
    saveVersion: history.saveVersion)
  try await reconnected.prepare(for: .shortest, in: history)
  #expect(reconnected.rows.first?.duration != nil)
  try files.removeItem(at: project)
  try await index.prepare(for: .shortest, in: history)
  #expect(index.rows.last?.duration != nil)
  #expect(history.entries == original && history.revision == revision)
  history.forget(original[0])
  #expect(history.revision > revision)
  let remainder = ProjectIndex(
    history.entries.map(ProjectItem.recent), reusing: index,
    saveVersion: history.saveVersion)
  #expect(remainder.rows.last?.duration != nil)
  let retained = ProjectRow.retained(byDate, in: history.entries)
  #expect(retained.map(\.title) == ["First Light", "Unknown length"])
  let renamed = folder.appendingPathComponent("Renamed.edijoon")
  try files.moveItem(at: invalid, to: renamed)
  await history.update(.recent(original[1]), after: .rename, at: renamed)
  #expect(history.entries.first?.id == original[1].id)
  let changed = ProjectIndex(
    history.entries.map(ProjectItem.recent), reusing: remainder,
    saveVersion: history.saveVersion)
  #expect(changed.rows.first?.modified == nil)
  #expect(changed.rows.last?.duration != nil)
  #expect(ProjectRow.retained(retained, in: history.entries).map(\.title) == ["First Light"])
}
