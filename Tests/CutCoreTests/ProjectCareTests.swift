import Foundation
import Testing

@testable import StudioApp

private func careFolder() throws -> URL {
  let root =
    ProcessInfo.processInfo.environment["EDIJOON_SCRATCH"].map {
      URL(fileURLWithPath: $0, isDirectory: true)
    } ?? FileManager.default.temporaryDirectory
  let folder = root.appendingPathComponent("Care-" + UUID().uuidString, isDirectory: true)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  return folder
}

@Test func advancedProjectRoundTripsPictureTrackMixerAndLibrary() async throws {
  let base = try careFolder()
  defer { try? FileManager.default.removeItem(at: base) }
  let audio = try await MediaFixtures.audio()
  let movie = try await MediaFixtures.movie()
  let studio = Studio(independent: true, empty: true)
  try studio.importMedia([movie])
  var clips = studio.clips
  clips[0].layer = 2
  var state = EditingState()
  state.tracks.append(EditTrack(layer: 2, name: "Interview", gain: 0.85, pan: -0.2, locked: true))
  state.library = [100, clips[0].art]
  state.items[clips[0].id] = ClipOptions(picture: PictureSettings(scale: 0.6, opacity: 0.9))
  state.overlays = [TextOverlay(end: 18, text: "Welcome")]
  state.selection = 2..<18
  let snapshot = ProjectSnapshot(
    clips: clips, format: studio.format, playhead: 0, selected: 0, unmuteGains: [1],
    marks: [100: [1, 2]], editing: state, library: [100: audio])
  for portable in [false, true] {
    let file = base.appendingPathComponent("Cut." + (portable ? "edijoonbundle" : "edijoon"))
    let data = try await ProjectStorage.write(snapshot, to: file, expected: nil)
    #expect(try ProjectFile.version(data) == (portable ? 6 : 5))
    var malformed = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    var metadata = try #require(malformed["editing"] as? [String: Any])
    var tracks = try #require(metadata["tracks"] as? [[String: Any]])
    tracks[2]["layer"] = 1
    metadata["tracks"] = tracks
    malformed["editing"] = metadata
    let corrupt = try JSONSerialization.data(withJSONObject: malformed)
    #expect(throws: (any Error).self) {
      try ProjectFile.validateManifest(corrupt, portable: portable)
    }
    let decoded = try await ProjectFile.read(file)
    #expect(decoded.editing.library == [7, 6])
    #expect(decoded.marks == [7: [1, 2]])
    #expect(decoded.library[7]?.name == audio.name)
    #expect(decoded.editing.overlays == state.overlays)
    try studio.restore(decoded)
    #expect(studio.clips[0].layer == 2 && studio.clips[0].picture.opacity == 0.9)
    #expect(studio.editing.tracks[2].locked && studio.clips[0].pan == -0.2)
    #expect(studio.library.count == 2)
    let thumbnail = try await ProjectFile.thumbnailInput(file)
    #expect(thumbnail.frame == 0)
    if portable {
      let relink = try await ProjectFile.relocations(snapshot, manifest: data, to: file)
      #expect(relink[audio.id]?.url.path.hasPrefix(file.path) == true)
      #expect(relink[movie.id]?.url.path.hasPrefix(file.path) == true)
    }
  }
}

