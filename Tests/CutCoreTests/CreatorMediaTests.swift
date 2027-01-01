import AVFoundation
import Testing

@testable import StudioApp

private func mediaWorkArea() throws -> URL {
  let root =
    ProcessInfo.processInfo.environment["EDIJOON_SCRATCH"].map {
      URL(fileURLWithPath: $0, isDirectory: true)
    } ?? FileManager.default.temporaryDirectory
  let dir = root.appendingPathComponent("CreatorMedia-\(UUID())", isDirectory: true)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  return dir
}

@Test func creatorMediaPendingTakesRecoverOnlyRecordedUUIDs() throws {
  let root = try mediaWorkArea()
  defer { try? FileManager.default.removeItem(at: root) }
  let fm = FileManager.default
  let media = root.appendingPathComponent("Media", isDirectory: true)
  func makeRecording(_ name: String) throws -> URL {
    let folder = media.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent(name)
    try Data([1, 2]).write(to: file)
    return file
  }
  let captured = try makeRecording("Screen Private.mp4")
  let complete = try makeRecording("Camera Already imported.mov")
  let unrelated = try makeRecording("Other.mov")
  let outside = root.appendingPathComponent("Camera Outside.mov")
  try Data([3]).write(to: outside)
  let journal = PendingTakeManifest(root: root)
  try journal.save([captured, unrelated, outside])
  let file = root.appendingPathComponent("PendingTakes.json")
  let ids = try JSONDecoder().decode([String].self, from: Data(contentsOf: file))
  #expect(ids == [captured.deletingLastPathComponent().lastPathComponent])
  let reopened = PendingTakeManifest(root: root)
  #expect(reopened.read().map(\.path) == [captured.path])
  try reopened.save([])
  #expect(journal.read().isEmpty)
  #expect(fm.fileExists(atPath: captured.path))
  try JSONEncoder().encode(["../Media"]).write(to: file)
  #expect(journal.read().isEmpty)
  journal.discardFailed(outside)
  journal.discardFailed(unrelated)
  #expect(fm.fileExists(atPath: outside.path))
  #expect(fm.fileExists(atPath: unrelated.path))
  #expect(fm.fileExists(atPath: complete.path))
  let failed = try makeRecording("Camera Failed.mov")
  let sibling = failed.deletingLastPathComponent().appendingPathComponent("untouched.txt")
  try Data([4]).write(to: sibling)
  journal.discardFailed(failed)
  #expect(!fm.fileExists(atPath: failed.path))
  #expect(fm.fileExists(atPath: sibling.path))
  let empty = try makeRecording("Screen Empty.mp4")
  try Data().write(to: empty)
  try journal.save([empty])
  #expect(journal.read().isEmpty)
  journal.discardFailed(empty)
  #expect(!fm.fileExists(atPath: empty.deletingLastPathComponent().path))
}

