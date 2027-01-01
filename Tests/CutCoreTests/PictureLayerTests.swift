import AVFoundation
import CoreImage
import ImageIO
import Testing

@testable import StudioApp

@Test func captionsRoundTripOnFractionalClocksAndSplitWithoutLosingDuration() throws {
  let rate = FrameRate(numerator: 30000, denominator: 1001)
  let content =
    "\u{feff}WEBVTT\r\n\r\ncue-1\r\n00:00.000 --> 00:01.001 align:center\r\nHello from\r\nTehran\r\n\r\n00:01.001 --> 00:03.003\r\nSecond cue"
  let cues = try CaptionFile.decode(content, rate: rate)
  #expect(cues.map(\.start) == [0, 30])
  #expect(cues.map(\.end) == [30, 90])
  #expect(cues.map(\.text) == ["Hello from\nTehran", "Second cue"])
  for type in CaptionFile.Format.allCases {
    let encoded = CaptionFile.encode(cues, format: type, rate: rate)
    let result = try CaptionFile.decode(encoded, rate: rate)
    #expect(result.map(\.start) == cues.map(\.start))
    #expect(result.map(\.end) == cues.map(\.end))
    #expect(result.map(\.text) == cues.map(\.text))
  }
  let parts = try #require(CaptionFile.split(cues[1], at: 60))
  #expect(parts[0].end == parts[1].start)
  #expect(parts[0].text == "Second" && parts[1].text == "cue")
  let merged = try #require(CaptionFile.merge(parts[0], parts[1]))
  #expect(merged.start == cues[1].start && merged.end == cues[1].end)
  #expect(merged.text == "Second\ncue")
  #expect(throws: CaptionError.self) {
    try CaptionFile.decode("00:01.000 --> 00:00.000\nImpossible", rate: rate)
  }
  #expect(throws: CaptionError.self) {
    try CaptionFile.decode("00:frog.000 --> 00:03.000\nBad time", rate: rate)
  }
}

@Test func titleIndexSkipsHiddenCuesAndPreservesStackingAcrossTenThousandCues() {
  var items = (0..<9_998).map {
    TextOverlay.make(.caption, from: $0 * 30, to: $0 * 30 + 20, text: "Caption #\($0)")
  }
  items[1].burn = false
  items.append(.make(.title, from: 10, to: 240_000, text: "Long title"))
  items.append(.make(.lowerThird, from: 500, to: 700, text: "Name"))
  let index = CaptionTrack(items)
  for frame in [0, 11, 33, 556, 699, 700, 20_012, 240_000, 299_926, 300_000] {
    let expected = items.filter { $0.burn && $0.start <= frame && frame < $0.end }
    #expect(index.visible(at: frame) == expected)
  }
}

@Test func pictureTransformCropsBeforeRotationAndCentersOnNewAnchor() throws {
  var p = PictureSettings()
  p.left = 0.1
  p.rotation = 90
  p.flipY = true
  p.x = -0.1
  p.y = 0.2
  let size = CGSize(width: 100, height: 90)
  let canvas = CGSize(width: 1000, height: 500)
  let bounds = p.crop(size).applying(p.transform(size, in: canvas))
  #expect(abs(bounds.width - 500) < 0.001)
  #expect(abs(bounds.height - 500) < 0.001)
  #expect(abs(bounds.midX - 400) < 0.001)
  #expect(abs(bounds.midY - 350) < 0.001)
  #expect(p.isValid)
  p.right = 0.9
  #expect(!p.isValid)
}

private struct Pixel {
  let b, g, r: Int
  var white: Bool { min(r, g, b) > 200 }
}

private func pixels(_ edit: MediaComposition) async throws -> [[Pixel]] {
  let video = try await edit.asset.loadTracks(withMediaType: .video)
  let reader = try AVAssetReader(asset: edit.asset)
  let output = AVAssetReaderVideoCompositionOutput(
    videoTracks: video,
    videoSettings: [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
    ])
  output.videoComposition = edit.videoComposition
  try #require(reader.canAdd(output))
  reader.add(output)
  try #require(reader.startReading())
  var results: [[Pixel]] = []
  while let sample = output.copyNextSampleBuffer() {
    let image = try #require(sample.imageBuffer)
    try #require(CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess)
    defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
    let width = CVPixelBufferGetWidth(image)
    let y = CVPixelBufferGetHeight(image) / 2
    let base = try #require(CVPixelBufferGetBaseAddress(image)).advanced(
      by: y * CVPixelBufferGetBytesPerRow(image))
    results.append(
      (0..<width).map { x in
        let pixel = base.advanced(by: x * 4).assumingMemoryBound(to: UInt8.self)
        return Pixel(b: Int(pixel[0]), g: Int(pixel[1]), r: Int(pixel[2]))
      })
  }
  if let error = reader.error { throw error }
  try #require(reader.status == .completed)
  return results
}

