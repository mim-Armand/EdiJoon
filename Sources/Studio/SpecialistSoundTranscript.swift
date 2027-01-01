import SwiftUI

// A single map drives picture, sound, caption translations, titles and
// marks. Searching the source-sorted slices avoids an O(cues × cuts) walk
// when a transcript search creates a long sequence of very short excerpts.
struct TranscriptMap {
  struct Slice {
    let source: Range<Int>
    let shift: Int
    func moved(_ range: Range<Int>) -> Range<Int> {
      (range.lowerBound + shift)..<(range.upperBound + shift)
    }
  }
  private var slices = [Slice]()
  init?(keeping ranges: [Range<Int>], end: Int) {
    var cursor = 0
    for range in ranges {
      guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= end,
        cursor <= end - range.count
      else { return nil }
      if let previous = slices.last, previous.source.upperBound == range.lowerBound {
        slices[slices.count - 1] = Slice(
          source: previous.source.lowerBound..<range.upperBound, shift: previous.shift)
      } else {
        slices.append(Slice(source: range, shift: cursor - range.lowerBound))
      }
      cursor += range.count
    }
    slices.sort { $0.source.lowerBound < $1.source.lowerBound }
    guard
      zip(slices, slices.dropFirst()).allSatisfy({ $0.source.upperBound <= $1.source.lowerBound })
    else { return nil }
  }
  func parts(_ range: Range<Int>) -> ArraySlice<Slice> {
    var lo = 0
    var hi = slices.count
    while lo < hi {
      let mid = (lo + hi) / 2
      if slices[mid].source.upperBound <= range.lowerBound { lo = mid + 1 } else { hi = mid }
    }
    var last = lo
    while last < slices.count, slices[last].source.lowerBound < range.upperBound { last += 1 }
    return slices[lo..<last]
  }
  func map(_ frame: Int) -> Int? {
    parts(frame..<(frame + 1)).first.map { frame + $0.shift }
  }

  // An all-track ripple keeps the surviving part of a marked export
  // interval contiguous, even when the deletion cuts through its middle.
  func mappedSelection(_ range: Range<Int>) -> Range<Int>? {
    let kept = parts(range)
    guard let first = kept.first, let last = kept.last else { return nil }
    let start = first.moved(range.clamped(to: first.source)).lowerBound
    let end = last.moved(range.clamped(to: last.source)).upperBound
    return start < end ? start..<end : nil
  }

  struct PinChange: Identifiable {
    let id: UUID
    let original: Int
    let revised: Int?
  }

  // Version pins belong to the reviewed cut. Warn before applying the edit
  // without overwriting the reviewer's position or a later manual re-pin.
  func affectedPins(in studio: Studio) -> [PinChange] {
    guard let sequence = studio.editing.sequenceID else { return [] }
    return studio.editing.workshop.feedback.compactMap { pin -> PinChange? in
      guard pin.target == sequence else { return nil }
      let original = pin.position(at: studio.rate)
      guard original < studio.lookup.end else { return nil }
      let revised = map(original)
      guard revised != original else { return nil }
      return PinChange(id: pin.id, original: original, revised: revised)
    }.sorted { $0.original < $1.original }
  }

  func mappedOverlays(_ overlays: [TextOverlay]) -> [TextOverlay]? {
    var result = [TextOverlay]()
    var spans = [Range<Int>]()
    for item in overlays {
      let range = item.start..<item.end
      spans.removeAll(keepingCapacity: true)
      for slice in parts(range) {
        spans.append(slice.moved(range.clamped(to: slice.source)))
      }
      // Search in source order, then rejoin each cue in playback order.
      // Moving a passage inside a title must not restart its animation.
      if spans.count > 1 { spans.sort { $0.lowerBound < $1.lowerBound } }
      for (i, times) in spans.enumerated() {
        if i > 0 && result.last?.end == times.lowerBound {
          result[result.count - 1].end = times.upperBound
          continue
        }
        guard result.count < 10_000 else { return nil }
        var copy = item
        if i > 0 { copy.id = UUID() }
        copy.start = times.lowerBound
        copy.end = times.upperBound
        result.append(copy)
      }
    }
    // The original overlay order determines stacking in the compositor.
    return result
  }

