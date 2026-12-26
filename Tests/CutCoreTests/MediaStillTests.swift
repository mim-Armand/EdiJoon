import CoreGraphics
import Testing

@testable import StudioApp

@Test func softwareAndAutomaticStillsPreserveAspectRatioAndBoundTheCacheImage() async throws {
  let source = try await MediaFixtures.movie()
  for forceCPU in [true, false] {
    let decoder = StillFrames(renderer: StillRenderer(forceCPU: forceCPU))
    let thumbnail = await decoder.image(source: source, frame: 0, quality: .thumbnail)
    let image = try #require(thumbnail)
    #expect(image.width == 288 && image.height == 162)
    let preview = await decoder.image(source: source, frame: 0, quality: .preview)
    #expect(preview?.width == 320 && preview?.height == 180)
    let viewer = await decoder.image(source: source, frame: 59, quality: .viewer)
    #expect(viewer?.width == 320 && viewer?.height == 180)
    let pastEnd = await decoder.image(source: source, frame: 60, quality: .viewer)
    #expect(pastEnd == nil)
  }
}

@Test func concurrentStillRequestsReuseTheSameDecodedPixels() async throws {
  let source = try await MediaFixtures.movie()
  let decoder = StillFrames()
  async let first = decoder.image(source: source, frame: 22, quality: .thumbnail)
  async let second = decoder.image(source: source, frame: 22, quality: .thumbnail)
  let (a, b) = await (first, second)
  let original = try #require(a)
  #expect(original === b)
  let cached = await decoder.image(source: source, frame: 22, quality: .thumbnail)
  #expect(original === cached)
  let bytes = await decoder.cachedBytes
  #expect(bytes == original.bytesPerRow * original.height)
  await decoder.clearCachedImages()
  let after = await decoder.cachedBytes
  #expect(after == 0)
}

@Test func cancelledScrubsDoNotPoisonAReissuedStillRequest() async throws {
  let source = try await MediaFixtures.movie()
  let decoder = StillFrames()
  let stale = (0..<16).map { i in
    Task { await decoder.image(source: source, frame: i, quality: .preview) }
  }
  await Task.yield()
  for job in stale { job.cancel() }
  let fresh = await decoder.image(source: source, frame: 5, quality: .preview)
  #expect(fresh != nil)
  for job in stale { _ = await job.value }
}

@Test func pausedMonochromeViewerDoesNotReuseAnUngradedCacheEntry() async throws {
  let movie = try await MediaFixtures.movie()
  let decoder = StillFrames()
  async let plain = decoder.image(source: movie, frame: 8, quality: .viewer)
  async let graded = decoder.image(source: movie, frame: 8, quality: .viewer, look: .mono)
  let (original, mono) = await (plain, graded)
  let first = try #require(original)
  let second = try #require(mono)
  #expect(first !== second)
  #expect(first.width == second.width && first.height == second.height)
  let cached = await decoder.image(source: movie, frame: 8, quality: .viewer, look: .mono)
  #expect(cached === second)
}
