import Foundation
import Testing

@testable import StudioApp

private func packageFolder() throws -> URL {
  let root =
    ProcessInfo.processInfo.environment["EDIJOON_SCRATCH"]
    .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
  let folder = root.appendingPathComponent("Package-\(UUID())", isDirectory: true)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  return folder
}

private func bundledIDs(_ package: URL) throws -> Set<String> {
  Set(
    try FileManager.default.contentsOfDirectory(
      atPath: package.appendingPathComponent("Media").path))
}

@Test func portableCopyOpensAfterTransferWithoutOriginals() async throws {
  let folder = try packageFolder()
  let files = FileManager.default
  defer { try? files.removeItem(at: folder) }
  let originals = folder.appendingPathComponent("Originals", isDirectory: true)
  let package = folder.appendingPathComponent("My film.edijoonbundle")
  let moved = folder.appendingPathComponent("Moved film.edijoonbundle")
  let fixture = try await MediaFixtures.movie()
  let sound = try await MediaFixtures.audio()
  let paths = ["a/take.mov", "b/take.mov", "a/recording.wav"].map {
    originals.appendingPathComponent($0)
  }
  for path in paths {
    try files.createDirectory(
      at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
    try files.copyItem(at: path.pathExtension == "mov" ? fixture.url : sound.url, to: path)
  }

  let studio = Studio(motion: true, independent: true)
  let a = try await MediaSource.open(paths[0])
  let b = try await MediaSource.open(paths[1])
  let recording = try await MediaSource.open(paths[2])
  let repeatA = try await MediaSource.open(paths[0])
  try studio.importMedia([a, b, recording, repeatA])
  studio.seek(0.5)
  studio.split()
  studio.volume(0.25)
  let snapshot = studio.snapshotForSaving(marks: [studio.clips[0].art: [10]])
  let manifest = try await ProjectFile.savePortable(snapshot, to: package, updating: false)
  #expect(try bundledIDs(package).count == 3)
  let text = String(decoding: manifest, as: UTF8.self)
  #expect(!text.contains("bookmark") && !text.contains("Originals"))
  try files.moveItem(at: package, to: moved)
  try files.removeItem(at: originals)
  let reopened = try await ProjectFile.readVersioned(moved)
  #expect(reopened.manifest == manifest)
  let loaded = reopened.snapshot
  #expect(loaded.format == snapshot.format)
  #expect(loaded.clips.map(\.position) == snapshot.clips.map(\.position))
  #expect(loaded.clips.map(\.sourceOffset) == snapshot.clips.map(\.sourceOffset))
  #expect(loaded.clips.map(\.gain) == snapshot.clips.map(\.gain))
  #expect(loaded.clips.map(\.title) == snapshot.clips.map(\.title))
  #expect(loaded.marks[loaded.clips[0].art] == [10])
  for clip in loaded.clips {
    let file = try #require(clip.media?.url)
    #expect(file.path.hasPrefix(moved.path + "/Media/"))
    #expect(
      files.contentsEqual(
        atPath: file.path, andPath: (clip.hasVideo ? fixture.url : sound.url).path))
  }
  let pictures = loaded.clips.filter(\.hasVideo)
  #expect(Set(pictures.compactMap { $0.media?.url }).count == 2)
  let restored = Studio(motion: true, independent: true)
  try restored.restore(loaded)
  #expect(restored.clips == loaded.clips)
  try await MediaExport.write(
    restored.clips, format: restored.format,
    to: folder.appendingPathComponent("Reopened.mov")
  ) { _ in }
}

@Test func portableUpdatesReuseCopiedAssetsAndRespectConcurrentChanges() async throws {
  let folder = try packageFolder()
  defer { try? FileManager.default.removeItem(at: folder) }
  let url = folder.appendingPathComponent("Edit.edijoonbundle")
  let studio = Studio(motion: true, independent: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  let initial = try await ProjectFile.savePortable(
    studio.snapshotForSaving(), to: url, updating: false)
  let first = try bundledIDs(url)
  let loaded = try await ProjectFile.read(url)
  try studio.restore(loaded)
  // Separate import records can refer to the same physical recording.
  let soundtrack = try await MediaFixtures.audio()
  let repeated = try await MediaFixtures.audio()
  try studio.importMedia([soundtrack, repeated])
  let added = try await ProjectFile.savePortable(
    studio.snapshotForSaving(), to: url, updating: true, expectedManifest: initial)
  let both = try bundledIDs(url)
  #expect(both.count == 2 && first.isSubset(of: both))
  studio.volume(0.2)
  let current = try await ProjectFile.savePortable(
    studio.snapshotForSaving(), to: url, updating: true, expectedManifest: added)
  #expect(try bundledIDs(url) == both)
  #expect(added != current)
  let afterAutosave = try await ProjectFile.read(url)
  let recordings = afterAutosave.clips.filter { !$0.hasVideo }
  try #require(recordings.count == 2)
  #expect(recordings[0].media === recordings[1].media)
  await #expect(throws: PortableProject.Failure.changed) {
    try await ProjectFile.savePortable(loaded, to: url, updating: true, expectedManifest: added)
  }
  await #expect(throws: PortableProject.Failure.existing) {
    try await ProjectFile.savePortable(loaded, to: url, updating: false)
  }
  await #expect(throws: PortableProject.Failure.existing) {
    try await ProjectFile.savePortable(
      loaded, to: url.appendingPathComponent("Nested.edijoonbundle"), updating: false)
  }
  #expect(try Data(contentsOf: ProjectFile.manifestURL(url)) == current)
  // Removing a clip must not break undo by deleting the underlying asset.
  try await ProjectFile.savePortable(loaded, to: url, updating: true)
  #expect(try bundledIDs(url) == both)
  let reopened = try await ProjectFile.read(url)
  #expect(reopened.clips.count == 1)
}

