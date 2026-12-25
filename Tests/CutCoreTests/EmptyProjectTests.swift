import CoreGraphics
import Testing

@testable import StudioApp

@Test func aNewStudioHasNoSampleOrImplicitEditingTarget() throws {
  let studio = Studio(motion: true, independent: true, empty: true)
  #expect(studio.time == 0 && studio.selected == -1)
  #expect(studio.clips.isEmpty && studio.program.isEmpty && studio.lookup.end == 0)
  #expect(studio.lookup.shot(0, in: studio.clips) == nil)
  #expect(studio.duration == 0 && studio.playheadFrame == 0)
  #expect(!studio.imported && studio.retainedMediaURLs.isEmpty)
  for action in Proposal.Action.allCases {
    #expect(!studio.plan(action).valid(for: studio))
  }
  try studio.importMedia([])
  studio.seek(12)
  studio.stepFrame(1)
  studio.split()
  studio.agent()
  studio.undo()
  studio.redo()
  #expect(!studio.hasSelection && !studio.sheet && studio.time == 0)
  #expect(studio.revision == 0 && !studio.canUndo && !studio.canRedo)
}

@Test func theFirstBatchIsTheUndoBaselineForANewProject() async throws {
  let studio = Studio(motion: true, independent: true, empty: true)
  let movie = try await MediaFixtures.movie()
  let audio = try await MediaFixtures.audio()
  try studio.importMedia([movie, audio])
  let original = studio.clips
  #expect(original.compactMap(\.media) == [movie, audio])
  #expect(studio.format == movie.format && studio.selected == 0 && studio.time == 0)
  #expect(studio.revision == 1 && !studio.canUndo && !studio.canRedo)
  studio.undo()
  #expect(studio.clips == original && studio.revision == 1)

  studio.seek(0.5)
  studio.split()
  let split = studio.clips
  #expect(split.count == 3 && studio.canUndo)
  studio.undo()
  #expect(studio.clips == original && !studio.canUndo && studio.canRedo)
  studio.redo()
  #expect(studio.clips == split)
  try studio.importMedia([movie])
  #expect(studio.clips.count == 4)
  studio.undo()
  #expect(studio.clips == split)
  studio.undo()
  #expect(studio.clips == original && !studio.canUndo)
}

@Test @MainActor func startingOverDropsThePreviousProjectAndItsHistory() async throws {
  let studio = Studio(motion: true, independent: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  studio.volume(0.5)
  studio.undo()
  try #require(studio.canRedo && studio.canUndo)
  studio.seek(0.5)
  let layout = RailLayout(design: .tandem, width: 600, height: 220, independent: true)
  let map = Skimmer().map(studio, .tandem, width: layout.width)
  let point = CGPoint(x: map.x(1.5), y: layout.rect(.video, 0).midY)
  let range = try #require(ClipRange(point: point, layout: layout, map: map, studio: studio))
  try #require(studio.editRange(.copy, range))
  let proposal = studio.plan(.split)
  let id = studio.projectID
  let revision = studio.revision
  studio.agent()
  studio.announce("Previous project")
  studio.playing = true

  studio.startEmptyProject()
  #expect(studio.projectID != id && studio.revision == revision + 1)
  #expect(studio.clips.isEmpty && studio.program.isEmpty && studio.lookup.end == 0)
  #expect(studio.format == nil && studio.retainedMediaURLs.isEmpty)
  #expect(studio.clipboard == nil && !studio.canUndo && !studio.canRedo)
  #expect(!studio.playing && !studio.sheet && studio.notice == nil)
  #expect(studio.time == 0 && studio.playheadFrame == 0 && studio.selected == -1)

  let audio = try await MediaFixtures.audio()
  try studio.importMedia([audio])
  studio.undo()
  #expect(studio.clips.count == 1 && studio.clip.media == audio && !studio.canUndo)
  #expect(!range.valid(in: studio) && !proposal.valid(for: studio))
}
