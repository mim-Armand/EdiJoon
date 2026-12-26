import SwiftUI

enum TimingEdit: String, CaseIterable {
  case slip = "Slip"
  case slide = "Slide"

  func bounds(in studio: Studio, index: Int) -> ClosedRange<Int>? {
    guard studio.clips.indices.contains(index) else { return nil }
    let c = studio.clips[index]
    guard studio.unlocked(c.layer) else { return nil }
    if self == .slip {
      return -c.sourceOffset...max(0, Int(c.sourceFrames) - c.sourceOffset - c.frames)
    }
    guard let left = studio.lookup.hit(c.position - 1, in: studio.clips, layer: c.layer),
      let right = studio.lookup.hit(c.end, in: studio.clips, layer: c.layer)
    else { return nil }
    let a = studio.clips[left]
    let b = studio.clips[right]
    let earlier = min(a.frames - max(1, a.fadeIn + a.fadeOut + a.crossfade), b.sourceOffset)
    let later = min(
      Int(a.sourceFrames) - a.sourceOffset - a.frames,
      b.frames - max(1, b.fadeIn + b.fadeOut + b.crossfade))
    return -max(0, earlier)...max(0, later)
  }

  struct Change {
    var index: Int
    var clip: Clip
  }
  func preview(_ offset: Int, in studio: Studio, index: Int) -> [Change] {
    guard bounds(in: studio, index: index)?.contains(offset) == true else { return [] }
    var current = studio.clips[index]
    let fps = studio.rate.fps
    if self == .slip {
      current.sourceStart = Double(current.sourceOffset + offset) / fps
      return [Change(index: index, clip: current)]
    }
    guard
      let left = studio.lookup.hit(current.position - 1, in: studio.clips, layer: current.layer),
      let right = studio.lookup.hit(current.end, in: studio.clips, layer: current.layer)
    else { return [] }
    var a = studio.clips[left]
    var b = studio.clips[right]
    a.duration = Double(a.frames + offset) / fps
    current.position += offset
    b.position += offset
    b.duration = Double(b.frames - offset) / fps
    b.sourceStart = Double(b.sourceOffset + offset) / fps
    return [
      Change(index: left, clip: a), Change(index: index, clip: current),
      Change(index: right, clip: b),
    ]
  }

  func commit(_ offset: Int, in studio: Studio, index: Int) -> Bool {
    let updates = preview(offset, in: studio, index: index)
    guard offset != 0, !updates.isEmpty else { return false }
    var proposed = studio.clips
    for change in updates { proposed[change.index] = change.clip }
    return studio.applyScene(proposed, state: studio.editing, target: studio.clips[index].id)
  }
}

enum CreatorClock {
  static func parse(_ text: String, rate: FrameRate, end: Int) -> Int? {
    let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(
      separator: ":", omittingEmptySubsequences: false)
    guard (1...4).contains(parts.count), rate.isValid, end > 0 else { return nil }
    var values = [Int]()
    for word in parts {
      guard !word.isEmpty, word.count <= 9,
        word.allSatisfy({ (0...9).contains($0.wholeNumberValue ?? -1) })
      else {
        return nil
      }
      values.append(word.reduce(0) { $0 * 10 + ($1.wholeNumberValue ?? 0) })
    }
    if values.count == 1 { return values[0] < end ? values[0] : nil }
    let sub = values.removeLast()
    let sec = values.removeLast()
    let min = values.popLast() ?? 0
    let hr = values.popLast() ?? 0
    guard sec < 60, min < (parts.count == 4 ? 60 : 1440), hr < 24 else { return nil }
    let seconds = Double(hr * 3600 + min * 60 + sec)
    let first = Int(ceil(seconds * rate.fps - 1e-8))
    let next = Int(ceil((seconds + 1) * rate.fps - 1e-8))
    return first + sub < next && first + sub < end ? first + sub : nil
  }
  static func display(_ frame: Int, rate: FrameRate) -> String {
    let seconds = Int(floor(Double(frame) / rate.fps + 1e-8))
    let sub = frame - Int(ceil(Double(seconds) * rate.fps - 1e-8))
    return String(
      format: "%02d:%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60, sub)
  }
}

extension Studio {
  func jump(_ frame: Int) {
    playing = false
    seek(Double(min(max(0, lookup.end - 1), max(0, frame))) / rate.fps)
  }

  func jumpBoundary(next: Bool, notesOnly: Bool) {
    let current = playheadFrame
    let points =
      notesOnly
      ? orderedNotes.map(\.frame).filter { $0 < lookup.end }
      : clips.flatMap { [$0.position, $0.end] }
    let value = next ? points.filter { $0 > current }.min() : points.filter { $0 < current }.max()
    jump(value ?? (next ? lookup.end - 1 : 0))
  }