  static func moving(_ range: Range<Int>, before: Int, end: Int) -> [Range<Int>]? {
    guard range.lowerBound >= 0, range.upperBound <= end, !range.isEmpty,
      (0...end).contains(before), before < range.lowerBound || before > range.upperBound
    else { return nil }
    let start = range.lowerBound
    let stop = range.upperBound
    let order =
      before < start
      ? [0..<before, range, before..<start, stop..<end]
      : [0..<start, stop..<before, range, before..<end]
    return order.filter { !$0.isEmpty }
  }
}

extension Studio {
  func transcriptDraft(keeping ranges: [Range<Int>]) -> Studio? {
    guard let map = TranscriptMap(keeping: ranges, end: lookup.end),
      let edit = mappedCut(map, keepSelection: false),
      let draft = try? auditionCopy(),
      draft.applyScene(edit.clips, state: edit.state, joins: edit.joins)
    else { return nil }
    return draft
  }

  // Transcript edits and all-track ripple both cut the entire program.
  // Compute a proposal once, so a live edit can commit in a single undo step
  // without rebuilding a preview or copying media grants.
  func mappedCut(_ map: TranscriptMap, keepSelection: Bool)
    -> (clips: [Clip], state: EditingState, joins: [Int: Int])?
  {
    guard let overlays = map.mappedOverlays(editing.overlays) else { return nil }
    var state = editing
    state.selection = keepSelection ? editing.selection.flatMap(map.mappedSelection) : nil
    state.overlays = overlays
    var result = [Clip]()
    var serial = nextClipID
    var splitSync = [UUID: [Int: UUID]]()
    var fragmentIDs = [Int: [Int: Int]]()
    var syncCounts = [UUID: Int]()
    var joins = [Int: Int]()
    let hasClipNotes = editing.notes?.contains { $0.clipID != nil } == true
    for clip in clips {
      let pieces = map.parts(clip.interval)
      if !unlocked(clip.layer) {
        guard pieces.count == 1, let slice = pieces.first, slice.shift == 0,
          clip.interval.clamped(to: slice.source) == clip.interval
        else { return nil }
      }
      for (i, slice) in pieces.enumerated() {
        guard result.count < 4096 else { return nil }
        let id = i == 0 ? clip.id : serial
        if i != 0 { serial += 1 }
        let range = clip.interval.clamped(to: slice.source)
        var part = clip.portion(range, id: id)
        part.position += slice.shift
        var options = editing.items[clip.id] ?? ClipOptions()
        if range.upperBound == slice.source.upperBound && range.upperBound < lookup.end {
          part.crossfade = 0
          part.picture.removeTransition()
        }
        if part.crossfade > 0, id != clip.id,
          let next = lookup.hit(clip.end, in: clips, layer: clip.layer)
        {
          joins[id] = clips[next].id
        }
        if !unlocked(clip.layer)
          && (part.picture != clip.picture || part.crossfade != clip.crossfade)
        {
          return nil
        }
        options.picture = part.picture
        if let sync = options.sync {
          let key = slice.source.lowerBound
          let fresh = splitSync[sync]?[key] ?? (splitSync[sync] == nil ? sync : UUID())
          splitSync[sync, default: [:]][key] = fresh
          options.sync = fresh
          syncCounts[fresh, default: 0] += 1
        }
        if options != ClipOptions() { state.items[id] = options }
        if hasClipNotes { fragmentIDs[clip.id, default: [:]][slice.source.lowerBound] = id }
        result.append(part)
      }
    }
    for part in result {
      if let sync = state.items[part.id]?.sync, syncCounts[sync] != 2 {
        state.items[part.id]?.sync = nil
      }
    }
    let byID = hasClipNotes ? Dictionary(uniqueKeysWithValues: clips.map { ($0.id, $0) }) : [:]
    state.notes = editing.notes?.compactMap { note in
      var copy = note
      if let id = note.clipID, let source = note.sourceFrame, let clip = byID[id] {
        let frame = max(
          clip.position, min(clip.end - 1, clip.position + source - clip.sourceOffset))
        guard let slice = map.parts(frame..<(frame + 1)).first,
          let mappedID = fragmentIDs[id]?[slice.source.lowerBound]
        else { return nil }
        copy.clipID = mappedID
        copy.frame = frame + slice.shift
      } else {
        guard let frame = map.map(note.frame) else { return nil }
        copy.frame = frame
      }
      return copy
    }
    return (result, state, joins)
  }

