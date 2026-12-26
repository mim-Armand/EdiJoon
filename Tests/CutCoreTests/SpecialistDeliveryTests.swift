import AVFoundation
import Testing

@testable import StudioApp

private func deliveryURL(_ ext: String) -> URL {
  let root =
    ProcessInfo.processInfo.environment["EDIJOON_SCRATCH"]
    .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
  return root.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
}

private func deliveryStudio() async throws -> Studio {
  let studio = Studio(motion: true, independent: true, empty: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  try #require(studio.setOverlays([.make(.title, from: 0, to: 30, text: "Test")]))
  return studio
}

@Test func deliveryWavIsTrueStereoPCM24() async throws {
  let studio = try await deliveryStudio()
  let url = deliveryURL("wav")
  defer { try? FileManager.default.removeItem(at: url) }
  try await MediaExport.write(
    studio.clips, format: studio.format, to: url,
    range: 2..<26, master: .pcm24
  ) { _ in }
  let file = try AVAudioFile(forReading: url)
  let info = file.fileFormat.streamDescription.pointee
  #expect(info.mFormatID == kAudioFormatLinearPCM)
  #expect(info.mBitsPerChannel == 24)
  #expect(info.mChannelsPerFrame == 2)
  #expect(info.mSampleRate == 48_000)
  #expect(abs(file.length - 38_400) <= 1)
}

@Test func deliveryMastersPreserveCodecAndTransparentTitleLayers() async throws {
  let studio = try await deliveryStudio()
  let profiles = await MasterProfile.supported()
  #expect(profiles.contains(.png))
  #expect(profiles.contains(.pcm24))
  #if os(macOS)
    #expect(profiles.contains(.standard))
    #expect(profiles.contains(.alpha))
  #endif
  for profile in profiles where profile.codec != nil && profile != .hlg {
    let url = deliveryURL("mov")
    defer { try? FileManager.default.removeItem(at: url) }
    try await MediaExport.write(
      studio.clips, format: studio.format, to: url,
      range: 0..<6, master: profile, graphicsOnly: profile == .alpha
    ) { _ in }
    let asset = AVURLAsset(url: url)
    let video = try await asset.loadTracks(withMediaType: .video)
    let track = try #require(video.first)
    let descriptions = try await track.load(.formatDescriptions)
    #expect(descriptions.first?.mediaSubType.rawValue == profile.subtype)
    let color = PictureProfile(try #require(descriptions.first))
    #expect(color.primaries == AVVideoColorPrimaries_ITU_R_709_2)
    #expect(color.transfer == AVVideoTransferFunction_ITU_R_709_2)
    #expect(color.matrix == AVVideoYCbCrMatrix_ITU_R_709_2)
    let audio = try await asset.loadTracks(withMediaType: .audio)
    if profile == .alpha {
      #expect(audio.isEmpty)
      let reader = try AVAssetReader(asset: asset)
      let output = AVAssetReaderTrackOutput(
        track: track,
        outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
      reader.add(output)
      try #require(reader.startReading())
      let sample = try #require(output.copyNextSampleBuffer())
      let image = try #require(sample.imageBuffer)
      try #require(CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess)
      defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
      let pixels = try #require(CVPixelBufferGetBaseAddress(image)).assumingMemoryBound(
        to: UInt8.self)
      #expect(pixels[3] == 0)
      var maxAlpha: UInt8 = 0
      for y in 0..<CVPixelBufferGetHeight(image) {
        for x in 0..<CVPixelBufferGetWidth(image) {
          maxAlpha = max(maxAlpha, pixels[y * CVPixelBufferGetBytesPerRow(image) + x * 4 + 3])
        }
      }
      #expect(maxAlpha > 240)
    } else {
      #expect(!audio.isEmpty)
    }
  }
}

@Test func deliveryImageSequenceWritesOnlyRequestedFrames() async throws {
  let studio = try await deliveryStudio()
  let plan = await ExportCheck.inspect(
    studio.clips, format: studio.format,
    options: MasterProfile.png.options, range: 2..<6, master: .png)
  let size = try #require(studio.format?.size)
  #expect(plan.bytes >= Int64(size.width * size.height) * 4 * 4)
  #expect(plan.scratch >= plan.bytes * 3)
  let url = deliveryURL("zip")
  defer { try? FileManager.default.removeItem(at: url) }
  try await MediaExport.write(
    studio.clips, format: studio.format, to: url,
    range: 2..<6, master: .png, graphicsOnly: true
  ) { _ in }
  let data = try Data(contentsOf: url)
  #expect(data.starts(with: [0x50, 0x4b, 3, 4]))
  for i in 1...4 { #expect(data.range(of: Data("Frame-0000000\(i).png".utf8)) != nil) }
  #expect(data.range(of: Data("Frame-00000005.png".utf8)) == nil)
  let ticket = RenderTicket(title: "Frames", options: .init(container: .mov), master: .png)
  #expect(ticket.filename == "Frames.zip")
}

@Test @MainActor func deliveryEDLRoundTripPreservesCutsAndReportsOmissions() async throws {
  let studio = try await deliveryStudio()
  let input = studio.snapshotForSaving()
  let output = try DeliveryEDL.export(input, layer: 0)
  #expect(output.count == 1)
  #expect(output.report.contains { $0.contains("Titles") })
  let edl = try DeliveryEDL.parse(output.data, rate: studio.rate)
  #expect(edl.events.first?.content == .linked)
  #expect(edl.report.contains { $0.contains("Titles") })
  let map = edl.matches(studio.library)
  try edl.add(to: studio, mapping: map, title: "Alternate")
  #expect(studio.clips == input.clips)
  let alternate = try #require(studio.editing.sequences?.first)
  try #require(studio.activateSequence(alternate.id))
  #expect(studio.clips[0].frames == input.clips[0].frames)
  #expect(studio.overlays.isEmpty)
  #expect(studio.clips[0].media == input.clips[0].media)
  #expect(throws: EDLError.self) {
    _ = try DeliveryEDL.parse(output.data, rate: FrameRate(numerator: 25, denominator: 1))
  }
}

@Test func deliveryEDLRejectsAmbiguousTimingAndReadsNTSCGaps() throws {
  let event = "001 R0000001 V C 00:00:00:05 00:00:00:25 00:00:02:00 00:00:02:20"
  let rate = FrameRate(numerator: 30_000, denominator: 1001)
  let edl = try DeliveryEDL.parse(Data(event.utf8), rate: rate)
  #expect(edl.events.first?.offset == 5)
  #expect(edl.events.first?.position == 60)
  #expect(edl.events.first?.length == 20)
  for text in [
    event + "\n" + event, "FCM: DROP FRAME\n" + event,
    event.replacingOccurrences(of: " V C ", with: " V D "),
    event.replacingOccurrences(of: "02:20", with: "02:21"), event + "\nM2 R0000001 15",
  ] {
    #expect(throws: EDLError.self) { _ = try DeliveryEDL.parse(Data(text.utf8), rate: rate) }
  }
}

@Test func deliveryVersionSnapshotsAreIndependentAndEditable() async throws {
  let studio = try await deliveryStudio()
  let input = studio.snapshotForSaving()
  let clip = input.clips[0]
  var shot = DeliveryFraming(clip)
  let start = SubjectKey(time: 0, rect: CGRect(x: 0.3, y: 0.4, width: 0.2, height: 0.2))
  let end = SubjectKey(time: 1, rect: CGRect(x: 0.5, y: 0.4, width: 0.2, height: 0.2))
  try shot.setPath([start, end], for: clip)
  shot.subject?.correct(.init(time: 0.5, rect: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)))
  var portrait = DeliveryVersion(aspect: .portrait)
  portrait.framing[clip.id] = shot
  portrait.textShift = 0.2
  let square = DeliveryVersion(aspect: .square)
  let a = portrait.snapshot(input, edge: 1920)
  let b = square.snapshot(input, edge: 1920)
  #expect(a.format?.size == CGSize(width: 1080, height: 1920))
  #expect(b.format?.size == CGSize(width: 1080, height: 1080))
  #expect(a.editing.overlays[0].y == input.editing.overlays[0].y + 0.2)
  #expect(b.editing.overlays == input.editing.overlays)
  let keys = try #require(a.clips[0].picture.keyframes)
  #expect(keys.count == 3)
  #expect(keys[0].x > 0 && abs(keys[1].x) < 0.001 && keys[2].x < 0)
  #expect(b.clips[0].picture.keyframes == nil)
  #expect(studio.clips == input.clips)
  let root = deliveryURL("renders")
  defer { try? FileManager.default.removeItem(at: root) }
  let store = RenderStore(root: root)
  let list = [(portrait.ticket("First"), a), (square.ticket("Second"), b)]
  try await store.prepareVersions(list)
  let jobs = await store.recover()
  #expect(jobs.count == 2)
  for (ticket, expected) in list {
    let saved = try await ProjectFile.read(
      ticket.directory(root).appendingPathComponent("Edit.edijoon"))
    #expect(saved.format == expected.format)
    #expect(saved.editing.overlays == expected.editing.overlays)
    #expect(saved.editing.items.values.first?.picture == expected.clips[0].picture)
  }
}

@Test func deliveryVersionBatchRollsBackOnStagingFailure() async throws {
  let input = try await deliveryStudio().snapshotForSaving()
  let root = deliveryURL("renders")
  defer { try? FileManager.default.removeItem(at: root) }
  let store = RenderStore(root: root)
  let ticket = RenderTicket(title: "Same job", options: .init(container: .mov))
  do {
    try await store.prepareVersions([(ticket, input), (ticket, input)])
    Issue.record("Staging two outputs with the same identity should fail")
  } catch {
    let jobs = await store.recover()
    #expect(jobs.isEmpty)
  }
}
