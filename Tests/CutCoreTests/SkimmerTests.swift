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

  init(_ design: TimelineDesign = .tandem, width: CGFloat = 1080) {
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

@Test @MainActor func skimmingPreservesTheParkedFrame() {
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
  let s = SkimSession(.tandem)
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
    let s = SkimSession(.tandem, width: 390)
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

@Test @MainActor func handleDropAcrossFourClipsIsOneUndoAfterReopening() throws {
  let s = SkimSession(.tandem)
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
  s.show(.tandem)
  #expect(s.studio.time == parked)
  s.studio.undo()
  #expect(s.studio.clips == original)
  #expect(!s.studio.canUndo)
  #expect(s.studio.canRedo)
}

@Test @MainActor func pinchingAndPanningRespectBothProjectEdges() {
  let s = SkimSession(.tandem)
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
  let s = SkimSession(.tandem)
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

@Test @MainActor func reopeningKeepsAnUneditedSeek() {
  let s = SkimSession(.tandem)
  s.studio.seek(2.0)
  for design in TimelineDesign.allCases {
    s.skim.setUp(s.studio, design: design, width: 390, reviewing: false, selectSample: false)
    #expect(s.studio.playheadFrame == 60)
    let x = s.skim.map(s.studio, design, width: 390).x(60)
    #expect(x >= 0 && x < 390)
  }
}

@Test @MainActor func keyframesFollowSourceTimeAcrossASplit() throws {
  let s = SkimSession(.tandem, width: 2760)
  let first = s.studio.clips[0]
  s.skim.mark(first, at: 43)
  s.studio.seek(31 / Studio.fps)
  s.studio.split()
  s.show(.tandem)
  // Fit the whole cut to leave exactly three slots for this fragment.
  s.skim.viewport = TimeViewport()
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

@Test @MainActor func zoomedThumbnailsStayUnderTheirSourceFrames() throws {
  let session = SkimSession(.tandem)
  session.skim.viewport = TimeViewport(zoom: 48)
  session.skim.center(165.5 / Double(session.map.frames))
  let span = try #require(session.map.spans(session.studio.clips).first)
  #expect(span.index == 1)
  for marks: Set<Int> in [[], [60, 61, 100]] {
    let samples = span.thumbnails(
      session.map, minimum: 107, playhead: 165, keys: marks, height: 120)
    #expect(!samples.isEmpty)
    if !marks.isEmpty { #expect(samples.contains { $0.frame == 60 }) }
    for t in samples {
      let center = session.map.x(Double(span.start + t.frame) + 0.5)
      #expect(abs(t.frame - 60) < 10)
      #expect(abs(t.rect.midX + 1.5 + span.left - center) <= t.rect.width / 2 + 0.001)
    }
  }
}

@Test @MainActor func waveformSurvivesSplitInSourceOrder() throws {
  let session = SkimSession(.tandem)
  let original = try #require(session.map.spans(session.studio.clips).first)
  session.studio.seek(31 / Studio.fps)
  session.studio.split()
  let shots = session.map.spans(session.studio.clips)
  #expect(Array(shots[0].audioBins) + Array(shots[1].audioBins) == Array(original.audioBins))
}

@Test @MainActor func navigationStopsPlaybackAndAutoFollowTracksTheFrameCenter() {
  let s = SkimSession(.tandem)
  s.studio.playing = true
  s.driver.wheel(40)
  #expect(!s.studio.playing)
  s.studio.playing = true
  s.driver.zoom(48, anchor: 0)
  #expect(!s.studio.playing)
  s.skim.viewport = TimeViewport(zoom: 48)
  s.studio.seek(14.0 / Studio.fps)
  #expect(s.map.x(14.5) > s.size.width)
  s.skim.follow(s.studio)
  #expect(abs(s.map.x(14.5) - s.size.width / 2) < 1e-6)
}

@Test @MainActor func marksBesideCutsLeaveBothEndpointFramesVisible() throws {
  let s = SkimSession(.tandem, width: 634.8)
  s.skim.viewport = TimeViewport()
  let span = try #require(s.map.spans(s.studio.clips).first { $0.index == 1 })
  for key in [1, 148] {
    let thumbs = span.thumbnails(s.map, minimum: 43, playhead: 180, keys: [key], height: 60)
    #expect(thumbs.map(\.frame) == [0, key, 149])
    #expect(thumbs.allSatisfy { $0.rect.width >= 20 })
  }
}
