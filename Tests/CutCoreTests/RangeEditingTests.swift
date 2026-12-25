import CoreGraphics
import Testing

@testable import StudioApp

@MainActor private struct SelectionFixture {
  let studio = Studio(motion: true, independent: true)
  let layout = RailLayout(design: .tandem, width: 1380, height: 220, independent: true)
  var map: TimelineMap { Skimmer().map(studio, .tandem, width: layout.width) }

  func select(_ bounds: Range<Int>, kind: TrackKind = .video, layer: Int = 0) throws -> ClipRange {
    let pt = CGPoint(x: map.x(Double(bounds.lowerBound) + 0.5), y: layout.rect(kind, layer).midY)
    var r = try #require(ClipRange(point: pt, layout: layout, map: map, studio: studio))
    r.adjust(.end, to: bounds.upperBound - 1)
    #expect(r.frames == bounds)
    return r
  }
}

@Test @MainActor func cutAndPasteRetainTimingLookGainAndClipboardAcrossUndo() throws {
  let f = SelectionFixture()
  let s = f.studio
  let a = try f.select(115..<200)
  try #require(s.editRange(.look(.warm), a))
  let volume = try f.select(129..<190, kind: .audio)
  try #require(s.editRange(.gain(0.5), volume))
  let before = s.clips
  let r = try f.select(142..<183)
  try #require(s.editRange(.cut, r))
  #expect(s.clips.shot(at: 152, layer: 0) == nil)
  #expect(s.clipboard?.frames == 41 && s.clipboard?.source == 37)
  #expect(!s.editRange(.cut, r))
  let cut = s.clips
  try #require(s.paste(layer: 0, at: 142))
  #expect(s.clip.look == .warm && s.clip.gain == 0.5)
  #expect(s.clip.frames == 41 && s.clip.position == 142)
  #expect(ReelFrame(142, in: s.clips).frame == 37)
  s.undo()
  #expect(s.clips == cut)
  s.undo()
  #expect(s.clips == before)
  #expect(s.clipboard?.frames == 41)
  s.redo()
  s.redo()
  #expect(s.clip.look == .warm && s.clip.gain == 0.5)
}

@Test @MainActor func copyingAndDeletingAreDistinctAndFailedPastePreservesRedo() throws {
  let f = SelectionFixture()
  let s = f.studio
  let copied = try f.select(130..<154, kind: .audio)
  let removed = try f.select(175..<188, kind: .audio)
  try #require(s.editRange(.copy, copied))
  let clipboard = try #require(s.clipboard)
  #expect(s.revision == 0 && !s.canUndo)
  try #require(s.editRange(.delete, removed))
  #expect(s.clipboard == clipboard)
  #expect(s.clips.shot(at: 175) == nil)
  #expect(ReelFrame(188, in: s.clips).frame == 83)
  s.undo()
  #expect(!s.paste(layer: 0, at: 130))
  #expect(s.canRedo && s.revision == 2)
  try #require(s.paste(layer: 1, at: 130))
  #expect(!s.canRedo && s.clip.layer == 1 && s.clip.frames == 24)
}

@Test @MainActor func effectsOnlyChangeTheSelectedFramesAndMedia() throws {
  let f = SelectionFixture()
  let s = f.studio
  let range = try f.select(163..<164)
  #expect(!s.editRange(.gain(0), range))
  try #require(s.editRange(.look(.mono), range))
  for frame in 162...164 {
    #expect(ReelFrame(frame, in: s.clips).look == (frame == 163 ? .mono : .original))
  }
  #expect(s.clip.gain == 1)
  let audio = try f.select(163..<164, kind: .audio)
  #expect(!s.editRange(.look(.cool), audio))
  try #require(s.editRange(.gain(0), audio))
  #expect(s.clip.gain == 0 && s.clip.look == .mono)
  #expect(s.revision == 2)
  s.undo()
  #expect(s.clip.gain == 1 && s.clip.look == .mono)
  s.undo()
  #expect(s.clips.count == 6 && s.clip.look == .original)
}

