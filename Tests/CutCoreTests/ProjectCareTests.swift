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

@Test func alternateCutsRequireRealMediaEvenWhenTheActiveCutIsIllustrated() async throws {
  let root = try careFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let file = root.appendingPathComponent("Illustrated.edijoon")
  let sample = Studio(motion: true, independent: true)
  try #require(sample.comment("Review", by: "", version: "A", ink: [], at: 1))
  let saved = try await ProjectFile.encode(sample.snapshotForSaving())
  try saved.write(to: file)
  let loaded = try await ProjectFile.read(file)
  #expect(loaded.allMedia.isEmpty && loaded.clips.count == sample.clips.count)
  var doc = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
  var edit = loaded.editing
  var cut = AlternateCut(studio: sample, name: "Invalid source")
  cut.clips = Array(cut.clips.prefix(1))
  for art in [0, Studio.reel.count, Int.max] {
    cut.clips[0].art = art
    edit.sequences = [cut]
    doc["editing"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(edit))
    try JSONSerialization.data(withJSONObject: doc).write(to: file)
    await #expect(throws: (any Error).self) { try await ProjectFile.read(file) }
  }
}

@Test func replacementCannotTruncateAnInactiveSequenceOnAFasterClock() async throws {
  let root = try careFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let file = root.appendingPathComponent("Interview.edijoon")
  let source = try await MediaFixtures.movie()
  let studio = Studio(independent: true, empty: true)
  try studio.importMedia([source])
  let size = try #require(source.format?.size)
  let slow = VideoFormat(rate: FrameRate(numerator: 24000, denominator: 1001), size: size)
  let fast = VideoFormat(rate: FrameRate(numerator: 60, denominator: 1), size: size)
  try #require(studio.setCanvas(slow))
  try #require(studio.duplicateSequence(name: "60 fps"))
  let snapshot = studio.snapshotForSaving()
  let data = try await ProjectFile.encode(snapshot)
  var doc = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  var media = try #require(doc["media"] as? [[String: Any]])
  // A 2.001s recording spans 48 frames at 23.976 and 121 frames at 60.
  // The 2.000s replacement spans the same 48 but only 120 at 60.
  media[0].removeValue(forKey: "bookmark")
  media[0]["seconds"] = 2.001
  media[0]["name"] = "Missing.mov"
  doc["media"] = media
  var edit = snapshot.editing
  edit.sequences?[0].format = fast
  edit.sequences?[0].clips[0].length = 121
  doc["editing"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(edit))
  try JSONSerialization.data(withJSONObject: doc).write(to: file)
  let art = studio.clips[0].art
  await #expect(throws: MissingMedia.self) {
    try await ProjectFile.read(file, replacements: [art: source.url])
  }
  try studio.restore(await ProjectFile.readVersioned(file, allowOffline: true).snapshot)
  let revision = studio.revision
  #expect(throws: MissingMedia.self) { try studio.relink([art: source]) }
  #expect(studio.revision == revision && studio.library[art]?.isOffline == true)
  let cut = try #require(edit.sequences?.first)
  #expect(studio.activateSequence(cut.id))
  #expect(studio.lookup.end == 121)
}

@Test func replacingInactiveSceneMediaInvalidatesAllParentsAndTheirCovers() async throws {
  let root = try careFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let file = root.appendingPathComponent("Nested.edijoon")
  let source = try await MediaFixtures.movie()
  let studio = Studio(independent: true, empty: true)
  try studio.importMedia([source])
  try studio.addMedia([source, source], toLibraryOnly: true)
  try #require(studio.duplicateSequence(name: "Outer"))
  try #require(studio.duplicateSequence(name: "Inner"))
  var snapshot = studio.snapshotForSaving()
  let arts = studio.library.keys.sorted()
  let cuts = try #require(snapshot.editing.sequences)
  snapshot.editing.sequences?[0].clips[0].art = arts[1]
  snapshot.editing.sequences?[1].clips[0].art = arts[2]
  snapshot.editing.workshop.links = [
    NestedSource(id: cuts[0].id, art: arts[0]), NestedSource(id: cuts[1].id, art: arts[1]),
  ]
  let data = try await ProjectFile.encode(snapshot)
  var doc = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  var media = try #require(doc["media"] as? [[String: Any]])
  media[2].removeValue(forKey: "bookmark")
  media[2]["name"] = "Missing.mov"
  doc["media"] = media
  try JSONSerialization.data(withJSONObject: doc).write(to: file)
  let direct = try await ProjectFile.read(file, replacements: [arts[2]: source.url])
  #expect(direct.editing.workshop.links.allSatisfy { $0.stale })
  try studio.restore(await ProjectFile.readVersioned(file, allowOffline: true).snapshot)
  try studio.relink([arts[2]: source])
  #expect(studio.clips[0].staleScene)
  #expect(studio.editing.workshop.links.allSatisfy { $0.stale })
  studio.undo()
  #expect(!studio.clips[0].staleScene && studio.library[arts[2]]?.isOffline == true)
  studio.redo()
  #expect(studio.clips[0].staleScene && studio.library[arts[2]] === source)
  let report = try await ProjectStorageReport.inspect(
    studio.snapshotForSaving(), retained: [], documents: [], unavailable: 0,
    history: ProjectHistory(drafts: root.appendingPathComponent("Drafts")),
    library: root.appendingPathComponent("Imports"))
  #expect(report.media.count == 1 && report.media.first?.count == 3)
  try await ProjectFile.encode(studio.snapshotForSaving()).write(to: file)
  #expect(try await ProjectFile.thumbnailInput(file).media == nil)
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
