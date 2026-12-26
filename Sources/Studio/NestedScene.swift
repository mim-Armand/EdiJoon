import SwiftUI

extension Studio {
  func sceneDraft(_ range: Range<Int>) throws -> Studio {
    let shots = clips.filter { $0.interval.overlaps(range) }
    guard !range.isEmpty, shots.map(\.position).min() == range.lowerBound,
      shots.map(\.end).max() == range.upperBound,
      shots.allSatisfy({ $0.position >= range.lowerBound && $0.end <= range.upperBound }),
      !clips.contains(where: {
        ($0.end == range.lowerBound || $0.end == range.upperBound)
          && ($0.crossfade > 0 || $0.picture.transitionFrames > 0)
      })
    else { throw WorkshopError.handles }
    guard shots.allSatisfy({ $0.media != nil }) else { throw WorkshopError.source }
    guard shots.allSatisfy({ unlocked($0.layer) }) else { throw WorkshopError.locked }
    guard !shots.contains(where: \.staleScene) else { throw WorkshopError.sceneRefresh }
    let draft = Studio(motion: motion, independent: true, empty: true)
    draft.sources = sources
    draft.nextSourceID = nextSourceID
    var state = EditingState()
    state.tracks = editing.tracks
    state.items = editing.items
    state.customCanvas = editing.customCanvas
    let a = range.lowerBound
    for var title in overlays where (title.start..<title.end).overlaps(range) {
      guard title.start >= a, title.end <= range.upperBound else { throw WorkshopError.handles }
      title.start -= a
      title.end -= a
      state.overlays.append(title)
    }
    state.notes = orderedNotes.compactMap { note in
      var note = note
      let frame = note.at(clips)
      guard range.contains(frame) else { return nil }
      note.frame = frame - a
      return note
    }
    let rebased = shots.map { shot in
      var shot = shot
      shot.position -= a
      return shot
    }
    guard
      draft.publish(
        rebased, state: state, canvas: format, opening: true,
        gains: shots.map { $0.mutedGain ?? max($0.gain, 0.01) })
    else { throw WorkshopError.invalid }
    return draft
  }

  @MainActor func renderScene(
    name: String, range: Range<Int>?, destination: URL? = nil,
    progress: @escaping @Sendable (Double) async -> Void
  ) async throws {
    let stamp = EditStamp(self)
    let draft = try range.map(sceneDraft) ?? draftCut()
    let existing = editing.workshop.links.first { $0.id == editing.sequenceID }
    if range == nil {
      guard let existing, let old = library[existing.art],
        old.frameCount(at: rate) == draft.lookup.end,
        !old.hasVideo || old.format?.size == draft.pictureCanvas
      else { throw WorkshopError.duration }
      guard
        !(editing.sequences ?? []).contains(where: { cut in
          cut.clips.contains { $0.art == existing.art && cut.tracks[$0.layer].locked }
        })
      else { throw WorkshopError.locked }
    }
    var options = ExportOptions.defaults(draft.clips)
    options.quality = .high
    let file =
      try destination
      ?? CreatorFiles.newFile(ext: options.container.movie ? "mov" : "m4a", stem: name)
    guard !FileManager.default.fileExists(atPath: file.path) else {
      throw ExportFailure.destination
    }
    var installed = false
    var rendered = false
    defer { if rendered && !installed { try? FileManager.default.removeItem(at: file) } }
    try await MediaExport.write(
      draft.clips, format: draft.format, to: file, options: options, progress: progress)
    rendered = true
    let source = try await MediaSource.open(file)
    try Task.checkCancellation()
    guard stamp == EditStamp(self) else { throw WorkshopError.stale }
    let art = nextSourceID
    guard art < Int(Int32.max), source.frameCount(at: rate) >= draft.lookup.end else {
      throw WorkshopError.duration
    }
    var state = editing
    state.library = library.keys.sorted() + [art]
    var result = clips
    if let range {
      let child = AlternateCut(studio: draft, name: name)
      state.sequenceID = state.sequenceID ?? UUID()
      state.sequenceName = state.sequenceName ?? "Main"
      state.sequences = (state.sequences ?? []) + [child]
      state.workshop.links.append(NestedSource(id: child.id, art: art))
      state.selection = nil
      state.overlays.removeAll { $0.burn && range.contains($0.start) }
      state.notes = orderedNotes.map { note in
        var n = note
        if n.kind == .clip, range.contains(n.at(clips)) {
          n.frame = n.at(clips)
          n.kind = .timeline
          n.clipID = nil
          n.sourceFrame = nil
        }
        return n
      }
      result.removeAll { $0.interval.overlaps(range) }
      let solo = state.tracks.contains(where: \.solo)
      let neutral = state.tracks.first {
        !$0.locked && !$0.hidden && !$0.mute && $0.solo == solo && $0.gain == 1 && $0.pan == 0
          && $0.content == .linked
      }
      let layer = neutral?.layer ?? state.tracks.count
      if neutral == nil { state.tracks.append(EditTrack(layer: layer, name: "Scenes", solo: solo)) }
      result.append(
        Clip(
          id: nextClipID, art: art, title: source.name, duration: Double(range.count) / rate.fps,
          gain: 1, position: range.lowerBound, layer: layer,
          sourceFrames: source.frameCount(at: rate), media: source, rate: rate))
    } else if let existing, let old = library[existing.art], var cuts = state.sequences,
      var workshop = state.specialist,
      let index = workshop.links.firstIndex(of: existing)
    {
      guard source.hasVideo == old.hasVideo, source.hasAudio == old.hasAudio else {
        throw WorkshopError.duration
      }
      for i in cuts.indices {
        let clock = cuts[i].format?.rate ?? .standard
        for j in cuts[i].clips.indices where cuts[i].clips[j].art == existing.art {
          let part = cuts[i].clips[j]
          guard part.offset + part.length <= source.frameCount(at: clock) else {
            throw WorkshopError.duration
          }
          cuts[i].clips[j].art = art
        }
      }
      workshop.links[index].art = art
      workshop.links[index].stale = false
      state.specialist = workshop
      state.sequences = cuts
    } else {
      throw WorkshopError.invalid
    }
    // Publishing immediately prunes the registry against the new timeline.
    nextSourceID = art + 1
    sources[art] = source
    guard publish(result, state: state, canvas: format) else {
      nextSourceID = art
      sources[art] = nil
      throw WorkshopError.invalid
    }
    installed = true
  }
}

