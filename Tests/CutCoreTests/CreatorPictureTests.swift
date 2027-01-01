import AVFoundation
import CoreImage
import Testing

@testable import StudioApp

private func generatedURL() -> URL {
  FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
}

private func redLevel(_ image: CGImage) throws -> Int {
  let image = CIImage(cgImage: image)
  var bytes = [UInt8](repeating: 0, count: 4)
  StillRenderer.cpu.render(
    image, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: 10, y: 10, width: 1, height: 1),
    format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
  return Int(bytes[0])
}

/// The camera fixture contains a 440 Hz sine. Measure the middle of the
/// retimed track, avoiding any AAC priming or pitch processor transients.
private func toneFrequency(_ source: MediaSource) async throws -> Double {
  let tracks = try await source.asset.loadTracks(withMediaType: .audio)
  let track = try #require(tracks.first)
  let reader = try AVAssetReader(asset: source.asset)
  let output = AVAssetReaderTrackOutput(
    track: track,
    outputSettings: [
      AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
      AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false,
    ])
  reader.add(output)
  try #require(reader.startReading())
  var audio = [Int16]()
  while let sample = output.copyNextSampleBuffer() {
    let buffer = try #require(sample.dataBuffer)
    var values = [Int16](repeating: 0, count: sample.numSamples * 2)
    let status = values.withUnsafeMutableBytes {
      CMBlockBufferCopyDataBytes(
        buffer, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
    }
    try #require(status == noErr)
    for i in stride(from: 0, to: values.count, by: 2) { audio.append(values[i]) }
  }
  try #require(reader.status == .completed && audio.count > 4000)
  let span = audio.count / 4..<(3 * audio.count) / 4
  let crossings = span.filter { audio[$0] > 0 && audio[$0 - 1] <= 0 }
  return Double(crossings.count) * 48000 / Double(span.count)
}

@Test func creatorPictureMotionPreservesSourceTimingThroughSplitAndReopen() async throws {
  let studio = Studio(independent: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  let p = PictureSettings(
    correction: .init(exposure: 0.5),
    keyframes: [
      PictureKeyframe(time: 0, strength: 0, eased: true),
      PictureKeyframe(time: 1, x: 0.5, scale: 2, rotation: 90, opacity: 0.2),
    ])
  try #require(studio.setPicture(p, index: 0))
  #expect(p.animated(at: 0.5).settings.rotation == 45)
  #expect(p.animated(at: 0.25).settings.x == 0.078125)
  #expect(p.animated(at: 1.5).settings.opacity == 0.2)
  studio.seek(0.5)
  studio.split()
  #expect(studio.clips[1].picture.animated(at: studio.clips[1].sourceStart).strength == 0.5)
  let url = generatedURL().deletingPathExtension().appendingPathExtension("edijoon")
  defer { try? FileManager.default.removeItem(at: url) }
  try await ProjectFile.encode(studio.snapshotForSaving()).write(to: url)
  try studio.restore(try await ProjectFile.read(url))
  #expect(studio.clips[1].picture == p)
  var invalid = p
  invalid.keyframes?.append(PictureKeyframe(time: 0.3))
  #expect(!invalid.isValid)
}

@Test func gradedPictureExportInterpolatesEffectAndCanBypassIt() async throws {
  let studio = Studio(independent: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  var grade = PictureCorrection(
    exposure: 1, contrast: 1.05, temperature: 6000, tint: 3, shadows: 0.2, highlights: 0.7,
    saturation: 0.8)
  let input = CIImage(color: CIColor(red: 0.25, green: 0.16, blue: 0.1)).cropped(
    to: CGRect(x: 0, y: 0, width: 40, height: 40))
  let before = try #require(StillRenderer.cpu.createCGImage(input, from: input.extent))
  let after = try #require(
    StillRenderer.cpu.createCGImage(grade.applying(to: input), from: input.extent))
  #expect(try redLevel(after) > redLevel(before))
  grade.bypass = true
  #expect(grade.applying(to: input) === input)
  grade.bypass = false
  let p = PictureSettings(
    correction: grade, keyframes: [.init(time: 0, strength: 0), .init(time: 1, strength: 1)])
  try #require(studio.setPicture(p, index: 0))
  let url = generatedURL()
  defer { try? FileManager.default.removeItem(at: url) }
  try await MediaExport.write(studio.clips, format: studio.format, to: url) { _ in }
  let rendered = try await MediaSource.open(url)
  let image = try #require(
    await StillFrames.shared.image(source: rendered, frame: 32, quality: .preview))
  #expect(try redLevel(image) > 135)
}

@Test func creatorStabilityRecognizesTranslationAndKeepsCropVisible() async throws {
  var first = [UInt8]()
  for i in 0..<6912 {
    let noise = (i * 683) + (i % 53) * 91
    first.append(UInt8(noise % 255))
  }
  var next = first
  for y in 0..<72 {
    for x in 0..<94 { next[y * 96 + x + 2] = first[y * 96 + x] }
  }
  let delta = try #require(PictureProbe(bytes: next).translation(from: PictureProbe(bytes: first)))
  #expect(abs(delta.x * 96 - 2) < 0.2 && abs(delta.y) < 0.002)
  var stable = PictureStability.solve(
    [(0, nil), (0.1, delta), (0.2, CGPoint(x: -delta.x, y: 0))], radius: 2)
  #expect(stable.isValid && stable.correction(at: 0.1).x < 0)
  stable.angle = 3
  #expect(stable.zoom(for: CGSize(width: 1920, height: 1080)) > 1.08)
  let studio = Studio(independent: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  let analyzed = try await PictureStability.analyze(clip: studio.clip) { _ in }
  #expect(analyzed.isValid && analyzed.offsets.count == 60)
}

@Test func retimeWritesForwardReverseAndSilentStillWithFrameAccurateDuration() async throws {
  let studio = Studio(independent: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  let envelope = CreatorAudioSettings(points: [
    .init(second: 0.4, dB: -10), .init(second: 1.6, dB: 0),
  ])
  try #require(studio.setSound(envelope, id: studio.clip.id))
  let original = studio.clip
  for plan in [
    PictureRetime(speed: 2), PictureRetime(speed: 0.5, preservePitch: false),
    PictureRetime(reverse: true), PictureRetime(speed: 0.25, reverse: true),
    PictureRetime(hold: 31, holdLength: 24),
  ] {
    let url = generatedURL()
    defer { try? FileManager.default.removeItem(at: url) }
    let result = try await PictureRetimer().write(original, plan: plan, to: url) { _ in }
    #expect(result.hasAudio == (plan.hold == nil))
    if result.hasAudio {
      let pitch = try await toneFrequency(result)
      let expected = plan.preservePitch ? 440 : 440 * plan.speed
      #expect(abs(pitch - expected) < 6)
    }
    #expect(abs(result.duration - Double(plan.outputFrames(for: original)) / 30) < 0.002)
    let start = try #require(
      await StillFrames.shared.image(source: result, frame: 0, quality: .preview))
    let end = try #require(
      await StillFrames.shared.image(
        source: result, frame: plan.outputFrames(for: original) - 1, quality: .preview))
    let delta = try redLevel(end) - redLevel(start)
    if plan.hold != nil {
      #expect(abs(delta) < 8)
    } else if plan.reverse {
      #expect(delta < -180)
    } else {
      #expect(delta > 180)
    }
    try #require(
      studio.installRetime(
        result, replacing: original, plan: plan, ripple: false, revision: studio.revision))
    #expect(studio.library[original.art] === original.media)
    #expect(studio.clip.media === result)
    if result.hasAudio {
      let first = try #require(studio.clip.audio.points.first)
      #expect(first.dB == (plan.reverse ? 0 : -10))
      #expect(abs(first.second - 0.4 / plan.speed) < 0.00001)
    }
    studio.undo()
    #expect(studio.clip == original)
  }
}