  // Keep the original picture and time, substituting a user-auditioned
  // patch of ambience for speech. Music and effects pass through untouched.
  func roomToneDraft(replacing range: Range<Int>, with id: Int, sample: Range<Int>) -> Studio? {
    guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= lookup.end,
      let source = clips.first(where: { $0.id == id }), source.hasAudio,
      source.media?.isOffline == false,
      !sample.isEmpty, sample.clamped(to: source.interval) == sample, !sample.overlaps(range),
      editing.tracks.count < 32, 1 + (range.count - 1) / sample.count <= 4096 - clips.count
    else { return nil }
    var state = editing
    var found = false
    let windows = audibleWindows()
    for c in clips where c.audio.bus == .main || c.audio.bus == .dialogue {
      guard let frames = windows[c.id], frames.overlaps(range) else { continue }
      guard unlocked(c.layer) else { return nil }
      let overlap = frames.clamped(to: range)
      let a =
        c.sourceStart + Double(overlap.lowerBound - c.position) / rate.fps - c.audio.delaySeconds
      let b =
        c.sourceStart + Double(overlap.upperBound - c.position) / rate.fps - c.audio.delaySeconds
      if b > 0 {
        guard state.items[c.id, default: ClipOptions()].audio.redact(a..<b) else { return nil }
        found = true
      }
    }
    guard found else { return nil }
    let layer = state.tracks.count
    state.tracks.append(EditTrack(layer: layer, name: "Room tone", content: .sound))
    let remaining = [0..<range.lowerBound, range.upperBound..<rate.frameLimit].filter {
      !$0.isEmpty
    }
    var labels = state.overlays.filter { $0.kind != .caption }
    for cue in state.overlays where cue.kind == .caption {
      var first = true
      for span in remaining {
        let visible = (cue.start..<cue.end).clamped(to: span)
        if visible.isEmpty { continue }
        var part = cue
        if !first { part.id = UUID() }
        part.start = visible.lowerBound
        part.end = visible.upperBound
        labels.append(part)
        first = false
      }
    }
    state.overlays = labels
    var result = clips
    var serial = nextClipID
    for start in stride(from: range.lowerBound, to: range.upperBound, by: sample.count) {
      let length = min(sample.count, range.upperBound - start)
      var patch = source.portion(sample.lowerBound..<(sample.lowerBound + length), id: serial)
      patch.position = start
      patch.layer = layer
      patch.content = .sound
      patch.fadeIn = length >= 4 ? 1 : 0
      patch.fadeOut = patch.fadeIn
      patch.crossfade = 0
      var options = ClipOptions(content: .sound)
      options.audio = source.audio
      options.audio.route = mixRoute(.effects)
      state.items[serial] = options
      result.append(patch)
      serial += 1
    }
    guard let draft = try? auditionCopy(), draft.applyScene(result, state: state) else {
      return nil
    }
    return draft
  }
}

// Keep the cue list and its selection together. A navigation destination
// can outlive the transcript that created it, including during undo.
struct TranscriptPassage {
  let cues: [TextOverlay]
  let index: Int
  private let revision: UInt64
  private let project: UUID

  init?(cues: [TextOverlay], index: Int, studio: Studio) {
    guard cues.indices.contains(index) else { return nil }
    self.cues = cues
    self.index = index
    revision = studio.revision
    project = studio.projectID
  }

  func isCurrent(in studio: Studio) -> Bool {
    studio.projectID == project && studio.revision == revision
  }

  func lastIndex(through: Int) -> Int {
    min(cues.count - 1, max(index, through))
  }
}

struct TranscriptEditPanel: View {
  @ObservedObject var studio: Studio
  @State private var query = ""
  @State private var language = ""
  var body: some View {
    let cues = studio.overlays.filter { $0.kind == .caption && $0.start < studio.lookup.end }.sorted
    { $0.start < $1.start }
    let languages = Set(cues.map { $0.language ?? "" }).sorted()
    let track = languages.contains(language) ? language : (languages.first ?? "")
    let visible = cues.filter { ($0.language ?? "") == track }
    List {
      Section {
        NavigationLink {
          SpeechCaptionPanel(studio: studio) { language = $0 }
        } label: {
          Label("Generate transcript", systemImage: "waveform.and.mic")
        }
        if languages.count > 1 {
          Picker("Transcript", selection: Binding(get: { track }, set: { language = $0 })) {
            ForEach(languages, id: \.self) { code in
              Text(
                code.isEmpty
                  ? "Default" : Locale.current.localizedString(forIdentifier: code) ?? code
              ).tag(code)
            }
          }
        }
      } footer: {
        Text("Choose the first line of a passage. All caption languages follow speech edits.")
      }
      if cues.isEmpty {
        ContentUnavailableView(
          "No timed speech yet", systemImage: "captions.bubble",
          description: Text("Generate captions from a recording or import a caption file to begin.")
        )
      } else {
        ForEach(
          Array(visible.enumerated()).filter {
            query.isEmpty || $0.element.displayText.localizedCaseInsensitiveContains(query)
          }, id: \.element.id
        ) { index, cue in
          NavigationLink {
            if let passage = TranscriptPassage(cues: visible, index: index, studio: studio) {
              PassageEditor(studio: studio, passage: passage)
            }
          } label: {
            VStack(alignment: .leading, spacing: 6) {
              Text(CreatorClock.display(cue.start, rate: studio.rate)).font(
                .caption.monospacedDigit()
              ).foregroundStyle(.secondary)
              Text(cue.displayText).lineLimit(4).multilineTextAlignment(.leading)
            }.padding(.vertical, 4)
          }
        }
      }
    }
    .searchable(text: $query, prompt: "Find words or a speaker")
    .navigationTitle("Transcript edit")
  }
}

