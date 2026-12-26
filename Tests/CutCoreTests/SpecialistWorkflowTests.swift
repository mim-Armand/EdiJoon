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
  let sidecar = TextOverlay(kind: .caption, start: 30, end: 39, text: "Translation", burn: false)
  try #require(s.saveNote(kind: .chapter, name: "Scene start", body: "", at: 20))
  try #require(s.setOverlays([TextOverlay(start: 26, end: 36, text: "Scene"), sidecar]))
  try await s.renderScene(
    name: "Interior", range: 20..<60, destination: root.appendingPathComponent("first.mov")
  ) { _ in }
  let ref = try #require(s.editing.workshop.links.first)
  let parent = try #require(s.editing.sequenceID)
  #expect(
    s.clips.count == 2 && s.lookup.end == 60 && s.overlays == [sidecar]
      && s.orderedNotes.first?.frame == 20)
  try #require(
    s.placeSource(art: ref.art, range: 0..<40, content: .linked, mode: .append, layer: 0))
  let part = try #require(ClipRange(index: 1, frames: 20..<40, kind: .video, studio: s))
  try #require(s.editRange(.copy, part))
  try #require(s.activateSequence(ref.id))
  #expect(!s.paste(layer: 0, at: 40))
  #expect(s.overlays.first?.start == 6 && s.clips.map(\.sourceOffset) == [20, 40])
  #expect(!s.placeSource(art: ref.art, range: 0..<40, content: .linked, mode: .append, layer: 0))
  try #require(s.setOverlays([]))
  #expect(s.editing.workshop.links.first?.stale == true)
  try #require(s.activateSequence(parent))
  #expect(s.clips.filter(\.staleScene).count == 2)
  let check = await ExportCheck.inspect(
    s.clips, format: s.format, options: .defaults(s.clips), range: nil, folder: root)
  #expect(check.issues.contains(WorkshopError.sceneRefresh.localizedDescription))
  try #require(s.activateSequence(ref.id))
  try await s.renderScene(
    name: "Interior", range: nil, destination: root.appendingPathComponent("second.mov")
  ) { _ in }
  try #require(s.activateSequence(parent))
  let updated = try #require(s.editing.workshop.links.first)
  #expect(!updated.stale && !s.clips.contains(where: \.staleScene))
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
  let translation = TextOverlay(
    kind: .caption, start: 16, end: 31, text: "En privado", language: "es")
  try #require(s.setOverlays([cue, translation]))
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
  #expect(s.overlays == [cue, translation] && s.clips[0].audio.redactedRanges.isEmpty)
  try #require(s.setState(draft.editing))
  #expect(s.overlays[1].text != translation.text)
  #expect(s.overlays[0].text != cue.text && s.overlays[0].speaker == nil)
  #expect(s.clips[0].picture.specialist?.regions.count == 1)
  #expect(s.clips.map { $0.audio.redactedRanges.count } == [1, 1, 0])
  s.undo()
  #expect(
    s.overlays == [cue, translation] && s.clips[0].picture.specialist == nil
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
  #expect(one.manifestDigest.count == 32)
  let published = ProjectExchange.package(one.id, in: folder)
  await #expect(throws: ExchangeError.self) { try await ProjectFile.read(published) }
  await #expect(throws: ExchangeError.self) { try await ProjectFiles.inspect(published) }
  await #expect(throws: ExchangeError.self) {
    try await ProjectFile.savePortable(snap, to: published, updating: true)
  }
  snap.editing.workshop.origin = one.base
  try #require(s.setState(snap.editing))
  s.undo()
  #expect(s.editing.workshop.origin == one.base && s.editing.sequenceID == sequence)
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