@Test @MainActor func deletingLastClipKeepsSavedSettingsAndSourceInEmptyProject() async throws {
  let base = try careFolder()
  defer { try? FileManager.default.removeItem(at: base) }
  let studio = Studio(independent: true, empty: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  let format = studio.format
  let screen = ProjectWorkspace(draftFolder: base)
  studio.remove()
  #expect(studio.clips.isEmpty && studio.canUndo)
  #expect(screen.screen(for: studio) == .empty)
  let snapshot = studio.snapshotForSaving()
  for name in ["No clips.edijoon", "No clips.edijoonbundle"] {
    let file = base.appendingPathComponent(name)
    _ = try await ProjectStorage.write(snapshot, to: file, expected: nil)
    let loaded = Studio(independent: true, empty: true)
    try loaded.restore(await ProjectFile.read(file))
    #expect(loaded.clips.isEmpty)
    #expect(loaded.format == format)
    #expect(loaded.library.count == 1)
    #expect(screen.screen(for: loaded) == .empty)
    await #expect(throws: (any Error).self) { try await ProjectFile.thumbnailInput(file) }
  }
  studio.undo()
  #expect(studio.clips.count == 1)
}

@Test func missingReferencesSurviveOfflineSaveAndBatchSearchRequiresDisambiguation() async throws {
  let root = try careFolder()
  let files = FileManager.default
  defer { try? files.removeItem(at: root) }
  let audio = try await MediaFixtures.audio()
  let studio = Studio(independent: true, empty: true)
  try studio.importMedia([audio, audio])
  let data = try await ProjectFile.encode(studio.snapshotForSaving())
  var doc = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  var media = try #require(doc["media"] as? [[String: Any]])
  try #require(media.count == 2)
  for i in media.indices {
    media[i].removeValue(forKey: "bookmark")
    media[i]["name"] = i == 0 ? "Vocal.wav" : "Music.wav"
  }
  doc["media"] = media
  let file = root.appendingPathComponent("Offline.edijoon")
  try JSONSerialization.data(withJSONObject: doc).write(to: file)
  await #expect(throws: MissingMedia.self) { try await ProjectFile.read(file) }
  let offline = try await ProjectFile.readVersioned(file, allowOffline: true)
  try studio.restore(offline.snapshot)
  #expect(studio.library.count == 2 && studio.library.values.allSatisfy(\.isOffline))
  let placeholder = try #require(studio.library[6])
  let waveform = await placeholder.waveform.start(placeholder)
  #expect(waveform == nil)
  #expect(placeholder.duration == audio.duration)
  studio.volume(0.45)
  let saved = try await ProjectFile.encode(studio.snapshotForSaving())
  #expect(!String(decoding: saved, as: UTF8.self).contains("EdiJoonMissing"))
  try saved.write(to: file)
  let reloaded = try await ProjectFile.readVersioned(file, allowOffline: true).snapshot
  #expect(reloaded.clips.first?.gain == 0.45)
  let batch = root.appendingPathComponent("Recordings", isDirectory: true)
  for directory in ["Day 1", "Day 2"] {
    let child = batch.appendingPathComponent(directory)
    try files.createDirectory(at: child, withIntermediateDirectories: true)
    try files.copyItem(at: audio.url, to: child.appendingPathComponent("Music.wav"))
  }
  try files.copyItem(at: audio.url, to: batch.appendingPathComponent("Vocal.wav"))
  let report = try await RelinkScan.scan(studio.library, in: batch, rate: studio.rate)
  #expect(report.compatible.count == 1 && report.choices[7]?.count == 2)
  let candidate = try #require(report.choices[7]?.first)
  let resolved = try await ProjectFile.replacement(
    for: #require(studio.library[7]), at: candidate,
    rate: studio.rate, folder: report.access)
  try studio.relink(report.compatible.merging([7: resolved]) { _, new in new })
  let hasOfflineMedia = studio.library.values.contains(where: \.isOffline)
  #expect(!hasOfflineMedia)
  studio.undo()
  let allOffline = studio.library.values.allSatisfy(\.isOffline)
  #expect(allOffline)
  #expect(studio.clips.first?.media?.isOffline == true)
  studio.redo()
  #expect(studio.library[7]?.id == resolved.id)
  #expect(studio.clips[0].gain == 0.45)
  try await ProjectFile.encode(studio.snapshotForSaving()).write(to: file)
  #expect(try await ProjectFile.read(file).clips.count == 2)
}

@Test func preUpgradeAndAutosaveVersionsRestoreIndependentDocuments() async throws {
  let root = try careFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let drafts = root.appendingPathComponent("Drafts", isDirectory: true)
  let history = ProjectHistory(drafts: drafts)
  let studio = Studio(motion: true, independent: true)
  let original = studio.snapshotForSaving()
  var newer = original
  newer.editing.tracks[1].name = "Cutaways"
  for name in ["History.edijoon", "History.edijoonbundle"] {
    let file = root.appendingPathComponent(name)
    let before = try await ProjectStorage.write(original, to: file, expected: nil, history: history)
    let after = try await ProjectStorage.write(newer, to: file, expected: before, history: history)
    let upgrade = try #require(try await history.versions(for: file).first)
    #expect(upgrade.kind == .upgrade)
    #expect(try Data(contentsOf: upgrade.id) == before)
    #expect(try await history.preview(upgrade, project: file).hasImage)
    let copy = try await history.copy(upgrade, project: file, into: drafts)
    #expect(copy != file)
    #expect(try await ProjectFile.read(copy).editing.tracks[1].name != "Cutaways")
    #expect(try Data(contentsOf: ProjectFile.manifestURL(file)) == after)
    let now = Date()
    try history.keep(after, for: file, kind: .automatic, now: now)
    try history.keep(before, for: file, kind: .automatic, now: now.addingTimeInterval(10))
    try await history.capture(after, for: file)
    let entries = try await history.versions(for: file)
    #expect(entries.count == 3 && entries.filter { $0.kind == .automatic }.count == 1)
    await history.renamed(from: file, to: copy)
    #expect(try await history.versions(for: copy).count == 3)
    #expect(try await history.versions(for: file).isEmpty)
  }
}

@Test func upgradeCannotReplaceOriginalWhenHistoryIsUnavailable() async throws {
  let root = try careFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let history = ProjectHistory(drafts: root.appendingPathComponent("Drafts"))
  let blocked = URL(fileURLWithPath: history.folder.path, isDirectory: false)
  try Data("Unavailable".utf8).write(to: blocked, options: .withoutOverwriting)
  let baseline = Studio(motion: true, independent: true).snapshotForSaving()
  var upgrade = baseline
  upgrade.editing.masterGain = 0.8
  for name in ["Original.edijoon", "Original.edijoonbundle"] {
    let project = root.appendingPathComponent(name)
    let original = try await ProjectStorage.write(baseline, to: project, expected: nil)
    await #expect(throws: (any Error).self) {
      try await ProjectStorage.write(upgrade, to: project, expected: original, history: history)
    }
    #expect(try Data(contentsOf: ProjectFile.manifestURL(project)) == original)
  }
}

