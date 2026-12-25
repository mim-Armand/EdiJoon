import CoreGraphics
import Testing

@testable import StudioApp

@MainActor
private final class TimelineProbe {
  let driver = TimelineGestureDriver()
  let first = CGPoint(x: 40, y: 35)
  let second = CGPoint(x: 280, y: 42)
  let outside = CGPoint(x: 280, y: -5)
  var events: [TimelineEvent] = []

  init(tool: Bool = false, handle: Bool = false, selectable: Bool = false, movable: Bool = true) {
    driver.size = CGSize(width: 400, height: 100)
    driver.input = TimelineInput(
      moveTool: tool, isHandle: { _ in handle },
      canSelect: { _ in selectable }, canMove: { _ in movable },
      event: { [weak self] in self?.events.append($0) })
  }

  func tap() {
    driver.down(first, time: 0, mouse: true, double: false)
    driver.up(first, time: 0.05)
  }

  var commits: [CGPoint] {
    events.compactMap {
      if case .commit(let point) = $0 { return point }
      return nil
    }
  }

  // Poll for the actual event instead of assuming an exact timer wake-up.
  func wait(for event: TimelineEvent) async throws {
    for _ in 0..<150 {
      if events.contains(event) { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("Timed out waiting for \(event) in \(events)")
  }
}

@Test @MainActor func hoveringNeverSeeks() {
  let p = TimelineProbe()
  p.driver.hover(p.first)
  p.driver.hover(p.second)
  p.driver.hover(nil)
  #expect(p.events == [.hover(p.first), .hover(p.second), .leave])
}

@Test @MainActor func delayedClickCommitsReleasePointAndKeepsNewHover() async throws {
  let p = TimelineProbe(selectable: true)
  p.tap()
  #expect(p.events.last == .stage(p.first))
  #expect(p.commits.isEmpty)
  p.driver.hover(nil)
  p.driver.hover(p.second)
  try await p.wait(for: .commit(p.first))
  #expect(p.events.last == .commit(p.first))
  #expect(p.commits == [p.first])
  #expect(!p.events.contains(.unstage))
}

@Test @MainActor func doubleTapDragCancelsStagedSeekAndReorders() async throws {
  let p = TimelineProbe(selectable: true)
  p.tap()
  p.driver.down(p.first, time: 0.12, mouse: false, double: true)
  #expect(p.events.contains(.unstage))
  p.driver.drag(p.second, time: 0.23)
  p.driver.up(p.second, time: 0.28)
  try await Task.sleep(for: .milliseconds(350))
  #expect(p.events.contains(.reorderStart(p.first)))
  #expect(p.events.contains(.reorderDrag(p.second)))
  #expect(p.events.last == .reorderEnd(p.second))
  #expect(p.commits.isEmpty)
}

@Test @MainActor func longPressInspectsAndSeeksOnlyInside() async throws {
  let p = TimelineProbe(selectable: true)
  p.driver.down(p.first, time: 0, mouse: false, double: false)
  try await p.wait(for: .hover(p.first))
  p.driver.drag(p.second, time: 0.4)
  #expect(p.events.last == .hover(p.second))
  #expect(p.commits.isEmpty)
  p.driver.up(p.second, time: 0.5)
  #expect(p.commits == [p.second])
  #expect(p.events.last == .leave)
}

@Test @MainActor func releaseOutsideAfterLongPressDiscardsPreview() async throws {
  let p = TimelineProbe()
  p.driver.down(p.first, time: 0, mouse: false, double: false)
  try await p.wait(for: .hover(p.first))
  p.driver.up(p.outside, time: 0.5)
  #expect(p.events.last == .leave)
  #expect(p.commits.isEmpty)
  #expect(!p.events.contains(.stage(p.outside)))
}

@Test @MainActor func quickDragPansAndCoastsWithoutSeeking() {
  for mouse in [true, false] {
    let p = TimelineProbe()
    p.driver.down(p.first, time: 0, mouse: mouse, double: false)
    p.driver.drag(p.second, time: 0.05)
    p.driver.up(p.second, time: 0.07)
    #expect(p.events.contains(.pan(240)))
    #expect(
      p.events.contains {
        if case .coast(let v) = $0 { return v > 0 }
        return false
      })
    #expect(!p.events.contains(.stage(p.second)))
    #expect(p.commits.isEmpty)
  }
}

@Test @MainActor func pinchInterruptsPendingTouchWithoutCommitting() async throws {
  let p = TimelineProbe()
  p.driver.down(p.first, time: 0, mouse: false, double: false)
  p.driver.zoom(1.5, anchor: 210)
  p.driver.up(p.second, time: 0.3)
  try await Task.sleep(for: .milliseconds(400))
  #expect(p.events.last == .zoom(1.5, 210))
  #expect(p.commits.isEmpty)
}

@Test @MainActor func handleAndMoveToolCanCancelWithoutSeeking() async throws {
  let p = TimelineProbe(handle: true, selectable: true)
  p.driver.down(p.first, time: 0, mouse: false, double: false)
  try await p.wait(for: .reorderStart(p.first))
  p.driver.up(p.first, time: 0.5)
  #expect(p.events.last == .reorderEnd(nil))
  #expect(p.commits.isEmpty)

  let q = TimelineProbe(tool: true, selectable: true)
  q.driver.down(q.first, time: 0, mouse: true, double: false)
  q.driver.drag(q.second, time: 0.04)
  q.driver.up(q.outside, time: 0.1)
  #expect(q.events.contains(.reorderStart(q.first)))
  #expect(q.events.last == .reorderEnd(nil))
  #expect(q.commits.isEmpty)
}

@Test @MainActor func secondTouchAfterQuarterSecondStillStartsMoveWithoutSeeking() async throws {
  let p = TimelineProbe()
  p.driver.down(p.first, time: 0, mouse: false, double: false)
  p.driver.up(p.first, time: 0.05)
  try await Task.sleep(for: .milliseconds(272))
  p.driver.down(p.first, time: 0.322, mouse: false, double: true)
  p.driver.drag(p.second, time: 0.38)
  p.driver.up(p.second, time: 0.42)
  #expect(p.events.last == .reorderEnd(p.second))
  #expect(p.commits.isEmpty)
}

@Test @MainActor func clipBodyDragSelectsFromThePressWithoutSeekingOrPanning() {
  for mouse in [true, false] {
    let p = TimelineProbe(selectable: true)
    p.driver.down(p.first, time: 0, mouse: mouse, double: false)
    p.driver.drag(CGPoint(x: 41, y: 36), time: 0.02)
    #expect(p.events == [.press])
    p.driver.drag(p.second, time: 0.05)
    p.driver.up(p.second, time: 0.08)
    #expect(
      p.events == [
        .press, .rangeStart(p.first), .rangeDrag(p.second), .rangeEnd(p.second),
      ])
    #expect(p.driver.idle)
  }
}

