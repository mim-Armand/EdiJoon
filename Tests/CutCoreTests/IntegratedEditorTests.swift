import Foundation
import Testing

@testable import StudioApp

@Test @MainActor func fileSelectionCannotBeDeliveredToANewProjectOrNewPicker() throws {
  let studio = Studio(independent: true)
  let projects = ProjectWorkspace()
  projects.choose(.media, for: studio, libraryOnly: true)
  let old = try #require(projects.fileRequest)
  try #require(studio.startEmptyProject())
  #expect(projects.finishPicker(old, for: studio) == nil)
  #expect(!projects.choosingFile)
  projects.choose(.replacement(6), for: studio)
  let replacement = try #require(projects.fileRequest)
  projects.choosingFile = false
  projects.choose(.media, for: studio, libraryOnly: true)
  let current = try #require(projects.fileRequest)
  #expect(projects.finishPicker(replacement, for: studio) == nil)
  #expect(projects.choosingFile)
  projects.choosingFile = false
  #expect(projects.finishPicker(current, for: studio)?.libraryOnly == true)
  #expect(projects.finishPicker(current, for: studio) == nil)
}

@Test func foldedAudioPicksTheContributorAfterSampleTrimAndRedaction() async throws {
  let source = try await MediaFixtures.audio()
  let base = Clip(
    id: 1, art: 8, title: "Base", duration: 1, gain: 1,
    sourceFrames: source.frames, media: source)
  var upper = base
  upper.id = 2
  upper.layer = 3
  upper.audio.precision = SampleTiming(delay: 4800, lower: 0.2, upper: 0.7)
  let muted = upper.audio.redact(0.4..<0.5)
  try #require(muted)
  let clips = [base, upper]
  let lookup = TimelineIndex(clips)
  for frame in 0..<30 {
    let mixed = TrackRow(kind: .audio, layer: nil)
    let audible = (9..<24).contains(frame) && !(15..<18).contains(frame)
    #expect(lookup.target(mixed, at: frame, in: clips) == (audible ? 1 : 0))
    #expect(lookup.target(TrackRow(kind: .audio, layer: 3), at: frame, in: clips) == 1)
  }
  upper.audio.precision = SampleTiming(lower: 0.21, upper: 0.49)
  upper.audio.redact(0.21..<0.30)
  #expect(!upper.audible(at: 6))
  #expect(upper.audible(at: 9))
  #expect(!upper.audible(at: 14))
  upper.audio.precision?.lower = 0.205
  #expect(upper.audible(at: 6))
}

@Test func groupedPlacementsRespectOtherTracksAfterUndoAndRelocking() throws {
  let studio = Studio(motion: true, independent: true)
  try #require(studio.addTrack(.linked, name: "Third"))
  let clip = studio.clips[0]
  let partner = studio.clips[1].id
  let ids = Set([clip.id, partner])
  try #require(studio.scene(.group, ids: ids))
  let before = studio.clips
  #expect(studio.canPlace(id: clip.id, layer: 2, at: 0))
  #expect(!studio.canPlace(id: clip.id, layer: 2, at: 1))
  try #require(studio.place(id: clip.id, layer: 2, at: 0))
  #expect(studio.clips.first(where: { $0.id == partner })?.layer == 1)
  studio.undo()
  #expect(studio.clips == before)
  var track = studio.editing.tracks[0]
  track.locked = true
  try #require(studio.updateTrack(track))
  #expect(!studio.canPlace(id: clip.id, layer: 2, at: 0))
  studio.undo()
  #expect(studio.canPlace(id: clip.id, layer: 2, at: 0))
}

@Test func commandSearchCoversAllToolGroupsAndIgnoresExtraSpaces() {
  let tools = StudioTool.basic + StudioTool.creator + StudioTool.specialist
  #expect(tools == Array(StudioTool.allCases.dropFirst()))
  for (query, tool) in [
    (" Detach  SOUND ", StudioTool.tracks), ("frame freeze", .color),
    ("markers chapter", .markers), ("voiceover", .audio), ("ProRes alpha", .masters),
    ("Blur faces", .privacy), ("green screen", .imaging), ("camera waveform", .angles),
    ("keyboard shortcuts", .layout), ("sync offline", .syncFolder),
  ] {
    #expect(tool.matchesTask(query))
  }
  #expect(!StudioTool.media.matchesTask("camera waveform"))
  #expect(!StudioTool.imaging.matchesTask("blur faces"))
}

