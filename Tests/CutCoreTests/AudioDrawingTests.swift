import CoreGraphics
import Testing

@testable import StudioApp

private func audioMap(
  frames: Int = 150, width: CGFloat = 1200, zoom: Double = 1,
  offset: Double = 0, focus: CGFloat? = nil
) -> TimelineMap {
  TimelineMap(
    viewport: TimeViewport(zoom: zoom, offset: offset),
    lens: TimeLens(width: width, focus: focus, strength: 1, profile: 0), frames: frames)
}

private func audioShot(
  _ id: Int, layer: Int, at position: Int, length: Int, source: Int = 0, gain: Double = 1
) -> Clip {
  Clip(
    id: id, art: id - 1, title: "Audio", duration: Double(length) / Studio.fps, gain: gain,
    sourceStart: Double(source) / Studio.fps, position: position, layer: layer)
}

@Test func mixedAudioCombinesBothLayersWithoutFillingGaps() {
  let map = audioMap()
  let base = audioShot(1, layer: 0, at: 10, length: 90, gain: 0.7)
  let top = audioShot(2, layer: 1, at: 70, length: 60, source: 24, gain: 0.55)
  let a = AudioDrawing(map: map, shots: map.spans([base]), mixed: false)
  let b = AudioDrawing(map: map, shots: map.spans([top]), mixed: false)
  let mix = AudioDrawing(map: map, shots: map.spans([base, top]), mixed: true)
  let reversed = AudioDrawing(map: map, shots: map.spans([top, base]), mixed: true)
  #expect(mix.levels == reversed.levels)
  #expect(mix.levels[0] == 0 && mix.levels[599] == 0)
  #expect(mix.levels[120] == a.levels[120] && mix.levels[120] > 0)
  #expect(mix.levels[450] == b.levels[450] && mix.levels[450] > 0)
  #expect(mix.levels[300] > max(a.levels[300], b.levels[300]))
  #expect(mix.levels.allSatisfy { (0...1).contains($0) })
}

@Test func mutedOverlayLeavesTheOtherAudioSourceIntact() {
  let base = audioShot(1, layer: 0, at: 0, length: 150)
  let muted = audioShot(2, layer: 1, at: 43, length: 40, gain: 0)
  for map in [audioMap(), audioMap(width: 369, focus: 144)] {
    let primary = AudioDrawing(map: map, shots: map.spans([base]), mixed: false)
    let mixed = AudioDrawing(map: map, shots: map.spans([base, muted]), mixed: true)
    #expect(mixed.levels == primary.levels)
    let silent = AudioDrawing(map: map, shots: map.spans([muted]), mixed: false)
    #expect(silent.levels.allSatisfy { $0 == 0 })
  }
}

@Test func audioProjectionKeepsTheCorrectSourceTimeAtHighZoom() throws {
  let map = audioMap(zoom: 48, offset: 0.5)
  let shot = audioShot(1, layer: 0, at: 30, length: 90, source: 32)
  let span = try #require(map.spans([shot]).first)
  let bins = AudioDrawing.visibleBins(span, map: map)
  #expect(bins.count <= 16)
  #expect(bins.lowerBound == 179)
  let audio = AudioDrawing(map: map, shots: [span], mixed: false)
  #expect(audio.levels.count == 600)
  #expect(audio.levels.allSatisfy { $0 > 0 })
  // The first bar is between source bins 307 and 308, halfway from
  // project bin 299's center to bin 300's center plus one display point.
  let source = span.audioBins
  let expected = source[307] + (source[308] - source[307]) * (0.5 + 1.0 / 96.0)
  #expect(abs(audio.levels[0] - expected) < 0.000001)
}

@Test func audioColumnsFollowWarpedClipBounds() throws {
  let map = audioMap(width: 395, focus: 115)
  let shot = audioShot(2, layer: 1, at: 44, length: 25)
  let span = try #require(map.spans([shot]).first)
  let audio = AudioDrawing(map: map, shots: [span], mixed: false)
  let audible = audio.columns(for: span)
  #expect(!audible.isEmpty)
  #expect(
    audio.levels.indices.allSatisfy { i in
      let hit = shot.contains(map.frame(at: audio.center(i)))
      return hit == audible.contains(i) && hit == (audio.levels[i] > 0)
    })
}

@Test @MainActor func waveformFollowsSampleSyncTrimsAndPrivacyThroughZoom() async throws {
  let source = try await MediaFixtures.audio()
  let work = try #require(source.waveform.start(source))
  await work.value
  var clip = Clip(
    id: 1, art: 99, title: source.name, duration: 0.8, gain: 1, sourceStart: 0.1,
    position: 6, sourceFrames: source.frames, media: source)
  clip.audio.precision = SampleTiming(delay: 4800, lower: 0.2, upper: 0.7)
  clip.audio.redact([0.3..<0.4, 0.5..<0.6])
  // Timeline starts at 0.2 s, source at 0.1 s, plus a 0.1 s delay.
  // Audible bars start at 0.4, 0.6 and 0.8 seconds.
  func visible(_ map: TimelineMap) -> [Int] {
    let bars = AudioDrawing(map: map, shots: map.spans([clip]), mixed: false).levels
    return bars.indices.filter { bars[$0] > 0.1 }
  }
  #expect(visible(audioMap(frames: 30, width: 20)) == [4, 6, 8])
  #expect(visible(audioMap(frames: 30, width: 10, zoom: 2, offset: 0.5)) == [1, 3])
  #expect(visible(audioMap(frames: 30, width: 2)) == [0])
  clip.audio.precision?.delay = -4800
  #expect(visible(audioMap(frames: 30, width: 20)) == [2, 4, 6])
}
