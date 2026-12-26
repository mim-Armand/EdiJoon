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
