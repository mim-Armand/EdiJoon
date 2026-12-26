import SwiftUI

struct EditRecipe: Identifiable, Codable, Equatable, Sendable {
  var id = UUID()
  var name = "Daily selects"
  var trimStart = 0, trimEnd = 0, fade = 0
  var gain = 1.0
  var look = VideoLook.original.rawValue
  var addTitle = false
  var title = TextOverlay(text: "{name}", size: 0.07, backgroundOpacity: 0.55, y: 0.82)
  var output = ExportOptions(container: .mov)
  var valid: Bool {
    !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 64
      && (0...600).contains(trimStart) && (0...600).contains(trimEnd) && (0...600).contains(fade)
      && (0...2).contains(gain) && VideoLook(rawValue: look) != nil && (!addTitle || title.isValid)
      && [44100, 48000].contains(output.sampleRate)
  }
  func make(_ source: MediaSource) throws -> (RenderTicket, ProjectSnapshot) {
    guard valid, !source.isOffline,
      output.container.movie ? (source.hasVideo || addTitle) : source.hasAudio
    else { throw WorkshopError.source }
    let rate = source.format?.rate ?? .standard
    let frames = source.initialFrames(at: rate) - trimStart - trimEnd
    guard frames > 0, !source.hasAudio || frames >= 2 * fade else { throw WorkshopError.handles }
    var options = output
    let name = (source.name as NSString).deletingPathExtension
    var state = EditingState()
    var canvas = source.format
    if options.container.movie && addTitle {
      var overlay = title
      overlay.id = UUID()
      overlay.start = 0
      overlay.end = min(frames, max(1, Int(3 * rate.fps)))
      overlay.text = title.text.replacingOccurrences(of: "{name}", with: name)
      state.overlays = [overlay]
      if canvas == nil { canvas = VideoFormat(rate: rate, size: CGSize(width: 1920, height: 1080)) }
    }
    let art = Studio.reel.count
    let ramp = source.hasAudio ? fade : 0
    if !options.container.movie {
      options = ExportOptions(
        container: output.container, quality: output.quality, sampleRate: output.sampleRate)
    }
    let shot = Clip(
      id: 1, art: art, title: source.name, duration: Double(frames) / rate.fps, gain: gain,
      sourceStart: Double(trimStart) / rate.fps, look: VideoLook(rawValue: look) ?? .original,
      sourceFrames: source.frameCount(at: rate), media: source, rate: rate, fadeIn: ramp,
      fadeOut: ramp, overlays: state.overlays)
    try state.validate(clips: [shot], rate: rate)
    let snap = ProjectSnapshot(
      clips: [shot], format: canvas, playhead: 0, selected: 0, unmuteGains: [gain > 0 ? gain : 1],
      editing: state, library: [art: source])
    return (RenderTicket(title: name + " " + self.name, options: options), snap)
  }
}