@Test @MainActor func rangeCrossesRowsAndClampsToBothViewportEdges() {
  let p = TimelineProbe(selectable: true)
  p.driver.down(p.second, time: 0, mouse: true, double: false)
  // An updated hit-test closure after a layout change cannot redirect a selection.
  p.driver.input?.canSelect = { _ in false }
  p.driver.drag(CGPoint(x: 450, y: 115), time: 0.05)
  let right = CGPoint(x: p.driver.size.width.nextDown, y: 115)
  #expect(p.events.last == .rangeDrag(right))
  p.driver.up(CGPoint(x: -100, y: -30), time: 0.10)
  let left = CGPoint(x: 0, y: -30)
  #expect(p.events.suffix(3) == [.rangeDrag(left), .rangeEnd(left), .leave])
  #expect(p.commits.isEmpty)
}

@Test @MainActor func moveToolAndRepeatedPressDoNotStealAnAudioSelection() {
  let p = TimelineProbe(tool: true, selectable: true, movable: false)
  p.driver.down(p.first, time: 0, mouse: false, double: true)
  p.driver.up(p.second, time: 0.1)
  #expect(p.events == [.press, .rangeStart(p.first), .rangeDrag(p.second), .rangeEnd(p.second)])
}

@Test @MainActor func videoHandleAndOptionDragOverrideRangeSelection() {
  let p = TimelineProbe(handle: true, selectable: true)
  p.driver.down(p.first, time: 0, mouse: true, double: false)
  p.driver.up(p.second, time: 0.1)
  #expect(p.events.last == .reorderEnd(p.second))
  let q = TimelineProbe(tool: true, handle: true, selectable: true)
  q.driver.down(q.first, time: 0, mouse: true, double: false, panOnly: true)
  q.driver.up(q.second, time: 0.1)
  #expect(q.events.contains(.pan(240)))
  #expect(!q.events.contains(.rangeStart(q.first)))
  #expect(!q.events.contains(.reorderStart(q.first)))
}

@Test @MainActor func pinchOrCancellationAbortsRangeExactlyOnce() {
  for pinch in [true, false] {
    let p = TimelineProbe(selectable: true)
    p.driver.down(p.first, time: 0, mouse: false, double: false)
    p.driver.drag(p.second, time: 0.05)
    if pinch { p.driver.zoom(1.5, anchor: 200) } else { p.driver.cancel() }
    p.driver.up(p.second, time: 0.1)
    let endings = p.events.filter {
      if case .rangeEnd = $0 { return true }
      return false
    }
    #expect(endings == [.rangeEnd(nil)])
    #expect(p.commits.isEmpty)
    #expect(p.driver.idle)
  }
}

@Test @MainActor func rangeGripWinsOverMoveAndRespondsToASinglePointDrag() {
  for mouse in [true, false] {
    let p = TimelineProbe(tool: true, handle: true, selectable: true)
    p.driver.input?.rangeHandle = { _, isMouse in isMouse ? .start : .end }
    p.driver.down(p.first, time: 0, mouse: mouse, double: true)
    let moved = CGPoint(x: p.first.x + 1, y: p.first.y)
    p.driver.up(moved, time: 0.1)
    #expect(
      p.events == [
        .press, .resizeStart(mouse ? .start : .end, p.first), .rangeDrag(moved), .rangeEnd(moved),
      ])
    #expect(p.driver.idle)
  }
}

@Test @MainActor func pinchCancelsRangeHandleAndOptionCanStillPan() {
  let p = TimelineProbe(selectable: true)
  p.driver.input?.rangeHandle = { _, _ in .end }
  p.driver.down(p.first, time: 0, mouse: false, double: false)
  p.driver.drag(p.second, time: 0.05)
  p.driver.zoom(1.3, anchor: 110)
  p.driver.up(p.second, time: 0.1)
  #expect(
    p.events == [
      .press, .resizeStart(.end, p.first), .rangeDrag(p.second), .rangeEnd(nil),
      .coast(0), .leave, .zoom(1.3, 110),
    ])
  p.events.removeAll()
  p.driver.down(p.first, time: 0.2, mouse: true, double: false, panOnly: true)
  p.driver.up(p.second, time: 0.3)
  #expect(p.events.contains(.pan(240)))
  #expect(!p.events.contains(.resizeStart(.end, p.first)))
}
