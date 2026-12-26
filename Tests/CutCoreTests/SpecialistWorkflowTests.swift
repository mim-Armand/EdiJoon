import AVFoundation
import Testing

@testable import StudioApp

private func workshopStudio() async throws -> Studio {
  let s = Studio(independent: true, empty: true)
  try s.addMedia([try await MediaFixtures.movie()], toLibraryOnly: true)
  let art = try #require(s.library.keys.first)
  for lower in [0, 20, 40] {
    try #require(
      s.placeSource(
        art: art, range: lower..<(lower + 20), content: .linked, mode: .append, layer: 0))
  }
  return s
}

@Test func studioFeedbackFollowsVersionsAndPersistsInGuardedFormat() async throws {
  let s = try await workshopStudio()
  #expect(!s.comment("", by: "", version: "One", ink: [[ReviewPoint(x: 2, y: 0)]], at: 5))
  let drawing = [[ReviewPoint(x: 0.2, y: 0.3), ReviewPoint(x: 0.92, y: 0.9)]]
  try #require(s.comment("Check crop", by: "Editor", version: "One", ink: drawing, at: 7))
  let note = try #require(s.editing.workshop.feedback.first)
  #expect(s.editing.sequenceID == note.sequence)
  try #require(s.resolveFeedback(note.id, resolved: true))
  try #require(s.duplicateSequence(name: "Cut 2"))
  let cut = try #require(s.editing.sequences?.first)
  try #require(s.activateSequence(cut.id))
  s.jump(12)
  try #require(s.resolveFeedback(note.id, resolved: false, move: true))
  let data = try await ProjectFile.encode(s.snapshotForSaving())
  #expect(try ProjectFile.version(data) == 9)
  let url = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".edijoon")
  defer { try? FileManager.default.removeItem(at: url) }
  try data.write(to: url)
  let reopened = try await ProjectFile.read(url)
  let after = try #require(reopened.editing.workshop.feedback.first)
  #expect(after.sequence == note.sequence && after.movedTo == cut.id && !after.resolved)
  #expect(after.position(at: .standard) == 12 && after.ink == drawing && after.frame == 7)
}

@Test @MainActor func studioNestedRenderReopenRefreshAndReuse() async throws {
  let s = try await workshopStudio()
  let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let original = s.clips
  #expect(throws: WorkshopError.self) { try s.sceneDraft(1..<40) }
  try #require(s.setOverlays([TextOverlay(start: 26, end: 36, text: "Scene")]))
  try await s.renderScene(
    name: "Interior", range: 20..<60, destination: root.appendingPathComponent("first.mov")
  ) { _ in }
  let ref = try #require(s.editing.workshop.links.first)
  let parent = try #require(s.editing.sequenceID)
  #expect(s.clips.count == 2 && s.lookup.end == 60 && s.overlays.isEmpty)
  try #require(
    s.placeSource(art: ref.art, range: 0..<40, content: .linked, mode: .append, layer: 0))
  try #require(s.activateSequence(ref.id))
  #expect(s.overlays.first?.start == 6 && s.clips.map(\.sourceOffset) == [20, 40])
  #expect(!s.placeSource(art: ref.art, range: 0..<40, content: .linked, mode: .append, layer: 0))
  try #require(s.setOverlays([]))
  try await s.renderScene(
    name: "Interior", range: nil, destination: root.appendingPathComponent("second.mov")
  ) { _ in }
  try #require(s.activateSequence(parent))
  let updated = try #require(s.editing.workshop.links.first)
  #expect(ref.art != updated.art && s.clips.filter { $0.art == updated.art }.count == 2)
  let package = root.appendingPathComponent("Nested.edijoonbundle")
  let manifest = try await ProjectFile.savePortable(
    s.snapshotForSaving(), to: package, updating: false)
  #expect(try ProjectFile.version(manifest) == 10)
  let restored = Studio(independent: true, empty: true)
  try restored.restore(try await ProjectFile.read(package))
  #expect(restored.activateSequence(ref.id))
  #expect(restored.clips.map(\.frames) == original.dropFirst().map(\.frames))
}

@Test func studioCompareFindsBoundariesAndAlignsTheSameFrame() async throws {
  let s = try await workshopStudio()
  let b = try s.draftCut()
  #expect(CutComparison(s, b).changes.isEmpty)
  var edited = b.clips
  edited[1].look = .warm
  try #require(b.publish(edited, state: b.editing, canvas: b.format))
  #expect(CutComparison(s, b).changes == [20..<40])
  edited[1].look = .original
  for i in edited.indices { edited[i].position += 10 }
  try #require(b.publish(edited, state: b.editing, canvas: b.format))
  s.jump(28)
  let shift = try #require(CutComparison.sourceAlignment(s, b))
  let pair = CutComparison(s, b, shift: shift)
  #expect(pair.changes.isEmpty && pair.otherFrame(28) == 38)
  try #require(b.setOverlays([TextOverlay(start: 21, end: 29, text: "Check")]))
  #expect(CutComparison(s, b, shift: shift).changes == [11..<19])
}

