import AVFoundation
import CutCore
import Observation

/// Shared by every trim and copy of a source. Keep decoding independent of
/// lane visibility so scrolling, collapsing tracks or changing views is cheap.
@Observable final class Waveform {
  private(set) var envelope: AudioEnvelope?
  private(set) var failed = false
  @ObservationIgnored private var work: Task<Void, Never>?

  @discardableResult
  @MainActor func start(_ source: MediaSource) -> Task<Void, Never>? {
    guard source.hasAudio, !source.isOffline, work == nil else { return work }
    let url = source.url
    let duration = source.duration
    let key = source.previewID
    work = Task(priority: .utility) { [weak self] in
      do {
        if let key, let envelope = await MediaPreviewCache.shared.envelope(key, duration: duration)
        {
          try Task.checkCancellation()
          self?.envelope = envelope
          return
        }
        let result = try await WaveformReader.shared.read(url: url, duration: duration)
        try Task.checkCancellation()
        self?.envelope = result
        if let key { await MediaPreviewCache.shared.save(result, key: key) }
      } catch {
        if Task.isCancelled { self?.work = nil } else { self?.failed = true }
      }
    }
    return work
  }

  deinit { work?.cancel() }
}

/// A peak pyramid preserves transients at every zoom level. Each layer
/// holds the maximum over pairs from the previous one. At 120 bins/second
/// the full pyramid costs at most 2 MiB per source, including long recordings.
struct AudioEnvelope: Sendable {
  static let maxBins = 1 << 18
  let binsPerSecond: Double
  private let levels: [[Float]]
  var rawPeaks: Data { levels[0].withUnsafeBytes { Data($0) } }
  var cachedBytes: Int { levels.reduce(0) { $0 + $1.count * MemoryLayout<Float>.stride } }

  init(peaks: [Float], binsPerSecond: Double) {
    self.binsPerSecond = binsPerSecond
    var pyramid = [peaks]
    while let row = pyramid.last, row.count > 1 {
      var next: [Float] = []
      next.reserveCapacity((row.count + 1) / 2)
      for i in stride(from: 0, to: row.count, by: 2) {
        next.append(max(row[i], row[min(i + 1, row.count - 1)]))
      }
      pyramid.append(next)
    }
    levels = pyramid
  }

  /// Half-open source interval in seconds. Only the two boundary bins
  /// need to be inspected at each level, regardless of project duration.
  func peak(from start: Double, to end: Double) -> Double {
    guard end > start, end > 0, start.isFinite, end.isFinite else { return 0 }
    let count = Double(levels[0].count)
    var low = Int(min(count, max(0, start * binsPerSecond)))
    var high = Int(min(count, ceil(end * binsPerSecond)))
    var result: Float = 0
    var level = 0
    while low < high {
      if low % 2 == 1 {
        result = max(result, levels[level][low])
        low += 1
      }
      if high % 2 == 1 {
        high -= 1
        result = max(result, levels[level][high])
      }
      low /= 2
      high /= 2
      level += 1
    }
    return Double(result)
  }
}

/// AVAssetReader's sample loop is blocking. A dedicated serial executor
/// confines it to one utility worker across all imported files.
actor WaveformReader {
  static let shared = WaveformReader()
  private nonisolated let queue = DispatchSerialQueue(label: "EdiJoon.waveforms", qos: .utility)
  nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

  enum Failure: Error { case noAudio, unsupportedPCM, unreadable }

  func read(url: URL, duration: Double) async throws -> AudioEnvelope {
    try Task.checkCancellation()
    guard duration.isFinite, duration > 0 else { throw Failure.unreadable }
    let asset = AVURLAsset(url: url)
    guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
      throw Failure.noAudio
    }
    try Task.checkCancellation()
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(
      track: track,
      outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsNonInterleaved: false,
        AVLinearPCMIsBigEndianKey: false,
      ])
    output.alwaysCopiesSampleData = false
    guard reader.canAdd(output) else { throw Failure.unsupportedPCM }
    reader.add(output)
    guard reader.startReading() else { throw reader.error ?? Failure.unreadable }
    defer { if reader.status == .reading { reader.cancelReading() } }

    let count = max(1, Int(min(Double(AudioEnvelope.maxBins), ceil(duration * 120))))
    let rate = min(120, Double(count) / duration)
    var peaks = [Float](repeating: 0, count: count)
    var hasSamples = false
    while true {
      try Task.checkCancellation()
      let more = try autoreleasepool {
        guard let sample = output.copyNextSampleBuffer() else { return false }
        let time = sample.presentationTimeStamp.seconds
        let frames = sample.numSamples
        guard frames > 0 else { return true }
        guard time.isFinite, let format = sample.formatDescription,
          let stream = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
          stream.mSampleRate > 0
        else { throw Failure.unsupportedPCM }
        try sample.withAudioBufferList(flags: .audioBufferListAssure16ByteAlignment) { buffers, _ in
          guard buffers.count == 1, let data = buffers[0].mData else {
            throw Failure.unsupportedPCM
          }
          let channels = Int(buffers[0].mNumberChannels)
          guard channels > 0, frames <= Int(buffers[0].mDataByteSize) / 4 / channels
          else { throw Failure.unsupportedPCM }
          EJAccumulateAudioPeaks(
            data.assumingMemoryBound(to: Float.self), frames, channels, time, stream.mSampleRate,
            rate, &peaks, count)
        }
        hasSamples = true
        return true
      }
      if !more { break }
    }
    guard reader.status == .completed, hasSamples else { throw reader.error ?? Failure.unreadable }
    try Task.checkCancellation()
    return AudioEnvelope(peaks: peaks, binsPerSecond: rate)
  }
}
