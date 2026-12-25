import Foundation
import Testing

@testable import StudioApp

private func projectURL(in folder: URL? = nil) -> URL {
  let directory =
    folder ?? ProcessInfo.processInfo.environment["EDIJOON_SCRATCH"]
    .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
  return directory.appendingPathComponent("edit-\(UUID().uuidString).edijoon")
}

@Test func sampleProjectRestoresSelectionsAndActiveSourceMarks() async throws {
  let studio = Studio(motion: true, independent: true)
  let snapshot = ProjectSnapshot(
    clips: studio.clips, format: nil, playhead: studio.playheadFrame, selected: studio.selected,
    unmuteGains: studio.clips.map { _ in 1 }, marks: [1: [0, 12, 149], 61: [0]])
  let file = projectURL()
  defer { try? FileManager.default.removeItem(at: file) }
  try await ProjectFile.encode(snapshot).write(to: file)
  let restored = try await ProjectFile.read(file)
  #expect(restored.format == nil)
  #expect(restored.clips == snapshot.clips)
  #expect(restored.selected == snapshot.selected && restored.playhead == snapshot.playhead)
  #expect(restored.marks == [1: [0, 12, 149]])
}

@Test func mixedMediaBookmarksRestoreIntegerEditsAndSharedSources() async throws {
  let movie = try await MediaFixtures.movie()
  let audio = try await MediaFixtures.audio()
  let rate = FrameRate(numerator: 30_000, denominator: 1001)
  let format = VideoFormat(rate: rate, size: CGSize(width: 3840, height: 2160))
  let clips = [
    Clip(
      id: 7, art: 300, title: movie.name, duration: 12 / rate.fps, gain: 0,
      sourceStart: 8 / rate.fps, position: 9, look: .vivid,
      sourceFrames: movie.frameCount(at: rate), media: movie, rate: rate),
    Clip(
      id: 8, art: 300, title: movie.name, duration: 17 / rate.fps, gain: 1.3,
      sourceStart: 20 / rate.fps, position: 26, look: .mono,
      sourceFrames: movie.frameCount(at: rate), media: movie, rate: rate),
    Clip(
      id: 12, art: 504, title: audio.name, duration: 30 / rate.fps, gain: 0.6, position: 1,
      layer: 1, sourceFrames: audio.frameCount(at: rate), media: audio, rate: rate),
  ]
  let snapshot = ProjectSnapshot(
    clips: clips, format: format, playhead: 15, selected: 2, unmuteGains: [0.45, 1, 1],
    marks: [300: [11, 22], 511: [14]])
  let file = projectURL()
  defer { try? FileManager.default.removeItem(at: file) }
  try await ProjectFile.encode(snapshot).write(to: file)
  let opened = try await ProjectFile.read(file)
  #expect(opened.format == format)
  #expect(opened.unmuteGains == snapshot.unmuteGains)
  #expect(opened.clips.map(\.id) == [7, 8, 12])
  #expect(opened.clips.map(\.frames) == [12, 17, 30])
  #expect(opened.clips.map(\.position) == [9, 26, 1])
  #expect(opened.clips.map(\.sourceOffset) == [8, 20, 0])
  #expect(opened.clips.map(\.layer) == [0, 0, 1])
  #expect(opened.clips.map(\.gain) == [0, 1.3, 0.6])
  #expect(opened.clips.map(\.look) == [.vivid, .mono, .original])
  #expect(opened.clips[0].media === opened.clips[1].media)
  #expect(opened.clips[2].media?.hasVideo == false)
  #expect(opened.marks == [opened.clips[0].art: [11, 22]])
  let studio = Studio(motion: true, independent: true)
  try studio.restore(opened)
  #expect(studio.format == format)
  #expect(studio.clips == opened.clips)
  #expect(studio.playheadFrame == 15 && studio.selected == 2)
  #expect(!studio.canUndo && !studio.canRedo)
  studio.targetClip(0)
  studio.toggleMute()
  #expect(studio.clip.gain == 0.45)
}

