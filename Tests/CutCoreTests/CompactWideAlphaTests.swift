#if os(macOS)
  import AVFoundation
  import Testing

  @testable import StudioApp

  private func wideAlphaPackets(_ movie: MediaSource, count: Int) async throws -> [Data] {
    let track = try #require(try await movie.asset.loadTracks(withMediaType: .video).first)
    let description = try #require(try await track.load(.formatDescriptions).first)
    #expect(CMFormatDescriptionGetMediaSubType(description) == kCMVideoCodecType_AppleProRes4444)
    let profile = PictureProfile(description)
    #expect(profile.transfer == AVVideoTransferFunction_ITU_R_2100_HLG)
    #expect(profile.primaries == AVVideoColorPrimaries_ITU_R_2020)
    #expect(profile.matrix == AVVideoYCbCrMatrix_ITU_R_2020)
    let audio = try #require(movie.audioTimeRange)
    #expect(abs(audio.start.seconds) < 0.001)
    #expect(abs(audio.end.seconds - FrameRate.standard.time(count).seconds) < 0.001)

    // Check the alpha plane and highlight in an actual decoded frame. A
    // 4444 sample description alone doesn't guarantee non-opaque pixels.
    let decoder = try AVAssetReader(asset: movie.asset)
    let pixels = AVAssetReaderTrackOutput(
      track: track,
      outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_4444AYpCbCr16,
        AVVideoAllowWideColorKey: true,
      ])
    decoder.add(pixels)
    try #require(decoder.startReading())
    do {
      defer { decoder.cancelReading() }
      let image = try #require(pixels.copyNextSampleBuffer()?.imageBuffer)
      try #require(CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_4444AYpCbCr16)
      try #require(CVPixelBufferGetWidth(image) == 320)
      try #require(CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess)
      defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
      let row = try #require(CVPixelBufferGetBaseAddress(image)).assumingMemoryBound(
        to: UInt16.self)
      #expect(abs(Int(row[4 * 80]) - 32_768) < 256)
      #expect(row[4 * 240] > 65_000)
      #expect(row[4 * 240 + 1] >> 6 > 880)
    }

    let reader = try AVAssetReader(asset: movie.asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
    reader.add(output)
    try #require(reader.startReading())
    defer { if reader.status == .reading { reader.cancelReading() } }
    var packets: [Data] = []
    while let sample = output.copyNextSampleBuffer() {
      if sample.numSamples == 0 { continue }
      #expect(sample.presentationTimeStamp == FrameRate.standard.time(packets.count))
      let buffer = try #require(sample.dataBuffer)
      var bytes = Data(count: CMBlockBufferGetDataLength(buffer))
      try #require(!bytes.isEmpty)
      let status = bytes.withUnsafeMutableBytes {
        CMBlockBufferCopyDataBytes(
          buffer, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
      }
      try #require(status == noErr)
      packets.append(bytes)
    }
    try #require(reader.status == .completed && packets.count == count)
    return packets
  }

  extension CompactMovieTests {
    @Test func compactCopyKeepsOriginalHLGAndAlphaInTheSameProResFrames() async throws {
      let root = FileManager.default.temporaryDirectory
      let original = root.appendingPathComponent(UUID().uuidString + ".mov")
      let trimmed = root.appendingPathComponent(UUID().uuidString + ".mov")
      defer {
        try? FileManager.default.removeItem(at: original)
        try? FileManager.default.removeItem(at: trimmed)
      }
      let settings: [String: Any] = [
        AVVideoCodecKey: AVVideoCodecType.proRes4444, AVVideoWidthKey: 320, AVVideoHeightKey: 192,
      ]
      try await CompactMovieFixture.write(
        to: original, settings: settings, pixelFormat: kCVPixelFormatType_4444AYpCbCr16
      ) { image, frame in
        SpecialistHDR.tag(image)
        let base = try #require(CVPixelBufferGetBaseAddress(image))
        // y416 stores 16-bit A, Y, Cb and Cr. Vary the gray stripe each
        // frame so even a one-frame offset changes the encoded bytes.
        for y in 0..<CVPixelBufferGetHeight(image) {
          let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(image))
            .assumingMemoryBound(to: UInt16.self)
          for x in 0..<320 {
            row[4 * x] = x < 160 ? 32_768 : 65_535
            row[4 * x + 1] = UInt16(x < 160 ? 220 + 7 * frame : 900) << 6
            row[4 * x + 2] = 32_768
            row[4 * x + 3] = 32_768
          }
        }
      }
      let source = try await MediaSource.open(original)
      let frames = 7..<23
      try await CompactPlan.trimOnMac(
        source, frames: frames, rate: .standard, to: trimmed, offlineAudio: true)
      let copy = try await MediaSource.open(trimmed)
      let before = try await wideAlphaPackets(source, count: 30)
      let after = try await wideAlphaPackets(copy, count: frames.count)
      for (index, frame) in frames.enumerated() {
        #expect(before[frame] == after[index])
      }
    }
  }
#endif
