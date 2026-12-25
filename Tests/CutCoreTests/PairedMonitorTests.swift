import CoreGraphics
import Testing

@testable import StudioApp

@Test func pairedTimelineNavigationStaysInItsOwnCollection() {
  #expect(TimelineDesign.original.count == 9)
  #expect(TimelineDesign.paired.count == 12)
  #expect(TimelineDesign.tandem.number == "01")
  #expect(TimelineDesign.cinema.number == "12")
  #expect(TimelineDesign.tandem.adjacent(-1) == .cinema)
  #expect(TimelineDesign.cinema.adjacent(1) == .tandem)
  #expect(TimelineDesign.shuttle.adjacent(1) == .glide)
  for design in TimelineDesign.allCases {
    #expect(design.group[design.position] == design)
    #expect(design.adjacent(1).isPaired == design.isPaired)
    #expect(design.adjacent(-1).adjacent(1) == design)
    #expect(design.adjacent(-2 * design.group.count) == design)
    #expect((0..<9).contains(design.timeProfile))
    #expect(Studio.reel.indices.contains(design.first))
    #expect(Studio.reel.indices.contains(design.review))
    #expect(!design.hint.isEmpty)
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
  for design in TimelineDesign.paired {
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
}

@Test func pairedLanesAndSoundCanBeSelectedIndependently() {
  for design in TimelineDesign.paired {
    for width: CGFloat in [375, 1216] {
      var rail = RailLayout(design: design, width: width, height: 180)
      #expect(rail.layered == design.startsLayered)
      #expect(rail.sound == design.startsWithSound)
      for layered in [false, true] {
        for sound in [false, true] {
          rail.layerOverride = layered
          rail.soundOverride = sound
          #expect((rail.lane > 0) == sound)
          #expect(rail.top(0) == rail.top(2))
          #expect((rail.top(1) > rail.top(0)) == layered)
          #expect(rail.top(1) + rail.imageH <= rail.height - rail.lane + 0.001)
          #expect(rail.minimum > 0)
        }
      }
    }
  }
}

@Test func liveSkimsAndNewPinsTakePriorityOverAProgramCrop() {
  var settings = ComparisonSettings()
  settings.linked = true
  settings.divider = 0.21
  settings.corner = CGPoint(x: 0, y: 1)
  settings.aim = CGPoint(x: 0.7, y: 0.4)
  #expect(settings.showsProgramCrop(skimming: false))
  #expect(!settings.showsProgramCrop(skimming: true))
  #expect(settings.showsProgramCrop(skimming: false))
  settings.pinChanged()
  #expect(!settings.showsProgramCrop(skimming: false))
  #expect(settings.divider == 0.21)
  #expect(settings.aim == CGPoint(x: 0.7, y: 0.4))
  #expect(settings.corner == CGPoint(x: 0, y: 1))
}

@Test func shelfAndFloatingPreviewShareGeometry() {
  for size in [CGSize(width: 374, height: 440), CGSize(width: 1216, height: 436)] {
    let layout = ShelfLayout(width: size.width, height: size.height)
    let topMargin = (size.height - layout.top - layout.bottom - layout.gap) / 2
    #expect(layout.clearance >= layout.bottom)
    #expect(abs(size.height - layout.clearance - topMargin - layout.top - layout.gap) < 0.001)
  }
}