private func graphicURL() throws -> URL {
  let dir =
    ProcessInfo.processInfo.environment["EDIJOON_SCRATCH"].map {
      URL(fileURLWithPath: $0, isDirectory: true)
    }
    ?? FileManager.default.temporaryDirectory
  let file = dir.appendingPathComponent("Layer-\(UUID()).png")
  let context = try #require(
    CGContext(
      data: nil, width: 320, height: 180, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  )
  context.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
  context.fill(CGRect(x: 0, y: 0, width: 160, height: 180))
  let image = try #require(context.makeImage())
  let output = try #require(
    CGImageDestinationCreateWithURL(file as CFURL, "public.png" as CFString, 1, nil))
  CGImageDestinationAddImage(output, image, nil)
  try #require(CGImageDestinationFinalize(output))
  return file
}

@Test func projectCoverAndPickerRespectSourceTimedPrivacyOnATrimmedStill() async throws {
  let url = try graphicURL()
  let file = url.deletingPathExtension().appendingPathExtension("edijoon")
  defer {
    try? FileManager.default.removeItem(at: file)
    try? FileManager.default.removeItem(at: url)
  }
  let source = try await MediaSource.open(url)
  let studio = Studio(independent: true, empty: true)
  try studio.addMedia([source], toLibraryOnly: true)
  let art = try #require(studio.library.keys.first)
  try #require(
    studio.placeSource(art: art, range: 30..<90, content: .linked, mode: .append, layer: 0))
  studio.jump(0)
  try await ProjectFile.encode(studio.snapshotForSaving()).write(to: file)
  let before = try await ProjectThumbnail.load(file)
  var picture = PictureSettings()
  let added = picture.addPrivacyBlur(
    rect: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5), start: 1, end: 2)
  try #require(added && studio.setPicture(picture, index: 0))
  let manifest = try await ProjectFile.encode(studio.snapshotForSaving())
  try manifest.write(to: file)
  let gallery = try await ProjectThumbnail.load(file)
  let session = try await ProjectFile.thumbnailSession(file, manifest: manifest)
  #expect(session.initialFrame == 0)
  let after = try await session.preview(at: 30)
  func edgeAlpha(_ thumbnail: ProjectThumbnail) throws -> UInt8 {
    let image = try #require(thumbnail.image)
    var bytes = [UInt8](repeating: 0, count: 4)
    let pixel = CGRect(x: image.width / 2 - 1, y: image.height / 2, width: 1, height: 1)
    StillRenderer.cpu.render(
      CIImage(cgImage: image), toBitmap: &bytes, rowBytes: 4, bounds: pixel,
      format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    return bytes[3]
  }
  #expect(try edgeAlpha(before) > 250)
  #expect(try edgeAlpha(gallery) < 220)
  #expect(try edgeAlpha(after) > 250)
  func request(_ time: Double) -> CreatorPreview.Request {
    CreatorPreview.Request(
      source: source, frame: 0, rate: .standard, look: .original, correction: nil,
      strength: 1, specialist: picture.specialist, seconds: time)
  }
  #expect(!request(1).canDisplay(request(2)))
  #expect(request(1.5).canDisplay(request(1)))
  let previous = request(1)
  picture.specialist?.blur = 0.1
  #expect(!request(1).canDisplay(previous))
}

