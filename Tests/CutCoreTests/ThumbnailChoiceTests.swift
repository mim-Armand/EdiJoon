import CoreGraphics
import Foundation
import Testing

@testable import StudioApp

private func choiceURL(portable: Bool = false) -> URL {
  let root =
    ProcessInfo.processInfo.environment["EDIJOON_SCRATCH"]
    .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
  return root.appendingPathComponent(UUID().uuidString)
    .appendingPathExtension(portable ? "edijoonbundle" : "edijoon")
}

@Test func choosingAndResettingThumbnailChangesOnlyItsFrame() async throws {
  let clips = [
    Clip(id: 1, art: 1, title: "Base", duration: 2, gain: 1),
    Clip(
      id: 2, art: 3, title: "Overlay", duration: 0.5, gain: 0.5, sourceStart: 1,
      position: 10, layer: 1, look: .warm),
  ]
  let snapshot = ProjectSnapshot(
    clips: clips, format: nil, playhead: 4, selected: 0, unmuteGains: [1, 1],
    marks: [1: [12, 15]])
  let url = choiceURL()
  defer { try? FileManager.default.removeItem(at: url) }
  var raw = try await ProjectFile.encode(snapshot)
  var fields = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
  #expect(fields["thumbnailFrame"] == nil)
  fields["customField"] = "keep this"
  raw = try JSONSerialization.data(withJSONObject: fields)
  let session = try await ProjectFile.thumbnailSession(url, manifest: raw)
  #expect(session.kind == .sample && session.initialFrame == 4 && session.customFrame == nil)
  let frame = try await session.preview(at: 18)
  #expect(frame.hasImage && frame.sampleArt == 3 && frame.sampleFrame == 38)
  #expect(frame.sampleLook == .warm)
  let chosen = try await session.data(selecting: 18)
  try chosen.write(to: url)
  let saved = try await ProjectFile.read(url)
  #expect(saved.thumbnailFrame == 18 && saved.playhead == 4 && saved.selected == 0)
  #expect(saved.marks == snapshot.marks)
  let gallery = try await ProjectThumbnail.load(url)
  #expect(gallery.sampleArt == 3 && gallery.sampleFrame == 38 && gallery.sampleLook == .warm)
  let reopened = try await ProjectFile.thumbnailSession(url, manifest: chosen)
  #expect(reopened.initialFrame == 18 && reopened.customFrame == 18 && reopened.automaticFrame == 4)
  let reset = try await reopened.data(selecting: nil)
  let restored = try #require(JSONSerialization.jsonObject(with: reset) as? NSDictionary)
  #expect(restored.isEqual(to: fields))
  try reset.write(to: url)
  let automatic = try await ProjectThumbnail.load(url)
  #expect(automatic.sampleArt == 1 && automatic.sampleFrame == 4)
}

@Test func thumbnailSkipsEmptyTimeAndSurvivesShorteningAndUndo() async throws {
  let snapshot = ProjectSnapshot(
    clips: [
      Clip(id: 1, art: 0, title: "First", duration: 1, gain: 1, position: 5),
      Clip(id: 2, art: 3, title: "Last", duration: 1, gain: 1, position: 100),
    ], format: nil, playhead: 50, selected: -1, unmuteGains: [1, 1], thumbnailFrame: 121)
  let url = choiceURL()
  defer { try? FileManager.default.removeItem(at: url) }
  let session = try await ProjectFile.thumbnailSession(url, manifest: ProjectFile.encode(snapshot))
  #expect(session.frameCount == 130 && session.automaticFrame == 34)
  #expect(session.nearestFrame(Int.min) == 5 && session.nearestFrame(Int.max) == 129)
  #expect(session.step(from: 34, by: 1) == 100 && session.step(from: 100, by: -1) == 34)
  #expect(session.step(from: 129, by: 1) == 129 && session.step(from: 5, by: -1) == 5)
  let studio = Studio(motion: true, independent: true, empty: true)
  try studio.restore(snapshot)
  studio.select(1)
  studio.remove()
  try await ProjectFile.encode(studio.snapshotForSaving()).write(to: url)
  let trimmed = try await ProjectFile.read(url)
  #expect(trimmed.thumbnailFrame == 34)
  studio.undo()
  #expect(studio.snapshotForSaving().thumbnailFrame == 121)
  studio.startEmptyProject()
  #expect(studio.snapshotForSaving().thumbnailFrame == nil)
}