@Test func studioGradesShareOneTableAcrossSequencesAndSplits() async throws {
  let s = try await workshopStudio()
  let lut = try PictureCube(
    name: "Grade", source: "LUT_3D_SIZE 8\n" + String(repeating: "0.1 0.2 0.3\n", count: 512))
  var edit = s.editing
  for clip in s.clips {
    edit.items[clip.id, default: ClipOptions()].picture.specialist = SpecialistPicture(lut: lut)
  }
  try #require(s.setState(edit))
  for i in 1...4 { try #require(s.duplicateSequence(name: "Version \(i)")) }
  let manifest = try await ProjectFile.encode(s.snapshotForSaving())
  let fields = try #require(try JSONSerialization.jsonObject(with: manifest) as? [String: Any])
  #expect((fields["colorTables"] as? [Any])?.count == 1)
  let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".edijoon")
  defer { try? FileManager.default.removeItem(at: file) }
  try manifest.write(to: file)
  let restored = try await ProjectFile.read(file)
  #expect(restored.editing == s.editing)
  var corrupt = fields
  corrupt["colorTables"] = []
  let data = try JSONSerialization.data(withJSONObject: corrupt)
  #expect(throws: (any Error).self) { try ProjectFile.validateManifest(data, portable: false) }
}

@Test func studioCompactPrivacyAndDelayedSoundStayWithSourceFrames() async throws {
  let s = try await workshopStudio()
  var shot = s.clips[1]
  let box = CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2)
  var options = ClipOptions()
  options.picture.scale = 1.5
  options.picture.addPrivacyBlur(rect: box, start: 1, end: 2)
  options.picture.resetFraming()
  options.offsetRecording(by: 0.75)
  let region = try #require(options.picture.specialist?.regions.first)
  #expect(region.start == 0.25 && region.end == 1.25 && region.keys.first?.time == 0.25)
  #expect(
    SpecialistPicture.regionTime(frame: 4, start: 10, end: 20, source: 1, rate: .standard) == 1)
  #expect(
    SpecialistPicture.regionTime(frame: 28, start: 10, end: 20, source: 1, rate: .standard) == 1.3)
  shot.audio.precision = SampleTiming(delay: 4800)
  #expect(CompactPlan([shot], margin: 0).segments.first?.span == 17..<40)
  shot.audio.precision = SampleTiming(delay: -4800)
  #expect(CompactPlan([shot], margin: 0).segments.first?.span == 20..<43)
  shot.audio.precision = SampleTiming(
    delay: 4800, lower: shot.sourceStart, upper: shot.sourceStart + shot.duration)
  #expect(CompactPlan([shot], margin: 0).segments.first?.span == 20..<40)
  #expect(shot.timedAudioFrames == 23..<40)
}

@Test func studioSteepRampsBoundDeviationAndPreserveRedactions() async throws {
  let s = try await workshopStudio()
  let curve = SpeedRamp(points: [.init(x: 0, speed: 0.25), .init(x: 1, speed: 4)])
  let duration = 600 * curve.durationFactor
  let sections = try curve.sections(duration: duration)
  var worst = 0.0
  for span in sections {
    let a = span.lowerBound
    let b = span.upperBound
    let error =
      abs(
        curve.outputFraction((a + b) / 2) - (curve.outputFraction(a) + curve.outputFraction(b)) / 2)
      * duration
    worst = max(worst, error)
  }
  #expect(worst < 0.001)
  var audio = CreatorAudioSettings()
  let accepted = audio.redact(0.1..<0.2)
  try #require(accepted)
  audio.retimeSpecialist(for: s.clips[0], duration: 1, reverse: false, ramp: curve)
  let mask = try #require(audio.redactedRanges.first)
  #expect(mask.contains(curve.outputFraction(0.15)) && mask.contains(curve.outputFraction(0.30)))
}

