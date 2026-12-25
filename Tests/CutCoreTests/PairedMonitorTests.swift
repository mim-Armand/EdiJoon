import CoreGraphics
import Testing

@testable import StudioApp

@Test func tandemIsTheOnlyEditor() {
  #expect(TimelineDesign.allCases == [.tandem])
  #expect(Studio.reel.indices.contains(TimelineDesign.tandem.first))
  #expect(Studio.reel.indices.contains(TimelineDesign.tandem.review))
}

@Test func tandemStartsExpandedAndFoldsTracksIndependently() {
  for width: CGFloat in [375, 1216] {
    var rail = RailLayout(design: .tandem, width: width, height: 180, independent: true)
    #expect(rail.layered && rail.splitAudio)
    for layered in [false, true] {
      for audioExpanded in [false, true] {
        rail.layerOverride = layered
        rail.audioExpanded = audioExpanded
        #expect((rail.top(1) > rail.top(0)) == layered)
        #expect((rail.audioRect(0).minY > rail.audioRect(1).minY) == audioExpanded)
        #expect(rail.top(1) + rail.imageH <= rail.audioStart)
        #expect(rail.minimum > 0)
      }
    }
  }
}

@Test @MainActor func comparisonRespectsEditedBoundariesAndSourceFrames() {
  let studio = Studio(motion: true)
  // Isolate source frame 30, then trim six frames from its predecessor.
  studio.seek(30 / Studio.fps)
  studio.split()
  studio.seek(31 / Studio.fps)
  studio.split()
  studio.seek(0)
  studio.trim(6 / Studio.fps)
  studio.seek(24 / Studio.fps)
  let shots = ShotComparison(
    clips: studio.clips, playhead: studio.playheadFrame, preview: nil, pin: nil)
  #expect(shots.picture.index == 1)
  #expect(shots.picture.frame == 30)
  #expect(shots.outgoing?.time == 23)
  #expect(shots.outgoing?.frame == 23)
  #expect(shots.incoming?.time == 25)
  #expect(shots.incoming?.frame == 31)
  #expect(shots.reference.index == 2)
  #expect(shots.reference.frame == 31 + (105 - 31) / 2)
  #expect(studio.playheadFrame == 24)
}

@Test @MainActor func comparisonDoesNotWrapAtSequenceEnds() {
  let studio = Studio(motion: true)
  let clips = studio.clips
  let final = clips.reduce(0) { $0 + $1.frames } - 1
  let first = ShotComparison(clips: clips, playhead: 0, preview: nil, pin: nil)
  let last = ShotComparison(clips: clips, playhead: final, preview: nil, pin: nil)
  #expect(first.outgoing == nil)
  #expect(first.incoming?.time == clips[0].frames)
  #expect(first.candidate.index == 1)
  #expect(last.incoming == nil)
  #expect(last.outgoing?.time == final - clips[clips.count - 1].frames)
  #expect(last.candidate.index == clips.count - 2)

  let only = ShotComparison(clips: [clips[0]], playhead: 12, preview: nil, pin: nil)
  #expect(only.incoming == nil)
  #expect(only.outgoing == nil)
  #expect(only.candidate.index == 0)
}

@Test @MainActor func skimmingTemporarilyOverridesThePinWithoutMovingThePlayhead() throws {
  let studio = Studio(motion: true)
  let skim = Skimmer()
  skim.reduced = true
  let size = CGSize(width: 390, height: 160)
  studio.seek(180 / Studio.fps)
  let savedTime = studio.time
  let savedRevision = studio.revision
  let design = TimelineDesign.tandem
  skim.setUp(studio, design: design, width: size.width, reviewing: false, selectSample: false)
  @MainActor func comparison() -> ShotComparison {
    let map = skim.map(studio, design, width: size.width)
    let preview = skim.pointer.map { ReelFrame(map.frame(at: $0), in: studio.clips) }
    return ShotComparison(
      clips: studio.clips, playhead: studio.playheadFrame, preview: preview, pin: 0)
  }
  let before = comparison()
  #expect(before.isPinned)
  #expect(before.candidate.time == 0)
  skim.handle(.hover(CGPoint(x: 340, y: 12)), studio: studio, design: design, size: size)
  let during = comparison()
  let preview = try #require(during.preview)
  #expect(during.candidate == preview)
  #expect(during.candidate != before.candidate)
  #expect(during.picture == before.picture)
  #expect(during.reference == before.reference)
  #expect(during.outgoing == before.outgoing)
  #expect(during.incoming == before.incoming)
  skim.handle(.leave, studio: studio, design: design, size: size)
  #expect(comparison().candidate == before.candidate)
  #expect(studio.time == savedTime)
  #expect(studio.revision == savedRevision)
}
