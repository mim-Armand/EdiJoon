import SwiftUI

extension Studio {
  func nearestFreeTrack(for clip: Clip) -> Int? {
    for distance in 1..<max(1, editing.tracks.count) {
      for layer in [clip.layer - distance, clip.layer + distance]
      where canPlace(id: clip.id, layer: layer, at: clip.position) {
        return layer
      }
    }
    return nil
  }

  func railRows(_ content: TrackContent, anchor: Int, count: Int) -> [Int] {
    var all = editing.tracks.filter { $0.content == .linked || $0.content == content }.map(\.layer)
    if all.isEmpty { all = [0] }
    let slot = all.firstIndex(of: anchor) ?? 0
    let first = min(max(0, all.count - count), slot / count * count)
    return Array(all.dropFirst(first).prefix(count))
  }
}

struct TrackMoveMenu: View {
  let studio: Studio
  let clip: Clip
  let move: (Int) -> Void
  var body: some View {
    if studio.editing.tracks.count == 2,
      let other = studio.editing.tracks.first(where: {
        $0.layer != clip.layer
      })
    {
      Button("Move to track \(other.layer + 1) · \(other.name)") { move(other.layer) }
        .disabled(!studio.canPlace(id: clip.id, layer: other.layer, at: clip.position))
    } else {
      Menu("Move to track") {
        ForEach(studio.editing.tracks) { track in
          if track.layer != clip.layer {
            Button("\(track.layer + 1) · \(track.name)") { move(track.layer) }
              .disabled(!studio.canPlace(id: clip.id, layer: track.layer, at: clip.position))
          }
        }
      }
    }
  }
}