@Test func studioRoughSelectionsRespectRejectionsAndKeepApprovalSeparate() async throws {
  let s = try await workshopStudio()
  let art = s.clips[0].art
  var edit = s.editing
  edit.catalog.cards[art] = MediaCatalog.Card(
    rating: .favorite, picks: [.init(frames: 10..<25, rating: .rejected)])
  try #require(s.setState(edit))
  let picks = RoughSelect.suggest(s, spoken: false, query: "")
  #expect(picks.map(\.frames) == [0..<10, 25..<60])
  let preview = try RoughSelect.assemble(picks, studio: s)
  #expect(preview.lookup.end == 45 && s.lookup.end == 60)
  let stamp = EditStamp(s)
  try s.addCandidate(preview, name: "Select", stamp: stamp)
  #expect(s.clips.count == 3 && s.editing.sequences?.first?.clips.count == 2)
  #expect(throws: WorkshopError.self) { try s.addCandidate(preview, name: "Stale", stamp: stamp) }
  s.undo()
  try #require(
    s.setOverlays([
      TextOverlay(kind: .caption, start: 12, end: 23, text: "Include this"),
      TextOverlay(kind: .caption, start: 26, end: 28, text: "Skip"),
    ]))
  let spoken = RoughSelect.suggest(s, spoken: true, query: "include")
  let clips = try RoughSelect.assemble(spoken, studio: s)
  #expect(clips.lookup.end == 11 && clips.overlays.first?.start == 0)
}

@Test func studioPrivacyReviewMatchesContactDataAndCommitsOnce() async throws {
  let s = try await workshopStudio()
  let cue = TextOverlay(kind: .caption, start: 15, end: 30, text: "a@example.org", speaker: "Host")
  try #require(s.setOverlays([cue]))
  let proposed = try await PrivacyFinding.scan(
    clip: nil, captions: s.overlays, keywords: [], end: 60
  ) { _ in }
  #expect(proposed.count == 1)
  #expect(PrivacyFinding.sensitive("Call (555) 123-4567", keywords: []))
  #expect(!PrivacyFinding.sensitive("Take 5", keywords: []))
  let face = PrivacyFinding(
    reason: "Face", range: 3..<14, clipID: s.clips[0].id,
    rect: CGRect(x: 0.2, y: 0.3, width: 0.3, height: 0.5))
  let draft = try s.privacyDraft(proposed + [face])
  #expect(s.overlays == [cue] && s.clips[0].audio.redactedRanges.isEmpty)
  try #require(s.setState(draft.editing))
  #expect(s.overlays[0].text != cue.text && s.overlays[0].speaker == nil)
  #expect(s.clips[0].picture.specialist?.regions.count == 1)
  #expect(s.clips.map { $0.audio.redactedRanges.count } == [1, 1, 0])
  s.undo()
  #expect(
    s.overlays == [cue] && s.clips[0].picture.specialist == nil
      && s.clips[0].audio.redactedRanges.isEmpty)
}

@Test func studioBatchRecipePreservesSourceAndDescribesOutput() async throws {
  let s = try await workshopStudio()
  let file = try #require(s.clips.first?.media)
  var recipe = EditRecipe(
    trimStart: 8, trimEnd: 10, fade: 4, gain: 0.5, look: VideoLook.warm.rawValue, addTitle: true)
  let data = try JSONEncoder().encode(recipe)
  let job = try JSONDecoder().decode(EditRecipe.self, from: data).make(file)
  let part = try #require(job.1.clips.first)
  #expect(
    part.sourceOffset == 8 && part.frames == 42 && part.fadeOut == 4 && part.gain == 0.5
      && part.look == .warm)
  #expect(part.overlays.first?.end == 42 && part.overlays.first?.text.contains("{name}") == false)
  #expect(s.clips.count == 3 && s.clips[0].gain == 1)
  recipe.trimEnd = 56
  #expect(throws: WorkshopError.self) { try recipe.make(file) }
}

@Test func studioOfflineExchangeRequiresHandoffAndConflictChoice() async throws {
  let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  let folder = root.appendingPathComponent("Shared", isDirectory: true)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let owner = UUID()
  let editor = UUID()
  let sequence = UUID()
  let first = ProjectExchange(folder, device: owner)
  let second = ProjectExchange(folder, device: editor)
  let room = try await first.create(sequence: sequence, name: "Main")
  let s = try await workshopStudio()
  var snap = s.snapshotForSaving()
  snap.editing.sequenceID = sequence
  await #expect(throws: ExchangeError.self) {
    try await second.publish(snap, label: "Viewer", expected: room, resolve: false, proxies: false)
  }
  let one = try await first.publish(
    snap, label: "One", expected: room, resolve: false, proxies: false)
  let privateURL = try await second.checkout(
    one, under: root.appendingPathComponent("Private"), proxies: false)
  let copy = try await ProjectFile.read(privateURL)
  #expect(
    copy.editing.workshop.origin == one.base
      && copy.clips[0].media?.url.path.hasPrefix(folder.path) == false)
  let before = try #require(try await first.read())
  let access = try await first.update(.grant(editor), from: before)
  await #expect(throws: ExchangeError.self) {
    try await first.update(.handoff(editor), from: before)
  }
  let secondVersion = try await first.publish(
    copy, label: "Two", expected: access, resolve: false, proxies: false)
  let latest = try #require(try await first.read())
  let pass = try await first.update(.handoff(editor), from: latest)
  await #expect(throws: ExchangeError.self) {
    try await first.publish(
      copy, label: "Old editor", expected: pass, resolve: true, proxies: false)
  }
  await #expect(throws: ExchangeError.self) {
    try await second.publish(copy, label: "Offline", expected: pass, resolve: false, proxies: false)
  }
  let replacement = try await second.publish(
    copy, label: "Resolve", expected: pass, resolve: true, proxies: false)
  #expect(replacement.parents == [secondVersion.id])
  let end = try #require(try await first.read())
  #expect(end.heads == [replacement.id] && end.versions.count == 3)
  let revoked = try await first.update(.revoke(editor), from: end)
  #expect(revoked.team.holder == owner && !revoked.team.canEdit(editor))
  #expect(try await ProjectFile.read(privateURL).editing.workshop.origin == one.base)
}