  @discardableResult func saveNote(
    id: UUID = UUID(), kind: EditNote.Kind, name: String, body: String, at frame: Int
  ) -> Bool {
    let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
    var state = editing
    var notes = state.notes ?? []
    var note = EditNote(id: id, kind: kind, title: title, detail: body, frame: frame)
    guard frame < lookup.end, !title.isEmpty else { return false }
    if kind == .clip {
      guard let c = selectedClip, c.contains(frame), unlocked(c.layer) else { return false }
      note.clipID = c.id
      note.sourceFrame = c.sourceOffset + frame - c.position
    }
    if let i = notes.firstIndex(where: { $0.id == id }) {
      notes[i] = note
    } else {
      notes.append(note)
    }
    state.notes = notes.sorted { $0.frame < $1.frame }
    return setState(state)
  }
}

struct TimingPanel: View {
  @ObservedObject var studio: Studio
  @State private var mode = TimingEdit.slip
  @State private var delta = 0
  @State private var message = ""
  var body: some View {
    Form {
      Section {
        Picker("Edit", selection: $mode) {
          ForEach(TimingEdit.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
        }.pickerStyle(.segmented)
        Text(
          mode == .slip
            ? "Choose different source frames without moving the shot."
            : "Move the shot by trimming the clips on either side. The outer boundaries stay in place."
        )
        if let current = studio.selectedClip { Text(current.title).font(.headline) }
      }
      if let limits = mode.bounds(in: studio, index: studio.selected),
        limits.lowerBound < limits.upperBound
      {
        let edits = mode.preview(delta, in: studio, index: studio.selected)
        if let first = edits.first, let last = edits.last {
          Section("Boundary preview") {
            HStack(spacing: 6) {
              tile(first, out: mode == .slide)
              if edits.count == 3 {
                tile(edits[1], out: false)
                tile(edits[1], out: true)
              }
              tile(last, out: mode == .slip)
            }
            Slider(
              value: Binding(get: { Double(delta) }, set: { delta = Int($0.rounded()) }),
              in: Double(limits.lowerBound)...Double(limits.upperBound), step: 1
            ).accessibilityLabel("Frame offset")
            Stepper("\(delta) frames", value: $delta, in: limits)
            HStack {
              Button("Reset") { delta = 0 }
              Spacer()
              Button("Apply edit") {
                let applied = mode.commit(delta, in: studio, index: studio.selected)
                if applied { delta = 0 }
                message =
                  applied
                  ? "Edit applied. Undo is available." : "Check audio transitions and spare frames."
              }.buttonStyle(.borderedProminent).disabled(delta == 0)
            }.buttonStyle(.borderless)
            if !message.isEmpty { Text(message) }
          }
        }
      } else {
        Text(
          mode == .slip
            ? "Trim this clip first to leave spare source frames. Unlock the track if needed."
            : "Slide needs touching neighbors on the same unlocked track and spare source frames on at least one side."
        ).foregroundStyle(.secondary)
      }
    }.formStyle(.grouped).navigationTitle("Slip & slide")
      .onChange(of: mode) {
        delta = 0
        message = ""
      }
  }
  private func tile(_ item: TimingEdit.Change, out: Bool) -> some View {
    let c = item.clip
    let frame = ReelFrame(edge: c, index: item.index, time: out ? c.end - 1 : c.position)
    return VStack {
      MediaPicture(frame: frame, quality: .preview, trackingEdge: true).aspectRatio(
        16 / 9, contentMode: .fit
      ).background(.black)
      Text("\(out ? "OUT":"IN") \(frame.frame)").font(.caption.monospacedDigit())
        .minimumScaleFactor(0.6)
    }
  }
}

struct MarkerPanel: View {
  @ObservedObject var studio: Studio
  let close: () -> Void
  @State private var search = ""
  @State private var name = ""
  @State private var detail = ""
  @State private var kind = EditNote.Kind.timeline
  @State private var edit: UUID?
  @State private var failed = false
  @State private var time = ""
  var body: some View {
    Form {
      Section {
        TextField("Timecode or frame", text: $time).monospacedDigit().onSubmit(jump)
        Button("Go to timecode", action: jump)
        HStack {
          Button("Previous edit") { studio.jumpBoundary(next: false, notesOnly: false) }
          Spacer()
          Button("Next edit") { studio.jumpBoundary(next: true, notesOnly: false) }
        }.buttonStyle(.borderless)
      } header: {
        Text(CreatorClock.display(studio.playheadFrame, rate: studio.rate)).monospacedDigit()
      } footer: {
        Text("Enter a frame number or hours, minutes, seconds and frames separated by colons.")
      }
      Section(edit == nil ? "Mark the playhead" : "Edit marker") {
        Picker("Anchor", selection: $kind) {
          ForEach(EditNote.Kind.allCases, id: \.self) {
            Text(LocalizedStringKey($0.rawValue)).tag($0)
          }
        }.pickerStyle(.segmented)
        TextField("Name", text: $name)
        TextField("Notes", text: $detail, axis: .vertical).lineLimit(2...5)
        Button(edit == nil ? "Add marker" : "Save changes") {
          failed = !studio.saveNote(
            id: edit ?? UUID(), kind: kind, name: name, body: detail, at: studio.playheadFrame)
          if !failed { clear() }
        }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        if edit != nil { Button("Cancel edit") { clear() } }
        if failed {
          Text(
            "Check the timecode, name and clip selection. Clip markers require an unlocked clip at the playhead."
          ).foregroundStyle(.orange)
        }
      }
      Section("Markers and chapters") {
        TextField("Search names and notes", text: $search)
        ForEach(
          studio.orderedNotes.filter {
            search.isEmpty || ($0.title + " " + $0.detail).localizedCaseInsensitiveContains(search)
          }
        ) { n in
          HStack {
            Button {
              studio.jump(n.frame)
              close()
            } label: {
              VStack(alignment: .leading) {
                Label(n.title, systemImage: n.kind == .chapter ? "bookmark.fill" : "flag.fill")
                Text(CreatorClock.display(n.frame, rate: studio.rate) + " · " + n.kind.rawValue)
                  .font(.caption.monospacedDigit())
                if !n.detail.isEmpty { Text(n.detail).lineLimit(3).foregroundStyle(.secondary) }
              }.frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(.plain).disabled(n.frame >= studio.lookup.end)
            Menu("Options", systemImage: "ellipsis.circle") {
              Button("Edit marker") {
                studio.jump(n.frame)
                if let i = studio.clips.firstIndex(where: { $0.id == n.clipID }) {
                  studio.targetClip(i)
                }
                edit = n.id
                kind = n.kind
                name = n.title
                detail = n.detail
              }
              Button("Delete", role: .destructive) {
                var state = studio.editing
                state.notes?.removeAll { $0.id == n.id }
                if state.notes?.isEmpty == true { state.notes = nil }
                studio.setState(state)
                if edit == n.id { clear() }
              }
            }.labelStyle(.iconOnly)
          }
        }
      }
    }.formStyle(.grouped).navigationTitle("Markers & timecode")
  }
  private func clear() {
    edit = nil
    name = ""
    detail = ""
    failed = false
  }
  private func jump() {
    guard let value = CreatorClock.parse(time, rate: studio.rate, end: studio.lookup.end) else {
      failed = true
      return
    }
    studio.jump(value)
    time = ""
    failed = false
  }
}

struct SequencePanel: View {
  @ObservedObject var studio: Studio
  @State private var name = ""
  @State private var failed = false
  @State private var removing: AlternateCut?
  var body: some View {
    Form {
      Section("Active sequence") {
        Text(studio.editing.sequenceName ?? "Main").font(.headline)
        TextField("Sequence name", text: $name)
        Button("Rename active sequence") {
          var state = studio.editing
          state.sequenceName = name.trimmingCharacters(in: .whitespacesAndNewlines)
          failed = !studio.setState(state)
          if !failed { name = "" }
        }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 100)
        Button("Duplicate as alternate") { add(false) }
        Button("New empty sequence") { add(true) }
        if failed {
          Text("Check the name, available media and 24-alternate limit.").foregroundStyle(.orange)
        }
      }
      Section {
        ForEach(studio.editing.sequences ?? []) { cut in
          HStack {
            VStack(alignment: .leading) {
              Text(cut.name).font(.headline)
              Text("\(cut.clips.count) clips").foregroundStyle(.secondary)
            }
            Spacer()
            Button("Open") { failed = !studio.activateSequence(cut.id) }.buttonStyle(.bordered)
            Button("Delete", systemImage: "trash", role: .destructive) { removing = cut }
              .labelStyle(.iconOnly).buttonStyle(.borderless)
          }
        }
      } header: {
        Text("Alternate sequences")
      } footer: {
        Text(
          "Each cut has its own edits, canvas, markers and mix. Media and saved stills are shared. Import media to start making sequences."
        )
      }
    }.formStyle(.grouped).navigationTitle("Sequences")
      .confirmationDialog(
        "Delete this alternate sequence?",
        isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
        presenting: removing
      ) { cut in
        Button("Delete \(cut.name)", role: .destructive) {
          var state = studio.editing
          state.sequences?.removeAll { $0.id == cut.id }
          state.workshop.links.removeAll { $0.id == cut.id }
          failed = !studio.setState(state)
        }
      } message: { cut in
        if studio.editing.workshop.links.contains(where: { $0.id == cut.id }) {
          Text(
            "Existing uses keep the last rendered file. Deleting this scene detaches them from the original shots."
          )
        }
      }
  }
  private func add(_ empty: Bool) {
    failed = !studio.duplicateSequence(
      name: name.isEmpty ? "Cut \((studio.editing.sequences?.count ?? 0)+2)" : name, empty: empty)
    if !failed { name = "" }
  }
}
