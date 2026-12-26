import Combine
import CoreGraphics
import Testing

@testable import StudioApp

@MainActor private struct SnapRoom {
  let studio = Studio(motion: true, independent: true)
  let skim = Skimmer()
  let width: CGFloat
  var layout: RailLayout {
    RailLayout(design: .tandem, width: width, height: 200, independent: true)
  }
  var map: TimelineMap { skim.map(studio, .tandem, width: width) }
  func point(_ frame: Int, _ layer: Int = 1) -> CGPoint {
    CGPoint(x: map.x(Double(frame) + 0.5), y: layout.rect(.video, layer).midY)
  }
  func send(_ event: TimelineEvent) {
    skim.handle(
      event, studio: studio, design: .tandem, size: CGSize(width: width, height: layout.height),
      layout: layout)
  }
}

@Test @MainActor func dragSnapsBothEndsAcrossLayersAndCommitsThePreview() throws {
  for width: CGFloat in [342, 980, 1380] {
    let room = SnapRoom(width: width)
    let skim = room.skim
    let studio = room.studio
    let original = studio.clips
    room.send(.reorderStart(room.point(300)))
    // Frame 300 is 45 frames into the 90-frame shot. Its right edge
    // aligns with the end of the clip on the other lane at frame 255.
    room.send(.reorderDrag(room.point(212)))
    #expect(skim.drag?.drop?.guide == 255)
    #expect(skim.drag?.drop?.position == 165)
    room.send(.reorderDrag(room.point(268)))
    #expect(skim.drag?.drop?.guide == studio.playheadFrame)
    #expect(skim.drag?.drop?.position == 225)
    skim.mark(studio.clips[1], at: 54)
    let end = room.point(206)
    room.send(.reorderDrag(end))
    #expect(skim.drag?.drop?.guide == 159)
    #expect(skim.drag?.drop?.position == 159)
    #expect(studio.clips == original)
    skim.snapping = false
    room.send(.reorderDrag(end))
    #expect(skim.drag?.drop?.guide == nil)
    #expect(skim.drag?.drop?.position == 161)
    skim.snapping = true
    room.send(.reorderDrag(end))
    let preview = try #require(skim.drag?.drop)
    room.send(.reorderEnd(end))
    #expect(studio.clips[2].position == preview.position)
    #expect(studio.revision == 1)
    studio.undo()
    #expect(studio.clips == original)
  }
}

@Test @MainActor func rangeAndPasteShareSnappingAndNeverOverwriteNeighbors() throws {
  let r = SnapRoom(width: 1380)
  var range = try #require(
    ClipRange(point: r.point(150, 0), layout: r.layout, map: r.map, studio: r.studio))
  range.adjust(.end, to: 184)
  let fragment = try #require(RangeFragment(range, in: r.studio))
  for moving in [true, false] {
    let placement = RangePlacement(
      fragment: fragment, origin: moving ? range : nil, revision: r.studio.revision)
    func target(_ desired: Int, _ layer: Int = 1) -> RangePlacement.Target? {
      placement.target(
        r.point(desired + (moving ? 12 : 0), layer), from: moving ? r.point(162, 0) : nil,
        map: r.map, layout: r.layout, in: r.studio, skim: r.skim)
    }
    r.skim.snapping = true
    // Lifting the interval creates an additional edge at 185, closer than
    // the playhead until the trailing edge reaches 223.
    if moving { #expect(target(187) == .init(layer: 1, position: 185, valid: true, guide: 185)) }
    #expect(target(188) == .init(layer: 1, position: 190, valid: true, guide: 225))
    #expect(target(223) == .init(layer: 1, position: 220, valid: true, guide: 255))
    #expect(target(300)?.valid == false)
    #expect(target(150, 0)?.valid == false)
    r.skim.snapping = false
    #expect(target(187) == .init(layer: 1, position: 187, valid: true))
    #expect(target(223)?.valid == false)
  }
}

@Test @MainActor func trimSnapUsesVisiblePointsLiveMarksAndLegalLimits() throws {
  let r = SnapRoom(width: 1380)
  let s = r.studio
  func snap(_ at: Int, _ limits: ClosedRange<Int> = 0...690) -> Int? {
    r.skim.snappedBoundary(at, within: limits, excluding: [2], map: r.map, studio: s)
  }
  #expect(snap(222) == 225)
  #expect(snap(222, 100...224) == nil)
  s.seek(3)
  #expect(snap(222) == nil)
  r.skim.mark(s.clips[1], at: 54)
  #expect(snap(157) == 159)
  r.skim.viewport = TimeViewport(zoom: 6, offset: 100.0 / 690)
  #expect(snap(157) == nil)
  r.skim.viewport = TimeViewport()
  try #require(s.place(id: 2, layer: 0, at: 120))
  #expect(snap(157) == nil)
  #expect(snap(176) == 174)
  r.skim.mark(s.clips[1], at: 54)
  #expect(snap(176) == nil)
  s.undo()
  #expect(snap(257) == 255)
  r.skim.snapping = false
  #expect(snap(257) == nil)
}

