import Foundation
import Testing

@testable import StudioApp

private func editingMovie() async throws -> Studio {
  let studio = Studio(motion: true, independent: true, empty: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  return studio
}

@Test func librarySurvivesLastDeleteUndoRedoAndEmptyProjectSave() async throws {
  let studio = Studio(independent: true, empty: true)
  let media = try await MediaFixtures.movie()
  try studio.addMedia([media], toLibraryOnly: true)
  let art = try #require(studio.library.keys.first)
  #expect(studio.clips.isEmpty && studio.imported)
  try #require(
    studio.placeSource(art: art, range: 5..<25, content: .linked, mode: .append, layer: 0))
  let timeline = studio.clips
  let format = studio.format
  studio.remove()
  #expect(studio.clips.isEmpty && studio.format == format)
  #expect(studio.library[art] == media)
  studio.undo()
  #expect(studio.clips == timeline)
  studio.redo()
  #expect(studio.clips.isEmpty)
  let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).edijoon")
  defer { try? FileManager.default.removeItem(at: url) }
  _ = try await ProjectStorage.write(studio.snapshotForSaving(), to: url, expected: nil)
  try studio.restore(try await ProjectFile.read(url))
  let restored = try #require(studio.library.keys.first)
  #expect(studio.clips.isEmpty && studio.format == format)
  #expect(
    studio.placeSource(art: restored, range: 0..<10, content: .linked, mode: .append, layer: 0))
}

@Test func insertOverwriteAndReplaceRespectSourceOffsetsAndNeighborSettings() async throws {
  let studio = try await editingMovie()
  let art = studio.clip.art
  let picture = PictureSettings(scale: 0.7, flipX: true)
  try #require(studio.setPicture(picture, index: 0))
  studio.seek(20 / 30.0)
  let original = studio.clips
  for mode in [PlacementMode.insert, .overwrite] {
    try #require(
      studio.placeSource(art: art, range: 4..<14, content: .linked, mode: mode, layer: 0))
    let clips = studio.clips.sorted { $0.position < $1.position }
    #expect(clips.map(\.interval) == [0..<20, 20..<30, 30..<(mode == .insert ? 70 : 60)])
    #expect(clips.map(\.sourceOffset) == [0, 4, mode == .insert ? 20 : 30])
    #expect(clips.map(\.picture) == [picture, PictureSettings(), picture])
    studio.undo()
    #expect(studio.clips == original)
    studio.seek(20 / 30.0)
  }
  #expect(!studio.placeSource(art: art, range: 0..<20, content: .linked, mode: .replace, layer: 0))
  studio.trim(1)
  try #require(
    studio.placeSource(art: art, range: 10..<60, content: .linked, mode: .replace, layer: 0))
  #expect(
    studio.clip.sourceOffset == 10 && studio.clip.frames == 30 && studio.clip.picture == picture)
}

@Test func groupingAndPastingAcrossTracksMovesOnlyTheChosenGroup() async throws {
  let studio = try await editingMovie()
  try #require(studio.addTrack(.picture, name: "Cutaways"))
  let primary = studio.clip
  studio.seek(0.5)
  try #require(
    studio.placeSource(
      art: primary.art, range: 0..<15, content: .picture, mode: .overwrite, layer: 2))
  let both = Set(studio.clips.map(\.id))
  try #require(studio.scene(.group, ids: both))
  try #require(studio.place(id: primary.id, layer: 0, at: 10))
  #expect(studio.clips.map(\.position) == [10, 25])
  try #require(studio.scene(.copy, ids: both))
  try #require(
    studio.placeParts(try #require(studio.sceneClipboard), mode: .append, layer: nil, at: 0))
  #expect(studio.clips.map(\.position) == [10, 25, 70, 85])
  #expect(studio.sceneIDs(containing: primary.id) == both)
  #expect(!studio.canPlace(id: primary.id, layer: 0, at: 11))
  var track = studio.editing.tracks[2]
  track.locked = true
  try #require(studio.updateTrack(track))
  let revision = studio.revision
  #expect(!studio.scene(.delete, ids: both))
  #expect(!studio.place(id: primary.id, layer: 0, at: 0))
  #expect(!studio.reorderTrack(2, to: 0))
  #expect(studio.revision == revision)
  studio.undo()
  #expect(studio.scene(.delete, ids: both))
  #expect(studio.clips.count == 2)
}

