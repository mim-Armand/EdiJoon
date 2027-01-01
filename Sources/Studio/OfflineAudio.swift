#if os(macOS)
  import AVFoundation

  /// Synchronous, single-consumer PCM stream. Neither file decoding nor sample
  /// rate conversion connects to the Mac's playback or recording hardware.
  final class OfflineAudio {
    /// Keep encoded packets and their timestamps, including any leading
    /// silence. AVAudioFile can't select a track in a multi-stream file.
    static func isolate(_ track: AVAssetTrack, to file: URL, range: CMTimeRange? = nil) async throws
    {
      let asset = AVMutableComposition()
      guard
        let audio = asset.addMutableTrack(
          withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
      else { throw ImportError.unsupported }
      let extent = try await track.load(.timeRange)
      let time = range?.intersection(extent) ?? extent
      try audio.insertTimeRange(time, of: track, at: time.start)
      guard
        let session = AVAssetExportSession(
          asset: asset, presetName: AVAssetExportPresetPassthrough)
      else { throw ImportError.unsupported }
      try await session.export(to: file, as: .mov)
    }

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

    convenience init(silence range: CMTimeRange, channels: Int) throws {
      try self.init(range: range, channels: channels, regions: [])
    }

    private init(range: CMTimeRange, channels: Int, regions: [Region]) throws {
      guard range.start.isNumeric, range.duration.isNumeric,
        (0...172_800).contains(range.duration.seconds), (1...64).contains(channels)
      else { throw Failure.unsupported }
      if channels > 2 {
        // For channel extraction, the caller indexes the original microphone
        // order. The channel-count initializer only supports mono and stereo.
        guard
          let layout = AVAudioChannelLayout(
            layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels))
        else { throw Failure.unsupported }
        format = AVAudioFormat(
          commonFormat: .pcmFormatFloat32, sampleRate: Double(Self.hz), interleaved: true,
          channelLayout: layout)
      } else {
        guard
          let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: Double(Self.hz),
            channels: AVAudioChannelCount(channels), interleaved: true)
        else { throw Failure.unsupported }
        self.format = format
      }
      start = range.start
      length = Int(range.duration.convertScale(Self.hz, method: .roundHalfAwayFromZero).value)
      self.regions = regions.sorted { $0.frames.lowerBound < $1.frames.lowerBound }[...]
    }

    private struct Region {
      let url: URL
      let file: MediaComposition.AudioFile
      let frames: Range<Int>
      let source: CMTimeRange
      let movieOffset: CMTime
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
            source: CMTimeRange(start: source, end: end),
            movieOffset: mapping.target.start - mapping.source.start, edit: edit))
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
      private var remainder: AVAudioPCMBuffer?
      let folded: AVAudioPCMBuffer?
      let processor: SoundProcessing?
      private var muted: ArraySlice<Range<Int64>> = []

      private static func discrete(_ layout: AVAudioChannelLayout?) -> Bool {
        guard let layout else { return true }
        switch layout.layoutTag & 0xffff_0000 {
        case kAudioChannelLayoutTag_DiscreteInOrder, kAudioChannelLayoutTag_Unknown: return true
        case kAudioChannelLayoutTag_UseChannelDescriptions:
          return AudioChannelLayout.UnsafePointer(layout.layout).allSatisfy {
            let label = $0.mChannelLabel
            return label == kAudioChannelLabel_Unknown || label == kAudioChannelLabel_Discrete
              || (kAudioChannelLabel_Discrete_0...kAudioChannelLabel_Discrete_65535).contains(label)
          }
        default: return false
        }
      }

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
        // In a raw source extraction there is no timeline processing mask.
        // Keep the first sample before a fractional cut out of the file.
        let position: Int64
        if region.edit == nil {
          let tick = (region.source.start.seconds - base) * rate
          guard let first = Int64(exactly: (tick - 1e-6).rounded(.up)), first >= 0 else {
            throw Failure.unsupported
          }
          position = first
        } else {
          position = try frame(region.source.start)
        }
        let stop = try frame(region.source.end)
        guard stop <= file.length + 1, position <= file.length else { throw Failure.incomplete }
        // The movie clock can round a final boundary one sample past EOF.
        // Pad that sample in read() instead of asking the file to supply it.
        limit = min(stop, file.length)
        if position != 0 { file.framePosition = position }
        if input.channelCount > 2, format.channelCount <= 2, Self.discrete(input.channelLayout) {
          guard
            let reduced = AVAudioFormat(
              commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: format.channelCount,
              interleaved: true),
            let folded = AVAudioPCMBuffer(pcmFormat: reduced, frameCapacity: buffer.frameCapacity)
          else { throw Failure.unsupported }
          self.folded = folded
        } else {
          folded = nil
        }
        let decoded = folded?.format ?? input
        if rate == format.sampleRate && decoded.channelCount == format.channelCount {
          converter = nil
        } else {
          guard let converter = AVAudioConverter(from: decoded, to: format) else {
            throw Failure.unsupported
          }
          if decoded.channelCount == 1 && format.channelCount == 2 {
            converter.channelMap = [0, 0]
          } else if decoded.channelCount > format.channelCount && format.channelCount <= 2 {
            converter.downmix = true
          } else if decoded.channelCount != format.channelCount {
            throw Failure.unsupported
          } else if format.channelCount > 2 {
            converter.channelMap = (0..<format.channelCount).map { NSNumber(value: $0) }
          }
          self.converter = converter
        }
        if let edit = region.edit, let section = edit.processing,
          section.settings.active || edit.pan != 0
        {
          let dsp = SoundProcessing([section], pan: edit.pan)
          dsp.prepare(format.streamDescription.pointee)
          processor = dsp
          // Fractional frame boundaries can shift a sample even at 48 kHz.
          try mask(section.settings, from: position, movieStart: region.movieOffset.seconds + base)
        } else {
          processor = nil
        }
      }

      deinit { file.close() }

      // SoundProcessing zeros exact output intervals. Also exclude private
      // samples from the resampler's look-ahead and history on the file clock.
      private func mask(_ settings: CreatorAudioSettings, from first: Int64, movieStart: Double)
        throws
      {
        func edge(_ time: Double) throws -> Int64 {
          let tick = (time - movieStart) * region.file.sampleRate
          guard let sample = Int64(exactly: (tick - 1e-6).rounded(.up)) else {
            throw Failure.unsupported
          }
          return min(limit, max(first, sample))
        }
        let lower = try settings.precision?.lower.map(edge) ?? first
        let upper = try settings.precision?.upper.map(edge) ?? limit
        if first < lower { muted.append(first..<lower) }
        for range in settings.redactedRanges {
          let start = max(lower, try edge(range.lowerBound))
          let end = min(upper, try edge(range.upperBound))
          if start < end { muted.append(start..<end) }
        }
        if upper < limit { muted.append(upper..<limit) }
      }

      private func read(_ count: AVAudioFrameCount) throws -> AVAudioPCMBuffer {
        let position = file.framePosition
        let request = min(Int64(count), max(0, limit - position))
        guard let data = buffer.floatChannelData?[0] else { throw Failure.unsupported }
        let channels = Int(buffer.format.channelCount)
        if request > 0 {
          try file.read(into: buffer, frameCount: AVAudioFrameCount(request))
          var filled = Int(buffer.frameLength)
          // A decoder may return a short block well before EOF, especially
          // with multichannel PCM. Keep the converter's input contiguous.
          while filled < request {
            try Task.checkCancellation()
            guard filled > 0 else { throw Failure.incomplete }
            if remainder == nil {
              remainder = AVAudioPCMBuffer(
                pcmFormat: buffer.format, frameCapacity: buffer.frameCapacity)
            }
            guard let remainder, let extra = remainder.floatChannelData?[0] else {
              throw Failure.unsupported
            }
            try file.read(into: remainder, frameCount: AVAudioFrameCount(request) - UInt32(filled))
            let frames = Int(remainder.frameLength)
            guard frames > 0 else { throw Failure.incomplete }
            data.advanced(by: filled * channels).update(from: extra, count: frames * channels)
            filled += frames
          }
        }
        buffer.frameLength = count
        let end = position + request
        while let range = muted.first, range.lowerBound < end {
          let overlap = range.clamped(to: position..<end)
          if !overlap.isEmpty {
            data.advanced(by: Int(overlap.lowerBound - position) * channels).update(
              repeating: 0, count: overlap.count * channels)
          }
          if range.upperBound > end { break }
          muted.removeFirst()
        }
        // Supply silence for resampler look-ahead, never samples from the
        // next cut. Only the requested project interval reaches the mixer.
        if request < count {
          data.advanced(by: Int(request) * channels).update(
            repeating: 0, count: (Int(count) - Int(request)) * channels)
        }
        guard let folded else { return buffer }
        // Discrete microphones have no speaker roles for a matrix downmix.
        // Average successive pairs by side so later inputs are audible too.
        folded.frameLength = count
        guard let samples = folded.floatChannelData?[0] else { throw Failure.unsupported }
        let sides = Int(folded.format.channelCount)
        for i in 0..<Int(count) {
          for side in 0..<sides {
            var sum: Float = 0
            for c in stride(from: side, to: channels, by: sides) {
              sum += data[i * channels + c]
            }
            samples[i * sides + side] = sum / Float((channels + sides - 1 - side) / sides)
          }
        }
        return folded
      }

      private func decode(_ count: AVAudioFrameCount) throws -> AVAudioPCMBuffer {
        guard let converter else { return try read(count) }
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else {
          throw Failure.unsupported
        }
        var failure: Error?
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { [self] packets, state in
          do {
            let input = try read(min(packets, buffer.frameCapacity))
            state.pointee = .haveData
            return input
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
