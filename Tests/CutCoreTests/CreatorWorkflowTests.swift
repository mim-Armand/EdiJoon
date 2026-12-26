import AVFoundation
import Testing

@testable import StudioApp

private func threeShots() async throws -> Studio {
  let s = Studio(motion: true, independent: true, empty: true)
  try s.addMedia([try await MediaFixtures.movie()], toLibraryOnly: true)
  let art = try #require(s.library.keys.first)
  for _ in 0..<3 {
    try #require(s.placeSource(art: art, range: 10..<25, content: .linked, mode: .append, layer: 0))
  }
  s.select(1)
  return s
}

@Test func creatorSlipAndSlidePreserveOuterEdgesAndFollowClipNotes() async throws {
  let s = try await threeShots()
  let original = s.clips
  try #require(s.saveNote(kind: .clip, name: "Beat", body: "Review", at: 21))
  #expect(TimingEdit.slip.bounds(in: s, index: 1) == -10...35)
  #expect(!TimingEdit.slip.commit(36, in: s, index: 1))
  #expect(TimingEdit.slip.commit(3, in: s, index: 1))
  #expect(s.clips.map(\.sourceOffset) == [10, 13, 10])
  #expect(s.orderedNotes.first?.frame == 18)
  #expect(s.clips.map(\.interval) == original.map(\.interval))
  s.undo()
  #expect(s.clips == original && s.orderedNotes.first?.frame == 21)
  #expect(
    TimingEdit.slide.preview(-5, in: s, index: 1).map(\.clip.interval) == [
      0..<10, 10..<25, 25..<45,
    ])
  #expect(TimingEdit.slide.commit(-5, in: s, index: 1))
  #expect(s.clips.map(\.sourceOffset) == [10, 10, 5])
  #expect(s.orderedNotes.first?.frame == 16)
  s.undo()
  s.jump(19)
  s.split()
  #expect(s.orderedNotes.first?.clipID == s.clips[2].id)
  #expect(s.orderedNotes.first?.frame == 21)
}

@Test func creatorClockHandlesFractionalRatesAndLocalizedDigits() {
  let rate = FrameRate(numerator: 30000, denominator: 1001)
  for n in [0, 29, 30, 999, 1000, 107892, 1_471_412] {
    let value = CreatorClock.display(n, rate: rate)
    #expect(CreatorClock.parse(value, rate: rate, end: rate.frameLimit) == n)
  }
  #expect(CreatorClock.parse("۰۱:۰۲", rate: .standard, end: 40) == 32)
  for bad in ["-1", "0::5", "00:60:30", "9999999999", "45"] {
    #expect(CreatorClock.parse(bad, rate: .standard, end: 45) == nil)
  }
}

@Test func creatorChapterOutputCoversOpeningAndIgnoresDuplicateBoundaries() async throws {
  let s = try await threeShots()
  for frame in [10, 10, 20] {
    try #require(s.saveNote(kind: .chapter, name: "Shot\nA", body: "", at: frame))
  }
  try #require(s.saveNote(kind: .timeline, name: "Private", body: "", at: 30))
  let chapters = Chapter.list(s.orderedNotes, end: s.lookup.end)
  #expect(chapters.map(\.range) == [0..<10, 10..<20, 20..<45])
  #expect(
    Chapter.text(chapters, rate: s.rate)
      == "00:00:00.000 Opening\n00:00:00.333 Shot A\n00:00:00.667 Shot A\n")
  s.jump(0)
  s.jumpBoundary(next: true, notesOnly: true)
  #expect(s.playheadFrame == 10)
  s.jumpBoundary(next: true, notesOnly: false)
  #expect(s.playheadFrame == 15)
}

@Test func creatorReviewIsAtomicStaleSafeAndAnonymousByDefault() async throws {
  let s = try await threeShots()
  let id = s.clip.id
  let name = s.clip.title
  let original = s.clips
  let before = s.revision
  let steps = try JoonBatch.request("trim 4 frames then set volume to 70%", clipID: id, in: s)
  let encoded = try JSONEncoder().encode(steps)
  let batch = try JoonBatch(JoonBatch.decode(String(decoding: encoded, as: UTF8.self)), studio: s)
  #expect(s.revision == before && s.clips == original)
  #expect(batch.draft.clips[1].frames == 11 && batch.draft.clips[1].gain == 0.7)
  let bad = try JoonBatch.request("mute then trim 80 frames", clipID: id, in: s)
  #expect(throws: ReviewError.self) { try JoonBatch(bad, studio: s) }
  #expect(throws: ReviewError.self) { try JoonBatch.request("remove all", clipID: id, in: s) }
  #expect(throws: ReviewError.self) { try JoonBatch.request("remove", clipID: nil, in: s) }
  #expect(s.revision == before && s.clips == original)
  #expect(batch.commit(to: s))
  #expect(!batch.commit(to: s))
  s.undo()
  #expect(s.clips == original)
  #expect(!batch.commit(to: s))
  let hidden = try s.handoff(anonymous: true, transcript: false)
  #expect(hidden.contains("Clip 1") && !hidden.contains(name) && !hidden.contains("transcript"))
  let named = try s.handoff(anonymous: false, transcript: true)
  #expect(named.contains(name) && named.contains("transcript"))
}