@Test func creatorMediaCatalogFindsSourcesAndPreservesSourceCoordinates() async throws {
  let source = try await MediaFixtures.movie()
  let studio = Studio(independent: true, empty: true)
  try studio.addMedia([source], toLibraryOnly: true)
  let art = try #require(studio.library.keys.first)
  let tags = MediaCatalog.Card.parseTags("Dialogue, Good take ، آماده, dialogue")
  #expect(tags == ["Dialogue", "Good take", "آماده"])
  let pick = MediaCatalog.Pick(frames: 10..<20, rating: .favorite)
  let card = MediaCatalog.Card(bin: "Scene A", tags: tags, picks: [pick])
  let query = MediaCatalog.Search(text: "take dialogue", bin: "Scene A", filter: .favorites)
  #expect(query.matches(source, card: card, uses: 0))
  #expect(!MediaCatalog.Search(filter: .used).matches(source, card: card, uses: 0))
  #expect(studio.organize(art, card: card))
  var catalog = studio.editing.catalog
  catalog.searches.append(query)
  let reopened = try JSONDecoder().decode(MediaCatalog.self, from: JSONEncoder().encode(catalog))
  #expect(reopened == catalog && reopened.isValid)
  catalog.remap([art: art + 1])
  #expect(catalog.cards[art + 1] == card && catalog.bins == ["Scene A"])
  catalog.rescale(from: .standard, to: FrameRate(numerator: 60, denominator: 1))
  #expect(catalog.cards[art + 1]?.picks.first?.frames == 20..<40)
  let slow = FrameRate(numerator: 12, denominator: 1)
  catalog.rescale(from: .init(numerator: 60, denominator: 1), to: slow)
  catalog.rescale(from: slow, to: .standard)
  #expect(catalog.cards[art + 1]?.picks.first?.frames == pick.frames)
  studio.undo()
  #expect(studio.editing.catalog.isEmpty)
  studio.redo()
  #expect(studio.editing.catalog.cards[art] == card)
  try #require(
    studio.placeSource(art: art, range: 10..<25, content: .linked, mode: .append, layer: 0))
  try #require(
    studio.placeSource(art: art, range: 25..<55, content: .linked, mode: .append, layer: 0))
  #expect(studio.sourceUses(art) == [0, 1])
  #expect(studio.sourceUseCounts() == [art: 2])
  studio.seek(20.0 / 30)
  #expect(studio.matchAtPlayhead == .init(art: art, offset: 30))
}

@Test func creatorMediaWaveformAndPixelsReopenAndEvictIndependentlyOfOriginals() async throws {
  let dir = try mediaWorkArea()
  defer { try? FileManager.default.removeItem(at: dir) }
  let source = try await MediaFixtures.movie()
  let cache = MediaPreviewCache(root: dir, budget: 1 << 20)
  let key = try #require(source.previewID)
  let reopened = try await MediaSource.open(source.url)
  #expect(key == reopened.previewID)
  let envelope = try await WaveformReader.shared.read(url: source.url, duration: source.duration)
  await cache.save(envelope, key: key)
  let pixels = try #require(
    await StillFrames.shared.image(source: source, frame: 8, quality: .thumbnail))
  await cache.save(pixels, key: key)
  let restored = MediaPreviewCache(root: dir, budget: 1 << 20)
  let wave = try #require(await restored.envelope(key, duration: source.duration))
  #expect(wave.peak(from: 0, to: 1) == envelope.peak(from: 0, to: 1))
  let decoded = try #require(await restored.image(key))
  #expect(decoded.height == pixels.height && decoded.width == pixels.width)
  let before = await restored.summary()
  #expect(before.waveforms == 1 && before.images == 1)
  let unrelated = dir.appendingPathComponent("private.mov")
  try Data([1, 2, 3]).write(to: unrelated)
  await restored.resize(to: 0)
  let after = await restored.clear()
  #expect(after.bytes == 0)
  #expect(FileManager.default.fileExists(atPath: source.url.path))
  #expect(try Data(contentsOf: unrelated) == Data([1, 2, 3]))
}

@Test func creatorMediaChannelSelectionCreatesDistinctMonoAndStereoVariants() async throws {
  let dir = try mediaWorkArea()
  defer { try? FileManager.default.removeItem(at: dir) }
  let original = try await MediaFixtures.movie()
  let tracks = try await SourceTracks.inspect(original)
  #expect(tracks.video.count == 1 && tracks.sound.count == 1 && tracks.choices.count == 1)
  let input = try #require(tracks.choices.first)
  for option in [SourceTracks.Routing.mono, .pair, .silent] {
    let file = dir.appendingPathComponent(UUID().uuidString).appendingPathExtension("mov")
    try await SourceTracks.export(
      original, video: 0, audio: 0, routing: option, left: input, right: input, to: file)
    let movie = try await MediaSource.open(file)
    let info = try await SourceTracks.inspect(movie)
    #expect(movie.frames == original.frames)
    if option == .silent {
      #expect(!movie.hasAudio)
    } else {
      #expect(info.choices.count == (option == .mono ? 1 : 2))
      let envelope = try await WaveformReader.shared.read(url: file, duration: movie.duration)
      #expect(envelope.peak(from: 0.1, to: 1) > 0.2)
    }
  }
}

