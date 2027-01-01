import AVFoundation

struct AudioPeak: Equatable, Sendable {
  var left: Float = 0
  var right: Float = 0
  var louder: Float { max(left, right) }
  func merging(_ other: Self) -> Self {
    Self(left: max(left, other.left), right: max(right, other.right))
  }
}

struct MeterWindow: Sendable {
  static let binsPerSecond = 30
  static let master = -1
  let key: Studio.PlaybackKey
  let start: Int
  let readings: [Int: [AudioPeak]]

  func levels(at bin: Int) -> [Int: AudioPeak] {
    let index = bin - start
    return readings.mapValues { $0.indices.contains(index) ? $0[index] : AudioPeak() }
  }
}

/// Decode short, overlapping windows on a dedicated queue, only while the
/// mixer is open. Measure each lane and the actual stereo mix independently
/// so gain ramps, phase cancellation and channel balance are represented.
actor MeterReader {
  private nonisolated let queue = DispatchSerialQueue(label: "EdiJoon.meters", qos: .utility)
  nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
  private var key: Studio.PlaybackKey?
  private var mixes: [Int: MediaComposition] = [:]
  private let composer = MediaComposer()

  func read(_ clips: [Clip], key: Studio.PlaybackKey, start: Int) async throws -> MeterWindow {
    if self.key != key {
      mixes.removeAll()
      self.key = key
    }
    let first = CMTime(value: Int64(start), timescale: CMTimeScale(MeterWindow.binsPerSecond))
    let recordings = clips.filter {
      $0.hasAudio && $0.media?.isOffline == false && !$0.audioFrames.isEmpty
    }
    var tracks = Dictionary(grouping: recordings, by: \.layer)
    if !recordings.isEmpty { tracks[MeterWindow.master] = recordings }
    var readings: [Int: [AudioPeak]] = [:]
    for channel in tracks.keys.sorted() {
      try Task.checkCancellation()
      guard let shots = tracks[channel] else { continue }
      if channel != MeterWindow.master, tracks.count == 2 {
        readings[channel] = readings[MeterWindow.master]
        continue
      }
      guard
        shots.contains(where: {
          Double($0.end) / $0.rate.fps > first.seconds
            && Double($0.position) / $0.rate.fps < first.seconds + 3
        })
      else { continue }
      if mixes[channel] == nil {
        let built = try await composer.build(shots, audioOnly: true)
        try Task.checkCancellation()
        guard key == self.key else { throw CancellationError() }
        mixes[channel] = built
      }
      guard let mix = mixes[channel] else { continue }
      readings[channel] = try await samples(in: mix, start: first)
      guard key == self.key else { throw CancellationError() }
    }
    return MeterWindow(key: key, start: start, readings: readings)
  }

  private func samples(in mix: MediaComposition, start: CMTime) async throws -> [AudioPeak] {
    let tracks = try await mix.asset.loadTracks(withMediaType: .audio)
    let duration = try await mix.asset.load(.duration)
    guard start < duration else { return [] }
    try Task.checkCancellation()
    let reader = try AVAssetReader(asset: mix.asset)
    reader.timeRange = CMTimeRange(
      start: start, end: min(duration, start + CMTime(value: 3, timescale: 1)))
    let output = AVAssetReaderAudioMixOutput(
      audioTracks: tracks,
      audioSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVNumberOfChannelsKey: 2, AVSampleRateKey: 48_000,
        AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
      ])
    output.audioMix = mix.audioMix
    output.alwaysCopiesSampleData = false
    guard reader.canAdd(output) else { throw CocoaError(.fileReadCorruptFile) }
    reader.add(output)
    #if os(macOS)
      try MacPreviewOutput.checkProcessing()
    #endif
    guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
    defer { if reader.status == .reading { reader.cancelReading() } }

    var bins = [AudioPeak](repeating: .init(), count: 3 * MeterWindow.binsPerSecond)
    let stride = 48_000 / MeterWindow.binsPerSecond
    while true {
      try Task.checkCancellation()
      let more = try autoreleasepool {
        guard let sample = output.copyNextSampleBuffer() else { return false }
        let pts = sample.presentationTimeStamp - start
        guard pts.isNumeric else { throw CocoaError(.fileReadCorruptFile) }
        let offset = Int(pts.convertScale(48_000, method: .roundHalfAwayFromZero).value)
        try sample.withAudioBufferList(flags: .audioBufferListAssure16ByteAlignment) { buffers, _ in
          guard buffers.count == 1, buffers[0].mNumberChannels == 2,
            let data = buffers[0].mData, Int(buffers[0].mDataByteSize) / 8 >= sample.numSamples
          else { throw CocoaError(.fileReadCorruptFile) }
          let samples = data.assumingMemoryBound(to: Float.self)
          var i = max(0, -offset)
          while i < sample.numSamples {
            let index = (offset + i) / stride
            guard bins.indices.contains(index) else { break }
            let end = min(sample.numSamples, (index + 1) * stride - offset)
            var peak = bins[index]
            while i < end {
              peak.left = max(peak.left, abs(samples[i * 2]))
              peak.right = max(peak.right, abs(samples[i * 2 + 1]))
              i += 1
            }
            bins[index] = peak
          }
        }
        return true
      }
      if !more { break }
    }
    guard reader.status == .completed else {
      throw reader.error ?? CocoaError(.fileReadCorruptFile)
    }
    return bins
  }
}
