import CoreGraphics
import Testing

@testable import StudioApp

@MainActor private final class LayerWorkspace {
  let studio = Studio(motion: true, independent: true)
  let skim = Skimmer()
  let input = TimelineGestureDriver()
  let size: CGSize
  let layout: RailLayout
  var map: TimelineMap { skim.map(studio, .tandem, width: size.width) }

  init(width: CGFloat = 1380, compact: Bool = false) {
    size = CGSize(width: width, height: compact ? 130 : 201)
    layout = RailLayout(
      design: .tandem, width: width, height: size.height,
      soundOverride: !compact, independent: true)
    skim.reduced = true
    input.size = size
    input.input = TimelineInput(
      moveTool: false,
      isHandle: { [weak self] point in
        guard let self else { return false }
        return layout.isHandle(point, spans: map.spans(studio.clips))
      },
      event: { [weak self] event in self?.send(event) })
  }

  func send(_ e: TimelineEvent) {
    skim.handle(e, studio: studio, design: .tandem, size: size, layout: layout)
  }

  func point(_ frame: Int, layer: Int) -> CGPoint {
    CGPoint(x: map.x(Double(frame) + 0.5), y: layout.top(1 - layer) + 12)
  }
}

@Test @MainActor func realHandleMovesBetweenRowsThenOverlapsInOneUndoEach() throws {
  for width: CGFloat in [360, 1030, 1380] {
    let s = LayerWorkspace(width: width, compact: width < 400)
    let original = s.studio.clips
    s.studio.seek(6)
    let start = s.point(52, layer: 1)
    let end = s.point(52, layer: 0)
    s.input.down(start, time: 0, mouse: true, double: false)
    s.input.drag(end, time: 0.1)
    #expect(s.skim.drag?.drop?.layer == 0)
    #expect(s.studio.clips == original)
    s.input.up(end, time: 0.2)
    #expect(s.studio.clips[0].layer == 0)
    #expect(s.studio.clips[0].position == 0)
    let moved = s.studio.clips
    let blue = s.point(300, layer: 1)
    let overFirstLight = s.point(180, layer: 1)
    s.input.down(blue, time: 1, mouse: true, double: false)
    s.input.drag(overFirstLight, time: 1.1)
    let drop = try #require(s.skim.drag?.drop)
    #expect(drop.position == 135)
    s.input.up(overFirstLight, time: 1.2)
    #expect(s.studio.clips[2].position == drop.position)
    #expect(s.studio.clips[1] == original[1])
    #expect(s.studio.time == 6)
    #expect(s.studio.revision == 2)
    let overlap = s.studio.clips
    s.studio.undo()
    #expect(s.studio.clips == moved)
    s.studio.undo()
    #expect(s.studio.clips == original)
    s.studio.redo()
    s.studio.redo()
    #expect(s.studio.clips == overlap)
  }
}

@Test @MainActor func overlapResumesLowerSourceAndLeavesAGapInTheProgram() throws {
  let s = LayerWorkspace()
  try #require(s.studio.place(id: 3, layer: 1, at: 135))
  let clips = s.studio.clips
  let program = s.studio.program
  #expect(program.prefix(5).map(\.index) == [0, 1, 2, 1, nil])
  let shots = ShotComparison(clips: clips, playhead: 180, preview: nil, pin: nil, program: program)
  #expect(shots.picture.art == 2 && shots.picture.frame == 45)
  #expect(shots.label == "V1 BELOW")
  #expect(shots.candidate.frame == 75 && shots.candidate.index == 1)
  #expect(shots.outgoing?.frame == 29 && shots.outgoing?.time == 134)
  #expect(shots.incoming?.frame == 120 && shots.incoming?.time == 225)
  let fragments = s.map.spans(clips, program: program).filter { $0.id == 2 }
  #expect(fragments.map(\.start) == [105, 225])
  #expect(fragments.map(\.source) == [0, 120])
  #expect(fragments.map { $0.clip.frames } == [30, 30])
  #expect(Set(fragments.map(\.renderID)).count == 2)
  for frame in [134, 135, 224, 225, 254, 255, 344, 345] {
    s.studio.seek(Double(frame) / Studio.fps)
    let output = ReelFrame(frame, in: clips)
    #expect(output.index == s.studio.selected)
    #expect(output.time == frame)
  }
  s.studio.seek(10)
  #expect(!s.studio.hasSelection)
  #expect(ReelFrame(300, in: clips).art == -1)
  s.studio.split()
  s.studio.remove()
  s.studio.trim(0.5)
  s.studio.toggleMute()
  #expect(s.studio.clips == clips)
}

@Test @MainActor func coveredShotCanBeSelectedTrimmedAndMovedIndependently() throws {
  let s = LayerWorkspace()
  try #require(s.studio.place(id: 3, layer: 1, at: 135))
  let lower = s.point(180, layer: 0)
  s.send(.hover(lower))
  #expect(s.skim.skimLayer == 0)
  s.send(.stage(lower))
  s.send(.leave)
  s.send(.commit(lower))
  #expect(s.studio.selected == 1)
  let top = s.studio.clips[2]
  s.studio.trim(0.5)
  #expect(s.studio.clips[1].frames == 135)
  s.send(.reorderStart(lower))
  #expect(s.skim.drag?.id == 2)
  s.send(.reorderEnd(s.point(200, layer: 0)))
  #expect(s.studio.clips[1].position == 125)
  #expect(s.studio.clips[2] == top)
}