@Test func studioCopiedRedactionsAndBusMuteSurviveReplacementAndPaste() async throws {
  let s = try await workshopStudio()
  var state = s.editing
  let shot = s.clips[0]
  let target = s.clips[2]
  let box = CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2)
  var option = ClipOptions()
  option.picture.addPrivacyBlur(rect: box, start: 0, end: 0.6)
  option.audio.route = SoundRoute(bus: .dialogue)
  let masked = option.audio.redact(0.2..<0.5)
  try #require(masked)
  state.items[shot.id] = option
  try #require(s.setState(state))
  let range = try #require(ClipRange(index: 0, frames: 0..<20, kind: .video, studio: s))
  try #require(s.editRange(.copy, range))
  try #require(s.adjustBus(SoundRoute(bus: .dialogue, muted: true)))
  try #require(s.paste(layer: 0, at: 60))
  #expect(s.clips.last?.audio.route?.muted == true)
  s.select(2)
  let scene = SceneClipboard(parts: [s.clips[0]], options: [shot.id: option], span: 20)
  try #require(s.placeParts(scene, mode: .replace, layer: 0, at: 40))
  let pasted = try #require(s.clips.first { $0.id == target.id })
  #expect(
    pasted.picture.specialist?.regions.count == 1 && pasted.audio.redactedRanges == [0.2..<0.5])
}

@Test func studioExchangeRejectsAChangedManifestAndPermissionRace() async throws {
  let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let device = UUID()
  let sequence = UUID()
  let exchange = ProjectExchange(root, device: device)
  let room = try await exchange.create(sequence: sequence, name: "First")
  let s = try await workshopStudio()
  var snap = s.snapshotForSaving()
  snap.editing.sequenceID = sequence
  let version = try await exchange.publish(
    snap, label: "Test", expected: room, resolve: false, proxies: true)
  let before = try #require(try await exchange.read())
  let editor = UUID()
  let allowed = try await exchange.update(.grant(editor), from: before)
  snap.editing.workshop.origin = version.base
  await #expect(throws: ExchangeError.self) {
    try await exchange.publish(
      snap, label: "Race", expected: allowed, resolve: false, proxies: false
    ) { _ in
      _ = try? await exchange.update(.handoff(editor), from: allowed)
    }
  }
  let after = try #require(try await exchange.read())
  #expect(after.versions.count == 1 && after.team.holder == editor)
  let url = ProjectFile.manifestURL(ProjectExchange.package(version.id, in: root))
  var manifest = try Data(contentsOf: url)
  manifest.append(0x20)
  try manifest.write(to: url, options: .atomic)
  await #expect(throws: ExchangeError.self) {
    try await exchange.checkout(
      version, under: root.appendingPathComponent("Checkout"), proxies: true)
  }
}

@Test func studioProxyTransferValidatesStagedBytesAndHonorsBudget() async throws {
  let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let source = try await MediaFixtures.movie()
  let creator = MediaPreviewCache(
    root: root.appendingPathComponent("Source"), budget: 24 * 1_048_576)
  try await creator.createProxy(source)
  let key = try #require(source.previewID)
  let lease = try #require(await creator.proxy(key))
  let digest = try ProjectExchange.digest(lease.file)
  let receiver = MediaPreviewCache(
    root: root.appendingPathComponent("Receiver"), budget: 24 * 1_048_576)
  await #expect(throws: (any Error).self) {
    try await receiver.importPreview(lease.file, for: source, expected: Data())
  }
  #expect(await !receiver.hasProxy(source))
  try await receiver.importPreview(lease.file, for: source, expected: digest)
  #expect(await receiver.hasProxy(source))
  let small = MediaPreviewCache(root: root.appendingPathComponent("Small"), budget: 0)
  await #expect(throws: (any Error).self) {
    try await small.importPreview(lease.file, for: source, expected: digest)
  }
}

@Test func studioComparisonAtProjectLimitFindsSingleChangedSection() async throws {
  let s = try await workshopStudio()
  var shots = [Clip]()
  let original = s.clips[0]
  for i in 0..<4096 {
    var part = original
    part.id = i + 1
    part.position = 20 * i
    shots.append(part)
  }
  try #require(s.publish(shots, state: s.editing, canvas: s.format))
  let b = try s.draftCut()
  shots[2048].gain = 0.125
  try #require(b.publish(shots, state: b.editing, canvas: b.format))
  #expect(CutComparison(s, b).changes == [40960..<40980])
}