@Test func portableCopyRejectsSameSizeReplacementDuringTransfer() async throws {
  let folder = try packageFolder()
  defer { try? FileManager.default.removeItem(at: folder) }
  let audio = try await MediaFixtures.audio()
  let original = folder.appendingPathComponent("Audio.wav")
  let url = folder.appendingPathComponent("Edit.edijoonbundle")
  let bytes = try Data(contentsOf: audio.url)
  try bytes.write(to: original)
  let studio = Studio(motion: true, independent: true)
  try studio.importMedia([try await MediaSource.open(original)])
  let snapshot = studio.snapshotForSaving()
  await #expect(throws: PortableProject.Failure.sourceChanged) {
    try await ProjectFile.savePortable(snapshot, to: url, updating: false) { progress in
      if progress == 0 {
        try? bytes.write(to: original, options: .atomic)
      }
    }
  }
  #expect(!FileManager.default.fileExists(atPath: url.path))
}

@Test func portableManifestRejectsEscapingPathsAndRedirectedEntries() async throws {
  let folder = try packageFolder()
  let files = FileManager.default
  defer { try? files.removeItem(at: folder) }
  let url = folder.appendingPathComponent("Unsafe.edijoonbundle")
  let manifest = ProjectFile.manifestURL(url)
  let studio = Studio(motion: true, independent: true)
  let audio = try await MediaFixtures.audio()
  try studio.importMedia([audio])
  let data = try await ProjectFile.savePortable(
    studio.snapshotForSaving(), to: url, updating: false)
  let original = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  for damage in [
    ["name": "../\(audio.name)"], ["assetID": "../../outside"], ["bookmark": "AAA="],
    ["photoImportID": UUID().uuidString],
  ] {
    var json = original
    var entries = try #require(json["media"] as? [[String: Any]])
    for (key, value) in damage { entries[0][key] = value }
    json["media"] = entries
    try JSONSerialization.data(withJSONObject: json).write(to: manifest)
    await #expect(throws: (any Error).self) { try await ProjectFile.read(url) }
  }
  try data.write(to: manifest)
  let loaded = try await ProjectFile.read(url)
  let embedded = try #require(loaded.clips.first?.media?.url)
  let redirected = [
    embedded, embedded.deletingLastPathComponent(), url.appendingPathComponent("Media"), manifest,
  ]
  for item in redirected {
    let outside = folder.appendingPathComponent(UUID().uuidString)
    try files.moveItem(at: item, to: outside)
    try files.createSymbolicLink(at: item, withDestinationURL: outside)
    await #expect(throws: PortableProject.Failure.invalid) { try await ProjectFile.read(url) }
    try files.removeItem(at: item)
    try files.moveItem(at: outside, to: item)
  }
}

@Test func portableCancellationLeavesTheOriginalEditAndMediaIntact() async throws {
  let folder = try packageFolder()
  let files = FileManager.default
  defer { try? files.removeItem(at: folder) }
  let url = folder.appendingPathComponent("Film.edijoonbundle")
  let studio = Studio(motion: true, independent: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  for updating in [false, true] {
    if updating {
      try await ProjectFile.savePortable(studio.snapshotForSaving(), to: url, updating: false)
      try studio.importMedia([try await MediaFixtures.audio()])
    }
    let snapshot = studio.snapshotForSaving()
    let work = Task {
      try await ProjectFile.savePortable(snapshot, to: url, updating: updating) { _ in
        withUnsafeCurrentTask { $0?.cancel() }
      }
    }
    await #expect(throws: CancellationError.self) { try await work.value }
    #expect(files.fileExists(atPath: url.path) == updating)
  }
  let reopened = try await ProjectFile.read(url)
  #expect(reopened.clips.count == 1)
  #expect(try bundledIDs(url).count == 1)
}
