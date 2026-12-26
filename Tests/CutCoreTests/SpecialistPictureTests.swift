import AVFoundation
import CoreImage
import Testing

@testable import StudioApp

private let sampleBounds = CGRect(x: 0, y: 0, width: 100, height: 100)
private let testCube = """
  # invert RGB
  TITLE "Negative"
  LUT_3D_SIZE 2
  DOMAIN_MIN 0 0 0
  DOMAIN_MAX 1 1 1
  1 1 1
  0 1 1
  1 0 1
  0 0 1
  1 1 0
  0 1 0
  1 0 0
  0 0 0
  """

private func samplePixel(_ image: CIImage, _ x: Int, _ y: Int) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 4)
  StillRenderer.cpu.render(
    image, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
    format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
  return bytes
}

@Test func specialistMaskKeyAndBlurRespectTopLeftAndSourceTime() throws {
  let red = CIImage(color: CIColor.red).cropped(to: sampleBounds)
  let green = CIImage(color: CIColor.green).cropped(to: sampleBounds)
  var value = SpecialistPicture(
    mask: [.zero, CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 0.5), CGPoint(x: 0, y: 0.5)],
    feather: 0)
  let cut = value.apply(red, at: 0)
  #expect(samplePixel(cut, 20, 75)[3] == 255)
  #expect(samplePixel(cut, 20, 25)[3] == 0)
  value.inverted = true
  value.feather = 0.06
  let soft = samplePixel(value.apply(red, at: 0), 20, 50)[3]
  #expect(soft > 0 && soft < 255)
  value = SpecialistPicture(keyGreen: true)
  #expect(samplePixel(value.apply(green, at: 0), 15, 15)[3] == 0)
  #expect(samplePixel(value.apply(red, at: 0), 15, 15)[3] == 255)
  let split = red.cropped(to: CGRect(x: 0, y: 0, width: 50, height: 100)).composited(over: green)
  var picture = PictureSettings()
  let invalid = picture.addPrivacyBlur(rect: .infinite, start: 0, end: 1)
  #expect(!invalid)
  let added = picture.addPrivacyBlur(
    rect: CGRect(x: 0.3, y: 0, width: 0.4, height: 0.4), start: 0, end: 2)
  try #require(added)
  try #require(picture.specialist != nil)
  picture.specialist?.regions[0].correct(
    SubjectKey(time: 1, rect: CGRect(x: 0.3, y: 0.6, width: 0.4, height: 0.4)))
  let tracked = try #require(picture.specialist)
  #expect(tracked.isValid)
  #expect(samplePixel(tracked.apply(split, at: 0), 50, 80)[0] > 40)
  #expect(samplePixel(tracked.apply(split, at: 0), 50, 20)[0] == 0)
  #expect(samplePixel(tracked.apply(split, at: 0.5), 50, 50)[0] > 40)
  #expect(samplePixel(tracked.apply(split, at: 2), 50, 20)[0] == 0)
}

@Test func specialistCubeChecksDimensionsDomainAndStrength() throws {
  let cube = try PictureCube(name: "Invert", source: testCube)
  let restored = try JSONDecoder().decode(PictureCube.self, from: JSONEncoder().encode(cube))
  #expect(restored == cube)
  for invalid in [
    testCube + "\n0 0 0", String(testCube.dropLast(2)),
    testCube.replacingOccurrences(of: "1 0 0", with: "NaN 0 0"),
    testCube.replacingOccurrences(of: "SIZE 2", with: "SIZE 730"),
    testCube.replacingOccurrences(of: "MAX 1", with: "MAX 4"),
  ] {
    #expect(throws: PictureCube.Issue.self) { try PictureCube(name: "Bad", source: invalid) }
  }
  let red = CIImage(color: .red).cropped(to: sampleBounds)
  #expect(samplePixel(cube.apply(red, amount: 0), 10, 10)[0] == 255)
  let negative = samplePixel(cube.apply(red, amount: 1), 10, 10)
  #expect(negative[0] < 5 && negative[1] > 250 && negative[2] > 250)
  let halfway = samplePixel(cube.apply(red, amount: 0.5), 10, 10)
  #expect(halfway[0] > 30 && halfway[0] < 220)
}

@Test func specialistRampClocksAndPrivacySurviveRetime() async throws {
  let studio = Studio(independent: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  let ramp = SpeedRamp(points: [
    .init(x: 0, speed: 0.5), .init(x: 0.3, speed: 0.5), .init(x: 1, speed: 3.5),
  ])
  #expect(ramp.isValid)
  for i in 0...100 {
    let t = Double(i) / 100
    #expect(abs(ramp.sourceFraction(ramp.outputFraction(t)) - t) < 0.000001)
  }
  #expect(!SpeedRamp(points: [.init(x: 0, speed: 0), .init(x: 1, speed: 1)]).isValid)
  var clip = studio.clip
  let added = clip.picture.addPrivacyBlur(
    rect: CGRect(x: 0.3, y: 0, width: 0.4, height: 0.4), start: 0.5, end: 1.5)
  try #require(added)
  let frozen = PictureRetime(hold: 30).remap(clip)
  #expect(frozen.specialist?.regions.first?.start == 0)
  #expect(frozen.specialist?.regions.first?.end == 3)
  #expect(PictureRetime(hold: 2).remap(clip).specialist == nil)
  let plan = PictureRetime(ramp: ramp, blend: true)
  #expect(plan.remap(clip).isValid)
  #expect(plan.remap(clip).specialist?.regions.first?.start ?? 0 > 0.8)
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString + ".mov")
  defer { try? FileManager.default.removeItem(at: url) }
  let source = try await PictureRetimer().write(clip, plan: plan, to: url) { _ in }
  #expect(source.hasAudio)
  #expect(abs(source.duration - Double(plan.outputFrames(for: clip)) / clip.rate.fps) < 0.002)
  let image = try #require(
    await StillFrames.shared.image(source: source, frame: 30, quality: .preview))
  let red = samplePixel(CIImage(cgImage: image), 10, 10)[0]
  #expect((40...95).contains(red))
}

