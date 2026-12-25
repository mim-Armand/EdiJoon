import Testing

@testable import StudioApp

@Test func everyTandemPaneCanExpandAndRestore() {
  for pane in MonitorPane.allCases {
    var focus = MonitorFocus()
    focus.toggle(pane)
    #expect(focus.pane == pane)
    #expect(!focus.fullWindow)
    focus.toggleWindow()
    #expect(focus.pane == pane)
    #expect(focus.fullWindow)
    focus.escape()
    #expect(!focus.fullWindow)
    #expect(focus.pane == pane)
    focus.escape()
    #expect(focus == MonitorFocus())
  }
}

@Test func switchingPanesKeepsTheWindowAndRestoringClearsIt() {
  var focus = MonitorFocus()
  focus.toggleWindow()
  #expect(focus.pane == .program)
  focus.toggle(.incoming)
  #expect(focus.pane == .incoming)
  #expect(focus.fullWindow)
  focus.toggle(.reference)
  #expect(focus.pane == .reference)
  #expect(focus.fullWindow)
  focus.toggle(.reference)
  #expect(focus == MonitorFocus())
}

@Test @MainActor func enlargedViewsStayLiveAndRespectMissingEdges() {
  let studio = Studio(motion: true)
  let clips = studio.clips
  let edge = clips[0].frames
  let first = ShotComparison(clips: clips, playhead: 0, preview: nil, pin: edge)
  #expect(MonitorPane.outgoing.image(in: first) == nil)
  #expect(MonitorPane.incoming.image(in: first)?.time == edge)
  #expect(MonitorPane.reference.image(in: first)?.time == edge)

  let skim = ReelFrame(edge + 18, in: clips)
  let during = ShotComparison(clips: clips, playhead: edge + 1, preview: skim, pin: edge)
  #expect(MonitorPane.program.image(in: during)?.time == edge + 1)
  #expect(MonitorPane.outgoing.image(in: during)?.time == edge - 1)
  #expect(MonitorPane.incoming.image(in: during)?.time == edge + clips[1].frames)
  #expect(MonitorPane.reference.image(in: during) == skim)
  #expect(during.reference.time == edge)
}

@Test @MainActor func maximizingAndVisitingTheLowerLayerPreservesTheProgram() throws {
  let studio = Studio(motion: true, independent: true)
  try #require(studio.place(id: studio.clips[1].id, layer: 0, at: 0))
  studio.seek(0.5)
  let shots = ShotComparison(
    clips: studio.clips, playhead: studio.playheadFrame, preview: nil, pin: nil)
  let below = try #require(MonitorPane.reference.image(in: shots))
  #expect(below.index == 1)
  #expect(below.time == shots.picture.time)
  studio.seek(Double(below.time) / Studio.fps, preferring: below.index)
  #expect(studio.selected == 1)
  #expect(ReelFrame(studio.playheadFrame, in: studio.clips) == shots.picture)
}
