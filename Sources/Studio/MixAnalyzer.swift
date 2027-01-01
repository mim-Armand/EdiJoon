import AVFoundation

struct MixMeasurement: Sendable {
  let loudness: Double?
  let peak: Double
  let voice: [Range<Double>]

  // Honor the sample-peak ceiling and the existing mixer's gain bounds.
  func suggestedGain(_ target: Double, current: Double) -> Double? {
    guard let loudness, peak > 0, current > 0 else { return nil }
    return min(2, current * pow(10, (target - loudness) / 20), current * 0.89125 / peak)
  }
}

private struct KWeight {
  // ITU-R BS.1770 prefilter and RLB stages for 48 kHz.
  private var shelf = SecondOrder(
    1.53512485958697, -2.69169618940638, 1.19839281085285, -1.69065929318241, 0.73248077421585)
  private var rolloff = SecondOrder(1, -2, 1, -1.99004745483398, 0.99007225036621)
  mutating func power(_ x: Double) -> Double {
    let value = rolloff.filter(shelf.filter(x))
    return value * value
  }
}

struct MixAnalyzerState {
  private var left = KWeight(), right = KWeight()
  private var peak = 0.0
  private var window = [Double](repeating: 0, count: 4)
  private var power = 0.0
  private var unweighted = 0.0
  private var gated = [Double]()
  private var windows = [Range<Double>]()
  private var tick = 0
  private var samples = 0
  private static let stride = 4800
  private static let minimum = pow(10.0, (-70 + 0.691) / 10)

  mutating func feed(_ l: Double, _ r: Double) {
    peak = max(peak, abs(l), abs(r))
    power += left.power(l) + right.power(r)
    unweighted += l * l + r * r
    samples += 1
    if samples == Self.stride { commit() }
  }

  private mutating func commit() {
    guard samples > 0 else { return }
    if unweighted / Double(samples) > 0.0001 {
      let t = Double(tick) / 10
      let start = windows.last.map { $0.upperBound >= t ? windows.removeLast().lowerBound : t } ?? t
      windows.append(start..<(Double(tick + 1) / 10))
    }
    window[tick % 4] = power / Double(samples)
    if tick >= 3 {
      let mean = window.reduce(0, +) / 4
      if mean > Self.minimum { gated.append(mean) }
    }
    tick += 1
    samples = 0
    power = 0
    unweighted = 0
  }
  mutating func finish() -> MixMeasurement {
    if tick < 4 {
      commit()
      let mean = window.reduce(0, +) / Double(max(1, tick))
      if gated.isEmpty && mean > Self.minimum { gated.append(mean) }
    } else if samples > 0 {
      // Partial windows cannot contribute a full 400 ms loudness block.
      let count = gated.count
      commit()
      if gated.count > count { gated.removeLast() }
    }
    let relative = gated.reduce(0, +) / Double(max(1, gated.count)) / 10
    var sum = 0.0
    var count = 0
    for energy in gated where energy > relative {
      sum += energy
      count += 1
    }
    let value = count == 0 ? nil : -0.691 + 10 * log10(sum / Double(count))
    return MixMeasurement(loudness: value, peak: peak, voice: windows)
  }
}

/// Video and native mixes share one AVAssetReader. The file mixer produces
/// timeline-stamped PCM itself, including when there is no video to read.
enum CompositionSamples {
  case native(AVAssetReaderOutput)
  #if os(macOS)
    case offline(OfflineAudio)
  #endif

  static func audio(
    _ mix: MediaComposition, tracks: [AVAssetTrack], range: CMTimeRange, sampleRate: Int? = 48_000
  ) throws -> Self {
    #if os(macOS)
      if PreviewOutput.requiresOfflineAudio {
        return .offline(try OfflineAudio(mix: mix, range: range))
      }
    #endif
    var settings: [String: Any] = [
      AVFormatIDKey: kAudioFormatLinearPCM, AVNumberOfChannelsKey: 2,
      AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
      AVLinearPCMIsNonInterleaved: false,
    ]
    if let sampleRate { settings[AVSampleRateKey] = sampleRate }
    let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
    output.audioMix = mix.audioMix
    return .native(output)
  }

