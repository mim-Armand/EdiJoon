import AVFoundation
import Testing

@testable import StudioApp

@Test func rippleClearsCrossfadesAndDissolvesAtTheEditedJoinOnEitherSide() async throws {
  let studio = Studio(independent: true, empty: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  studio.seek(1)
  studio.split()
  let picture = PictureSettings(scale: 1.2, transition: .dissolve, transitionFrames: 6)
  try #require(studio.setPicture(picture, index: 0))
  try #require(studio.setFade(id: studio.clips[0].id, kind: .crossfade, frames: 6))
  for allLayers in [false, true] {
    for (index, frames) in [(0, 24..<30), (1, 30..<36)] {
      let range = try #require(
        ClipRange(index: index, frames: frames, kind: .video, studio: studio))
      try #require(studio.ripple(range, allLayers: allLayers))
      #expect(studio.clips[0].picture.transition == .cut)
      #expect(studio.clips[0].picture.scale == 1.2)
      #expect(studio.clips[0].crossfade == 0)
      studio.undo()
      #expect(studio.clips[0].picture == picture)
      #expect(studio.clips[0].crossfade == 6)
    }
  }
}

@Test func allTrackRippleRetainsCuesAndMarkersBeyondTheLastShot() async throws {
  let studio = Studio(independent: true, empty: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  var state = studio.editing
  state.overlays = [
    TextOverlay.make(.caption, from: 50, to: 80, text: "Across the end"),
    TextOverlay.make(.caption, from: 85, to: 90, text: "Later"),
  ]
  state.notes = [EditNote(kind: .timeline, title: "Next", detail: "", frame: 99)]
  state.items[studio.clips[0].id] = ClipOptions(
    picture: PictureSettings(transition: .fade, transitionFrames: 4))
  try #require(studio.setState(state))
  let range = try #require(ClipRange(index: 0, frames: 5..<10, kind: .video, studio: studio))
  try #require(studio.ripple(range, allLayers: true))
  #expect(studio.lookup.end == 55)
  #expect(studio.overlays.map { $0.start..<$0.end } == [45..<75, 80..<85])
  #expect(studio.orderedNotes.map(\.frame) == [94])
  #expect(studio.clips.last?.picture.transition == .fade)
  studio.undo()
  #expect(studio.editing == state)
}

@Test func rippleAndTranscriptKeepTheUnchangedCrossfadeAfterASplit() async throws {
  let studio = Studio(independent: true, empty: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  studio.seek(1)
  studio.split()
  try #require(studio.setFade(id: studio.clips[0].id, kind: .crossfade, frames: 4))
  let cue = TextOverlay.make(.caption, from: 3, to: 23, text: "One cue")
  try #require(studio.setOverlays([cue]))
  let draft = try #require(studio.transcriptDraft(keeping: [0..<10, 15..<60]))
  #expect(draft.overlays.map(\.id) == [cue.id])
  #expect(draft.overlays.first?.end == 18)
  #expect(draft.clips.map(\.crossfade) == [0, 4, 0])
  let range = try #require(ClipRange(index: 0, frames: 10..<15, kind: .video, studio: studio))
  try #require(studio.ripple(range, allLayers: true))
  #expect(studio.clips == draft.clips)
  #expect(studio.editing == draft.editing)
}

@Test func allTrackRippleKeepsCaptionsNotesAndDetachedPairsWithTheirFootage() async throws {
  let studio = Studio(independent: true, empty: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  try #require(studio.detachSound(index: 0))
  let pair = try #require(studio.pair(for: 0))
  let original = studio.clips[0].id
  let sound = studio.clips[pair.audio].id
  var state = studio.editing
  let title = TextOverlay.make(.title, from: 3, to: 57, text: "Credit")
  var later = TextOverlay.make(.caption, from: 31, to: 44, text: "Hola")
  later.language = "es"
  state.overlays = [later, TextOverlay.make(.caption, from: 22, to: 28, text: "Cut"), title]
  state.notes = [
    EditNote(kind: .timeline, title: "Before", detail: "", frame: 7),
    EditNote(kind: .timeline, title: "Cut", detail: "", frame: 20),
    EditNote(kind: .chapter, title: "After", detail: "", frame: 30),
    EditNote(kind: .clip, title: "Later", detail: "", frame: 40, clipID: original, sourceFrame: 40),
  ]
  state.selection = 15..<52
  var audio = try #require(state.items[sound]?.audio)
  let redacted = audio.redact(1.1..<1.4)
  try #require(redacted)
  audio.precision = SampleTiming(delay: 4)
  state.items[sound]?.audio = audio
  try #require(studio.setState(state))
  try #require(studio.comment("Keep", by: "", version: "1", ink: [], at: 44))
  let before = studio.editing
  let range = try #require(ClipRange(index: 0, frames: 20..<30, kind: .video, studio: studio))
  try #require(studio.ripple(range, allLayers: true))
  #expect(studio.overlays.map(\.id) == [later.id, title.id])
  #expect(studio.overlays.map { $0.start..<$0.end } == [21..<34, 3..<47])
  #expect(studio.overlays.first?.language == "es")
  #expect(studio.orderedNotes.map(\.frame) == [7, 20, 30])
  #expect(studio.editing.selection == 15..<42)
  #expect(studio.editing.workshop.feedback == before.workshop.feedback)
  let right = try #require(studio.lookup.hit(30, in: studio.clips, layer: 0))
  let tail = try #require(studio.pair(for: right))
  #expect(studio.clips[tail.audio].audio == audio)
  #expect(studio.clips[tail.audio].position == 20)
  #expect(studio.orderedNotes.last?.clipID == studio.clips[right].id)
  #expect(studio.pair(for: 0)?.audio != tail.audio)
  let after = studio.editing
  studio.undo()
  #expect(studio.editing == before)
  studio.redo()
  #expect(studio.editing == after)
}

@Test func rippleOnOneTrackLeavesProjectTimingAloneAndAllTracksCanClearIt() async throws {
  let studio = Studio(independent: true, empty: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  var state = studio.editing
  state.overlays = [TextOverlay.make(.caption, from: 10, to: 32, text: "Speech")]
  state.notes = [EditNote(kind: .chapter, title: "Part one", detail: "", frame: 12)]
  state.selection = 10..<32
  try #require(studio.setState(state))
  let part = try #require(ClipRange(index: 0, frames: 10..<20, kind: .video, studio: studio))
  try #require(studio.ripple(part, allLayers: false))
  #expect(studio.editing == state)
  studio.undo()
  let full = try #require(ClipRange(index: 0, frames: 0..<60, kind: .video, studio: studio))
  try #require(studio.ripple(full, allLayers: true))
  #expect(studio.clips.isEmpty && studio.overlays.isEmpty)
  #expect(studio.orderedNotes.isEmpty && studio.editing.selection == nil)
  studio.undo()
  #expect(studio.editing == state)
}

@Test @MainActor func precisionStaysOnTheCutDuringLoopsAndRejectsOtherProjects() throws {
  let studio = Studio(motion: true, independent: true)
  let other = Studio(motion: true, independent: true)
  for target in [studio, other] {
    target.seek(5, preferring: 1)
    target.split()
  }
  let edit = try #require(PrecisionEdit(.rollIn, index: studio.selected, in: studio))
  #expect(!edit.valid(in: other))
  #expect(edit.frames(at: 152, in: other).incoming == nil)
  #expect(!other.applyPrecision(edit, value: 152))
  let skim = Skimmer()
  skim.zoom(48)
  skim.center(0)
  let start = try #require(edit.loop(in: studio, seconds: 5)).lowerBound
  studio.seek(Double(start) / studio.rate.fps)
  skim.revealEdge(edit, in: studio)
  let viewport = skim.viewport
  let cut = Double(edit.boundary) / Double(studio.lookup.end)
  #expect(abs(viewport.offset + 0.5 / viewport.zoom - cut) < 0.00001)
  #expect(studio.applyPrecision(edit, value: 151))
  let nudged = try #require(PrecisionEdit(.rollIn, index: edit.index, in: studio))
  studio.seek(Double(start + 1) / studio.rate.fps)
  skim.revealEdge(nudged, in: studio)
  #expect(skim.viewport == viewport)
}

@Test func previewAndCommitARollUseTheSameFramesAndOnlyOneUndo() throws {
  let studio = Studio(motion: true, independent: true)
  studio.seek(5, preferring: 1)
  studio.split()
  let original = studio.clips
  let roll = try #require(PrecisionEdit(.rollIn, index: studio.selected, in: studio))
  #expect(roll.boundary == 150 && roll.limits == 106...254)
  for position in roll.limits {
    let pair = roll.frames(at: position, in: studio)
    #expect(pair.out?.frame == position - 106)
    #expect(pair.incoming?.frame == position - 105)
    #expect(pair.out?.time == position - 1 && pair.incoming?.time == position)
  }
  #expect(studio.clips == original)
  #expect(studio.applyPrecision(roll, value: 155))
  #expect(studio.clips[1].end == 155 && studio.clips[2].position == 155)
  #expect(studio.clips[2].end == 255 && studio.clips[2].sourceOffset == 50)
  #expect(studio.revision == roll.revision + 1)
  #expect(!studio.applyPrecision(roll, value: 156))
  studio.undo()
  #expect(studio.clips == original && !roll.valid(in: studio))
  #expect(roll.loop(in: studio, seconds: 1) == nil)
}

@Test func precisionEdgesRecoverSameSourceFramesAndDetectLaneGaps() throws {
  let studio = Studio(motion: true, independent: true)
  let start = try #require(PrecisionEdit(.start, index: 1, in: studio))
  #expect(start.limits == 105...254)
  #expect(studio.applyPrecision(start, value: 120))
  let restore = try #require(PrecisionEdit(.start, index: 1, in: studio))
  #expect(restore.frames(at: 106, in: studio).incoming?.frame == 1)
  #expect(studio.gap(on: 0, at: 119) == 0..<120)
  #expect(studio.gap(on: 0, at: 120) == nil)
  #expect(studio.applyPrecision(restore, value: 105))
  #expect(studio.clips[1].sourceOffset == 0)
  let last = try #require(PrecisionEdit(.end, index: 5, in: studio))
  #expect(last.loop(in: studio, seconds: 1) == 660..<690)
  #expect(last.frames(at: 705, in: studio).out?.frame == 149)
  #expect(studio.applyPrecision(last, value: 705))
  #expect(studio.lookup.end == 705)
  #expect(studio.closeGap(on: 0, at: 0))
  #expect(studio.clips[1].position == 0 && studio.clips[0].position == 0)
  #expect(!studio.closeGap(on: 0, at: 0))
}

@Test @MainActor func rippleCreatesAJoinReadyForAnAudioCrossfade() async throws {
  let studio = Studio(motion: true, independent: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  let map = Skimmer().map(studio, .tandem, width: 600)
  let layout = RailLayout(design: .tandem, width: 600, height: 180, independent: true)
  var range = try #require(
    ClipRange(
      point: CGPoint(x: 205, y: layout.rect(.video, 0).midY),
      layout: layout, map: map, studio: studio))
  range.tip = 29
  #expect(studio.ripple(range, allLayers: true))
  #expect(!studio.ripple(range, allLayers: false))
  #expect(studio.lookup.end == 50 && studio.playheadFrame == 20)
  let cross = try #require(PrecisionEdit(.crossIn, index: 1, in: studio))
  #expect(cross.limits == 0...20)
  #expect(studio.applyPrecision(cross, value: 10))
  let ramps = AudioRamp.visible(in: studio, map: map)
  #expect(ramps.count == 1 && ramps[0].cross)
  #expect(abs(try #require(ramps.first).start - 150) < 0.001)
  #expect(studio.clips[0].crossfade == 10 && studio.clips[1].sourceOffset == 30)
  studio.undo()
  #expect(studio.clips[0].crossfade == 0 && studio.lookup.end == 50)
  studio.undo()
  #expect(studio.lookup.end == 60 && studio.clips.count == 1)
}

@Test @MainActor func rangeLookPreservesSoundOrWarnsAboutTheConflictingEdge() async throws {
  let studio = Studio(independent: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  let id = studio.clips[0].id
  #expect(studio.setFade(id: id, kind: .fadeIn, frames: 15))
  #expect(studio.setFade(id: id, kind: .fadeOut, frames: 15))
  let map = Skimmer().map(studio, .tandem, width: 600)
  let layout = RailLayout(design: .tandem, width: 600, height: 180, independent: true)
  func selection(_ frames: Range<Int>) throws -> ClipRange {
    var range = try #require(
      ClipRange(
        point: CGPoint(x: map.x(Double(frames.lowerBound) + 0.5), y: layout.rect(.video, 0).midY),
        layout: layout, map: map, studio: studio))
    range.tip = frames.upperBound - 1
    return range
  }
  let original = studio.clips
  for frames in [10..<20, 40..<50] {
    studio.seek(Double(frames.lowerBound == 10 ? 10 : 50) / studio.rate.fps)
    studio.split()
    #expect(studio.clips == original)
    let range = try selection(frames)
    #expect(studio.dividesFade(range))
    #expect(!studio.editRange(.look(.mono), range))
    #expect(range.valid(in: studio) && studio.clips == original)
  }
  let clear = try selection(15..<45)
  #expect(!studio.dividesFade(clear))
  #expect(studio.editRange(.look(.mono), clear))
  #expect(studio.clips.first(where: { $0.position == 0 })?.fadeIn == 15)
  #expect(studio.clips.first(where: { $0.end == 60 })?.fadeOut == 15)
  studio.undo()
  #expect(studio.clips == original)
}

@Test @MainActor func auditionLoopsAnExactIntervalOnOnePlayerItemAndCanBeInterrupted() async throws
{
  let studio = Studio(independent: true)
  try studio.importMedia([try await MediaFixtures.audio()])
  let transport = MediaPlayback()
  defer { transport.reset() }
  transport.player.isMuted = true
  transport.loop = 5..<17
  studio.seek(5.0 / 30)
  studio.playing = true
  await transport.prepare(studio) { nil }
  let item = try #require(transport.player.currentItem)
  #expect(item.forwardPlaybackEndTime == studio.rate.time(17))
  let limit = ContinuousClock.now + .seconds(7)
  var passes = 0
  var previous = studio.playheadFrame
  while studio.playing && passes < 2 && ContinuousClock.now < limit {
    try await Task.sleep(for: .milliseconds(12))
    let frame = studio.playheadFrame
    if previous > frame { passes += 1 }
    #expect((5..<17).contains(frame))
    previous = frame
  }
  #expect(passes == 2, "Final player time \(transport.player.currentTime().seconds)")
  #expect(transport.active)
  #expect(transport.problem == nil)
  #expect(transport.player.currentItem === item)
  studio.playing = false
  transport.pause()
  studio.seek(0.9)
  try await Task.sleep(for: .milliseconds(100))
  #expect(studio.playheadFrame == 27 && transport.player.rate == 0)
}
