import CoreGraphics
import CutCore
import Testing

@testable import StudioApp

@Test func timestampedPCMUsesBothChannelsAndPreservesGaps() {
  var peaks = [Float](repeating: 0, count: 4)
  let stereo: [Float] = [1, 1, 0.5, -0.5, 0, -0.75, 0.125, 0]
  EJAccumulateAudioPeaks(stereo, 4, 2, -0.25, 4, 2, &peaks, 4)
  #expect(peaks == [0.75, 0.125, 0, 0])
  let tail: [Float] = [0.25, .nan, -1.4, 0.5]
  EJAccumulateAudioPeaks(tail, 4, 1, 1.5, 8, 2, &peaks, 4)
  #expect(peaks == [0.75, 0.125, 0, 1])
  // A later buffer can share a bin but must never overwrite a louder peak.
  EJAccumulateAudioPeaks([0.3], 1, 1, 0, 8, 2, &peaks, 4)
  #expect(peaks[0] == 0.75)
}

@Test func waveformZoomPreservesTransientsAcrossOddSizedPyramidLevels() {
  let peaks: [Float] = [0.75, 0.125, 1, 0.5, 0.25, 0, 0.125, 0.25, 0.875]
  let envelope = AudioEnvelope(peaks: peaks, binsPerSecond: 4)
  for lo in peaks.indices {
    for hi in (lo + 1)...peaks.count {
      let peak = envelope.peak(from: Double(lo) / 4, to: Double(hi) / 4)
      #expect(peak == Double(peaks[lo..<hi].max()!))
    }
  }
  #expect(envelope.peak(from: -2, to: 0.01) == 0.75)
  #expect(envelope.peak(from: 2.24, to: 5) == 0.875)
  #expect(envelope.peak(from: 2.25, to: 5) == 0)
}

@Test func waveformColumnEdgesFollowTheLensAndViewport() {
  for focus: CGFloat? in [nil, 0, 150, 600, 1195] {
    let map = TimelineMap(
      viewport: TimeViewport(zoom: 4, offset: 0.5),
      lens: TimeLens(width: 1200, focus: focus, strength: 1, profile: 0), frames: 300)
    let times = AudioDrawing.columnTimes(map, count: 600)
    #expect(times.first == 5)
    #expect(times.last == 7.5)
    for i in 1...600 {
      #expect(times[i] > times[i - 1])
      #expect(abs(map.x(times[i] * Studio.fps) - Double(i * 2)) < 2.0)
    }
  }
}

@Test func realMovieAudioProducesPeaks() async throws {
  let movie = try await MediaFixtures.movie()
  let envelope = try await WaveformReader.shared.read(url: movie.url, duration: movie.duration)
  #expect(envelope.peak(from: 0, to: movie.duration) > 0)
  #expect(envelope.peak(from: movie.duration + 1, to: movie.duration + 2) == 0)
}

@MainActor
@Test func trimmedStandaloneAudioReusesTheEnvelopeAndRespectsGain() async throws {
  let audio = try await MediaFixtures.audio()
  let cancelled = try #require(audio.waveform.start(audio))
  cancelled.cancel()
  await cancelled.value
  #expect(audio.waveform.envelope == nil)
  #expect(!audio.waveform.failed)
  let job = try #require(audio.waveform.start(audio))
  #expect(audio.waveform.start(audio) == job)
  await job.value
  let envelope = try #require(audio.waveform.envelope)
  let clip = Clip(
    id: 1, art: 99, title: audio.name, duration: 0.5, gain: 0.25, sourceStart: 0.5,
    position: 15, sourceFrames: audio.frames, media: audio)
  let map = TimelineMap(
    viewport: TimeViewport(),
    lens: TimeLens(width: 8, focus: nil, strength: 0, profile: 0), frames: 60)
  let spans = map.spans([clip])
  let drawing = AudioDrawing(map: map, shots: spans, mixed: false)
  let peak = envelope.peak(from: 0.5, to: 1)
  #expect(peak > 0)
  #expect(drawing.levels == [0, peak * 0.25, 0, 0])
  #expect(AudioDrawing.regions(spans, mixed: true).first?.label == audio.name)
}

@Test func mixedAudioRegionsRespectGapsAndAdjacentEdits() {
  let map = TimelineMap(
    viewport: TimeViewport(),
    lens: TimeLens(width: 120, focus: nil, strength: 0, profile: 0), frames: 120)
  let clips = [0, 15, 60, 90].enumerated().map { i, start in
    Clip(id: i + 1, art: i, title: "Clip", duration: 1, gain: 1, position: start, layer: i % 2)
  }
  let regions = AudioDrawing.regions(map.spans(Array(clips.reversed())), mixed: true)
  #expect(regions.map { $0.left } == [0, 60, 90])
  #expect(regions.map { $0.right } == [45, 90, 120])
}