@Test func joonRequiresAnExactTargetWithinTheMarkedInterval() async throws {
  let s = try await threeShots()
  let id = s.clip.id
  let original = s.clips
  var state = s.editing
  state.selection = 17..<21
  try #require(s.setState(state))
  for input in ["delete the other shot", "move left and right", "trim -3 frames", "mute clip 9"] {
    #expect(throws: ReviewError.self) { try JoonBatch.request(input, clipID: id, in: s) }
  }
  let steps = try JoonBatch.request("mute", clipID: id, in: s)
  #expect(throws: ReviewError.self) { try JoonBatch(steps, studio: s, interval: 14..<21) }
  let batch = try JoonBatch(steps, studio: s, interval: 17..<21)
  #expect(batch.commit(to: s))
  #expect(s.clips.filter { $0.gain == 0 }.map(\.interval) == [17..<21])
  s.undo()
  #expect(s.clips == original)
}

@Suite(.serialized)
struct CreatorOutputTests {
  @Test func linkedAndPortableProjectsShareLibraryKeepStillsAndIsolateCuts() async throws {
    let s = try await threeShots()
    try #require(s.organize(s.clip.art, card: .init(bin: "Outdoors", tags: ["waves"])))
    let saved = s.snapshotForSaving()
    let jpeg = try await CreatorRender.image(saved, full: false)
    #expect(CreatorRender.thumbnail(jpeg) != nil)
    let png = try await CreatorRender.image(saved, full: true)
    #expect(Array(png.prefix(4)) == [137, 80, 78, 71])
    var state = s.editing
    state.comparisons = [SavedStill(title: "Sky", jpeg: jpeg)]
    try #require(s.setState(state))
    try #require(s.saveNote(kind: .chapter, name: "First", body: "", at: 9))
    try #require(s.duplicateSequence(name: "Other"))
    s.remove()
    #expect(s.clips.count == 2)
    let snap = s.snapshotForSaving()
    for portable in [false, true] {
      let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        .appendingPathExtension(portable ? "edijoonbundle" : "edijoon")
      defer { try? FileManager.default.removeItem(at: file) }
      if portable {
        try await ProjectFile.savePortable(snap, to: file, updating: false) { _ in }
      } else {
        _ = try await ProjectStorage.write(snap, to: file, expected: nil)
      }
      #expect(
        try ProjectFile.version(ProjectFile.manifestData(ProjectFile.manifestURL(file)))
          == (portable ? 8 : 7))
      let reopened = Studio(independent: true, empty: true)
      try reopened.restore(try await ProjectFile.read(file))
      let alt = try #require(reopened.editing.sequences?.first)
      #expect(reopened.editing.comparisons?.first?.jpeg == jpeg)
      #expect(reopened.editing.catalog.cards.values.first?.bin == "Outdoors")
      #expect(reopened.activateSequence(alt.id))
      #expect(reopened.clips.count == 3 && reopened.editing.sequenceName == "Other")
      #expect(reopened.library.count == 1 && reopened.orderedNotes.first?.frame == 9)
      reopened.undo()
      #expect(reopened.clips.count == 2 && reopened.editing.sequenceName == "Main")
    }
  }

  @Test func compactCopyTrimsOnceRebasesMarksAndExcludesUnusedMedia() async throws {
    let s = try await threeShots()
    let art = s.clip.art
    try s.addMedia([try await MediaFixtures.movie()], toLibraryOnly: true)
    try #require(s.duplicateSequence(name: "Private"))
    let plan = CompactPlan(s.clips, margin: 2)
    #expect(plan.segments.map(\.span) == [8..<27] && plan.extraFrames == 4)
    let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".edijoonbundle")
    defer { try? FileManager.default.removeItem(at: file) }
    try await CompactPlan.write(
      s.snapshotForSaving(marks: [art: [5, 12, 31]]), to: file, margin: 2
    ) { _ in }
    let read = try await ProjectFile.read(file)
    #expect(read.allMedia.count == 1 && read.editing.sequences == nil)
    #expect(read.marks.values.first == Set([4]))
    #expect(read.clips.map(\.sourceOffset) == [2, 2, 2])
    #expect(read.clips.first?.sourceFrames == 19)
  }

  @Test func renderStoreRecoversAfterInterruptionAndUsesFrozenRange() async throws {
    let s = try await threeShots()
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = RenderStore(root: dir)
    var ticket = RenderTicket(
      title: "A/b", options: ExportOptions.defaults(s.clips), interval: 10..<25)
    ticket.status = .running
    try await store.prepare([ticket], snapshot: s.snapshotForSaving())
    #expect(await store.recover().first?.status == .interrupted)
    s.remove()
    try await store.render(ticket) { _ in }
    let result = try await MediaSource.open(ticket.output(dir))
    #expect(abs(result.duration - 0.5) < 0.04)
    #expect(await store.recover().first?.status == .ready)
    try await store.remove(ticket)
    #expect(await store.recover().isEmpty)
  }
  @Test func firstEditUsesRealSoundAndSingleStepUndo() async throws {
    let url = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
    defer { try? FileManager.default.removeItem(at: url) }
    let source = try await PracticeMedia.create(at: url)
    let s = Studio(independent: true, empty: true)
    try s.importMedia([source])
    #expect(source.hasAudio && source.duration == 4)
    s.jump(60)
    s.split()
    s.select(1)
    s.toggleMute()
    #expect(s.clips.map(\.gain) == [1, 0])
    s.undo()
    #expect(s.clips.map(\.gain) == [1, 1])
    s.undo()
    #expect(s.clips.count == 1)
  }
}

@Test func creatorControlsRejectInvalidDefaultsAndResolveCollisions() throws {
  #expect(String(EditorKeys("xxxx").letters) == EditorKeys.defaults)
  #expect(EditorKeys("bmkt").assigning("k", to: 0) == "kmbt")
  let layout = SavedLayout(title: "Wide", scale: 1.2, share: 0.32, large: true)
  let data = try JSONEncoder().encode([layout])
  #expect(SavedLayout.read(data).first?.title == "Wide")
  #expect(SavedLayout.read(Data()).isEmpty)
}