@Test func creatorMediaProxyForPreviewNeverSubstitutesExportOrAudio() async throws {
  let dir = try mediaWorkArea()
  defer { try? FileManager.default.removeItem(at: dir) }
  _ = try await MediaFixtures.movie()
  let source = try await MediaFixtures.movie(
    rate: .standard, size: CGSize(width: 1312, height: 738))
  let cache = MediaPreviewCache(root: dir, budget: 32 << 20)
  try await cache.createProxy(source)
  let key = try #require(source.previewID)
  let studio = Studio(independent: true, empty: true)
  try studio.importMedia([source])
  let composer = MediaComposer()
  let proxy = try #require(await cache.proxy(key))
  let selection = [source.id: proxy.file]
  let preview = try await composer.build(studio.clips, format: studio.format, previews: selection)
  let movie = try await composer.build(
    studio.clips, format: studio.format, exporting: true, previews: selection)
  func url(_ asset: AVComposition, _ kind: AVMediaType) async throws -> URL? {
    let track = try #require(try await asset.loadTracks(withMediaType: kind).first)
    let segments = try await track.load(.segments)
    return segments.compactMap { ($0 as? AVCompositionTrackSegment)?.sourceURL }.first
  }
  #expect(try await url(preview.asset, .video) == proxy.file)
  #expect(try await url(preview.asset, .audio) == source.url)
  #expect(try await url(movie.asset, .video) == source.url)
  studio.seek(1)
  studio.split()
  var parts = studio.clips
  try #require(parts.count == 2)
  parts[1].picture.specialist = SpecialistPicture(input: .hlg)
  let plan = try await PreviewPlan.make(
    clips: parts, format: studio.format, stalled: true, cache: cache)
  #expect(plan.leases.isEmpty)
  let graded = try await composer.build(parts, format: studio.format, previews: selection)
  #expect(try await url(graded.asset, .video) == source.url)
  let restored = try await composer.build(studio.clips, format: studio.format, previews: selection)
  #expect(try await url(restored.asset, .video) == proxy.file)
  #expect(
    PreviewPlan.canvas(studio.format, underLoad: true)?.size == CGSize(width: 960, height: 540))
  let active = await cache.clear()
  #expect(active.playing == 1 && FileManager.default.fileExists(atPath: proxy.file.path))
  #expect(await !cache.hasProxy(source))
}

@Test func creatorMediaChannelRoutingSelectsTheRequestedMicrophone() async throws {
  let dir = try mediaWorkArea()
  defer { try? FileManager.default.removeItem(at: dir) }
  _ = try await MediaFixtures.movie()
  let file = dir.appendingPathComponent("Stereo.caf")
  let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
  let data = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100))
  let channels = try #require(data.floatChannelData)
  data.frameLength = data.frameCapacity
  for channel in 0..<2 {
    for frame in 0..<44100 {
      let gain: Float = channel == 0 ? 0.1 : 0.75
      channels[channel][frame] = gain * Float(sin(2 * .pi * 300 * Double(frame) / 44100))
    }
  }
  var fileSettings = format.settings
  fileSettings[AVLinearPCMIsNonInterleaved] = false
  let output = try AVAudioFile(forWriting: file, settings: fileSettings)
  try output.write(from: data)
  output.close()
  let media = try await MediaSource.open(file)
  let tracks = try await SourceTracks.inspect(media)
  try #require(tracks.choices.count == 2)
  for channel in 0..<2 {
    let url = dir.appendingPathComponent("Channel\(channel).mov")
    try await SourceTracks.export(
      media, video: -1, audio: 0, routing: .mono,
      left: tracks.choices[channel], right: tracks.choices[0], to: url)
    let result = try await MediaSource.open(url)
    let waveform = try await WaveformReader.shared.read(url: url, duration: result.duration)
    let expected: Double = channel == 0 ? 0.1 : 0.75
    #expect(abs(waveform.peak(from: 0.1, to: 0.9) - expected) < 0.02)
  }
}