  static func reader(
    for sources: [Self], asset: AVAsset, range: CMTimeRange, failure: Error
  ) throws -> AVAssetReader? {
    let outputs = sources.compactMap { source -> AVAssetReaderOutput? in
      switch source {
      case .native(let output): return output
      #if os(macOS)
        case .offline: return nil
      #endif
      }
    }
    guard !outputs.isEmpty else { return nil }
    let reader = try AVAssetReader(asset: asset)
    reader.timeRange = range
    for output in outputs {
      guard reader.canAdd(output) else { throw failure }
      output.alwaysCopiesSampleData = false
      reader.add(output)
    }
    return reader
  }

  func next() throws -> CMSampleBuffer? {
    switch self {
    case .native(let output): return output.copyNextSampleBuffer()
    #if os(macOS)
      case .offline(let audio): return try audio.next()
    #endif
    }
  }
}

actor MixAnalyzer {
  private nonisolated let queue = DispatchSerialQueue(
    label: "EdiJoon.mix.analysis", qos: .userInitiated)
  nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
  func analyze(
    _ clips: [Clip], range: Range<Double>? = nil,
    progress: @escaping @Sendable (Double) async -> Void = { _ in }
  ) async throws -> MixMeasurement {
    defer { withExtendedLifetime(clips) {} }
    let built = try await MediaComposer().build(clips, audioOnly: true)
    let tracks = try await built.asset.loadTracks(withMediaType: .audio)
    let total = try await built.asset.load(.duration)
    let start = CMTime(seconds: range?.lowerBound ?? 0, preferredTimescale: 48000)
    let end = min(
      total, CMTime(seconds: range?.upperBound ?? total.seconds, preferredTimescale: 48000))
    guard end > start else { throw CocoaError(.fileReadCorruptFile) }
    let interval = CMTimeRange(start: start, end: end)
    let output = try CompositionSamples.audio(built, tracks: tracks, range: interval)
    let reader = try CompositionSamples.reader(
      for: [output], asset: built.asset, range: interval, failure: CocoaError(.fileReadUnknown))
    if let reader, !reader.startReading() { throw reader.error ?? CocoaError(.fileReadUnknown) }
    defer { if let reader, reader.status == .reading { reader.cancelReading() } }
    var state = MixAnalyzerState()
    var completed = 0
    var last = ContinuousClock.now
    while true {
      try Task.checkCancellation()
      let more = try autoreleasepool {
        guard let sample = try output.next() else { return false }
        let pts = sample.presentationTimeStamp
        guard pts.isNumeric else { throw CocoaError(.fileReadCorruptFile) }
        let offset = Int(((pts - start).seconds * 48000).rounded())
        guard offset < 86401 * 48000 else { throw CocoaError(.fileReadCorruptFile) }
        while completed < offset {
          if completed % 48000 == 0 { try Task.checkCancellation() }
          state.feed(0, 0)
          completed += 1
        }
        try sample.withAudioBufferList(flags: .audioBufferListAssure16ByteAlignment) { buffers, _ in
          guard buffers.count == 1, buffers[0].mNumberChannels == 2,
            let data = buffers[0].mData, Int(buffers[0].mDataByteSize) / 8 >= sample.numSamples
          else { throw CocoaError(.fileReadCorruptFile) }
          let samples = data.assumingMemoryBound(to: Float.self)
          var i = max(0, completed - offset)
          while i < sample.numSamples {
            state.feed(Double(samples[2 * i]), Double(samples[2 * i + 1]))
            i += 1
            completed += 1
          }
        }
        return true
      }
      if !more { break }
      if last.duration(to: .now) > .milliseconds(140) {
        await progress(min(1, Double(completed) / 48000 / (end - start).seconds))
        last = .now
      }
    }
    if let reader, reader.status != .completed { throw reader.error ?? CocoaError(.fileReadUnknown) }
    return state.finish()
  }
}
