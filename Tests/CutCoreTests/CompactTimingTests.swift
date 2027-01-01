#if os(macOS)
  import AVFoundation
  import Testing

  @testable import StudioApp

  extension CompactMovieTests {
    @Test func compactAlphaMovieKeepsIndependentMonoAndStereoTracks() async throws {
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: folder) }
      let camera = folder.appendingPathComponent("Camera.mov")
      let stereo = folder.appendingPathComponent("Stereo.wav")
      let original = folder.appendingPathComponent("Multitrack.mov")
      let trimmed = folder.appendingPathComponent("Trimmed.mov")
      try await CompactAlphaFixture.write(to: camera, codec: .proRes4444)

      // A stereo bed only on the right, distinguishable from the camera's mono mic.
      let bed = try AVAudioFile(
        forWriting: stereo,
        settings: [
          AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
          AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
          AVLinearPCMIsBigEndianKey: false,
        ])
      let pcm = try #require(
        AVAudioPCMBuffer(pcmFormat: bed.processingFormat, frameCapacity: 48_000))
      pcm.frameLength = pcm.frameCapacity
      let data = try #require(pcm.floatChannelData)
      data[0].update(repeating: 0, count: 48_000)
      for i in 0..<48_000 {
        data[1][i] = 0.5 * Float(sin(2 * Double.pi * 880 * Double(i) / 48_000))
      }
      try bed.write(from: pcm)
      bed.close()

      let source = AVURLAsset(url: camera)
      let rate = FrameRate.standard
      let composition = AVMutableComposition()
      let parts: [(AVAsset, AVMediaType, Range<Int>)] = [
        (source, .video, 0..<30), (source, .audio, 2..<18),
        (AVURLAsset(url: stereo), .audio, 11..<27),
      ]
      for (asset, type, span) in parts {
        let input = try #require(try await asset.loadTracks(withMediaType: type).first)
        let output = try #require(
          composition.addMutableTrack(
            withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid))
        let range = CMTimeRange(start: rate.time(span.lowerBound), end: rate.time(span.upperBound))
        try output.insertTimeRange(range, of: input, at: range.start)
      }
      let writer = try #require(
        AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
      try await writer.export(to: original, as: .mov)
      let movie = try await MediaSource.open(original)
      try #require(try await movie.asset.loadTracks(withMediaType: .audio).count == 2)
      try await CompactPlan.trimOnMac(
        movie, frames: 5..<24, rate: rate, to: trimmed, offlineAudio: true)

      let copy = try await MediaSource.open(trimmed)
      #expect(copy.frames == 19)
      let tracks = try await copy.asset.loadTracks(withMediaType: .audio)
      try #require(tracks.count == 2)
      for (i, expected) in [0..<13, 6..<19].enumerated() {
        let format = try #require(try await tracks[i].load(.formatDescriptions).first)
        let stream = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(format))
        #expect(stream.pointee.mChannelsPerFrame == i + 1)
        let time = try await MediaSource.audioExtent(of: tracks[i])
        #expect(abs(time.start.seconds - rate.time(expected.lowerBound).seconds) < 0.0001)
        #expect(abs(time.end.seconds - rate.time(expected.upperBound).seconds) < 0.0001)
      }
      let isolated = folder.appendingPathComponent("Bed.mov")
      try await OfflineAudio.isolate(tracks[1], to: isolated)
      let audio = try AVAudioFile(forReading: isolated)
      defer { audio.close() }
      try #require(audio.processingFormat.channelCount == 2)
      let decoded = try #require(
        AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 8192))
      var peaks = [Float.zero, Float.zero]
      while audio.framePosition < audio.length {
        try audio.read(into: decoded)
        guard decoded.frameLength > 0 else { break }
        let samples = try #require(decoded.floatChannelData)
        for c in 0..<2 {
          for frame in 0..<Int(decoded.frameLength) {
            peaks[c] = max(peaks[c], abs(samples[c][frame]))
          }
        }
      }
      #expect(peaks[0] < 0.02 && peaks[1] > 0.4)
    }

    @Test func compactAlphaMoviePreservesDelayedSoundAndSilentCuts() async throws {
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: folder) }
      let original = folder.appendingPathComponent("Original.mov")
      let delayed = folder.appendingPathComponent("Delayed.mov")
      let package = folder.appendingPathComponent("Trimmed.edijoonbundle")
      try await CompactAlphaFixture.write(to: original, codec: .proRes4444)

      // A 30-frame movie with a microphone active only on frames 10..<20.
      let rate = FrameRate.standard
      let source = AVURLAsset(url: original)
      let composition = AVMutableComposition()
      for type in [AVMediaType.video, .audio] {
        let input = try #require(try await source.loadTracks(withMediaType: type).first)
        let output = try #require(
          composition.addMutableTrack(
            withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid))
        let span = type == .audio ? 10..<20 : 0..<30
        let range = CMTimeRange(start: rate.time(span.lowerBound), end: rate.time(span.upperBound))
        try output.insertTimeRange(range, of: input, at: range.start)
      }
      let writer = try #require(
        AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
      try await writer.export(to: delayed, as: .mov)
      let movie = try await MediaSource.open(delayed)
      try #require(movie.audioTimeRange == CMTimeRange(start: rate.time(10), end: rate.time(20)))

      let studio = Studio(motion: true, independent: true, empty: true)
      try studio.addMedia([movie], toLibraryOnly: true)
      let art = try #require(studio.library.keys.first)
      let spans = [1..<6, 8..<24, 25..<29]
      for span in spans {
        try #require(
          studio.placeSource(art: art, range: span, content: .linked, mode: .append, layer: 0))
      }
      try await CompactPlan.write(studio.snapshotForSaving(), to: package, margin: 0) { _ in }
      let copy = try await ProjectFile.read(package)
      try #require(copy.clips.count == spans.count && copy.allMedia.count == spans.count)
      for (clip, span) in zip(copy.clips, spans) {
        let media = try #require(clip.media)
        #expect(clip.sourceOffset == 0 && media.frames == span.count)
        let video = try #require(try await media.asset.loadTracks(withMediaType: .video).first)
        let format = try #require(try await video.load(.formatDescriptions).first)
        #expect(CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_AppleProRes4444)
        if span.overlaps(10..<20) {
          let sound = try #require(media.audioTimeRange)
          #expect(abs(sound.start.seconds - rate.time(2).seconds) < 0.0001)
          #expect(abs(sound.end.seconds - rate.time(12).seconds) < 0.0001)
          #expect(clip.audioFrames == (clip.position + 2)..<(clip.position + 12))
        } else {
          #expect(!media.hasAudio && clip.audioFrames.isEmpty)
          #expect(try await media.asset.loadTracks(withMediaType: .audio).isEmpty)
        }
      }
    }
  }
#endif