@Test func specialistTimelineHDRMasterCarriesTenBitHLGWhenAvailable() async throws {
  guard await MasterProfile.supported().contains(.hlg) else { return }
  let studio = Studio(independent: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  var picture = PictureSettings()
  let added = picture.addPrivacyBlur(
    rect: CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5), start: 0, end: 2)
  try #require(added)
  picture.specialist?.lut = try PictureCube(name: "Invert", source: testCube)
  try #require(studio.setPicture(picture, index: 0))
  let project = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString + ".edijoon")
  defer { try? FileManager.default.removeItem(at: project) }
  try await ProjectFile.encode(studio.snapshotForSaving()).write(to: project)
  try studio.restore(try await ProjectFile.read(project))
  #expect(studio.clip.picture == picture)
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString + ".mov")
  defer { try? FileManager.default.removeItem(at: url) }
  try await MediaExport.write(
    studio.clips, format: studio.format, to: url,
    options: MasterProfile.hlg.options, master: .hlg
  ) { _ in }
  let media = try await MediaSource.open(url)
  #expect(media.hasAudio)
  #expect(await PictureProfile.inspect(media).contains("HLG"))
}

@Test func specialistWaveformVectorAndParadeRenderTheGradedFrame() async throws {
  let source = try await MediaFixtures.movie()
  let edits = SpecialistPicture(input: .rec709, headroom: 4)
  for scope in PictureScope.allCases {
    let frame = SpecialistPictureFrame(
      media: source, rate: .standard,
      frame: 0, seconds: 0, settings: PictureSettings(), look: .original,
      edits: edits, original: false, scope: scope)
    let result = await frame.render()
    let image = try #require(result?.scope)
    #expect(image.width >= 256)
    #expect(image.height >= 144)
    let data = try #require(image.dataProvider?.data as Data?)
    #expect(data.contains(where: { $0 > 0 }))
  }
  #expect(PictureScope.chroma(0.5, 0.5, 0.5) == CGPoint(x: 0.5, y: 0.5))
}

@Test func specialistTrackerFollowsMovingBoxAfterTrim() async throws {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString + ".mov")
  defer { try? FileManager.default.removeItem(at: url) }
  let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
  let input = AVAssetWriterInput(
    mediaType: .video,
    outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180,
    ])
  let adaptor = AVAssetWriterInputPixelBufferAdaptor(
    assetWriterInput: input,
    sourcePixelBufferAttributes: [
      kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180,
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    ])
  try #require(writer.canAdd(input))
  writer.add(input)
  try #require(writer.startWriting())
  defer { if writer.status == .writing { writer.cancelWriting() } }
  writer.startSession(atSourceTime: .zero)
  let pool = try #require(adaptor.pixelBufferPool)
  let rate = FrameRate.standard
  let deadline = ContinuousClock.now.advanced(by: .seconds(30))
  for frame in 0..<24 {
    while !input.isReadyForMoreMediaData {
      try #require(writer.status == .writing && ContinuousClock.now < deadline)
      try await Task.sleep(for: .milliseconds(2))
    }
    var value: CVPixelBuffer?
    try #require(CVPixelBufferPoolCreatePixelBuffer(nil, pool, &value) == kCVReturnSuccess)
    let buffer = try #require(value)
    try #require(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    let data = try #require(CVPixelBufferGetBaseAddress(buffer))
    data.initializeMemory(as: UInt32.self, repeating: 0xff00_0000, count: stride * 180 / 4)
    for y in 0..<56 {
      let row = data.advanced(by: stride * (y + 35)).assumingMemoryBound(to: UInt32.self)
      for x in 0..<56 {
        row[x + 40 + 2 * frame] = (x / 12 + y / 10) % 2 == 0 ? 0xff60_b0ff : 0xffff_ffff
      }
    }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    try #require(adaptor.append(buffer, withPresentationTime: rate.time(frame)))
  }
  input.markAsFinished()
  writer.endSession(atSourceTime: rate.time(24))
  await writer.finishWriting()
  try #require(writer.status == .completed)
  let source = try await MediaSource.open(url)
  let clip = Clip(
    id: 1, art: 1, title: "Target", duration: 20 / 30.0, gain: 1,
    sourceStart: 4 / 30.0, sourceFrames: 24, media: source)
  let seed = CGRect(x: 48 / 320.0, y: 35 / 180.0, width: 56 / 320.0, height: 56 / 180.0)
  let keys = try await SubjectTracker.track(clip, from: 0, rect: seed) { _ in }
  let first = try #require(keys.first)
  let last = try #require(keys.last)
  #expect(first.time == clip.sourceStart)
  #expect(last.rect.midX > first.rect.midX + 0.05)
  #expect(abs(last.rect.midY - first.rect.midY) < 0.04)
}
