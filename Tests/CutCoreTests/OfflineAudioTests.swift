#if os(macOS)
  import AVFoundation
  import Testing

  @testable import StudioApp

  private func pcm(_ stream: OfflineAudio, start: CMTime = .zero, channels: Int = 2) throws
    -> [Float]
  {
    var result: [Float] = []
    while let sample = try stream.next() {
      let position = CMTime(value: Int64(result.count / channels), timescale: 48_000)
      #expect(sample.presentationTimeStamp == start + position)
      #expect((1...4096).contains(sample.numSamples))
      try sample.withAudioBufferList { buffers, _ in
        try #require(buffers.count == 1)
        let data = try #require(buffers[0].mData)
        try #require(Int(buffers[0].mNumberChannels) == channels)
        try #require(Int(buffers[0].mDataByteSize) == 4 * channels * sample.numSamples)
        result.append(
          contentsOf: UnsafeBufferPointer(
            start: data.assumingMemoryBound(to: Float.self), count: channels * sample.numSamples))
      }
    }
    #expect(try stream.next() == nil)
    return result
  }

  @Test func offlineMixPreservesGapsPanBoostFadesAndRedactions() async throws {
    let tone = try await MediaFixtures.audio()
    var clip = Clip(
      id: 1, art: 6, title: tone.name, duration: 1, gain: 1.5, position: 15,
      sourceFrames: tone.frames, media: tone, fadeIn: 6, fadeOut: 6, pan: 1)
    clip.audio.redact(0.3..<0.5)
    var muted = clip
    muted.id = 2
    muted.layer = 1
    muted.pan = -1
    muted.trackMuted = true
    let mix = try await MediaComposer().build([clip, muted], audioOnly: true)
    let range = CMTimeRange(
      start: CMTime(value: 1, timescale: 4), end: CMTime(value: 3, timescale: 2))
    let data = try pcm(OfflineAudio(mix: mix, range: range), start: range.start)
    try #require(data.count == 120_000)
    #expect(stride(from: 0, to: data.count, by: 2).allSatisfy { data[$0] == 0 })
    #expect(data[..<24_000].allSatisfy { $0 == 0 })
    #expect(data[52_800..<72_000].allSatisfy { $0 == 0 })
    func peak(_ frames: Range<Int>) -> Float {
      data[2 * frames.lowerBound..<2 * frames.upperBound].map { abs($0) }.max() ?? 0
    }
    #expect(abs(peak(16_560..<16_800) - 0.1875) < 0.01)
    #expect(abs(peak(37_000..<39_000) - 0.375) < 0.002)
    #expect(abs(peak(55_200..<55_440) - 0.1875) < 0.01)
  }

  @Test func offlineMovieMixAlignsTrimAndSimultaneousSources() async throws {
    let movie = try await MediaFixtures.movie()
    var first = Clip(
      id: 1, art: 6, title: movie.name, duration: 0.5, gain: 0.25, sourceStart: 0.5,
      sourceFrames: movie.frames, media: movie)
    first.pan = -1
    var second = first
    second.id = 2
    second.layer = 1
    second.gain = 0.5
    second.pan = 0
    let cut = try await MediaComposer().build([first, second])
    let range = CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 2))
    let mix = try pcm(OfflineAudio(mix: cut, range: range))
    try #require(mix.count == 48_000)
    #expect(abs(mix[54] - 0.1875) < 0.001)
    #expect(abs(mix[55] - 0.125) < 0.001)
    let tracks = try await movie.asset.loadTracks(withMediaType: .audio)
    let track = try #require(tracks.first)
    let source = try await OfflineAudio(
      asset: movie.asset, track: track,
      range: CMTimeRange(start: range.end, duration: range.duration), channels: 1)
    let mono = try pcm(source, start: range.end, channels: 1)
    try #require(mono.count == 24_000)
    #expect(
      mono.indices.allSatisfy {
        abs(mono[$0] * 0.75 - mix[2 * $0]) < 0.0001
          && abs(mono[$0] * 0.5 - mix[2 * $0 + 1]) < 0.0001
      })
  }

  @Test func offlineResamplingKeepsStereoChannelsAcrossBlocks() async throws {
    let root =
      ProcessInfo.processInfo.environment["EDIJOON_SCRATCH"]
      .map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
    let url = root.appendingPathComponent("\(UUID()).caf")
    defer { try? FileManager.default.removeItem(at: url) }
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
    let input = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100))
    let channels = try #require(input.floatChannelData)
    input.frameLength = input.frameCapacity
    for i in 0..<44_100 {
      channels[0][i] = 0.4 * Float(sin(Double(i) * 2 * .pi * 440 / 44_100))
      channels[1][i] = -0.5 * channels[0][i]
    }
    var settings = format.settings
    settings[AVLinearPCMIsNonInterleaved] = false
    let output = try AVAudioFile(forWriting: url, settings: settings)
    try output.write(from: input)
    output.close()
    let source = AVURLAsset(url: url)
    let tracks = try await source.loadTracks(withMediaType: .audio)
    let track = try #require(tracks.first)
    let range = CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1))
    let stream = try await OfflineAudio(asset: source, track: track, range: range, channels: 2)
    let data = try pcm(stream)
    try #require(data.count == 96_000)
    let portion = stride(from: 300, to: 47_700, by: 1)
    #expect(portion.allSatisfy { abs(data[2 * $0] + 2 * data[2 * $0 + 1]) < 0.001 })
    #expect(
      portion.allSatisfy { i in
        let expected = 0.4 * Float(sin(Double(i) * 2 * .pi * 440 / 48_000))
        return abs(data[2 * i] - expected) < 0.005
      })
  }
#endif