@Test func sceneRangeSpansCutsAndUndoKeepsPictureMetadata() async throws {
  let studio = try await editingMovie()
  try #require(studio.setPicture(PictureSettings(opacity: 0.4), index: 0))
  studio.seek(1)
  studio.split()
  let before = studio.clips
  try #require(before.count == 2 && before[1].picture.opacity == 0.4)
  let ids = Set(before.map(\.id))
  try #require(studio.scene(.move(70), ids: ids, interval: 15..<45))
  let moved = studio.clips.sorted { $0.position < $1.position }
  #expect(moved.map(\.interval) == [0..<15, 45..<60, 70..<85, 85..<100])
  #expect(moved.map(\.sourceOffset) == [0, 45, 15, 30])
  #expect(moved.allSatisfy { $0.picture.opacity == 0.4 })
  studio.undo()
  #expect(studio.clips == before)
  #expect(studio.scene(.delete, ids: ids, interval: 15..<45))
  #expect(!studio.canRedo && studio.clips.map(\.interval) == [0..<15, 45..<60])
}

@Test func separateAudioTracksReportDriftAndKeepTheirGainWhenRelinked() async throws {
  let studio = try await editingMovie()
  try #require(studio.detachSound(index: 0))
  let pair = try #require(studio.pair(for: 0))
  #expect(
    pair.offset == 0 && !studio.clips[pair.video].hasAudio && !studio.clips[pair.audio].hasVideo)
  studio.select(pair.audio)
  studio.volume(0.5)
  studio.trim(0.5)
  try #require(studio.place(id: studio.clip.id, layer: studio.clip.layer, at: 6))
  #expect(studio.pair(for: pair.audio)?.offset == 6)
  try #require(studio.syncSound(index: pair.audio, relink: false))
  #expect(studio.pair(for: pair.video)?.offset == 0)
  try #require(studio.syncSound(index: pair.video, relink: true))
  #expect(studio.clips.count == 1 && studio.clip.frames == 60 && studio.clip.gain == 0.5)
  studio.undo()
  #expect(studio.pair(for: pair.video) != nil)
}

@Test func railPagingReorderAndSoloFollowTrackIdentity() async throws {
  let studio = try await editingMovie()
  for i in 2..<8 { try #require(studio.addTrack(.sound, name: "Sound \(i)")) }
  #expect(studio.railRows(.sound, anchor: 7, count: 3) == [5, 6, 7])
  #expect(studio.railRows(.picture, anchor: 7, count: 3) == [0, 1])
  var other = studio.editing.tracks[7]
  other.solo = true
  try #require(studio.updateTrack(other))
  #expect(studio.clip.trackMuted && studio.clip.mixGain == 0)
  try #require(studio.reorderTrack(7, to: 0))
  #expect(studio.clip.layer == 1 && studio.editing.tracks[0].solo)
  studio.undo()
  studio.undo()
  #expect(studio.clip.layer == 0 && !studio.clip.trackMuted)
}

@Test func customCanvasSurvivesFirstImportAndRegridsEveryBoundary() async throws {
  let studio = Studio(independent: true)
  let output = VideoFormat(
    rate: FrameRate(numerator: 24, denominator: 1), size: CGSize(width: 1080, height: 1920))
  try #require(studio.setCanvas(output))
  try studio.importMedia([try await MediaFixtures.movie()])
  #expect(studio.format == output && studio.editing.customCanvas && studio.clip.frames == 48)
  studio.seek(1)
  studio.split()
  try #require(studio.setCanvas(nil))
  #expect(studio.clips.map(\.interval) == [0..<30, 30..<60])
  studio.undo()
  #expect(studio.format == output && studio.clips.map(\.interval) == [0..<24, 24..<48])
  try studio.restore(studio.snapshotForSaving())
  #expect(studio.format == output && !studio.canUndo)
}

@Test @MainActor func marksFollowCanvasChangesWithoutRoundingAwayUndo() async throws {
  let studio = try await editingMovie()
  let skim = Skimmer()
  let art = studio.clip.art
  skim.mark(studio.clip, at: 58)
  skim.mark(studio.clip, at: 59)
  let output = VideoFormat(
    rate: FrameRate(numerator: 24, denominator: 1), size: CGSize(width: 640, height: 360))
  try #require(studio.setCanvas(output))
  let marks = skim.marks(for: studio)
  #expect(marks[art] == [46, 47])
  _ = try await ProjectFile.encode(studio.snapshotForSaving(marks: marks))
  studio.undo()
  #expect(skim.marks(for: studio)[art] == [58, 59])
  studio.redo()
  #expect(skim.marks(for: studio)[art] == [46, 47])
  skim.loadMarks([art: [19]], at: studio.rate)
  #expect(skim.marks(for: studio)[art] == [19])
}

@Test @MainActor func sampleClipboardCannotLeakIntoImportedMediaThroughEmptyTimeline() async throws
{
  let studio = Studio(motion: true, independent: true)
  let layout = RailLayout(design: .tandem, width: 1000, height: 200, independent: true)
  let map = Skimmer().map(studio, .tandem, width: layout.width)
  let pt = CGPoint(x: map.x(120.5), y: layout.rect(.video, 0).midY)
  let range = try #require(ClipRange(point: pt, layout: layout, map: map, studio: studio))
  try #require(studio.editRange(.copy, range))
  let copied = try #require(studio.clipboard)
  try #require(studio.scene(.delete, ids: Set(studio.clips.map(\.id))))
  try studio.importMedia([try await MediaFixtures.movie()])
  #expect(studio.clipboard == nil)
  #expect(!studio.fits(copied, layer: 0, at: 60))
  _ = try await ProjectFile.encode(studio.snapshotForSaving())
}

@Test func pictureTransitionsStayOnTheOriginalTrailingBoundary() async throws {
  let studio = try await editingMovie()
  let picture = PictureSettings(scale: 0.8, transition: .fade, transitionFrames: 5)
  try #require(studio.setPicture(picture, index: 0))
  studio.seek(1)
  studio.split()
  #expect(studio.clips.map(\.picture.transition) == [.cut, .fade])
  #expect(studio.clips.map(\.picture.scale) == [0.8, 0.8])
  studio.undo()
  #expect(studio.clip.picture == picture)
  try #require(studio.scene(.delete, ids: [studio.clip.id], interval: 20..<40))
  #expect(studio.clips.map(\.picture.transition) == [.cut, .fade])
  studio.undo()
  studio.seek(1)
  try #require(
    studio.placeSource(
      art: studio.clip.art, range: 0..<5, content: .linked, mode: .insert, layer: 0))
  #expect(
    studio.clips.sorted { $0.position < $1.position }.map(\.picture.transition) == [
      .cut, .cut, .fade,
    ])
}