@Test func retimeRoundedFourTimesSpeedKeepsAudioOnTheShortenedClock() async throws {
  let studio = Studio(independent: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  var trimmed = studio.clip
  trimmed.duration = trimmed.rate.time(29).seconds
  let plan = PictureRetime(speed: 4, preservePitch: false)
  let url = generatedURL()
  defer { try? FileManager.default.removeItem(at: url) }
  let result = try await PictureRetimer().write(trimmed, plan: plan, to: url) { _ in }
  #expect(result.hasAudio)
  #expect(abs(result.duration - trimmed.rate.time(7).seconds) < 0.002)
}

@Test func retimeRampCoversBothVarispeedLimits() async throws {
  let studio = Studio(independent: true)
  try studio.importMedia([try await MediaFixtures.movie()])
  let plan = PictureRetime(
    preservePitch: false,
    ramp: SpeedRamp(points: [
      .init(x: 0, speed: 0.25), .init(x: 0.2, speed: 0.25),
      .init(x: 0.5, speed: 4), .init(x: 1, speed: 4),
    ]))
  let url = generatedURL()
  defer { try? FileManager.default.removeItem(at: url) }
  let result = try await PictureRetimer().write(studio.clip, plan: plan, to: url) { _ in }
  #expect(result.hasAudio)
  #expect(
    abs(result.duration - studio.clip.rate.time(plan.outputFrames(for: studio.clip)).seconds)
      < 0.002)
}

@Test func retimeHonorsTrimAndFractionalClock() async throws {
  let rate = FrameRate(numerator: 30000, denominator: 1001)
  let media = try await MediaFixtures.movie()
  let studio = Studio(independent: true)
  try studio.importMedia([media])
  var trimmed = studio.clip
  trimmed.rate = rate
  trimmed.sourceStart = rate.time(29).seconds
  trimmed.duration = rate.time(30).seconds
  let plan = PictureRetime(speed: 1.5, reverse: true)
  let url = generatedURL()
  defer { try? FileManager.default.removeItem(at: url) }
  let result = try await PictureRetimer().write(trimmed, plan: plan, to: url) { _ in }
  #expect(abs(result.duration - rate.time(20).seconds) < 0.001)
  let image = try #require(
    await StillFrames.shared.image(source: result, frame: 19, quality: .preview, rate: rate))
  let value = try redLevel(image)
  #expect((105...155).contains(value))
}
