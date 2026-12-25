import CoreGraphics
import Testing

@testable import StudioApp

@Test func pictureNavigatorCentersTapsAndKeepsDragsAnchored() {
  let fit = PictureNavigation(start: 750, width: 1000, viewport: TimeViewport())
  #expect(fit.centered(at: 750) == TimeViewport(zoom: 2, offset: 0.5))
  #expect(fit.dragged(to: 400) == fit.centered(at: 400))

  let current = TimeViewport(zoom: 4, offset: 0.25)
  let drag = PictureNavigation(start: 290, width: 1000, viewport: current)
  #expect(drag.target == .range)
  #expect(drag.dragged(to: 290) == current)
  #expect(drag.dragged(to: 540) == TimeViewport(zoom: 4, offset: 0.5))
  #expect(drag.dragged(to: -500).offset == 0)
  #expect(drag.dragged(to: 1200).offset == 0.75)

  let outside = PictureNavigation(start: 760, width: 1000, viewport: current)
  #expect(outside.dragged(to: 625) == TimeViewport(zoom: 4, offset: 0.5))
}

@Test func pictureNavigatorResizesWithOppositeEndFixed() {
  let current = TimeViewport(zoom: 4, offset: 0.25)
  let left = PictureNavigation(start: 255, width: 1000, viewport: current)
  let right = PictureNavigation(start: 495, width: 1000, viewport: current)
  #expect(left.dragged(to: 5) == TimeViewport(zoom: 2, offset: 0))
  #expect(right.dragged(to: 745) == TimeViewport(zoom: 2, offset: 0.25))
  for x: CGFloat in [-1000, 0, 450, 1000, 2000] {
    let a = left.dragged(to: x)
    let b = right.dragged(to: x)
    #expect(abs(a.offset + 1 / a.zoom - 0.5) < 1e-10)
    #expect(abs(b.offset - 0.25) < 1e-10)
    #expect((1...48).contains(a.zoom))
    #expect((1...48).contains(b.zoom))
  }
  #expect(left.dragged(to: 600).zoom == 48)
  #expect(right.dragged(to: 0).zoom == 48)
}

@Test func pictureNavigatorRetainsAPanTargetAtMaximumPhoneZoom() {
  let current = TimeViewport(zoom: 48, offset: 0.5)
  func target(_ x: CGFloat) -> PictureNavigation.Target {
    PictureNavigation(start: x, width: 384, viewport: current).target
  }
  #expect(target(192) == .left)
  #expect(target(196) == .range)
  #expect(target(200) == .right)
}
