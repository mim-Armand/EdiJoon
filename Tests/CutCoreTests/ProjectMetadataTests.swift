import CoreGraphics
import Foundation
import Testing

@testable import StudioApp

private func metadataURL(portable: Bool = false) -> URL {
  let root =
    ProcessInfo.processInfo.environment["EDIJOON_SCRATCH"]
    .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
  return root.appendingPathComponent(UUID().uuidString)
    .appendingPathExtension(portable ? "edijoonbundle" : "edijoon")
}

@Test func sampleMetadataIncludesGapsAndCanSkipDuration() async throws {
  let file = metadataURL()
  defer { try? FileManager.default.removeItem(at: file) }
  let clips = [
    Clip(id: 1, art: 1, title: "First", duration: 1, gain: 1, position: 15),
    Clip(id: 2, art: 2, title: "Second", duration: 1, gain: 1, position: 60),
  ]
  let snapshot = ProjectSnapshot(
    clips: clips, format: nil, playhead: 0, selected: 0, unmuteGains: [1, 1])
  try await ProjectFile.encode(snapshot).write(to: file)
  let date = Date(timeIntervalSince1970: 1_650_000_000)
  try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
  let dateOnly = try await ProjectFile.metadata(file, includeDuration: false)
  #expect(dateOnly == ProjectMetadata(modified: date, duration: nil))
  let full = try await ProjectFile.metadata(file, includeDuration: true)
  #expect(full == ProjectMetadata(modified: date, duration: 3))
}

@Test func linkedMetadataUsesSavedClockAndAudioTailEvenWithMissingSources() async throws {
  let movie = try await MediaFixtures.movie()
  let audio = try await MediaFixtures.audio()
  let rate = FrameRate(numerator: 30_000, denominator: 1001)
  let clips = [
    Clip(
      id: 1, art: 6, title: movie.name, duration: 30 / rate.fps, gain: 1, position: 15,
      sourceFrames: movie.frameCount(at: rate), media: movie, rate: rate),
    Clip(
      id: 2, art: 7, title: audio.name, duration: 15 / rate.fps, gain: 1, position: 40, layer: 1,
      sourceFrames: audio.frameCount(at: rate), media: audio, rate: rate),
  ]
  let format = VideoFormat(rate: rate, size: CGSize(width: 320, height: 180))
  let snapshot = ProjectSnapshot(
    clips: clips, format: format, playhead: 20, selected: 0, unmuteGains: [1, 1])
  let data = try await ProjectFile.encode(snapshot)
  var manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  var media = try #require(manifest["media"] as? [[String: Any]])
  for index in media.indices {
    media[index].removeValue(forKey: "bookmark")
    media[index]["name"] = "missing-\(UUID())"
  }
  manifest["media"] = media
  let file = metadataURL()
  defer { try? FileManager.default.removeItem(at: file) }
  try JSONSerialization.data(withJSONObject: manifest).write(to: file)
  let metadata = try await ProjectFile.metadata(file, includeDuration: true)
  #expect(metadata.duration == 55.0 * 1001 / 30_000)
}

@Test func fractionalRateKeepsWholeSecondBoundariesForSortingAndThumbnails() async throws {
  let movie = try await MediaFixtures.movie()
  let rate = FrameRate(numerator: 24_000, denominator: 1001)
  // A short clip after a leading gap ends at exactly 1,001 seconds.
  let clip = Clip(
    id: 1, art: 6, title: movie.name, duration: 12 / rate.fps, gain: 1, position: 23_988,
    sourceFrames: movie.frameCount(at: rate), media: movie, rate: rate)
  let snapshot = ProjectSnapshot(
    clips: [clip], format: VideoFormat(rate: rate, size: CGSize(width: 320, height: 180)),
    playhead: 23_988, selected: 0, unmuteGains: [1])
  let file = metadataURL()
  defer { try? FileManager.default.removeItem(at: file) }
  try await ProjectFile.encode(snapshot).write(to: file)
  let metadata = try await ProjectFile.metadata(file, includeDuration: true)
  let cover = try await ProjectFile.thumbnailInput(file)
  #expect(metadata.duration == 1001)
  #expect(cover.duration == metadata.duration)
  #expect(ProjectThumbnail.durationLabel(cover.duration) == "16:41")
}

@Test func portableMetadataUsesManifestDateAndRejectsRedirects() async throws {
  let package = metadataURL(portable: true)
  let alias = metadataURL(portable: true)
  let files = FileManager.default
  defer {
    try? files.removeItem(at: alias)
    try? files.removeItem(at: package)
  }
  let studio = Studio(motion: true, independent: true, empty: true)
  try studio.importMedia([try await MediaFixtures.audio()])
  try await ProjectFile.savePortable(studio.snapshotForSaving(), to: package, updating: false)
  let manifest = ProjectFile.manifestURL(package)
  let date = Date(timeIntervalSince1970: 1_650_000_000)
  try files.setAttributes([.modificationDate: date], ofItemAtPath: manifest.path)
  try files.setAttributes(
    [.modificationDate: date.addingTimeInterval(100)], ofItemAtPath: package.path)
  let metadata = try await ProjectFile.metadata(package, includeDuration: true)
  #expect(metadata == ProjectMetadata(modified: date, duration: 1))

  try files.createSymbolicLink(at: alias, withDestinationURL: package)
  await #expect(throws: (any Error).self) {
    try await ProjectFile.metadata(alias, includeDuration: false)
  }
  let original = package.appendingPathComponent("Original.json")
  try files.moveItem(at: manifest, to: original)
  try files.createSymbolicLink(at: manifest, withDestinationURL: original)
  await #expect(throws: (any Error).self) {
    try await ProjectFile.metadata(package, includeDuration: true)
  }
}

@Test func invalidArchiveKeepsDateWithoutTrustingFrameBoundaries() async throws {
  let file = metadataURL()
  defer { try? FileManager.default.removeItem(at: file) }
  let studio = Studio(motion: true, independent: true)
  let data = try await ProjectFile.encode(studio.snapshotForSaving())
  var manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  var clips = try #require(manifest["clips"] as? [[String: Any]])
  clips[0]["position"] = Int.max
  manifest["clips"] = clips
  try JSONSerialization.data(withJSONObject: manifest).write(to: file)
  let metadata = try await ProjectFile.metadata(file, includeDuration: true)
  #expect(metadata.modified != nil)
  #expect(metadata.duration == nil)
}

@Test func cancelledMetadataStopsBeforeOpeningAFile() async {
  let request = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return try await ProjectFile.metadata(metadataURL(), includeDuration: true)
  }
  await #expect(throws: CancellationError.self) { try await request.value }
}