@Test @MainActor func emptyLaneOccupiedRowAndCancelledDropsNeverMutate() {
  let s = LayerWorkspace()
  s.send(.reorderStart(s.point(180, layer: 1)))
  #expect(s.skim.drag == nil)
  let start = s.point(300, layer: 1)
  for end in [s.point(180, layer: 0), CGPoint(x: -2, y: 55), CGPoint(x: 180, y: 0), nil] {
    s.send(.reorderStart(start))
    if let end {
      s.send(.reorderDrag(end))
      #expect(s.skim.drag?.drop?.allowed != true)
    }
    s.send(.reorderEnd(end))
    #expect(s.skim.drag == nil)
    #expect(!s.studio.canUndo)
  }
  s.send(.reorderStart(start))
  s.studio.volume(0.6)
  s.send(.reorderEnd(s.point(165, layer: 1)))
  #expect(s.studio.revision == 1)
  #expect(s.studio.clips[2].position == 255)
}

@Test @MainActor func magnifiedTouchDragKeepsTheGrabbedFrameAndSnapsToAFreeEdge() throws {
  let s = LayerWorkspace()
  s.send(.hover(s.point(300, layer: 1)))
  let start = s.point(300, layer: 1)
  let to = s.point(175, layer: 1)
  s.input.down(start, time: 1, mouse: false, double: true)
  s.input.drag(to, time: 1.2)
  #expect(s.skim.drag?.drop?.position == 130)
  s.input.up(to, time: 1.3)
  #expect(s.studio.clips[2].position == 130)
  let down = s.point(175, layer: 1)
  s.send(.reorderStart(down))
  let near = s.point(298, layer: 0)
  s.send(.reorderDrag(near))
  let proposal = try #require(s.skim.drag?.drop)
  #expect(proposal.position == 255 && proposal.allowed)
  s.send(.reorderEnd(near))
  #expect(s.studio.clips[2].position == 255 && s.studio.clips[2].layer == 0)
}

@Test @MainActor func aGapSurvivesSwitchingToADesignWhoseSampleWasDeleted() {
  let s = LayerWorkspace()
  s.studio.select(2)
  s.studio.remove()
  #expect(!s.studio.hasSelection)
  s.skim.setUp(s.studio, design: .tandem, width: 360, reviewing: false, selectSample: false)
  #expect(s.studio.playheadFrame == 300)
  #expect(!s.studio.hasSelection)
}

@Test @MainActor func pinRetainsLowerLayerIdentityAtACoveredFrame() throws {
  let s = LayerWorkspace()
  try #require(s.studio.place(id: 3, layer: 1, at: 135))
  let shots = ShotComparison(
    clips: s.studio.clips, playhead: 175, preview: nil, pin: 180, pinIndex: 1)
  #expect(shots.reference.index == 1)
  #expect(shots.reference.frame == 75)
  #expect(shots.picture.index == 2)
}

@Test @MainActor func rulerPreviewsCrossAnOverlayButRowPreviewsFollowTheirSource() throws {
  let s = LayerWorkspace()
  try #require(s.studio.place(id: 3, layer: 1, at: 135))
  let clips = s.studio.clips
  for frame in [134 + 1, 225 - 1] {
    #expect(ReelFrame(frame, in: clips, skimLayer: nil).index == 2)
    #expect(ReelFrame(frame, in: clips, skimLayer: 0).index == 1)
  }
  s.studio.seek(6, preferring: 1)
  s.studio.split()
  let underneath = ReelFrame(180, in: s.studio.clips, skimLayer: 0)
  #expect(underneath.art == 1 && underneath.frame == 75)
  #expect(ReelFrame(180, in: s.studio.clips, skimLayer: nil).art == 2)
}

@Test @MainActor func frameSteppingPreservesAnExplicitLowerEditButFollowsTheRuler() throws {
  let s = LayerWorkspace()
  try #require(s.studio.place(id: 3, layer: 1, at: 135))
  let ruler = CGPoint(x: s.map.x(134.5), y: 6)
  s.send(.stage(ruler))
  s.send(.commit(ruler))
  s.studio.stepFrame(1)
  #expect(s.studio.selected == 2)
  s.studio.seek(6, preferring: 1)
  s.studio.stepFrame(1)
  #expect(s.studio.selected == 1)
  s.studio.split()
  #expect(s.studio.clips[1].frames == 76)
  #expect(s.studio.clips[3].frames == 90)
  s.studio.stepFrame(-1)
  #expect(s.studio.clip.art == 2)
}

@Test @MainActor func finalFrameAndEmptySpaceHaveDifferentSelectionStates() throws {
  for layered in [false, true] {
    let studio = Studio(motion: true, independent: layered)
    studio.seek(studio.duration)
    #expect(studio.selectedClip == studio.clips.last)
    #expect(studio.playheadFrame == 689)
    if layered {
      try #require(studio.place(id: 1, layer: 1, at: 10))
      studio.seek(0)
      #expect(studio.selectedClip == nil)
      #expect(studio.clip.title == "Gap")
    }
  }
}