@Test func portableVersionCanRecoverWithOneOriginalOffline() async throws {
  let root = try careFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let drafts = root.appendingPathComponent("Drafts", isDirectory: true)
  let history = ProjectHistory(drafts: drafts)
  let project = root.appendingPathComponent("Music.edijoonbundle")
  let studio = Studio(independent: true, empty: true)
  try studio.importMedia([try await MediaFixtures.audio(), try await MediaFixtures.movie()])
  let data = try await ProjectFile.savePortable(
    studio.snapshotForSaving(), to: project, updating: false)
  try await history.capture(data, for: project)
  let saved = try #require(try await history.versions(for: project).first)
  let before = try await ProjectFile.read(project)
  let missing = try #require(before.clips[0].media?.url)
  try FileManager.default.removeItem(at: missing)
  let restored = try await history.copy(saved, project: project, into: drafts)
  let edit = try await ProjectFile.readVersioned(restored, allowOffline: true).snapshot
  #expect(edit.clips[0].media?.isOffline == true)
  #expect(edit.clips[1].media?.url.path.hasPrefix(restored.path) == true)
  #expect(try Data(contentsOf: ProjectFile.manifestURL(project)) == data)
}

@Test func recoverableCleanupProtectsKnownPhotosUsesAndAvoidsOverwritingNewerFiles() async throws {
  let root = try careFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let files = FileManager.default
  let library = root.appendingPathComponent("Imports", isDirectory: true)
  let copy = try PhotoImport(copying: try await MediaFixtures.movie().url, into: library)
  copy.commit()
  let studio = Studio(independent: true, empty: true)
  func report(retained: [URL] = []) async throws -> ProjectStorageReport {
    try await ProjectStorageReport.inspect(
      studio.snapshotForSaving(), retained: retained,
      documents: [], unavailable: 1,
      history: ProjectHistory(drafts: root.appendingPathComponent("Drafts")),
      library: library)
  }
  let active = try await report(retained: [copy.url])
  #expect(active.unknown == 1)
  let item = try #require(active.copies.first)
  #expect(!item.uses.isEmpty)
  await #expect(throws: (any Error).self) {
    try await ProjectStorageReport.move(item, retained: [], library: library)
  }
  let unused = try #require(try await report().copies.first)
  try await ProjectStorageReport.move(unused, retained: [], library: library)
  #expect(!files.fileExists(atPath: copy.url.path))
  let parked = try #require(try await report().copies.first)
  #expect(parked.archived)
  try files.createDirectory(
    at: copy.url.deletingLastPathComponent(), withIntermediateDirectories: false)
  await #expect(throws: (any Error).self) {
    try await ProjectStorageReport.move(parked, retained: [], library: library)
  }
  try files.removeItem(at: copy.url.deletingLastPathComponent())
  try await ProjectStorageReport.move(parked, retained: [], library: library)
  #expect(files.fileExists(atPath: copy.url.path))
}