@Test @MainActor func movingAcrossManyTracksRespectsTypesLocksAndUndo() throws {
  let studio = Studio(motion: true, independent: true)
  try #require(studio.addTrack(.sound, name: "Narration"))
  try #require(studio.addTrack(.linked, name: "Cutaways"))
  try #require(studio.addTrack(.linked, name: "Spare"))
  studio.select(0)
  let before = studio.clips
  let clip = studio.clip
  var first = studio.editing.tracks[0]
  first.locked = true
  try #require(studio.updateTrack(first))
  studio.select(0)
  let move = studio.plan(.move)
  #expect(move.layer == 3)
  #expect(move.valid(for: studio))
  move.apply(to: studio)
  #expect(studio.clip.id == clip.id)
  #expect(studio.clip.layer == 3)
  #expect(studio.clip.position == clip.position)
  #expect(studio.plan(.move).layer == 4)
  #expect(!move.valid(for: studio))
  studio.undo()
  #expect(studio.clips == before)
  studio.redo()
  #expect(studio.clips.first(where: { $0.id == clip.id })?.layer == 3)
}

@Test func indexedTrackTargetsAndPlacementAgreeWithExhaustiveChecks() {
  var clips = [Clip]()
  for lane in 0..<5 {
    for i in 0..<7 {
      var c = Clip(
        id: clips.count + 1, art: 0, title: "Shot", duration: 0.5, gain: 1,
        position: i * 22 + lane * 3, layer: lane)
      c.content = [.picture, .linked, .sound][i % 3]
      c.trackMuted = lane == 4 || i == 3
      c.trackHidden = lane == 3
      clips.append(c)
    }
  }
  clips.reverse()
  let lookup = TimelineIndex(clips)
  for frame in 0..<165 {
    for layer in [nil, 0, 1, 2, 3, 4, 5] as [Int?] {
      for kind in [TrackKind.audio, .video] {
        var expected = clips.shot(at: frame, layer: layer, kind: kind)
        if kind == .audio, layer == nil {
          expected =
            clips.indices.filter { clips[$0].contains(frame) && clips[$0].mixGain > 0 }
            .max { clips[$0].layer < clips[$1].layer } ?? expected
        }
        let row = TrackRow(kind: kind, layer: layer)
        #expect(lookup.target(row, at: frame, in: clips) == expected)
      }
      if let layer {
        let clip = clips[frame % clips.count]
        let free = !clips.contains {
          $0.id != clip.id && $0.layer == layer
            && $0.interval.overlaps(frame..<(frame + clip.frames))
        }
        #expect(lookup.canMove(clip, to: layer, at: frame, in: clips) == free)
      }
    }
  }
}

@Test func largeTimelineCullsOffscreenClipsWithoutDroppingVisibleEdges() {
  var clips = [Clip]()
  for i in 0..<4096 {
    clips.append(
      Clip(
        id: i + 1, art: i % 6, title: "Shot", duration: 1, gain: 1,
        position: (i / 32) * 40 + (i % 7), layer: i % 32))
  }
  let lookup = TimelineIndex(clips)
  let layers = Set([0, 1, 30, 31])
  let program = clips.programSpans
  for (zoom, offset) in [(1.0, 0.0), (2, 0.5), (48, 0.0), (48, 0.3333), (48, 1 - 1.0 / 48)] {
    let map = TimelineMap(
      viewport: TimeViewport(zoom: zoom, offset: offset),
      lens: TimeLens(width: 350, focus: 170, strength: 1.5, profile: 0), frames: lookup.end)
    let candidates = lookup.visibleIndices(in: clips, layers: layers, frames: map.visibleFrames)
    let projected = map.spans(clips, indices: candidates)
    let exhaustive = map.spans(clips).filter { layers.contains($0.clip.layer) }
    #expect(projected.sorted { $0.index < $1.index } == exhaustive)
    let visible = program.filter {
      $0.index != nil && map.x(Double($0.end)) > 0 && map.x(Double($0.start)) < map.width
    }
    #expect(map.spans(clips, program: program).map(\.start) == visible.map(\.start))
    if zoom == 48 { #expect(candidates.count <= 20) }
  }
}