@Test @MainActor func movePreviewPreservesGrabOffsetAndRejectsCoveredDestinations() throws {
  let f = SelectionFixture()
  let s = f.studio
  let initial = s.clips
  let r = try f.select(150..<185)
  let p = RangePlacement(
    fragment: try #require(RangeFragment(r, in: s)), origin: r, revision: s.revision)
  func point(_ frame: Int, _ layer: Int) -> CGPoint {
    CGPoint(x: f.map.x(Double(frame) + 0.5), y: f.layout.rect(.video, layer).midY)
  }
  let press = point(162, 0)
  func target(_ frame: Int, _ layer: Int) -> RangePlacement.Target? {
    p.target(point(frame, layer), from: press, map: f.map, layout: f.layout, in: s)
  }
  #expect(target(180, 0)?.valid == false)
  #expect(target(260, 1)?.valid == false)
  #expect(target(180, 1) == .init(layer: 1, position: 168, valid: true))
  #expect(!s.editRange(.move(layer: 0, position: 168), r))
  try #require(s.editRange(.move(layer: 1, position: 168), r))
  #expect(s.clip.id == 2 && s.clip.frames == 35 && s.clip.layer == 1)
  #expect(s.clips.shot(at: 156, layer: 0) == nil)
  #expect(s.clips.shot(at: 197, layer: 0) != nil)
  #expect(target(190, 1) == nil)
  s.undo()
  #expect(s.clips == initial)
}

@Test func paletteTracksVisibleSelectionAndStaysInsideTheHorizontalSafeArea() throws {
  for width: CGFloat in [260, 342, 702, 1260] {
    for x: CGFloat in [-6, 10, width / 2, width - 1] {
      let box = CGRect(x: x, y: 80, width: 23, height: 50)
      let frame = try #require(PaletteFrame(box: box, railWidth: width))
      #expect(frame.center.x - frame.width / 2 >= 0)
      #expect(frame.center.x + frame.width / 2 <= width)
      #expect(frame.center.y + frame.height / 2 < box.minY)
    }
    #expect(
      PaletteFrame(box: CGRect(x: -50, y: 80, width: 12, height: 52), railWidth: width) == nil)
  }
}

@Test @MainActor func unmutePreservesThePreviousGainAfterRangeEditsPasteAndHistory() throws {
  let f = SelectionFixture()
  let s = f.studio
  s.volume(0.5)
  try #require(s.editRange(.gain(0), f.select(140..<200, kind: .audio)))
  try #require(s.editRange(.copy, f.select(160..<170, kind: .audio)))
  try #require(s.paste(layer: 1, at: 400))
  #expect(s.clip.gain == 0)
  s.toggleMute()
  #expect(s.clip.gain == 0.5)
  s.undo()
  s.undo()
  try #require(s.editRange(.look(.cool), f.select(150..<170)))
  for frame in [140, 155, 170] {
    s.seek(Double(frame) / Studio.fps)
    #expect(s.clip.gain == 0)
    s.toggleMute()
    #expect(s.clip.gain == 0.5)
  }
}

@Test @MainActor func offCenterGripCanReachBothViewportEdges() throws {
  let f = SelectionFixture()
  let s = f.studio
  let selection = RangeSelection()
  for edge in [RangeEdge.start, .end] {
    let atStart = edge == .start
    let range = try f.select(atStart ? 15..<45 : 640..<675, layer: atStart ? 1 : 0)
    let x = f.map.x(Double(range.frame(edge)) + 0.5) + (atStart ? -8 : 8)
    selection.begin(range, map: f.map)
    selection.finish(CGPoint(x: f.map.x(Double(range.frames.upperBound) - 0.5), y: 0), studio: s)
    selection.beginResize(edge, at: x, map: f.map, studio: s)
    selection.finish(CGPoint(x: atStart ? 0 : f.map.width.nextDown, y: 0), studio: s)
    #expect(selection.value?.frames == (atStart ? 0..<45 : 640..<690))
  }
}
