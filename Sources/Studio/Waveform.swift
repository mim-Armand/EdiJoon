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
    failed = false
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

/// The sample loop is blocking. A dedicated serial executor
/// confines it to one utility worker across all imported files.
actor WaveformReader {
  static let shared = WaveformReader()
  private nonisolated let queue = DispatchSerialQueue(label: "EdiJoon.waveforms", qos: .utility)
  nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

  enum Failure: Error { case noAudio, unsupportedPCM, unreadable }

  func read(url: URL, duration: Double) async throws -> AudioEnvelope {
    try Task.checkCancellation()
    guard duration.isFinite, duration > 0 else { throw Failure.unreadable }
    #if os(macOS)
      let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    #else
      let asset = AVURLAsset(url: url)
    #endif
    guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
      throw Failure.noAudio
    }
    try Task.checkCancellation()
    let count = max(1, Int(min(Double(AudioEnvelope.maxBins), ceil(duration * 120))))
    let rate = min(120, Double(count) / duration)
    var peaks = [Float](repeating: 0, count: count)
    #if os(macOS)
      do {
        try await readFile(url, track: track, rate: rate, peaks: &peaks)
      } catch {
        try Task.checkCancellation()
        // Discard partial peaks before retrying. Avoid a duplex queue if the
        // container needs to be unpacked while permission is undecided.
        peaks = [Float](repeating: 0, count: count)
        if PreviewOutput.requiresOfflineAudio {
          let file = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString + ".mov")
          defer { try? FileManager.default.removeItem(at: file) }
          try await OfflineAudio.isolate(track, to: file)
          let audio = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
          guard let isolated = try await audio.loadTracks(withMediaType: .audio).first else {
            throw Failure.noAudio
          }
          try await readFile(file, track: isolated, rate: rate, peaks: &peaks)
        } else {
          try readTrack(asset, track: track, rate: rate, peaks: &peaks)
        }
      }
    #else
      try readTrack(asset, track: track, rate: rate, peaks: &peaks)
    #endif
    try Task.checkCancellation()
    return AudioEnvelope(peaks: peaks, binsPerSecond: rate)
  }

  #if os(macOS)
    /// Converting an AVAssetReader output to PCM can open the Mac's duplex
    /// audio device. File decoding keeps background analysis offline.
    private func readFile(
      _ url: URL, track: AVAssetTrack, rate: Double, peaks: inout [Float]
    ) async throws {
      let segments = (try? await track.load(.segments)) ?? []
      var edits = segments.compactMap { $0.isEmpty ? nil : $0.timeMapping }
      if segments.isEmpty {
        let range = try await track.load(.timeRange)
        edits = [
          CMTimeMapping(
            source: CMTimeRange(start: .zero, duration: range.duration), target: range)
        ]
      }
      guard let first = edits.first else { throw Failure.noAudio }
      try Task.checkCancellation()
      let file = try AVAudioFile(
        forReading: url, commonFormat: .pcmFormatFloat32, interleaved: true)
      defer { file.close() }
      let format = file.processingFormat
      let hz = format.sampleRate
      let channels = Int(format.channelCount)
      let length = file.length
      guard (1...768_000).contains(hz), (1...64).contains(channels), length > 0,
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192)
      else { throw Failure.unsupportedPCM }

      // A gapless M4A reader already omits AAC priming. A QuickTime reader
      // can expose the same leading frames. Only subtract the edit's source
      // origin when the presented span fits but the raw end exceeds the file.
      let last = edits.lazy.map { $0.source.end.seconds }.max() ?? 0
      let origin = first.source.start.seconds
      let fileEnd = (Double(length) + 0.5) / hz
      let base = origin > 0 && last > fileEnd && last - origin <= fileEnd ? origin : 0
      func frame(_ seconds: Double) -> Int64 {
        let value = (max(0, seconds) * hz).rounded()
        return value >= Double(length) ? length : Int64(value)
      }
      // Map physical samples onto the movie clock so leading gaps, trims
      // and breaks between edits stay aligned with the picture.
      var hasSamples = false
      let count = peaks.count
      for edit in edits {
        try Task.checkCancellation()
        let start = edit.source.start.seconds - base
        let end = edit.source.end.seconds - base
        let time = edit.target.start.seconds
        let speed = edit.source.duration.seconds / edit.target.duration.seconds
        guard start.isFinite, end.isFinite, end > start, time.isFinite, speed.isFinite, speed > 0
        else { throw Failure.unreadable }
        var position = frame(start)
        let limit = frame(end)
        guard limit > position else { continue }
        if file.framePosition != position { file.framePosition = position }
        while position < limit {
          try Task.checkCancellation()
          let request = min(Int64(buffer.frameCapacity), limit - position)
          try file.read(into: buffer, frameCount: AVAudioFrameCount(request))
          let frames = Int(buffer.frameLength)
          // Variable bit rate files can end before their estimated length.
          if frames == 0 && hasSamples { break }
          guard frames > 0, let samples = buffer.floatChannelData?[0] else {
            throw Failure.unreadable
          }
          let timestamp = time + (Double(position) / hz - start) / speed
          EJAccumulateAudioPeaks(
            samples, frames, channels, timestamp, hz * speed, rate, &peaks, count)
          position += Int64(frames)
          hasSamples = true
        }
      }
      guard hasSamples else { throw Failure.unreadable }
    }
  #endif
  private func readTrack(
    _ asset: AVURLAsset, track: AVAssetTrack, rate: Double, peaks: inout [Float]
  ) throws {
    let count = peaks.count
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
        try sample.withAudioBufferList(flags: .audioBufferListAssure16ByteAlignment) {
          buffers, _ in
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
    guard reader.status == .completed, hasSamples else {
      throw reader.error ?? Failure.unreadable
    }
  }
}
