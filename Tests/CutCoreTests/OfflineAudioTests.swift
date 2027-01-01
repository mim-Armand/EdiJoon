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

  private func temporaryAudio(_ ext: String = "caf") -> URL {
    let root =
      ProcessInfo.processInfo.environment["EDIJOON_SCRATCH"]
      .map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
    return root.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
  }

  private func writePCM(
    _ url: URL, format: AVAudioFormat, fill: (UnsafePointer<UnsafeMutablePointer<Float>>) -> Void
  ) throws {
    var settings = format.settings
    settings[AVLinearPCMIsNonInterleaved] = false
    let output = try AVAudioFile(forWriting: url, settings: settings)
    defer { output.close() }
    let input = try #require(
      AVAudioPCMBuffer(
        pcmFormat: output.processingFormat, frameCapacity: AVAudioFrameCount(format.sampleRate)))
    input.frameLength = input.frameCapacity
    fill(try #require(input.floatChannelData))
    try output.write(from: input)
  }

  @Test func offlineResamplingKeepsStereoChannelsAcrossBlocks() async throws {
    let url = temporaryAudio()
    defer { try? FileManager.default.removeItem(at: url) }
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
    try writePCM(url, format: format) { channels in
      for i in 0..<44_100 {
        channels[0][i] = 0.4 * Float(sin(Double(i) * 2 * .pi * 440 / 44_100))
        channels[1][i] = -0.5 * channels[0][i]
      }
    }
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

  @Test(arguments: [
    kAudioChannelLayoutTag_DiscreteInOrder | 4, kAudioChannelLayoutTag_Quadraphonic,
  ])
  func offlineFourChannelRoutingKeepsMicrophoneOrder(_ tag: AudioChannelLayoutTag) async throws {
    let url = temporaryAudio()
    defer { try? FileManager.default.removeItem(at: url) }
    let layout = try #require(AVAudioChannelLayout(layoutTag: tag))
    let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channelLayout: layout)
    let levels: [Float] = [0.1, 0.2, 0.5, 0.6]
    try writePCM(url, format: format) { channels in
      for i in levels.indices { channels[i].update(repeating: levels[i], count: 44_100) }
    }
    let source = try await MediaSource.open(url)
    let tracks = try await source.asset.loadTracks(withMediaType: .audio)
    let track = try #require(tracks.first)
    let range = CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1))
    let stream = try await OfflineAudio(
      asset: source.asset, track: track, range: range, channels: 4)
    let data = try pcm(stream, channels: 4)
    try #require(data.count == 48_000 * 4)
    for i in [500, 4096, 25_000, 47_500] {
      for c in levels.indices { #expect(abs(data[4 * i + c] - levels[c]) < 0.001) }
    }
    let clip = Clip(
      id: 1, art: 6, title: source.name, duration: 1, gain: 1,
      sourceFrames: source.frames, media: source)
    let mix = try await MediaComposer().build([clip], audioOnly: true)
    let stereo = try pcm(OfflineAudio(mix: mix, range: range))
    try #require(stereo.count == 96_000)
    if tag == kAudioChannelLayoutTag_Quadraphonic {
      #expect(stereo[48_000] > 0 && stereo[48_001] > 0)
    } else {
      #expect(abs(stereo[48_000] - 0.3) < 0.001)
      #expect(abs(stereo[48_001] - 0.4) < 0.001)
    }
  }

  @Test func offlineResamplingCannotLeakMutedSourceSamples() async throws {
    let url = temporaryAudio()
    defer { try? FileManager.default.removeItem(at: url) }
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
    try writePCM(url, format: format) { channels in
      for c in 0..<2 { channels[c].update(repeating: 0, count: 44_100) }
      // Last trimmed head sample, both edges inside the mute and first trimmed tail sample.
      for i in [8_819, 13_230, 22_049, 30_870] { channels[0][i] = 1 }
      channels[1][11_025] = 0.5
    }
    let source = try await MediaSource.open(url)
    var clip = Clip(
      id: 1, art: 6, title: source.name, duration: 0.8, gain: 1, sourceStart: 0.1,
      position: 6, sourceFrames: source.frames, media: source)
    clip.audio.precision = SampleTiming(lower: 0.2, upper: 0.7)
    clip.audio.redact(0.3..<0.5)
    let mix = try await MediaComposer().build([clip], audioOnly: true)
    let range = CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1))
    let data = try pcm(OfflineAudio(mix: mix, range: range))
    try #require(data.count == 96_000)
    #expect(stride(from: 0, to: data.count, by: 2).allSatisfy { data[$0] == 0 })
    // The public impulse stays on its own channel at 0.25 - 0.1 + 0.2 seconds.
    #expect(data[2 * 16_800 + 1] > 0.3)
  }

  @Test func offlineFractionalTrimCannotRevealOneMutedSampleAt48kHz() async throws {
    let url = temporaryAudio()
    defer { try? FileManager.default.removeItem(at: url) }
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
    try writePCM(url, format: format) { channels in
      for c in 0..<2 { channels[c].update(repeating: 0, count: 48_000) }
      channels[0][1_602] = 1
      channels[1][1_604] = 0.5
    }
    let source = try await MediaSource.open(url)
    let rate = FrameRate(numerator: 30_000, denominator: 1001)
    var clip = Clip(
      id: 1, art: 6, title: source.name, duration: rate.time(5).seconds, gain: 1,
      sourceStart: rate.time(1).seconds, sourceFrames: source.frameCount(at: rate),
      media: source, rate: rate)
    // One picture frame is 1601.6 samples. The file starts at sample 1602,
    // while its mute starts 0.4 samples after the first output timestamp.
    clip.audio.redact((1602.0 / 48_000)..<(1603.0 / 48_000))
    let mix = try await MediaComposer().build([clip], audioOnly: true)
    let range = CMTimeRange(start: .zero, duration: rate.time(5))
    let data = try pcm(OfflineAudio(mix: mix, range: range))
    try #require(data.count == 2 * 8_008)
    #expect(stride(from: 0, to: data.count, by: 2).allSatisfy { data[$0] == 0 })
    #expect(data[2 * 2 + 1] == 0.5)
  }

  @Test func compactAudioExcludesSampleBeforeFractionalSourceCut() async throws {
    let url = temporaryAudio()
    defer { try? FileManager.default.removeItem(at: url) }
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
    try writePCM(url, format: format) { channels in
      channels[0].update(repeating: 0, count: 48_000)
      channels[0][3203] = 1
      channels[0][3204] = 0.25
    }
    let source = try await MediaSource.open(url)
    let track = try #require(try await source.asset.loadTracks(withMediaType: .audio).first)
    let rate = FrameRate(numerator: 30_000, denominator: 1001)
    // The cut at frame two lies 0.2 samples beyond the private impulse.
    let span = CMTimeRange(start: rate.time(2), end: rate.time(7))
    let audio = try await OfflineAudio(asset: source.asset, track: track, range: span, channels: 1)
    let samples = try pcm(audio, start: span.start, channels: 1)
    #expect(samples.first == 0.25)
    #expect(samples.max() == 0.25)
  }

  @Test func offlineIsolatesSecondAudioTrackWithoutMovingItsStart() async throws {
    let original = temporaryAudio()
    let movie = temporaryAudio("mov")
    let isolated = temporaryAudio("mov")
    defer {
      for url in [original, movie, isolated] { try? FileManager.default.removeItem(at: url) }
    }
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
    try writePCM(original, format: format) { channels in
      channels[0].update(repeating: 0.25, count: 24_000)
      channels[0].advanced(by: 24_000).update(repeating: 0.75, count: 24_000)
    }
    let source = AVURLAsset(url: original)
    let input = try #require(try await source.loadTracks(withMediaType: .audio).first)
    let composition = AVMutableComposition()
    let half = CMTime(value: 1, timescale: 2)
    for i: Int64 in [0, 1] {
      let track = try #require(
        composition.addMutableTrack(
          withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
      let span = CMTimeRange(start: CMTime(value: i, timescale: 2), duration: half)
      try track.insertTimeRange(span, of: input, at: CMTime(value: i, timescale: 4))
    }
    let session = try #require(
      AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
    try await session.export(to: movie, as: .mov)
    let asset = AVURLAsset(url: movie, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    let tracks = try await asset.loadTracks(withMediaType: .audio)
    try #require(tracks.count == 2)
    try await OfflineAudio.isolate(tracks[1], to: isolated)
    let range = CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1))
    let stream = try await OfflineAudio(
      asset: asset, track: tracks[1], range: range, channels: 1, fileURL: isolated)
    let data = try pcm(stream, channels: 1)
    try #require(data.count == 48_000)
    #expect(data[..<12_000].allSatisfy { $0 == 0 })
    #expect(data[12_000..<36_000].allSatisfy { $0 == 0.75 })
    #expect(data[36_000...].allSatisfy { $0 == 0 })
  }

  @Test func offlineAACUsesPresentationClockAfterPrimingAndTrim() async throws {
    let url = temporaryAudio("m4a")
    defer { try? FileManager.default.removeItem(at: url) }
    let output = try AVAudioFile(
      forWriting: url,
      settings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 2,
        AVSampleRateKey: 48_000, AVEncoderBitRateKey: 192_000,
      ])
    let input = try #require(
      AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: 48_000))
    let channels = try #require(input.floatChannelData)
    input.frameLength = input.frameCapacity
    for i in 0..<48_000 {
      channels[0][i] = 0
      channels[1][i] =
        (12_000..<36_000).contains(i)
        ? 0.5 * Float(sin(Double(i) * 2 * .pi * 440 / 48_000)) : 0
    }
    try output.write(from: input)
    output.close()
    let source = try await MediaSource.open(url)
    let clip = Clip(
      id: 1, art: 6, title: source.name, duration: 0.9, gain: 1, sourceStart: 0.1,
      sourceFrames: source.frames, media: source)
    let mix = try await MediaComposer().build([clip], audioOnly: true)
    let range = CMTimeRange(start: .zero, duration: CMTime(value: 9, timescale: 10))
    let data = try pcm(OfflineAudio(mix: mix, range: range))
    try #require(data.count == 86_400)
    func peak(_ frames: Range<Int>) -> Float {
      frames.map { abs(data[2 * $0 + 1]) }.max() ?? 0
    }
    // The audible interval must be 0.15..<0.65 even on gapless readers.
    #expect(peak(5_760..<6_720) < 0.05)
    #expect(peak(7_680..<8_640) > 0.4)
    #expect(peak(29_760..<30_720) > 0.4)
    #expect(peak(31_680..<32_640) < 0.05)
  }
#endif
