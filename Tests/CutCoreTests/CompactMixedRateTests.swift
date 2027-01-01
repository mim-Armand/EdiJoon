#if os(macOS)
  import AVFoundation
  import Testing

  @testable import StudioApp

  extension CompactMovieTests {
    @Test func compactProResTrimKeepsPartialFramesOnTheProjectClock() async throws {
      let directory = FileManager.default.temporaryDirectory
      let sourceURL = directory.appendingPathComponent(UUID().uuidString + ".mov")
      let copyURL = directory.appendingPathComponent(UUID().uuidString + ".mov")
      defer {
        try? FileManager.default.removeItem(at: sourceURL)
        try? FileManager.default.removeItem(at: copyURL)
      }
      try await CompactAlphaFixture.write(to: sourceURL, codec: .proRes4444)
      let source = try await MediaSource.open(sourceURL)
      let project = FrameRate(numerator: 24, denominator: 1)
      let cut = 15..<19
      // 18.75..<23.75 on the original 30 fps clock. Only one quarter of
      // frame 18 and three quarters of frame 23 should be displayed.
      let pictures = 18..<24
      let start = project.time(cut.lowerBound)
      let duration = project.time(cut.count)
      try await CompactPlan.trimOnMac(
        source, frames: cut, rate: project, to: copyURL, offlineAudio: true)
      let copy = try await MediaSource.open(copyURL)
      #expect(copy.frameCount(at: project) == cut.count)
      #expect(abs(copy.duration - duration.seconds) < 0.0001)
      let audio = try #require(copy.audioTimeRange)
      #expect(abs(audio.start.seconds) < 0.001)
      #expect(abs(audio.end.seconds - duration.seconds) < 0.001)

      let track = try #require(try await copy.asset.loadTracks(withMediaType: .video).first)
      let time = try await track.load(.timeRange)
      #expect(time.start == .zero && time.end == duration)
      let cursor = try #require(track.makeSampleCursorAtFirstSampleInDecodeOrder())
      // Even hidden preroll or postroll would add a physical packet.
      let steps = cursor.stepInDecodeOrder(byCount: Int64(pictures.count))
      #expect(steps == pictures.count - 1)
      let reader = try AVAssetReader(asset: copy.asset)
      let output = AVAssetReaderTrackOutput(
        track: track,
        outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
      reader.add(output)
      try #require(reader.startReading())
      defer { if reader.status == .reading { reader.cancelReading() } }
      var starts: [CMTime] = []
      for frame in pictures {
        let sample = try #require(output.copyNextSampleBuffer())
        starts.append(max(.zero, sample.presentationTimeStamp))
        let image = try #require(sample.imageBuffer)
        try #require(CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(image))
        let offset = 96 * CVPixelBufferGetBytesPerRow(image) + 4 * 160 + 3
        let alpha = Int(base.load(fromByteOffset: offset, as: UInt8.self))
        #expect(abs(alpha - CompactAlphaFixture.alpha(frame)) < 8)
      }
      #expect(output.copyNextSampleBuffer() == nil)
      #expect(reader.status == .completed)
      // Decoded video buffers can have invalid durations. A displayed frame
      // lasts until the next presentation timestamp or the end of the edit.
      starts.append(time.end)
      for (i, frame) in pictures.enumerated() {
        #expect(starts[i] == max(.zero, FrameRate.standard.time(frame) - start))
        #expect(starts[i + 1] == min(duration, FrameRate.standard.time(frame + 1) - start))
      }
    }
  }
#endif
