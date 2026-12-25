import CoreGraphics
import Foundation
import Testing

@testable import StudioApp

private func thumbnailURL(portable: Bool = false) -> URL {
  let root =
    ProcessInfo.processInfo.environment["EDIJOON_SCRATCH"]
    .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
  return root.appendingPathComponent(UUID().uuidString)
    .appendingPathExtension(portable ? "edijoonbundle" : "edijoon")
}

@Test func thumbnailFollowsVisibleTrimAndIgnoresUnrelatedMissingMedia() async throws {
  let movie = try await MediaFixtures.movie()
  let audio = try await MediaFixtures.audio()
  let clips = [
    Clip(
      id: 1, art: 300, title: movie.name, duration: 2, gain: 1,
      sourceFrames: movie.frames, media: movie),
    Clip(
      id: 2, art: 300, title: movie.name, duration: 0.5, gain: 1,
      sourceStart: 1.2, position: 9, layer: 1, look: .mono, sourceFrames: movie.frames, media: movie
    ),
    Clip(
      id: 3, art: 301, title: audio.name, duration: 1, gain: 1, position: 90,
      sourceFrames: audio.frames, media: audio),
  ]
  let snapshot = ProjectSnapshot(
    clips: clips, format: movie.format, playhead: 15, selected: 0, unmuteGains: [1, 1, 1])
  let data = try await ProjectFile.encode(snapshot)
  var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  var media = try #require(json["media"] as? [[String: Any]])
  media[1].removeValue(forKey: "bookmark")
  media[1]["name"] = "missing-\(UUID()).wav"
  json["media"] = media
  let file = thumbnailURL()
  defer { try? FileManager.default.removeItem(at: file) }
  try JSONSerialization.data(withJSONObject: json).write(to: file)
  let input = try await ProjectFile.thumbnailInput(file)
  #expect(input.frame == 42)
  #expect(input.look == .mono)
  let preview = try await ProjectThumbnail.load(file)
  #expect(preview.kind == .video)
  #expect(preview.duration == "00:04")
  let image = try #require(preview.image)
  #expect(image.width == 320 && image.height == 180)

  media[0].removeValue(forKey: "bookmark")
  media[0]["name"] = "missing-\(UUID()).mov"
  json["media"] = media
  try JSONSerialization.data(withJSONObject: json).write(to: file)
  let missing = try await ProjectThumbnail.load(file)
  #expect(missing.kind == .video && missing.duration == "00:04")
  #expect(missing.image == nil)
}

@Test func thumbnailReadsAnAudioExcerptFromAPortableProject() async throws {
  let audio = try await MediaFixtures.audio()
  let clip = Clip(
    id: 1, art: 600, title: audio.name, duration: 0.5, gain: 1, sourceStart: 0.25,
    position: 15, sourceFrames: audio.frames, media: audio)
  let snapshot = ProjectSnapshot(
    clips: [clip], format: nil, playhead: 20, selected: 0, unmuteGains: [1])
  let file = thumbnailURL(portable: true)
  defer { try? FileManager.default.removeItem(at: file) }
  try await ProjectFile.savePortable(snapshot, to: file, updating: false)
  let preview = try await ProjectThumbnail.load(file)
  #expect(preview.kind == .audio && preview.duration == "00:01")
  let image = try #require(preview.image)
  #expect(image.width == 560 && image.height == 315)
}

@Test func sampleThumbnailUsesNearestFrameAcrossAGapAndIncludesLeadingSpace() async throws {
  let clips = [
    Clip(
      id: 1, art: 1, title: "First", duration: 1, gain: 1, sourceStart: 2, position: 15, look: .warm
    ),
    Clip(id: 2, art: 2, title: "Second", duration: 1, gain: 1, position: 3600 * 30),
  ]
  let snapshot = ProjectSnapshot(
    clips: clips, format: nil, playhead: 48, selected: 1, unmuteGains: [1, 1])
  let file = thumbnailURL()
  defer { try? FileManager.default.removeItem(at: file) }
  try await ProjectFile.encode(snapshot).write(to: file)
  let preview = try await ProjectThumbnail.load(file)
  #expect(preview.kind == .sample && preview.duration == "1:00:01")
  #expect(preview.sampleLook == .warm)
  #expect(preview.sampleArt == 1 && preview.sampleFrame == 89)
}

@Test func invalidSourceReferenceFailsBeforeRenderingAGalleryCard() async throws {
  let movie = try await MediaFixtures.movie()
  let studio = Studio(motion: true, independent: true, empty: true)
  try studio.importMedia([movie])
  let data = try await ProjectFile.encode(studio.snapshotForSaving())
  var manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  var clips = try #require(manifest["clips"] as? [[String: Any]])
  clips[0]["source"] = 0
  manifest["clips"] = clips
  let file = thumbnailURL()
  defer { try? FileManager.default.removeItem(at: file) }
  try JSONSerialization.data(withJSONObject: manifest).write(to: file)
  await #expect(throws: (any Error).self) { try await ProjectThumbnail.load(file) }
}

@Test func cancelledThumbnailStopsBeforeOpeningAFile() async {
  let request = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return try await ProjectThumbnail.load(thumbnailURL())
  }
  await #expect(throws: CancellationError.self) { try await request.value }
}
