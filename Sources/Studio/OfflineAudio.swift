#if os(macOS)
  import AVFoundation

  /// Synchronous, single-consumer PCM stream. Neither file decoding nor sample
  /// rate conversion connects to the Mac's playback or recording hardware.
  final class OfflineAudio {
    private static let hz: Int32 = 48_000
    private let format: AVAudioFormat
    private let start: CMTime
    private let length: Int
    private var cursor = 0
    private var regions: ArraySlice<Region>
    private var active: [Decoder] = []

    private enum Failure: LocalizedError {
      case unsupported, incomplete
      var errorDescription: String? {
        switch self {
        case .unsupported:
          String(
            localized:
              "Couldn’t decode this audio offline. Convert it to WAV or AIFF and try again.")
        case .incomplete:
          String(localized: "The audio file ended before the edit finished.")
        }
      }
    }

    /// Source times refer to physical samples. Target times are on the
    /// movie clock and can contain leading or internal gaps.
    static func file(for track: AVAssetTrack) async throws -> MediaComposition.AudioFile {
      let (segments, descriptions) = try await track.load(.segments, .formatDescriptions)
      guard let description = descriptions.first,
        let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
        (1...64).contains(stream.mChannelsPerFrame),
        (1...768_000).contains(stream.mSampleRate)
      else { throw Failure.unsupported }
      var mappings = segments.compactMap { $0.isEmpty ? nil : $0.timeMapping }
      if segments.isEmpty {
        let time = try await track.load(.timeRange)
        mappings = [
          CMTimeMapping(source: CMTimeRange(start: .zero, duration: time.duration), target: time)
        ]
      }
      guard let end = mappings.map({ $0.source.end.seconds }).max(), end.isFinite else {
        throw Failure.unsupported
      }
      return .init(
        mappings: mappings, sampleRate: stream.mSampleRate, channels: stream.mChannelsPerFrame,
        end: end)
    }

    convenience init(mix: MediaComposition, range: CMTimeRange) throws {
      guard mix.audioMix != nil, let plan = mix.audioPlan else { throw Failure.unsupported }
      var regions: [Region] = []
      for key in plan.keys.sorted() {
        for edit in plan[key] ?? []
        where edit.gain > 0 && edit.target.intersection(range).duration > .zero {
          try Task.checkCancellation()
          guard let file = edit.audioFile else { throw Failure.unsupported }
          try Self.append(
            file, url: edit.source.url, edit: edit, range: range, to: &regions)
        }
      }
      try self.init(range: range, channels: 2, regions: regions)
    }

    /// AVAudioFile opens the first audio stream. Other selected tracks must
    /// be passed through to a single-track file on the same movie clock.
    convenience init(
      asset: AVURLAsset, track: AVAssetTrack, range: CMTimeRange, channels: Int, fileURL: URL? = nil
    ) async throws {
      let source =
        fileURL.map {
          AVURLAsset(url: $0, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        } ?? asset
      let tracks = try await source.loadTracks(withMediaType: .audio)
      guard let first = tracks.first,
        fileURL == nil ? first.trackID == track.trackID : tracks.count == 1
      else { throw Failure.unsupported }
      let file = try await Self.file(for: first)
      var regions: [Region] = []
      try Self.append(file, url: source.url, edit: nil, range: range, to: &regions)
      try self.init(range: range, channels: channels, regions: regions)
    }

    private init(range: CMTimeRange, channels: Int, regions: [Region]) throws {
      guard range.start.isNumeric, range.duration.isNumeric,
        (0...172_800).contains(range.duration.seconds), (1...64).contains(channels),
        let format = AVAudioFormat(
          commonFormat: .pcmFormatFloat32, sampleRate: Double(Self.hz),
          channels: AVAudioChannelCount(channels), interleaved: true)
      else { throw Failure.unsupported }
      self.format = format
      start = range.start
      length = Int(range.duration.convertScale(Self.hz, method: .roundHalfAwayFromZero).value)
      self.regions = regions.sorted { $0.frames.lowerBound < $1.frames.lowerBound }[...]
    }

    private struct Region {
      let url: URL
      let file: MediaComposition.AudioFile
      let frames: Range<Int>
      let source: CMTimeRange
      let edit: MediaComposer.Edit?
    }

    private static func append(
      _ file: MediaComposition.AudioFile, url: URL, edit: MediaComposer.Edit?,
      range: CMTimeRange, to regions: inout [Region]
    ) throws {
      let offset = edit.map { $0.target.start - $0.segment.timeMapping.source.start } ?? .zero
      let requested = edit.map { $0.target.intersection(range) } ?? range
      for mapping in file.mappings {
        let project = CMTimeRange(
          start: mapping.target.start + offset, duration: mapping.target.duration)
        let visible = project.intersection(requested)
        guard visible.isValid, !visible.isEmpty else { continue }
        guard mapping.source.start.isNumeric, mapping.source.duration == project.duration,
          visible.start.isNumeric, visible.end.isNumeric
        else { throw Failure.unsupported }
        // Choose the first sample on or after each half-open boundary. The
        // same boundary in adjacent edits must round to exactly the same tick.
        func index(_ time: CMTime) -> Int {
          Int((time - range.start).convertScale(hz, method: .roundTowardPositiveInfinity).value)
        }
        let first = index(visible.start)
        let last = index(visible.end)
        guard first < last else { continue }
        let sample = range.start + CMTime(value: Int64(first), timescale: hz)
        let source = mapping.source.start + (sample - project.start)
        let end = mapping.source.start + (visible.end - project.start)
        regions.append(
          Region(
            url: url, file: file, frames: first..<last,
            source: CMTimeRange(start: source, end: end), edit: edit))
      }
    }

    func next() throws -> CMSampleBuffer? {
      try Task.checkCancellation()
      guard cursor < length else { return nil }
      let n = min(4096, length - cursor)
      let frames = cursor..<(cursor + n)
      let time = start + CMTime(value: Int64(cursor), timescale: Self.hz)
      var samples = [Float](repeating: 0, count: n * Int(format.channelCount))
      for decoder in active {
        try Task.checkCancellation()
        try decoder.mix(frames, at: time, into: &samples)
      }
      active.removeAll { $0.region.frames.upperBound <= frames.upperBound }
      while let region = regions.first, region.frames.lowerBound < frames.upperBound {
        try Task.checkCancellation()
        let decoder = try Decoder(region, format: format)
        try decoder.mix(frames, at: time, into: &samples)
        if region.frames.upperBound > frames.upperBound { active.append(decoder) }
        regions.removeFirst()
      }
      var block: CMBlockBuffer?
      let bytes = samples.count * MemoryLayout<Float>.stride
      guard
        CMBlockBufferCreateWithMemoryBlock(
          allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes,
          blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
          offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: &block) == noErr,
        let block
      else { throw Failure.unsupported }
      let status = samples.withUnsafeBytes {
        CMBlockBufferReplaceDataBytes(
          with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes)
      }
      var sample: CMSampleBuffer?
      guard status == noErr,
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
          allocator: kCFAllocatorDefault, dataBuffer: block,
          formatDescription: format.formatDescription,
          sampleCount: n, presentationTimeStamp: time, packetDescriptions: nil,
          sampleBufferOut: &sample) == noErr, let sample
      else { throw Failure.unsupported }
      cursor += n
      return sample
    }

    /// Only overlapping regions keep decoders and DSP state open. A new
    /// converter at each cut keeps its resampling history inside that cut.
    private final class Decoder {
      let region: Region
      let file: AVAudioFile
      let limit: Int64
      let format: AVAudioFormat
      let converter: AVAudioConverter?
      let buffer: AVAudioPCMBuffer
      let processor: SoundProcessing?

      init(_ region: Region, format: AVAudioFormat) throws {
        self.region = region
        self.format = format
        let file = try AVAudioFile(
          forReading: region.url, commonFormat: .pcmFormatFloat32, interleaved: true)
        self.file = file
        let input = file.processingFormat
        let rate = input.sampleRate
        guard rate == region.file.sampleRate, input.channelCount == region.file.channels,
          let first = region.file.mappings.first, file.length > 0,
          let buffer = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: 8192)
        else { throw Failure.unsupported }
        self.buffer = buffer

        // Gapless audio files can already exclude priming samples while a
        // QuickTime container can expose the same samples before its edit.
        let origin = first.source.start.seconds
        let end = (Double(file.length) + 0.5) / rate
        let base =
          origin > 0 && region.file.end > end && region.file.end - origin <= end ? origin : 0
        func frame(_ t: CMTime) throws -> Int64 {
          let value = ((t.seconds - base) * rate).rounded()
          guard let frame = Int64(exactly: value), frame >= 0 else { throw Failure.unsupported }
          return frame
        }
        let position = try frame(region.source.start)
        limit = try frame(region.source.end)
        guard limit <= file.length + 1, position <= file.length else { throw Failure.incomplete }
        if position != 0 { file.framePosition = position }
        if rate == format.sampleRate && input.channelCount == format.channelCount {
          converter = nil
        } else {
          guard let converter = AVAudioConverter(from: input, to: format) else {
            throw Failure.unsupported
          }
          if input.channelCount == 1 && format.channelCount == 2 {
            converter.channelMap = [0, 0]
          } else if input.channelCount > format.channelCount && format.channelCount <= 2 {
            guard input.channelCount <= 2 || input.channelLayout != nil else {
              throw Failure.unsupported
            }
            converter.downmix = true
          } else if input.channelCount != format.channelCount {
            throw Failure.unsupported
          }
          self.converter = converter
        }
        if let edit = region.edit, let section = edit.processing,
          section.settings.active || edit.pan != 0
        {
          let dsp = SoundProcessing([section], pan: edit.pan)
          dsp.prepare(format.streamDescription.pointee)
          processor = dsp
        } else {
          processor = nil
        }
      }

      deinit { file.close() }

      private func read(_ into: AVAudioPCMBuffer, count: AVAudioFrameCount) throws {
        let request = min(Int64(count), max(0, limit - file.framePosition))
        if request > 0 {
          try file.read(into: into, frameCount: AVAudioFrameCount(request))
          guard into.frameLength == request else { throw Failure.incomplete }
        }
        // Supply silence for resampler look-ahead, never samples from the
        // next cut. Only the requested project interval reaches the mixer.
        if request < count {
          into.frameLength = count
          guard let data = into.floatChannelData?[0] else { throw Failure.unsupported }
          let stride = Int(into.format.channelCount)
          data.advanced(by: Int(request) * stride).update(
            repeating: 0, count: (Int(count) - Int(request)) * stride)
        }
      }

      private func decode(_ count: AVAudioFrameCount) throws -> AVAudioPCMBuffer {
        guard let converter else {
          try read(buffer, count: count)
          return buffer
        }
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else {
          throw Failure.unsupported
        }
        var failure: Error?
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { [self] packets, state in
          do {
            try read(buffer, count: min(packets, buffer.frameCapacity))
            state.pointee = .haveData
            return buffer
          } catch {
            failure = error
            state.pointee = .endOfStream
            return nil
          }
        }
        if let failure { throw failure }
        if let error { throw error }
        guard status == .haveData, output.frameLength == count else { throw Failure.incomplete }
        return output
      }

      func mix(_ frames: Range<Int>, at time: CMTime, into sum: inout [Float]) throws {
        let portion = frames.clamped(to: region.frames)
        guard !portion.isEmpty else { return }
        let offset = portion.lowerBound - frames.lowerBound
        let count = portion.count
        let data = try decode(AVAudioFrameCount(count))
        let begin = time + CMTime(value: Int64(offset), timescale: hz)
        processor?.process(
          data.mutableAudioBufferList, count: count,
          time: CMTimeRange(start: begin, duration: CMTime(value: Int64(count), timescale: hz)))
        guard let samples = data.floatChannelData?[0] else { throw Failure.unsupported }
        let channels = Int(format.channelCount)
        let edit = region.edit
        // Processed boosts already went through the limiter in SoundProcessing.
        let level = (edit?.gain ?? 1) / Float(edit?.processing?.boost ?? 1)
        let fadeIn = edit?.fadeIn.map { ($0.start.seconds, $0.duration.seconds) }
        let fadeOut = edit?.fadeOut.map { ($0.end.seconds, $0.duration.seconds) }
        let start = begin.seconds
        for i in 0..<count {
          let t = start + Double(i) / Double(hz)
          var gain = level
          if let (a, duration) = fadeIn { gain *= Float(min(1, max(0, (t - a) / duration))) }
          if let (b, duration) = fadeOut { gain *= Float(min(1, max(0, (b - t) / duration))) }
          for c in 0..<channels {
            let index = (i + offset) * channels + c
            sum[index] += gain * samples[i * channels + c]
            guard sum[index].isFinite else { throw Failure.unsupported }
          }
        }
      }
    }
  }
#endif
