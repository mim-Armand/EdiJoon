#if os(macOS)
  import AVFoundation
  import Testing
  import VideoToolbox

  @testable import StudioApp

  enum CompactAlphaFixture {
    static let ranges = [4..<11, 18..<25]

    // Use a different opacity for each cut, distinct first/last frame markers,
    // and opaque slates outside the cuts. A flattened or shifted trim is visible.
    static func alpha(_ frame: Int) -> Int {
      for (index, range) in ranges.enumerated() where range.contains(frame) {
        if frame == range.lowerBound { return 48 }
        if frame == range.upperBound - 1 { return 208 }
        return index == 0 ? 96 : 160
      }
      return 255
    }

    static func write(to url: URL, codec: AVVideoCodecType) async throws {
      let settings: [String: Any] = [
        AVVideoCodecKey: codec, AVVideoWidthKey: 320, AVVideoHeightKey: 192,
      ]
      try await CompactMovieFixture.write(
        to: url, settings: settings, pixelFormat: kCVPixelFormatType_32BGRA
      ) { image, frame in
        guard let pixels = CVPixelBufferGetBaseAddress(image) else {
          throw CocoaError(.fileWriteUnknown)
        }
        let opacity = UInt32(alpha(frame))
        for y in 0..<CVPixelBufferGetHeight(image) {
          let row = pixels.advanced(by: y * CVPixelBufferGetBytesPerRow(image))
            .assumingMemoryBound(to: UInt32.self)
          row.update(repeating: 0, count: 80)
          row.advanced(by: 80).update(repeating: (opacity << 24) | (opacity << 16), count: 160)
          row.advanced(by: 240).update(repeating: 0xff00_ff00, count: 80)
        }
      }
    }
  }

  private func checkAlphaTrim(_ source: MediaSource, frames: Range<Int>) async throws {
    let rate = FrameRate.standard
    #expect(source.frames == frames.count)
    let sound = try #require(source.audioTimeRange)
    #expect(abs(sound.start.seconds) < 0.001)
    #expect(abs(sound.end.seconds - rate.time(frames.count).seconds) < 0.001)
    let file = try AVAudioFile(forReading: source.url)
    defer { file.close() }
    #expect(file.processingFormat.sampleRate == 48_000)
    let buffer = try #require(
      AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192))
    try file.read(into: buffer)
    try #require(buffer.frameLength >= 8192)
    let channel = try #require(buffer.floatChannelData?[0])
    let peak = (4096..<8192).reduce(Float.zero) { max($0, abs(channel[$1])) }
    #expect(abs(peak - 0.25) < 0.05)

    let video = try await source.asset.loadTracks(withMediaType: .video)
    let track = try #require(video.first)
    // Count samples in decode order as well as displayed frames. A trim
    // that only hides unrequested keyframes in an edit list is insufficient.
    let cursor = try #require(track.makeSampleCursorAtFirstSampleInDecodeOrder())
    let steps = cursor.stepInDecodeOrder(byCount: Int64(frames.count))
    #expect(steps == frames.count - 1)

    let reader = try AVAssetReader(asset: source.asset)
    let output = AVAssetReaderTrackOutput(
      track: track,
      outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    reader.add(output)
    try #require(reader.startReading())
    defer { if reader.status == .reading { reader.cancelReading() } }
    for (i, frame) in frames.enumerated() {
      let sample = try #require(output.copyNextSampleBuffer())
      #expect(sample.presentationTimeStamp == rate.time(i))
      let image = try #require(sample.imageBuffer)
      try #require(CVPixelBufferGetWidth(image) == 320 && CVPixelBufferGetHeight(image) == 192)
      try #require(CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess)
      defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
      let data = try #require(CVPixelBufferGetBaseAddress(image)).assumingMemoryBound(
        to: UInt8.self)
      let row = 96 * CVPixelBufferGetBytesPerRow(image)
      #expect(data[row + 4 * 40 + 3] < 8)
      #expect(abs(Int(data[row + 4 * 160 + 3]) - CompactAlphaFixture.alpha(frame)) < 12)
      #expect(data[row + 4 * 280 + 3] > 247)
    }
    #expect(output.copyNextSampleBuffer() == nil)
    #expect(reader.status == .completed)
  }

  extension CompactMovieTests {
    @Test(arguments: [AVVideoCodecType.proRes4444, AVVideoCodecType.hevcWithAlpha])
    func compactCopyPreservesAlphaAndSoundAcrossSeparateCuts(_ codec: AVVideoCodecType) async throws
    {
      if codec == .hevcWithAlpha {
        var list: CFArray?
        VTCopyVideoEncoderList(nil, &list)
        let encoders = (list as? [[String: Any]]) ?? []
        guard
          encoders.contains(where: {
            ($0[kVTVideoEncoderList_CodecType as String] as? NSNumber)?.uint32Value
              == kCMVideoCodecType_HEVCWithAlpha
          })
        else { return }
      }
      let root =
        ProcessInfo.processInfo.environment["EDIJOON_SCRATCH"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? FileManager.default.temporaryDirectory
      let url = root.appendingPathComponent(UUID().uuidString + ".mov")
      let package = root.appendingPathComponent(UUID().uuidString + ".edijoonbundle")
      defer {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: package)
      }
      try await CompactAlphaFixture.write(to: url, codec: codec)
      let studio = Studio(motion: true, independent: true, empty: true)
      try studio.addMedia([try await MediaSource.open(url)], toLibraryOnly: true)
      let art = try #require(studio.library.keys.first)
      for cut in CompactAlphaFixture.ranges {
        try #require(
          studio.placeSource(art: art, range: cut, content: .linked, mode: .append, layer: 0))
      }
      try await CompactPlan.write(studio.snapshotForSaving(), to: package, margin: 0) { _ in }
      let copy = try await ProjectFile.read(package)
      try #require(copy.allMedia.count == 2 && copy.clips.count == 2)
      for (clip, frames) in zip(copy.clips, CompactAlphaFixture.ranges) {
        #expect(clip.sourceOffset == 0 && clip.frames == frames.count)
        try await checkAlphaTrim(try #require(clip.media), frames: frames)
      }
    }
  }
#endif