private struct PassageEditor: View {
  enum Operation: String, CaseIterable {
    case remove = "Remove and close gap"
    case move = "Move passage"
    case fill = "Replace with room tone"
    case fix = "Correct caption"
  }
  @ObservedObject var studio: Studio
  @State private var passage: TranscriptPassage
  @State private var through: Int
  @State private var before = -1
  @State private var mode = Operation.remove
  @State private var replacement = ""
  @State private var recording = -1
  @State private var begin = 0
  @State private var length = 1
  @State private var preview: PassagePreview?
  @State private var issue = ""
  @Environment(\.dismiss) private var dismiss
  init(studio: Studio, passage: TranscriptPassage) {
    self.studio = studio
    _passage = State(initialValue: passage)
    _through = State(initialValue: passage.index)
  }
  private var cues: [TextOverlay] { passage.cues }
  private var index: Int { passage.index }
  private var first: TextOverlay { cues[index] }
  private var endIndex: Int { mode == .fix ? index : passage.lastIndex(through: through) }
  private var range: Range<Int> {
    let end = cues[index...endIndex].map(\.end).max() ?? first.end
    return first.start..<max(first.start, min(end, studio.lookup.end))
  }
  private var sounds: [Clip] {
    studio.clips.filter { $0.hasAudio && $0.media?.isOffline == false && $0.mixGain > 0 }
  }
  private var destinations: [Int] {
    let span = range
    return cues.indices.filter {
      cues[$0].start < span.lowerBound || cues[$0].start > span.upperBound
    }
  }
  private func label(_ cue: TextOverlay) -> String {
    "\(CreatorClock.display(cue.start,rate:studio.rate)) · \(cue.displayText.prefix(48))"
  }
  var body: some View {
    if passage.isCurrent(in: studio) {
      editor
    } else {
      ContentUnavailableView(
        "Transcript changed", systemImage: "captions.bubble",
        description: Text("Return to the transcript to select a current passage."))
    }
  }
  private var editor: some View {
    Form {
      Section {
        Picker("Action", selection: $mode) {
          ForEach(Operation.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        if mode != .fix {
          Picker("Through", selection: $through) {
            ForEach(index..<cues.count, id: \.self) { i in
              Text(i == index ? "This line" : label(cues[i])).tag(i)
            }
          }
        }
        Text(first.displayText)
        if endIndex > index {
          if endIndex > index + 1 {
            Text("… \(endIndex-index-1) lines …").foregroundStyle(.secondary)
          }
          Text(cues[endIndex].displayText)
        }
        Text(
          "\(CreatorClock.display(range.lowerBound,rate:studio.rate)) – \(CreatorClock.display(range.upperBound,rate:studio.rate))"
        )
        .font(.footnote.monospacedDigit())
      } header: {
        Text("Selected speech")
      }
      switch mode {
      case .remove:
        Text(
          "Removes this time from every track. The next shot and its room tone move up to the cut.")
      case .move:
        Section {
          Picker("Insert before", selection: $before) {
            ForEach(destinations, id: \.self) { i in Text(label(cues[i])).tag(i) }
            Text("End of timeline").tag(-1)
          }
        } footer: {
          Text("Moves the passage on every track, including picture, music and captions.")
        }
      case .fill: ambience
      case .fix:
        Section {
          TextField("Corrected line", text: $replacement, axis: .vertical).lineLimit(2...6)
        } footer: {
          Text("Changes the caption text only.")
        }
      }
      Section {
        Button("Preview edit", systemImage: "play.rectangle") { audition() }
          .buttonStyle(.borderedProminent).disabled(range.isEmpty)
        if !issue.isEmpty { Text(issue).font(.footnote) }
      }
    }.formStyle(.grouped).navigationTitle("Edit passage")
      .onAppear {
        through = index
        replacement = first.text
        if let next = destinations.first { before = next }
        recording =
          sounds.first(where: { $0.interval.overlaps(range) })?.id ?? sounds.first?.id ?? -1
      }
      .onChange(of: recording) { _, _ in suggestTone() }
      .onChange(of: through) { _, _ in
        if !destinations.contains(before) { before = destinations.first ?? -1 }
        suggestTone()
      }
      .sheet(item: $preview) { proposal in
        PassageReview(studio: studio, proposal: proposal) { dismiss() }
      }
  }

  @ViewBuilder private var ambience: some View {
    Section {
      if sounds.isEmpty {
        Text("Add an audible recording with a quiet patch to sample.")
      } else {
        Picker("Sample from", selection: $recording) {
          ForEach(sounds) { clip in
            Text(
              "\(clip.track) · \(clip.title) · \(CreatorClock.display(clip.position,rate:studio.rate))"
            ).tag(clip.id)
          }
        }
        if let clip = sounds.first(where: { $0.id == recording }) {
          FrameEntry(title: "Start frame", value: $begin, limits: clip.position...(clip.end - 1))
          FrameEntry(title: "Frames", value: $length, limits: 1...max(1, clip.end - begin))
            .onChange(of: begin) { _, _ in length = min(length, max(1, clip.end - begin)) }
          if let envelope = clip.media?.waveform.envelope {
            let a =
              clip.sourceStart + Double(begin - clip.position) / clip.rate.fps
              - clip.audio.delaySeconds
            let peak = envelope.peak(from: a, to: a + Double(length) / clip.rate.fps)
            LabeledContent(
              "Source peak", value: peak > 0 ? "\(Int((20*log10(peak)).rounded())) dBFS" : "Silence"
            )
          }
          if (begin..<(begin + length)).overlaps(range) {
            Text("Choose a patch outside the selected speech.").foregroundStyle(.orange)
          }
        }
      }
    } header: {
      Text("Quiet patch on the timeline")
    } footer: {
      Text(
        "Replaces dialogue and direct sound with a repeating clip on the Effects bus. Picture, music and effects stay in place. Listen for unwanted words before applying."
      )
    }
  }

  private func suggestTone() {
    guard let source = sounds.first(where: { $0.id == recording }) else { return }
    if let media = source.media { media.waveform.start(media) }
    // Prefer the nearest space between captioned passages.
    var cursor = source.position
    var spaces = [Range<Int>]()
    for cue in cues {
      if cue.start >= source.end { break }
      if cue.start > cursor { spaces.append(cursor..<cue.start) }
      cursor = max(cursor, cue.end)
    }
    if cursor < source.end { spaces.append(cursor..<source.end) }
    let candidates = spaces.filter {
      !$0.overlaps(range) && $0.count >= max(1, Int(studio.rate.fps / 6))
    }
    let best = candidates.min {
      abs($0.lowerBound - range.lowerBound) < abs($1.lowerBound - range.lowerBound)
    }
    begin = best?.lowerBound ?? source.position
    length = min(best?.count ?? source.frames, max(1, Int(studio.rate.fps)), range.count)
  }

  private func audition() {
    guard passage.isCurrent(in: studio), !range.isEmpty, studio.overlays.contains(first) else {
      issue = "Reopen the updated transcript."
      return
    }
    var candidate: Studio?
    var pins: [TranscriptMap.PinChange] = []
    var focus = range.lowerBound
    let end = studio.lookup.end
    switch mode {
    case .remove:
      let order = [0..<range.lowerBound, range.upperBound..<end].filter { !$0.isEmpty }
      pins = TranscriptMap(keeping: order, end: end)?.affectedPins(in: studio) ?? []
      candidate = studio.transcriptDraft(keeping: order)
    case .move:
      guard before == -1 || destinations.contains(before) else {
        issue = "Choose a current insertion point."
        return
      }
      let target = before >= 0 ? cues[before].start : end
      guard let order = TranscriptMap.moving(range, before: target, end: end) else {
        issue = "Choose a different insertion point."
        return
      }
      focus = target < range.lowerBound ? target : target - range.count
      pins = TranscriptMap(keeping: order, end: end)?.affectedPins(in: studio) ?? []
      candidate = studio.transcriptDraft(keeping: order)
    case .fill:
      candidate = studio.roomToneDraft(
        replacing: range, with: recording, sample: begin..<(begin + length))
    case .fix:
      if let draft = try? studio.auditionCopy() {
        var labels = draft.overlays
        guard let i = labels.firstIndex(where: { $0.id == first.id }) else { return }
        labels[i].text = replacement
        if draft.setOverlays(labels) { candidate = draft }
      }
    }
    guard let candidate else {
      switch mode {
      case .fill:
        issue =
          "Check the sample range, dialogue routing, track locks and space for another sound track."
      case .fix: issue = "Enter a different, nonempty caption."
      default: issue = "Unlock affected tracks and check the project’s clip and caption limits."
      }
      return
    }
    issue = ""
    preview = PassagePreview(
      draft: candidate, revision: studio.revision, project: studio.projectID, action: mode.rawValue,
      language: first.language, start: range.lowerBound, focus: focus, pins: pins)
  }
}

private struct PassagePreview: Identifiable {
  let id = UUID()
  let draft: Studio
  let revision: UInt64
  let project: UUID
  let action: String
  let language: String?
  let start: Int
  let focus: Int
  let pins: [TranscriptMap.PinChange]
}

private struct PassageReview: View {
  @ObservedObject var studio: Studio
  let proposal: PassagePreview
  let applied: () -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var after = true
  @State private var issue = ""
  @State private var monitor: Studio?
  var body: some View {
    let shown = after ? proposal.draft : studio
    let focus = after ? proposal.focus : proposal.start
    let start = max(0, focus - Int(shown.rate.fps * 1.5))
    NavigationStack {
      List {
        Section {
          Picker("Compare", selection: $after) {
            Text("Before").tag(false)
            Text("After").tag(true)
          }.pickerStyle(.segmented)
          if let monitor {
            ReviewPlayer(studio: monitor, start: start).id(ObjectIdentifier(monitor))
          }
          LabeledContent(
            "Timeline", value: CreatorClock.display(shown.lookup.end, rate: shown.rate))
          Text(
            "Plays the complete mix with this transcript visible. Export caption settings are unchanged."
          ).font(.caption)
        }
        if !proposal.pins.isEmpty {
          Section {
            Label(
              "Frame comments to review · \(proposal.pins.count)",
              systemImage: "exclamationmark.triangle")
            Text(
              "Comments stay pinned to their original frames. Check these positions after applying the edit."
            )
            ForEach(proposal.pins) { pin in
              LabeledContent(
                CreatorClock.display(pin.original, rate: shown.rate),
                value: pin.revised.map { CreatorClock.display($0, rate: shown.rate) }
                  ?? "Footage removed"
              )
              .font(.footnote.monospacedDigit())
            }
          }
        }
        Section("Around the cut") {
          let lines = shown.overlays.filter {
            $0.kind == .caption && $0.language == proposal.language && $0.end > start
          }.sorted { $0.start < $1.start }.prefix(4)
          if lines.isEmpty { Text("No more speech.") }
          ForEach(lines) { line in
            Text("\(CreatorClock.display(line.start,rate:shown.rate)) · \(line.displayText)")
          }
        }
        if !issue.isEmpty { Text(issue) }
      }.navigationTitle(proposal.action)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            Button("Apply") {
              guard studio.revision == proposal.revision, studio.projectID == proposal.project,
                // The audition has already reconciled every join, including
                // crossfades carried to a newly split outgoing clip.
                studio.publish(
                  proposal.draft.clips, state: proposal.draft.editing, canvas: studio.format)
              else {
                issue = "The timeline changed. Close this preview and try again."
                return
              }
              studio.jump(proposal.focus)
              dismiss()
              applied()
            }
          }
        }
        .task(id: after) {
          // Burn this track into the monitor only, including sidecar captions.
          if let copy = try? shown.auditionCopy() {
            var text = copy.overlays
            for i in text.indices where text[i].kind == .caption {
              text[i].burn = text[i].language == proposal.language
            }
            copy.setOverlays(text)
            monitor = copy
          } else {
            monitor = shown
          }
        }
    }
    #if os(macOS)
      .frame(minWidth: 460, minHeight: 520)
    #endif
  }
}
