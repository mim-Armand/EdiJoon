import CoreGraphics
import Testing

@testable import StudioApp

@Test(arguments: 0..<9)
func lensPreservesFocusAndTimelineOrder(profile: Int) {
  let width: CGFloat = 1100
  for focus: CGFloat in [0, 0.01, 130, 550, 1099.99, 1100] {
    let lens = TimeLens(width: width, focus: focus, strength: 1, profile: profile)
    for x in [-10, 0, focus, width, width + 10] {
      #expect(lens.warp(x) == x)
      #expect(lens.unwarp(x) == x)
    }
    var previous: CGFloat = -1
    for tick in 0...40 {
      let x = width * CGFloat(tick) / 40
      let display = lens.warp(x)
      #expect(display > previous)
      #expect(abs(lens.unwarp(display) - x) < 1e-8)
      previous = display
    }
    let delta: CGFloat = focus < width / 2 ? 0.1 : -0.1
    let gain = (lens.warp(focus + delta) - focus) / delta
    #expect(gain > 2.9 && gain < 5.1)
  }
}

@Test func lensTransitionsFromUnmodifiedScale() {
  for lens in [
    TimeLens(width: 600, focus: nil, strength: 1, profile: 2),
    TimeLens(width: 600, focus: 200, strength: 0, profile: 2),
  ] {
    #expect(lens.warp(305) == 305)
    #expect(lens.unwarp(305) == 305)
  }
  let half = TimeLens(width: 600, focus: 200, strength: 0.5, profile: 2)
  let full = TimeLens(width: 600, focus: 200, strength: 1, profile: 2)
  #expect(abs(half.warp(305) - (305 + full.warp(305)) / 2) < 1e-9)
  #expect(abs(half.unwarp(half.warp(305)) - 305) < 1e-9)
}

@Test func thumbnailDensityAndEndpointSelection() {
  func samples(_ width: CGFloat, _ current: Int = 0) -> [Int] {
    TimeLens.samples(frames: 150, width: width, minimum: 60, current: current)
  }
  #expect(samples(0).isEmpty)
  #expect(samples(4, -25) == [0])
  #expect(samples(119.99, 74) == [0])
  #expect(samples(119.99, 75) == [149])
  #expect(samples(62, 500) == [149])
  #expect(samples(120) == [0, 149])
  #expect(samples(180) == [0, 75, 149])
  #expect(samples(300) == [0, 38, 75, 112, 149])
  #expect(samples(20_000) == Array(0..<150))
}

@Test func thumbnailKeysArePrioritizedAndRefinementIsStable() {
  var prior: Set<Int> = []
  for capacity in 2...32 {
    let samples = TimeLens.samples(
      frames: 32, width: CGFloat(capacity) * 75, minimum: 75, current: 28,
      keys: [33, 0, 22, 22, -2, 6, 31])
    if capacity == 3 { #expect(samples == [0, 22, 31]) }
    if capacity == 4 { #expect(samples == [0, 6, 22, 31]) }
    #expect(samples == samples.sorted())
    let current = Set(samples)
    #expect(current.count == capacity)
    #expect(prior.isSubset(of: current))
    prior = current
  }
}

@Test func thumbnailSamplingBounds() {
  #expect(TimeLens.samples(frames: 0, width: 400, minimum: 30, current: 2).isEmpty)
  #expect(TimeLens.samples(frames: 10, width: 400, minimum: 0, current: 2).isEmpty)
  #expect(TimeLens.samples(frames: 1, width: 400, minimum: 30, current: 2) == [0])
  let huge = TimeLens.samples(frames: Int.max, width: 120, minimum: 40, current: Int.min)
  #expect(huge == [0, Int.max / 2, Int.max - 1])
}

@Test func longFilmstripKeepsEarlierTiesAndRoundsOddGapsUp() {
  let samples = TimeLens.samples(
    frames: 38, width: 800, minimum: 100, current: 0, keys: [27, 9, 18, 9])
  #expect(samples == [0, 5, 9, 14, 18, 27, 32, 37])

  // One cell short of a complete subdivision. The last gap must split last.
  let capped = TimeLens.samples(
    frames: 1_048_577, width: 48 * 8192, minimum: 90, current: 0)
  let expected = (0..<4095).map { $0 * 256 } + [1_048_576]
  #expect(capped == expected)
}

@Test func longFilmstripCullsAt48TimesZoomWithoutMovingCellBoundaries() throws {
  let frames = 1_048_577
  let clip = Clip(
    id: 1, art: 0, title: "Long take", duration: Double(frames) / Studio.fps, gain: 1,
    sourceStart: 1, sourceFrames: Int64(frames + 30))
  let map = TimelineMap(
    viewport: TimeViewport(zoom: 48, offset: 0.25),
    lens: TimeLens(width: 2048, focus: nil, strength: 0, profile: 0), frames: frames)
  let span = try #require(map.spans([clip]).first)
  let thumbs = span.thumbnails(map, minimum: 96, playhead: 0, keys: [], height: 72)
  let expected = (256...277).map { 30 + $0 * 1024 }
  #expect(thumbs.map(\.frame) == expected)
  let cellWidth = map.width * 48 * 1024 / CGFloat(frames)
  for thumb in thumbs {
    let center = map.x(Double(thumb.frame - 30) + 0.5)
    #expect(abs(thumb.rect.midX + 1.5 + span.left - center) < 0.001)
    #expect(abs(thumb.rect.width - cellWidth) < 0.001)
  }
}

@Test func viewportAnchorsMagnificationAndBoundsInertialPan() {
  var viewport = TimeViewport()
  let anchor = 0.625
  viewport.magnify(4, at: anchor)
  #expect(viewport.offset + anchor / viewport.zoom == anchor)
  viewport.pan(0.5)
  #expect(viewport.offset == 0.34375)
  viewport.pan(-100)
  #expect(viewport.offset == 0.75)
  viewport.magnify(100, at: 1)
  #expect(viewport.zoom == 48)
  #expect(viewport.offset + 1 / viewport.zoom == 1)
  viewport.pan(100)
  #expect(viewport.offset == 0)
  viewport.magnify(0.001, at: 0.5)
  #expect(viewport == TimeViewport())
}