struct TracksPanel: View {
  @ObservedObject var studio: Studio
  @Binding var focusLayer: Int
  let close: () -> Void
  @State private var name = ""
  @State private var content = TrackContent.sound
  @State private var message = ""
  @State private var renaming: Int?
  @State private var newName = ""
  private var counts: [Int: Int] {
    Dictionary(grouping: studio.clips, by: \.layer).mapValues(\.count)
  }
  var body: some View {
    let used = counts
    Form {
      Section("Add a track") {
        Picker("Content", selection: $content) {
          ForEach(TrackContent.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        TextField("Track name", text: $name)
        Button("Add track", systemImage: "plus.circle") {
          if studio.addTrack(content, name: name) {
            focusLayer = studio.editing.tracks.count - 1
            name = ""
            message = "Added \(studio.editing.tracks[focusLayer].name)."
          } else {
            message = "Use a shorter name or check the 32-track limit."
          }
        }
      }
      if let c = studio.selectedClip {
        Section("Selected clip · \(c.title)") {
          if let pair = studio.pair(for: studio.selected) {
            Text(
              pair.offset == 0
                ? "Picture and sound are in sync."
                : "Sound is \(abs(pair.offset)) frames \(pair.offset < 0 ? "early" : "late")."
            ).foregroundStyle(pair.offset == 0 ? Color.primary : .orange)
            Button("Resync sound") {
              report(studio.syncSound(index: studio.selected, relink: false))
            }
            .disabled(pair.offset == 0)
            Button("Relink sound to picture length") {
              report(studio.syncSound(index: studio.selected, relink: true))
            }
            Button(c.hasVideo ? "Select sound" : "Select picture") {
              let i = c.hasVideo ? pair.audio : pair.video
              studio.select(i)
              focusLayer = studio.clip.layer
            }
            Text(
              "Trim the sound and picture separately to let one lead or trail the other. Relinking uses the picture’s timing."
            ).foregroundStyle(.secondary)
          } else if c.hasVideo && c.hasAudio {
            Button("Detach sound", systemImage: "link.badge.plus") {
              report(studio.detachSound(index: studio.selected))
            }
            .disabled(!studio.unlocked(c.layer))
          }
          TrackMoveMenu(studio: studio, clip: c) { track in
            let moved = studio.place(id: c.id, layer: track, at: c.position)
            report(moved)
            if moved { focusLayer = track }
          }
        }
      }
      if !message.isEmpty { Text(message) }
      Section {
        ForEach(studio.editing.tracks.reversed()) { t in
          VStack(alignment: .leading, spacing: 8) {
            HStack {
              VStack(alignment: .leading) {
                Text("\(t.layer+1)  \(t.name)").font(.headline)
                Text("\(t.content.rawValue) · \(used[t.layer] ?? 0) clips").font(.subheadline)
                  .foregroundStyle(.secondary)
              }
              Spacer()
              Menu {
                Button("Show on timeline") {
                  focusLayer = t.layer
                  close()
                }
                Button("Rename") {
                  renaming = t.layer
                  newName = t.name
                }
                Button("Move up") { report(studio.reorderTrack(t.layer, to: t.layer + 1)) }
                  .disabled(t.locked || t.layer + 1 == studio.editing.tracks.count)
                Button("Move down") { report(studio.reorderTrack(t.layer, to: t.layer - 1)) }
                  .disabled(t.locked || t.layer == 0)
              } label: {
                Image(systemName: "ellipsis.circle").frame(minWidth: 40, minHeight: 40)
              }
              .accessibilityLabel("Options for \(t.name)")
            }
            if used[t.layer] != nil {
              NavigationLink("Browse clips on \(t.name)") {
                List(
                  studio.clips.indices.filter { studio.clips[$0].layer == t.layer }
                    .sorted { studio.clips[$0].position < studio.clips[$1].position }, id: \.self
                ) { index in
                  let clip = studio.clips[index]
                  Button {
                    studio.select(index)
                    focusLayer = t.layer
                    close()
                  } label: {
                    HStack {
                      Text(clip.title).lineLimit(2)
                      Spacer()
                      Text(stamp(Double(clip.position) / studio.rate.fps, rate: studio.rate))
                        .monospacedDigit()
                    }.frame(minHeight: 44).contentShape(.rect)
                  }.buttonStyle(.plain)
                }.navigationTitle(t.name)
              }
            }
            if renaming == t.layer {
              HStack {
                TextField("Track name", text: $newName)
                Button("Save") {
                  var value = t
                  value.name = newName
                  report(studio.updateTrack(value))
                  renaming = nil
                }
              }
            }
            ViewThatFits(in: .horizontal) {
              HStack { toggles(t) }
              VStack(alignment: .leading) { toggles(t) }
            }
          }.padding(.vertical, 5)
        }
      } header: {
        Text("Tracks · top picture first")
      } footer: {
        Text(
          "Select Show on timeline to bring a track into view. A locked track cannot be moved or edited."
        )
      }
    }.formStyle(.grouped).navigationTitle("Tracks & sync")
  }

  private func report(_ ok: Bool) {
    message = ok ? "Track changes applied." : "Check the track locks and available space."
  }
  @ViewBuilder private func toggles(_ t: EditTrack) -> some View {
    control(t, "Lock", \.locked)
    if t.content != .sound { control(t, "Hide", \.hidden) }
    if t.content != .picture {
      control(t, "Mute", \.mute)
      control(t, "Solo", \.solo)
    }
  }
  private func control(_ t: EditTrack, _ label: String, _ kp: WritableKeyPath<EditTrack, Bool>)
    -> some View
  {
    Toggle(
      label,
      isOn: Binding(
        get: { t[keyPath: kp] },
        set: { enabled in
          var value = t
          value[keyPath: kp] = enabled
          report(studio.updateTrack(value))
        })
    ).toggleStyle(.button).accessibilityLabel("\(label) \(t.name)")
  }
}

struct FrameEntry: View {
  let title: String
  @Binding var value: Int
  let limits: ClosedRange<Int>
  var body: some View {
    HStack {
      Text(title)
      Spacer()
      TextField(
        title,
        value: Binding(
          get: { value }, set: { value = min(limits.upperBound, max(limits.lowerBound, $0)) }),
        format: .number.grouping(.never)
      )
      .frame(width: 82).multilineTextAlignment(.trailing).monospacedDigit().textFieldStyle(
        .roundedBorder
      )
      .accessibilityLabel("\(title), frame")
      Stepper(title, value: $value, in: limits).labelsHidden()
    }.frame(minHeight: 42)
  }
}

struct ScenePanel: View {
  @ObservedObject var studio: Studio
  let close: () -> Void
  @State private var ids = Set<Int>()
  @State private var marked = false
  @State private var first = 0
  @State private var last = 0
  @State private var destination = 0
  @State private var message = ""
  @State private var confirm = false
  var end: Int { max(0, studio.lookup.end - 1) }
  var interval: Range<Int>? { marked ? first..<(max(first, last) + 1) : nil }
  var body: some View {
    List {
      Section("Pick a scene") {
        Toggle("Limit selection to marked frames", isOn: $marked)
        if marked {
          FrameEntry(title: "First frame", value: $first, limits: 0...max(0, last))
          FrameEntry(title: "Last frame", value: $last, limits: min(first, end)...end)
          HStack {
            Button("From playhead") { first = min(last, studio.playheadFrame) }
            Spacer()
            Button("To playhead") { last = max(first, studio.playheadFrame) }
          }.buttonStyle(.borderless)
          Button("Use \(last-first+1) frames for export") {
            var state = studio.editing
            state.selection = interval
            if studio.setState(state) || state == studio.editing { message = "Marked for export." }
          }
        }
        if studio.editing.selection != nil {
          Button("Clear export range") {
            var state = studio.editing
            state.selection = nil
            studio.setState(state)
          }
        }
        HStack {
          Button("Select all") { ids = Set(studio.clips.map(\.id)) }
          Spacer()
          Button("Clear selection") { ids = [] }
        }.buttonStyle(.borderless)
      }
      if !ids.isEmpty { actions }
      if let clipboard = studio.sceneClipboard {
        Section("Copied scene · \(clipboard.span) frames") {
          ForEach([PlacementMode.insert, .overwrite, .append]) { mode in
            Button(mode.rawValue + " scene") {
              if studio.placeParts(clipboard, mode: mode, layer: nil, at: studio.playheadFrame) {
                close()
              } else {
                message = "These tracks are locked, incompatible or full."
              }
            }
          }
        }
      }
      if !message.isEmpty { Text(message) }
      Section("Clips in time order") {
        ForEach(studio.clips.sorted { ($0.position, $0.layer) < ($1.position, $1.layer) }) { c in
          let included = ids.contains(c.id)
          Button {
            let group = studio.sceneIDs(containing: c.id)
            if included { ids.subtract(group) } else { ids.formUnion(group) }
          } label: {
            HStack {
              Image(systemName: included ? "checkmark.circle.fill" : "circle")
              VStack(alignment: .leading) {
                Text(c.title).font(.headline).foregroundStyle(.primary)
                Text("\(studio.editing.tracks[c.layer].name) · \(c.position)–\(c.end-1)f")
                  .foregroundStyle(.secondary)
              }
              Spacer()
              if studio.editing.items[c.id]?.group != nil {
                Image(systemName: "rectangle.3.group").accessibilityLabel("Grouped")
              }
              if !studio.unlocked(c.layer) {
                Image(systemName: "lock").accessibilityLabel("Locked")
              }
            }.frame(minHeight: 46).contentShape(.rect)
          }.buttonStyle(.plain).accessibilityValue(included ? "Selected" : "Unselected")
            .disabled(!(interval?.overlaps(c.interval) ?? true))
        }
      }
    }
    .navigationTitle("Scene & range")
    .onAppear {
      first = studio.editing.selection?.lowerBound ?? 0
      last = (studio.editing.selection?.upperBound ?? (end + 1)) - 1
      marked = studio.editing.selection != nil
      destination = studio.playheadFrame
      if let c = studio.selectedClip { ids = studio.sceneIDs(containing: c.id) }
    }
    .confirmationDialog("Delete the selected scene?", isPresented: $confirm) {
      Button("Delete selected clips or frames", role: .destructive) { perform(.delete) }
    }
  }

  private var actions: some View {
    Section("\(ids.count) selected") {
      FrameEntry(title: "Move to frame", value: $destination, limits: 0...studio.rate.frameLimit)
      Button("Move scene") { perform(.move(destination)) }
      Button("Copy scene") { perform(.copy) }
      Button("Group selection") { perform(.group) }.disabled(ids.count < 2)
      Button("Ungroup") { perform(.ungroup) }
      Button("Delete selection", role: .destructive) { confirm = true }
    }
  }
  private func perform(_ action: SceneAction) {
    if studio.scene(action, ids: ids, interval: interval) {
      if case .copy = action {
        message = "Copied. Choose Insert, Overwrite or Append below."
      } else {
        close()
      }
    } else {
      message = "Choose an unlocked selection and an unoccupied destination."
    }
  }
}