struct BatchPanel: View {
  @ObservedObject var studio: Studio
  @AppStorage("studio.recipes.v1") private var data = Data()
  @State private var recipe = EditRecipe()
  @State private var selected = Set<Int>()
  @State private var preview = [(RenderTicket, ProjectSnapshot)]()
  @State private var issue = ""
  @State private var saving = false
  @State private var sample: Studio?
  // Keep unknown or newer recipe entries intact when editing this version's list.
  private var records: [Data]? {
    data.isEmpty ? [] : try? JSONDecoder().decode([Data].self, from: data)
  }
  private func parse(_ entry: Data) -> EditRecipe? {
    try? JSONDecoder().decode(EditRecipe.self, from: entry)
  }
  private var saved: [EditRecipe] { (records ?? []).compactMap(parse).filter(\.valid) }
  private func saveRecipe(remove: Bool) {
    guard var list = records else {
      issue = String(localized: "This preset list requires a newer version.")
      return
    }
    list.removeAll { entry in
      guard let r = parse(entry), r.valid else { return false }
      return r.name == recipe.name
    }
    if !remove {
      guard list.count < 48 else {
        issue = String(localized: "Remove a preset first.")
        return
      }
      var copy = recipe
      copy.id = UUID()
      guard let raw = try? JSONEncoder().encode(copy) else { return }
      list.append(raw)
    }
    if let encoded = try? JSONEncoder().encode(list) {
      data = encoded
      issue = remove ? "" : String(localized: "Saved on this device.")
    }
  }
  private var sources: [Int] { studio.library.keys.sorted() }
  private func invalidate() {
    preview = []
    sample = nil
    issue = ""
  }
  private func prepare() {
    invalidate()
    let library = studio.library
    for art in selected.sorted() {
      guard let source = library[art] else {
        invalidate()
        issue = WorkshopError.stale.localizedDescription
        return
      }
      do { preview.append(try recipe.make(source)) } catch {
        invalidate()
        issue = source.name + " · " + error.localizedDescription
        return
      }
    }
    if let first = preview.first { show(first.1) }
  }
  private func show(_ snap: ProjectSnapshot) {
    let cut = Studio(motion: true, independent: true, empty: true)
    cut.sources = snap.library
    cut.nextSourceID = (snap.library.keys.max() ?? (Studio.reel.count - 1)) + 1
    if cut.publish(snap.clips, state: snap.editing, canvas: snap.format, opening: true) {
      sample = cut
    }
  }
  private func enqueue() {
    let jobs = preview
    saving = true
    Task { @MainActor in
      defer { saving = false }
      let queue = CreatorQueue.shared
      if await queue.enqueueVersions(jobs) {
        invalidate()
        issue = String(localized: "Added to Render queue. Keep the app open to finish.")
      } else {
        issue = queue.issue
      }
    }
  }
  private var settings: some View {
    Group {
      Section("Preset") {
        if !saved.isEmpty {
          Menu("Load preset") { ForEach(saved) { r in Button(r.name) { recipe = r } } }
        }
        TextField("Preset name", text: $recipe.name)
        HStack {
          Button("Save preset") {
            saveRecipe(remove: false)
          }.disabled(!recipe.valid)
          Spacer()
          if saved.contains(where: { $0.name == recipe.name }) {
            Button("Remove", role: .destructive) {
              saveRecipe(remove: true)
            }
          }
        }.buttonStyle(.borderless)
      }
      Section("Edit chain") {
        Stepper("Trim head · \(recipe.trimStart) frames", value: $recipe.trimStart, in: 0...600)
        Stepper("Trim tail · \(recipe.trimEnd) frames", value: $recipe.trimEnd, in: 0...600)
        Stepper("Audio fades · \(recipe.fade) frames", value: $recipe.fade, in: 0...600)
        Slider(value: $recipe.gain, in: 0...2, step: 0.05) { Text("Gain") }
        Text("Gain · \(Int(recipe.gain*100))%").monospacedDigit()
        Picker("Look", selection: $recipe.look) {
          ForEach(VideoLook.allCases, id: \.rawValue) { v in
            Text(LocalizedStringKey(v.title)).tag(v.rawValue)
          }
        }
        Toggle("Opening title", isOn: $recipe.addTitle)
        if recipe.addTitle {
          TextField("Title with {name} for filename", text: $recipe.title.text)
          Picker("Typeface", selection: $recipe.title.font) {
            ForEach(TextOverlay.Typeface.allCases, id: \.self) { f in Text(f.rawValue).tag(f) }
          }
          Picker("Color", selection: $recipe.title.ink) {
            ForEach(PictureColor.allCases, id: \.self) { v in Text(v.rawValue.capitalized).tag(v) }
          }
          Slider(value: $recipe.title.size, in: 0.04...0.14) { Text("Size") }
          Slider(value: $recipe.title.y, in: 0.1...0.9) { Text("Vertical position") }
        }
      }
      Section("Output") {
        Picker("File type", selection: $recipe.output.container) {
          ForEach(ExportOptions.Container.allCases, id: \.self) { c in
            Text(c.rawValue.uppercased()).tag(c)
          }
        }
        if recipe.output.container.movie {
          Picker("Size", selection: $recipe.output.size) {
            ForEach(ExportOptions.Size.allCases, id: \.self) { s in Text(s.title).tag(s) }
          }
          Picker("Codec", selection: $recipe.output.codec) {
            ForEach(ExportOptions.Codec.allCases, id: \.self) { s in Text(s.rawValue).tag(s) }
          }
        }
        Picker("Quality", selection: $recipe.output.quality) {
          ForEach(ExportOptions.Quality.allCases, id: \.self) { q in Text(q.rawValue).tag(q) }
        }
      }
    }
  }
  var body: some View {
    Form {
      settings
      Section {
        Button(selected.isEmpty ? "Select first 100" : "Clear selection") {
          selected = selected.isEmpty ? Set(sources.prefix(100)) : []
        }
        let library = studio.library
        ForEach(sources, id: \.self) { art in
          if let source = library[art] {
            Toggle(
              source.name,
              isOn: Binding(
                get: { selected.contains(art) },
                set: { v in if v { selected.insert(art) } else { selected.remove(art) } })
            )
            .disabled(!selected.contains(art) && selected.count >= 100)
          }
        }
      } header: {
        Text("Original recordings")
      } footer: {
        Text(
          "Creates new outputs from raw media. Timeline trims, effects and privacy edits are excluded. Originals remain unchanged."
        )
      }
      Section {
        Button("Preview \(selected.count) files", systemImage: "eye") { prepare() }.disabled(
          selected.isEmpty || !recipe.valid)
        if !issue.isEmpty { Text(issue) }
        if let sample, !preview.isEmpty {
          ReviewPlayer(studio: sample, start: 0).id(ObjectIdentifier(sample))
          ForEach(preview.indices, id: \.self) { i in
            let pair = preview[i]
            Button {
              show(pair.1)
            } label: {
              VStack(alignment: .leading) {
                Text(pair.0.filename)
                Text("\(pair.1.clips.first?.frames ?? 0) frames").font(.caption)
              }
            }
          }
          if saving {
            ProgressView()
          } else {
            Button("Queue \(preview.count) outputs", systemImage: "square.stack.3d.up") {
              enqueue()
            }.buttonStyle(.borderedProminent)
          }
        }
      }
    }.disabled(saving).formStyle(.grouped).navigationTitle("Batch presets").onChange(of: recipe) {
      invalidate()
    }.onChange(of: selected) { invalidate() }.onChange(of: studio.playbackKey) {
      selected = []
      invalidate()
    }
  }
}
