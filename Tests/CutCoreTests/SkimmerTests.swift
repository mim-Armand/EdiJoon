import CoreGraphics
import Testing

@testable import StudioApp

/// Exercise the native input driver's events against the real mapping, clip
/// hit targets, project frame clock and C++ edit history.
@MainActor private final class SkimSession {
  let studio = Studio(motion: true)
  let skim = Skimmer()
  let driver = TimelineGestureDriver()
  let size: CGSize
  var design: TimelineDesign
  var map: TimelineMap { skim.map(studio, design, width: size.width) }
  var layout: RailLayout { RailLayout(design: design, width: size.width, height: size.height) }

  init(_ design: TimelineDesign = .glide, width: CGFloat = 1080) {
    self.design = design
    size = CGSize(width: width, height: 160)
    skim.reduced = true
    driver.size = size
    show(design)
  }

  func show(_ newDesign: TimelineDesign) {
    design = newDesign
    skim.setUp(studio, design: design, width: size.width, reviewing: false)
    driver.input = TimelineInput(
      moveTool: skim.moveTool,
      isHandle: { [weak self] point in
        guard let self else { return false }
        return self.layout.isHandle(point, spans: self.map.spans(self.studio.clips))
      },
      event: { [weak self] in self?.send($0) })
  }

  func send(_ event: TimelineEvent) {
    skim.handle(event, studio: studio, design: design, size: size)
  }

  func waitUntil(_ ready: () -> Bool) async throws {
    for _ in 0..<150 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("Timed out waiting for the timeline gesture to finish")
  }
}

@Test @MainActor func skimmingEveryDesignPreservesTheParkedFrame() {
  for width: CGFloat in [390, 1080] {
    for design in TimelineDesign.allCases {
      let s = SkimSession(design, width: width)
      let original = s.studio.time
      for x in [width * 0.5, width * 0.5 + 14, 0, width - 0.1] {
        s.driver.hover(CGPoint(x: x, y: 12))
        #expect(s.skim.pointer == x)
        let frame = s.map.frame(at: x)
        #expect(s.map.frame(at: s.map.x(Double(frame) + 0.5)) == frame)
        #expect(s.studio.time == original)
      }
      s.driver.hover(nil)
      #expect(s.skim.pointer == nil)
      #expect(s.studio.time == original)
      #expect(s.studio.revision == 0)
    }
  }
}

@Test @MainActor func stagedClickUsesTheMagnifiedFrameEvenAfterPointerExit() async throws {
  let s = SkimSession()
  let pointer = CGPoint(x: 536, y: 16)
  let parked = s.studio.playheadFrame
  s.driver.hover(CGPoint(x: 500, y: 16))
  s.driver.hover(pointer)
  let resolved = s.map.frame(at: pointer.x)
  #expect(parked != resolved)
  s.driver.down(pointer, time: 0, mouse: true, double: false)
  s.driver.up(pointer, time: 0.05)
  s.driver.hover(nil)
  #expect(s.map.frame(at: pointer.x) != resolved)
  #expect(s.studio.playheadFrame == parked)
  try await s.waitUntil { s.studio.playheadFrame == resolved }
  #expect(s.studio.playheadFrame == resolved)
  #expect(s.studio.revision == 0)
}

@Test @MainActor func revisionChangeInvalidatesBothPendingClickAndReorder() {
  let s = SkimSession(.slate)
  let first = CGPoint(x: 45, y: 50)
  let last = CGPoint(x: 1035, y: 50)
  let parked = s.studio.time
  s.send(.stage(first))
  s.studio.volume(0.6)
  s.skim.stop()
  s.send(.commit(first))
  #expect(s.studio.time == parked)
  s.send(.reorderStart(first))
  s.send(.reorderDrag(last))
  s.studio.volume(0.8)
  let beforeDrop = s.studio.clips
  s.send(.reorderEnd(last))
  #expect(s.skim.drag == nil)
  #expect(s.studio.clips == beforeDrop)
  #expect(s.studio.revision == 2)
}

