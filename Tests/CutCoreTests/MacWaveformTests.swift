#if os(macOS)
  import AVFoundation
  import Testing
  @testable import StudioApp

  private func writeWaveformAAC(_ url: URL) throws {
    let file = try AVAudioFile(
      forWriting: url,
      settings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 2,
        AVSampleRateKey: 48_000, AVEncoderBitRateKey: 192_000,
      ])
    defer { file.close() }
    let buffer = try #require(
      AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 48_000))
    let channels = try #require(buffer.floatChannelData)
    buffer.frameLength = buffer.frameCapacity
    for frame in 0..<48_000 {
      channels[0][frame] = 0
      channels[1][frame] =
        (4800..<43_200).contains(frame)
        ? 0.55 * Float(sin(2 * Double.pi * 440 * Double(frame) / 48_000)) : 0
    }
    try file.write(from: buffer)
  }

  @Test func macWaveformIncludesTheLastOf64Channels() async throws {
    let url = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("caf")
    defer { try? FileManager.default.removeItem(at: url) }
    let layout = try #require(
      AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 64))
    let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channelLayout: layout)
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    let buffer = try #require(
      AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4800))
    let channels = try #require(buffer.floatChannelData)
    buffer.frameLength = buffer.frameCapacity
    for i in 0..<64 {
      channels[i].update(repeating: i == 63 ? 0.625 : 0, count: 4800)
    }
    try file.write(from: buffer)
    file.close()
    let wave = try await WaveformReader.shared.read(url: url, duration: 0.1)
    #expect(abs(wave.peak(from: 0, to: 0.1) - 0.625) < 0.001)
  }

  @Test func macWaveformPreservesAACClockAndMovieOffsets() async throws {
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let aac = root.appendingPathExtension("m4a")
    let mov = root.appendingPathExtension("mov")
    defer {
      try? FileManager.default.removeItem(at: aac)
      try? FileManager.default.removeItem(at: mov)
    }
    try writeWaveformAAC(aac)
    let movie = try await MediaFixtures.movie()
    let audio = AVURLAsset(url: aac)
    let asset = AVMutableComposition()
    for type in [AVMediaType.video, .audio] {
      let source = type == .video ? movie.asset : audio
      let track = try #require(try await source.loadTracks(withMediaType: type).first)
      let output = try #require(
        asset.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid))
      let length = CMTime(value: type == .video ? 2 : 1, timescale: 1)
      try output.insertTimeRange(
        CMTimeRange(start: .zero, duration: length), of: track,
        at: type == .video ? .zero : CMTime(value: 1, timescale: 2))
    }
    let session = try #require(
      AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough))
    try await session.export(to: mov, as: .mov)
    for (url, start) in [(aac, 0.0), (mov, 0.5)] {
      let source = try await MediaSource.open(url)
      let wave = try await WaveformReader.shared.read(url: url, duration: source.duration)
      #expect(wave.peak(from: 0, to: start + 0.08) < 0.05)
      #expect(wave.peak(from: start + 0.11, to: start + 0.13) > 0.45)
      #expect(wave.peak(from: start + 0.87, to: start + 0.89) > 0.45)
      #expect(wave.peak(from: start + 0.92, to: source.duration) < 0.05)
      #expect(wave.peak(from: source.duration, to: source.duration + 1) == 0)
    }
  }

  @Test func macWaveformKeepsPCMEditsSeparatedBySilence() async throws {
    let movie = try await MediaFixtures.movie()
    let asset = AVMutableComposition()
    let input = try #require(try await movie.asset.loadTracks(withMediaType: .audio).first)
    let output = try #require(
      asset.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
    let time = { (tick: Int64) in CMTime(value: tick, timescale: 4) }
    for start: Int64 in [1, 5] {
      try output.insertTimeRange(
        CMTimeRange(start: time(start), duration: time(2)), of: input, at: time(start))
    }
    let mov = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
    defer { try? FileManager.default.removeItem(at: mov) }
    let session = try #require(
      AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough))
    try await session.export(to: mov, as: .mov)
    let source = try await MediaSource.open(mov)
    let wave = try await WaveformReader.shared.read(url: mov, duration: source.duration)
    #expect(wave.peak(from: 0, to: 0.2) == 0)
    #expect(wave.peak(from: 0.3, to: 0.7) > 0.2)
    #expect(wave.peak(from: 0.8, to: 1.2) == 0)
    #expect(wave.peak(from: 1.3, to: 1.7) > 0.2)
  }
#endif