struct NestedPanel: View {
  @ObservedObject var studio: Studio
  @State private var name = "Scene"
  @State private var whole = false
  @State private var message = ""
  @State private var working: Task<Void, Never>?
  @State private var amount = 0.0
  private var range: Range<Int>? { whole ? 0..<studio.lookup.end : studio.editing.selection }
  private func render(_ range: Range<Int>?) {
    amount = 0
    message = ""
    working = Task { @MainActor in
      defer { working = nil }
      do {
        try await studio.renderScene(
          name: range == nil ? studio.editing.sequenceName ?? name : name, range: range
        ) { p in await MainActor.run { amount = p } }
        message = String(localized: "Scene rendered. Undo restores the previous edit.")
      } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }
  }
  var body: some View {
    Form {
      Section {
        TextField("Scene name", text: $name)
        Picker("Include", selection: $whole) {
          Text("Marked range").tag(false)
          Text("Whole cut").tag(true)
        }.pickerStyle(.segmented)
        if let range {
          Text(
            "\(range.count) frames · \(studio.clips.filter{$0.interval.overlaps(range)}.count) shots"
          ).monospacedDigit()
        } else {
          Text("Mark complete shots in Scene & range first.").foregroundStyle(.secondary)
        }
        Button("Collapse to scene", systemImage: "rectangle.stack.badge.plus") {
          if let range { render(range) }
        }
        .disabled(
          range == nil || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || name.count > 80 || !studio.imported)
      } header: {
        Text("New scene")
      } footer: {
        Text(
          "Keeps the editable shots in Sequences and makes one high quality playback file. Import recordings first. Keep titles and transitions inside the range."
        )
      }
      .disabled(working != nil)
      if working != nil {
        ProgressView(value: amount)
        Button("Cancel", role: .cancel) { working?.cancel() }
      }
      if !message.isEmpty { Text(message) }
      ForEach(studio.editing.workshop.links) { link in
        if link.stale {
          Label(
            "Refresh required · \(studio.editing.sequences?.first(where:{$0.id==link.id})?.name ?? studio.editing.sequenceName ?? "Scene")",
            systemImage: "arrow.clockwise.circle"
          ).foregroundStyle(.orange)
        }
        if link.id == studio.editing.sequenceID {
          Section("Editing this scene") {
            Button("Refresh all uses", systemImage: "arrow.triangle.2.circlepath") { render(nil) }
            Text(
              "Refresh after editing the shots. Keep the length, canvas and audio layout unchanged. For nested scenes refresh the innermost first."
            ).foregroundStyle(.secondary)
          }.disabled(working != nil)
        } else if let cut = studio.editing.sequences?.first(where: { $0.id == link.id }) {
          Section {
            Button("Open shots") {
              message =
                studio.activateSequence(link.id) ? "" : WorkshopError.invalid.localizedDescription
            }
            Button("Append to main track") {
              guard let source = studio.library[link.art],
                studio.placeSource(
                  art: link.art, range: 0..<Int(source.frameCount(at: studio.rate)),
                  content: .linked, mode: .append, layer: 0)
              else {
                message = String(
                  localized:
                    "Check the main track is unlocked and this edit would not create a loop.")
                return
              }
              message = String(localized: "Added to the timeline.")
            }.disabled(studio.library[link.art]?.isOffline != false)
          } header: {
            Text(cut.name)
          }.disabled(working != nil)
        }
      }
    }.formStyle(.grouped).navigationTitle("Nested scenes").onDisappear { working?.cancel() }
  }
}