@Test func missingSourceResolvesBySiblingOrExplicitCompatibleReplacement() async throws {
  let audio = try await MediaFixtures.audio()
  let clip = Clip(
    id: 1, art: 6, title: audio.name, duration: 1, gain: 1, layer: 1,
    sourceFrames: audio.frames, media: audio)
  let snapshot = ProjectSnapshot(
    clips: [clip], format: nil, playhead: 0, selected: 0, unmuteGains: [1])
  let data = try await ProjectFile.encode(snapshot)
  var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  var media = try #require(json["media"] as? [[String: Any]])
  media[0].removeValue(forKey: "bookmark")
  json["media"] = media
  let file = projectURL(in: audio.url.deletingLastPathComponent())
  defer { try? FileManager.default.removeItem(at: file) }
  try JSONSerialization.data(withJSONObject: json).write(to: file)
  let moved = try await ProjectFile.read(file)
  #expect(moved.clips.first?.media?.name == audio.name)

  media[0]["name"] = "missing.wav"
  json["media"] = media
  try JSONSerialization.data(withJSONObject: json).write(to: file)
  do {
    _ = try await ProjectFile.read(file)
    Issue.record("Opening lost footage should request a replacement")
  } catch let missing as MissingMedia {
    #expect(missing.name == "missing.wav")
    let incompatible = try await MediaFixtures.movie()
    await #expect(throws: MissingMedia.self) {
      try await ProjectFile.read(file, replacements: [missing.id: incompatible.url])
    }
    #expect(!ProjectFile.acceptsVolume(isLocal: false, explicitlyChosen: false))
    #expect(ProjectFile.acceptsVolume(isLocal: false, explicitlyChosen: true))
    let restored = try await ProjectFile.read(file, replacements: [missing.id: audio.url])
    #expect(restored.clips.first?.media?.name == audio.name)
  }
  media[0]["name"] = "../\(audio.name)"
  json["media"] = media
  try JSONSerialization.data(withJSONObject: json).write(to: file)
  await #expect(throws: (any Error).self) {
    try await ProjectFile.read(file, replacements: [6: audio.url])
  }
}

@Test func duplicateSourceNamesRequireLocateWhenBookmarksAreMissing() async throws {
  let audio = try await MediaFixtures.audio()
  let clips = (0..<2).map { index in
    Clip(
      id: index + 1, art: 6 + index, title: audio.name, duration: 1, gain: 1, layer: index,
      sourceFrames: audio.frames, media: audio)
  }
  let snapshot = ProjectSnapshot(
    clips: clips, format: nil, playhead: 0, selected: 0, unmuteGains: [1, 1])
  let data = try await ProjectFile.encode(snapshot)
  var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  var media = try #require(json["media"] as? [[String: Any]])
  let file = projectURL(in: audio.url.deletingLastPathComponent())
  defer { try? FileManager.default.removeItem(at: file) }
  // Both IDs have the same metadata. One adjacent WAV must never fill both slots.
  for index in media.indices { media[index].removeValue(forKey: "bookmark") }
  media[1]["name"] = audio.name.uppercased()
  json["media"] = media
  try JSONSerialization.data(withJSONObject: json).write(to: file)
  var replacements = [Int: URL]()
  for id in Studio.reel.count..<(Studio.reel.count + 2) {
    do {
      _ = try await ProjectFile.read(file, replacements: replacements)
      Issue.record("An ambiguous sibling must require Locate for each unresolved source")
      return
    } catch let missing as MissingMedia {
      #expect(missing.id == id)
      replacements[id] = audio.url
    }
  }
  let restored = try await ProjectFile.read(file, replacements: replacements)
  #expect(restored.clips.count == 2)
}

@Test func projectRejectsMalformedAndOutOfRangeEditLists() async throws {
  let studio = Studio(motion: true, independent: true)
  let snapshot = ProjectSnapshot(
    clips: studio.clips, format: nil, playhead: 0, selected: 0,
    unmuteGains: studio.clips.map { _ in 1 })
  let data = try await ProjectFile.encode(snapshot)
  let original = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  let file = projectURL()
  defer { try? FileManager.default.removeItem(at: file) }
  let corruptions: [[String: Any]] = [
    ["id": 2], ["source": Int.max], ["start": Int.max], ["frames": 0], ["gain": 3],
    ["layer": -1], ["layer": 0, "position": 105], ["position": Int.max], ["look": 999],
  ]
  for invalid in corruptions {
    var json = original
    var edits = try #require(json["clips"] as? [[String: Any]])
    edits[0].merge(invalid) { _, new in new }
    json["clips"] = edits
    try JSONSerialization.data(withJSONObject: json).write(to: file)
    await #expect(throws: (any Error).self) { try await ProjectFile.read(file) }
  }
  for invalid: [String: Any] in [["version": 99], ["marks": ["0": [150]]], ["playhead": -1]] {
    var json = original
    json.merge(invalid) { _, new in new }
    try JSONSerialization.data(withJSONObject: json).write(to: file)
    await #expect(throws: (any Error).self) { try await ProjectFile.read(file) }
  }
}