@Test func stillOnlyPlaybackRendersAlphaAndTimedTextAndExportsFullDuration() async throws {
  let url = try graphicURL()
  let output = url.deletingPathExtension().appendingPathExtension("mov")
  defer {
    try? FileManager.default.removeItem(at: url)
    try? FileManager.default.removeItem(at: output)
  }
  let still = try await MediaSource.open(url)
  let studio = Studio(independent: true)
  try studio.importMedia([still])
  #expect(studio.clip.frames == 150 && still.isStill && !still.hasAudio)
  let thumbnail = await StillFrames.shared.image(source: still, frame: 149, quality: .thumbnail)
  #expect(thumbnail != nil)
  let trim = try #require(PrecisionEdit(.end, index: 0, in: studio))
  try #require(studio.applyPrecision(trim, value: 12))
  var title = TextOverlay.make(.title, from: 3, to: 8, text: "TEST")
  title.size = 0.2
  try #require(studio.setOverlays([title]))
  let render = try await MediaComposer().build(studio.clips, format: studio.format)
  let frames = try await pixels(render)
  try #require(frames.count == 12)
  #expect(frames[0][40].g > 200 && frames[0][280].g < 10)
  let visible = frames.map { row in row.contains(where: \.white) }
  #expect(!visible[2] && visible[3] && !visible[8])
  try await MediaExport.write(studio.clips, format: studio.format, to: output) { _ in }
  let length = try await AVURLAsset(url: output).load(.duration)
  #expect(abs(length.seconds - 0.4) < 0.035)
}

@Test func graphicLayersRevealVideoAndSurviveUndo() async throws {
  let url = try graphicURL()
  defer { try? FileManager.default.removeItem(at: url) }
  let still = try await MediaSource.open(url)
  let studio = Studio(independent: true)
  try studio.importMedia([try await MediaFixtures.movie(), still])
  try #require(studio.place(id: studio.clips[1].id, layer: 1, at: 0))
  let end = try #require(PrecisionEdit(.end, index: 1, in: studio))
  try #require(studio.applyPrecision(end, value: 10))
  var p = PictureSettings()
  p.scale = 0.5
  try #require(studio.setPicture(p, index: 1))
  let edit = try await MediaComposer().build(studio.clips, format: studio.format)
  let frames = try await pixels(edit)
  try #require(frames.count == 60)
  #expect(frames[0][100].g > 200)
  #expect(frames[0][40].b > 160 && frames[0][220].b > 160)
  #expect(frames[15][100].g < 120)
  studio.undo()
  #expect(studio.clips[1].picture == PictureSettings())
  studio.redo()
  #expect(studio.clips[1].picture == p)
}

@Test func dissolveUsesOnlyAvailableHandlesAndFadeReachesTheChosenColor() async throws {
  let source = try await MediaFixtures.movie()
  var first = Clip(
    id: 1, art: 6, title: "A", duration: 0.5, gain: 1, sourceFrames: 60, media: source)
  let second = Clip(
    id: 2, art: 6, title: "B", duration: 0.5, gain: 1, sourceStart: 1.5, position: 15,
    sourceFrames: 60, media: source)
  first.picture.transition = .dissolve
  first.picture.transitionFrames = 6
  let window = try #require(PictureTransition(first, second))
  #expect(window.frames == 12..<18)
  let dissolved = try await MediaComposer().build([first, second], format: source.format)
  let frames = try await pixels(dissolved)
  try #require(frames.count == 30)
  #expect(frames[11][100].r < frames[14][100].r)
  #expect(frames[14][100].r < frames[18][100].r)
  first.picture.transition = .fade
  first.picture.color = .white
  let faded = try await MediaComposer().build([first, second], format: source.format)
  let white = try await pixels(faded)
  try #require(white.count == 30)
  #expect(white[14][100].white && white[15][100].white)
}

@Test func sidecarCaptionsKeepTheFastMoviePathAndBurnInUsesTheExistingClock() async throws {
  let movie = try await MediaFixtures.movie()
  var clip = Clip(id: 1, art: 6, title: "A", duration: 0.5, gain: 1, sourceFrames: 60, media: movie)
  var cue = TextOverlay.make(.caption, from: 1, to: 10, text: "One")
  cue.burn = false
  clip.overlays = [cue]
  #expect(![clip].needsPictureLayers)
  #expect(CaptionFile.encode(clip.overlays, format: .vtt, rate: clip.rate).contains("One"))
  clip.overlays[0].burn = true
  #expect([clip].needsPictureLayers)
  let edit = try await MediaComposer().build([clip], format: movie.format)
  let tracks = try await edit.asset.loadTracks(withMediaType: .video)
  #expect(tracks.count == 1)
}