@Test func copiedSoundPairsRemainIndependentAndAudioFramesSuppressVideo() async throws {
  let studio = try await editingMovie()
  try #require(studio.detachSound(index: 0))
  try #require(studio.scene(.copy, ids: Set(studio.clips.map(\.id))))
  let copy = try #require(studio.sceneClipboard)
  try #require(studio.placeParts(copy, mode: .append, layer: nil, at: 0))
  let pair = try #require(studio.pair(for: 2))
  #expect(pair.video == 2 && pair.audio == 3)
  #expect(studio.pair(for: 0)?.audio == 1)
  let frame = ReelFrame(61, in: studio.clips, preferring: 3)
  #expect(!frame.hasVideo && frame.media?.hasVideo == true)
  try #require(studio.place(id: studio.clips[3].id, layer: studio.clips[3].layer, at: 70))
  #expect(studio.syncOffsets[studio.clips[3].id] == 10)
  #expect(studio.syncOffsets[studio.clips[0].id] == nil)
}

@Test func foldedTracksTargetVisibleAndAudibleClips() async throws {
  let studio = try await editingMovie()
  try #require(studio.addTrack(.linked, name: "Upper"))
  try #require(
    studio.placeSource(
      art: studio.clip.art, range: 0..<30, content: .linked, mode: .append, layer: 2))
  var track = studio.editing.tracks[2]
  track.hidden = true
  track.mute = true
  try #require(studio.updateTrack(track))
  for kind in [TrackKind.video, .audio] {
    #expect(TrackRow(kind: kind, layer: nil).target(at: 5, in: studio.clips) == 0)
    #expect(TrackRow(kind: kind, layer: 2).target(at: 5, in: studio.clips) == 1)
  }
}

@Test @MainActor func offlineAudioStaysQuietUntilTransportIsRequested() async throws {
  let studio = Studio(independent: true, empty: true)
  try studio.importMedia([
    MediaSource.offline(
      name: "missing.wav", format: nil, duration: 1, audio: true, reference: Data())
  ])
  let playback = MediaPlayback()
  await playback.prepare(studio) { nil }
  #expect(playback.problem == nil && !playback.preparing)
  studio.playing = true
  playback.play(studio, selection: nil)
  #expect(!studio.playing && playback.problem?.contains("Relink") == true)
}

@Test func mutedGainSurvivesSceneSubdivisionAndUnmute() async throws {
  let studio = try await editingMovie()
  studio.volume(1.5)
  studio.toggleMute()
  try #require(studio.scene(.delete, ids: [studio.clip.id], interval: 15..<35))
  #expect(studio.clips.count == 2)
  for i in studio.clips.indices {
    #expect(studio.unmuteGain(at: i) == 1.5)
    studio.select(i)
    studio.toggleMute()
    #expect(studio.clip.gain == 1.5)
  }
}

@Test func defaultsOnAnExistingSliceSurviveLaterEdits() async throws {
  let studio = try await editingMovie()
  studio.seek(1)
  studio.split()
  try #require(studio.setPicture(PictureSettings(opacity: 0.35), index: 0))
  studio.select(1)
  studio.trim(0.2)
  #expect(studio.clips[1].picture == PictureSettings())
  studio.undo()
  #expect(studio.clips[1].picture == PictureSettings())
}