@Test @MainActor func snapIndexHandlesThousandsOfClipsSharingOneMarkedSource() throws {
  let r = SnapRoom(width: 1320)
  let clips = (0..<4096).map {
    Clip(id: $0 + 1, art: 0, title: "A", duration: 4, gain: 1, sourceStart: 0.5, position: 150 * $0)
  }
  try r.studio.restore(
    ProjectSnapshot(
      clips: clips, format: nil, playhead: 0, selected: 0,
      unmuteGains: Array(repeating: 1, count: clips.count)))
  r.skim.keys = [0: [6, 75, 149]]
  let map = r.map
  for i in stride(from: 0, to: clips.count, by: 7) {
    let result = r.skim.snappedPlacement(
      at: clips[i].position + 61, length: 20, layer: 1, map: map, studio: r.studio)
    #expect(result.guide == clips[i].position + 60)
    #expect(result.allowed)
  }
}

@Test @MainActor func movingWithinALaneOnlyRedrawsThePlacementPreview() {
  let r = SnapRoom(width: 1380)
  r.send(.reorderStart(r.point(300)))
  var editorUpdates = 0
  var previewUpdates = 0
  let editor = r.skim.objectWillChange.sink { editorUpdates += 1 }
  let preview = r.skim.motion.objectWillChange.sink { previewUpdates += 1 }
  for frame in 170..<220 { r.send(.reorderDrag(r.point(frame))) }
  #expect(editorUpdates == 0)
  #expect(previewUpdates == 50)
  r.send(.reorderDrag(r.point(310, 0)))
  #expect(editorUpdates == 1)
  r.send(.reorderEnd(nil))
  #expect(r.skim.drag == nil && r.studio.revision == 0)
  editor.cancel()
  preview.cancel()
}

@Test @MainActor func trimSnappingCannotReverseAnEditOrPullItOffTheLimit() {
  let r = SnapRoom(width: 690)
  let s = r.studio
  s.seek(299 / Studio.fps)
  func result(_ frame: Int, from start: Int, within bounds: ClosedRange<Int>) -> Int {
    r.skim.snappedBoundary(
      frame, within: bounds, excluding: [3], map: r.map, studio: s, from: start) ?? frame
  }
  #expect(result(300, from: 300, within: 256...300) == 300)
  #expect(result(300, from: 298, within: 256...300) == 300)
  #expect(result(301, from: 300, within: 256...345) == 301)
  #expect(result(297, from: 300, within: 256...345) == 297)
  r.skim.mark(s.clips[2], at: 43)  // The mark at 298 lies behind an extension.
  #expect(result(301, from: 300, within: 256...345) == 301)
  #expect(result(297, from: 300, within: 256...345) == 298)
  #expect(result(296, from: 300, within: 296...345) == 296)
}

@Test @MainActor func onlyVisibleAlternateGripsCanTakeTheDrag() {
  let r = SnapRoom(width: 690)
  let row = r.layout.rect(.video, 0)
  func grip(_ frame: Int) -> PrecisionGrip {
    PrecisionGrip(frame: frame, map: r.map, row: row)
  }
  let active = grip(0)
  #expect(active.guide == 0 && active.center == 10)
  #expect(grip(690).guide == 690 && grip(690).center == 680)
  let hidden = grip(37)
  #expect(!hidden.hit(CGPoint(x: hidden.center, y: row.midY), beside: active))
  let other = grip(42)
  #expect(!other.hit(CGPoint(x: 29, y: row.midY), beside: active))
  #expect(!other.hit(CGPoint(x: 42, y: r.layout.rect(.audio, 0).midY), beside: active))
  #expect(other.hit(CGPoint(x: 42, y: row.midY), beside: active))
}

@Test func crossfadeGripFollowsTheAudibleOverlapFromEitherSideOfTheCut() throws {
  let studio = Studio(motion: true, independent: true)
  for (before, after) in [(0, 10), (10, 0), (10, 10), (5, 17), (17, 5)] {
    let clips = [
      Clip(
        id: 1, art: 0, title: "A", duration: 3, gain: 1,
        sourceStart: Double(60 - after) / Studio.fps),
      Clip(
        id: 2, art: 1, title: "B", duration: 3, gain: 1,
        sourceStart: Double(before) / Studio.fps, position: 90),
    ]
    try studio.restore(
      ProjectSnapshot(
        clips: clips, format: nil, playhead: 90, selected: 1, unmuteGains: [1, 1]))
    for tool in [PrecisionTool.crossIn, .crossOut] {
      let edit = try #require(PrecisionEdit(tool, index: tool.leading ? 1 : 0, in: studio))
      #expect(edit.limits.upperBound == before + after)
      let sign = before > after ? -1 : 1
      for duration in edit.limits {
        let fade = FadeGeometry(edit, duration: duration, studio: studio)
        let first = 90 - clips[0].crossfadeLead(into: clips[1], frames: duration)
        #expect(fade.frames == first..<(first + duration))
        #expect(fade.handle == (sign < 0 ? first : first + duration))
        #expect(fade.duration(movingBy: 0) == duration)
        for step in [-1, 1] {
          let length = fade.duration(movingBy: sign * step)
          let moved = FadeGeometry(edit, duration: length, studio: studio)
          let reach = min(max(before, after), max(0, abs(fade.handle - 90) + step))
          #expect(moved.handle == 90 + sign * reach)
        }
      }
    }
  }
}