@Test @MainActor func longPressCommitsOnlyTheFrameReleasedInside() async throws {
  for releaseInside in [true, false] {
    let s = SkimSession(.match, width: 390)
    let parked = s.studio.playheadFrame
    let start = CGPoint(x: 68, y: 12)
    let target = CGPoint(x: 87, y: 12)
    s.driver.down(start, time: 0, mouse: false, double: false)
    try await s.waitUntil { s.skim.pointer == start.x }
    s.driver.drag(target, time: 0.45)
    let shown = s.map.frame(at: target.x)
    #expect(parked != shown)
    #expect(s.studio.playheadFrame == parked)
    s.driver.up(releaseInside ? target : CGPoint(x: target.x, y: -1), time: 0.52)
    #expect(s.studio.playheadFrame == (releaseInside ? shown : parked))
    #expect(s.skim.pointer == nil)
    #expect(!s.studio.canUndo)
  }
}

@Test @MainActor func handleDropAcrossFourClipsIsOneUndoAcrossDesigns() throws {
  let s = SkimSession(.stagger)
  let original = s.studio.clips
  let parked = s.studio.time
  let spans = s.map.spans(original)
  let a = try #require(spans.first { $0.index == 0 })
  let b = try #require(spans.first { $0.index == 4 })
  let start = s.layout.handle(a)
  let end = s.layout.handle(b)
  s.driver.down(start, time: 0, mouse: true, double: false)
  s.driver.drag(end, time: 0.1)
  #expect(s.skim.drag?.target == b.index)
  #expect(s.studio.clips == original)
  s.driver.up(end, time: 0.15)
  #expect(s.studio.clips[b.index].id == a.id)
  #expect(s.studio.revision == 1)
  #expect(s.studio.time == parked)
  s.show(.navigator)
  #expect(s.studio.time == parked)
  s.studio.undo()
  #expect(s.studio.clips == original)
  #expect(!s.studio.canUndo)
  #expect(s.studio.canRedo)
}

@Test @MainActor func pinchingAndPanningRespectBothProjectEdges() {
  let s = SkimSession(.slate)
  let parked = s.studio.time
  let anchor: CGFloat = 416
  let anchoredFrame = s.map.frame(at: anchor)
  s.driver.zoom(4, anchor: anchor)
  #expect(s.map.frame(at: anchor) == anchoredFrame)
  s.driver.wheel(-700_000)
  #expect(s.map.frame(at: s.size.width) == s.map.frames - 1)
  #expect(s.skim.viewport.offset == 1 - 1 / s.skim.viewport.zoom)
  s.driver.wheel(700_000)
  #expect(s.map.frame(at: 0) == 0)
  #expect(s.skim.viewport.offset == 0)
  s.driver.zoom(0.01, anchor: anchor)
  #expect(s.skim.viewport == TimeViewport())
  #expect(s.studio.time == parked)
}

@Test @MainActor func zoomKeepsThePreviewedFrameUnderThePointer() {
  let s = SkimSession(.glide)
  s.driver.hover(CGPoint(x: 90, y: 15))
  s.driver.hover(CGPoint(x: 500, y: 15))
  s.driver.hover(CGPoint(x: 503, y: 15))
  s.driver.hover(CGPoint(x: 532, y: 15))
  let frame = s.map.frame(at: 532)
  #expect(s.skim.focus == 500)
  s.driver.zoom(2, anchor: 532)
  #expect(s.skim.pointer == nil)
  #expect(s.map.frame(at: 532) == frame)
}

@Test @MainActor func changingDesignKeepsAnUneditedSeek() {
  let s = SkimSession(.glide)
  s.studio.seek(2.0)
  for design in TimelineDesign.allCases {
    s.skim.setUp(s.studio, design: design, width: 390, reviewing: false, selectSample: false)
    #expect(s.studio.playheadFrame == 60)
    let x = s.skim.map(s.studio, design, width: 390).x(60)
    #expect(x >= 0 && x < 390)
  }
}

@Test @MainActor func keyframesFollowSourceTimeAcrossASplit() throws {
  let s = SkimSession(.slate, width: 2760)
  let first = s.studio.clips[0]
  s.skim.mark(first, at: 43)
  s.studio.seek(31 / Studio.fps)
  s.studio.split()
  s.show(.slate)
  let spans = s.map.spans(s.studio.clips)
  let right = try #require(spans.first { $0.index == 1 })
  #expect(right.source == 31)
  #expect(ReelFrame(43, in: s.studio.clips).frame == 43)
  let keys = try #require(s.skim.keys[first.art])
  let thumbs = right.thumbnails(s.map, minimum: 75, playhead: 31, keys: keys, height: 80)
  #expect(thumbs.map(\.frame) == [31, 43, first.frames - 1])
  s.skim.mark(right.clip, at: 43)
  #expect(s.skim.keys[first.art]?.contains(43) != true)
}