@Test func portableThumbnailSurvivesProjectResaveAndUsesTheOriginalClock() async throws {
  let rate = FrameRate(numerator: 30_000, denominator: 1001)
  let movie = try await MediaFixtures.movie()
  let clip = Clip(
    id: 1, art: 6, title: movie.name, duration: 30 / rate.fps, gain: 1,
    sourceStart: 10 / rate.fps, position: 15, look: .mono,
    sourceFrames: movie.frameCount(at: rate), media: movie, rate: rate)
  let snapshot = ProjectSnapshot(
    clips: [clip], format: VideoFormat(rate: rate, size: CGSize(width: 320, height: 180)),
    playhead: 20, selected: 0, unmuteGains: [1])
  let url = choiceURL(portable: true)
  defer { try? FileManager.default.removeItem(at: url) }
  let manifest = try await ProjectFile.savePortable(snapshot, to: url, updating: false)
  let session = try await ProjectFile.thumbnailSession(url, manifest: manifest)
  #expect(session.rate == rate && session.kind == .video)
  let image = try await session.preview(at: 40)
  #expect(image.hasImage && image.image?.width == 320)
  let chosen = try await session.data(selecting: 40)
  try chosen.write(to: ProjectFile.manifestURL(url), options: .atomic)
  let input = try await ProjectFile.thumbnailInput(url)
  #expect(input.frame == 35 && input.look == .mono)
  let studio = Studio(motion: true, independent: true, empty: true)
  try studio.restore(await ProjectFile.read(url))
  studio.seek(0.8)
  studio.volume(0.7)
  try await ProjectFile.savePortable(
    studio.snapshotForSaving(), to: url, updating: true, expectedManifest: chosen)
  let saved = try await ProjectFile.read(url)
  #expect(saved.thumbnailFrame == 40 && saved.playhead == studio.playheadFrame)
}

@Test func audioThumbnailChoiceMovesTheMarkerEvenOnAShortTrack() async throws {
  let studio = Studio(motion: true, independent: true, empty: true)
  try studio.importMedia([try await MediaFixtures.audio()])
  let url = choiceURL()
  defer { try? FileManager.default.removeItem(at: url) }
  let manifest = try await ProjectFile.encode(studio.snapshotForSaving())
  let session = try await ProjectFile.thumbnailSession(url, manifest: manifest)
  #expect(session.kind == .audio && session.frameCount == 30)
  let first = try await session.preview(at: 3)
  let last = try await session.preview(at: 27)
  let left = try #require(first.image?.dataProvider?.data)
  let right = try #require(last.image?.dataProvider?.data)
  #expect((left as Data) != (right as Data))
  try await session.data(selecting: 27).write(to: url)
  let saved = try await ProjectFile.read(url)
  #expect(saved.thumbnailFrame == 27 && saved.playhead == studio.playheadFrame)
}

@Test func unavailableFootageDoesNotBlockChoosingAnotherClip() async throws {
  let studio = Studio(motion: true, independent: true, empty: true)
  let movie = try await MediaFixtures.movie()
  try studio.importMedia([movie, movie])
  let manifest = try await ProjectFile.encode(studio.snapshotForSaving())
  var fields = try #require(JSONSerialization.jsonObject(with: manifest) as? [String: Any])
  var references = try #require(fields["media"] as? [[String: Any]])
  try #require(references.count == 2)
  references[1]["name"] = "\(UUID()).mov"
  references[1].removeValue(forKey: "bookmark")
  fields["media"] = references
  let session = try await ProjectFile.thumbnailSession(
    choiceURL(), manifest: JSONSerialization.data(withJSONObject: fields))
  let missing = try await session.preview(at: 65)
  let available = try await session.preview(at: 15)
  #expect(!missing.hasImage && available.hasImage)
  let chosen = try await session.data(selecting: 15)
  try ProjectFile.validateManifest(chosen, portable: false)
  fields["thumbnailFrame"] = Int.max
  let invalid = try JSONSerialization.data(withJSONObject: fields)
  #expect(throws: (any Error).self) { try ProjectFile.validateManifest(invalid, portable: false) }
}

@Test func rapidPickerCancellationDoesNotBlockTheFinalFrame() async throws {
  let studio = Studio(motion: true, independent: true, empty: true)
  let audio = try await MediaFixtures.audio()
  try studio.importMedia(Array(repeating: audio, count: 12))
  let session = try await ProjectFile.thumbnailSession(
    choiceURL(), manifest: ProjectFile.encode(studio.snapshotForSaving()))
  let requests = (0..<48).map { index in
    Task { try await session.preview(at: index % 12 * 30) }
  }
  await Task.yield()
  for request in requests.dropLast(2) { request.cancel() }
  for request in requests.suffix(2) {
    let rendered = try await request.value
    #expect(rendered.hasImage)
  }
  for request in requests.dropLast(2) { _ = await request.result }
  let final = try await session.preview(at: 357)
  #expect(final.hasImage && final.kind == .audio)
}
