import SwiftUI

struct ExportRequest {
  let name: String
  let photos: PhotoExport?
  let options: ExportOptions
  let range: Range<Int>?
}

/// Keep the destination out of a saved preset. A saved quality choice should
/// never cause a later export to write to Photos without the user's intent.
struct ExportPreset: Codable, Identifiable {
  var id = UUID()
  let name: String
  let options: ExportOptions
}

struct RenderPage: View {
  @Environment(\.dismiss) private var dismiss
  @AppStorage("EdiJoon.ExportPresets") private var saved = Data()
  @State private var name: String
  @State private var presetName = ""
  @State private var naming = false
  @State private var options: ExportOptions
  @State private var check: ExportCheck?
  @State private var checked: CheckKey?
  @State private var toPhotos = false
  @State private var partial = false
  @State private var first: Int
  @State private var last: Int
  let clips: [Clip]
  let format: VideoFormat?
  let rate: FrameRate
  let end: Int
  let submit: (ExportRequest) -> Void
  let movie: Bool
  let audio: Bool
  private let design = TimelineDesign.tandem

  init(
    studio: Studio, title: String?, selection: Range<Int>?,
    submit: @escaping (ExportRequest) -> Void
  ) {
    let defaults = ExportOptions.defaults(studio.clips)
    let length = max(1, studio.lookup.end)
    let interval: Range<Int>? = (selection ?? studio.editing.selection).flatMap { selected in
      let active = selected.clamped(to: 0..<length)
      return active.isEmpty ? nil : active
    }
    clips = studio.clips
    format = ExportOptions.projectFormat(studio.clips, format: studio.format)
    rate = studio.rate
    end = length
    self.submit = submit
    movie = defaults.container.movie
    audio = studio.clips.contains(where: \.hasAudio)
    _name = State(initialValue: title ?? "My Edit")
    _options = State(initialValue: defaults)
    _first = State(initialValue: interval?.lowerBound ?? 0)
    _last = State(initialValue: (interval?.upperBound ?? length) - 1)
    _partial = State(initialValue: interval != nil)
  }

  private var presets: [ExportPreset] {
    get { (try? JSONDecoder().decode([ExportPreset].self, from: saved)) ?? [] }
    nonmutating set { if let data = try? JSONEncoder().encode(newValue) { saved = data } }
  }
  private var range: Range<Int>? { partial ? first..<(last + 1) : nil }
  private var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var valid: Bool {
    !cleanName.isEmpty && cleanName.utf8.count < 240 && !cleanName.hasPrefix(".")
      && cleanName.rangeOfCharacter(
        from: CharacterSet(charactersIn: "/:").union(.controlCharacters)) == nil
  }
  private var photoExport: PhotoExport? {
    #if os(iOS)
      if options.container.movie && toPhotos { return .library }
    #endif
    return nil
  }

  private struct CheckKey: Equatable {
    let options: ExportOptions
    let range: Range<Int>?
  }

  private var key: CheckKey { CheckKey(options: options, range: range) }

  private var status: some View {
    HStack {
      if let check, checked == key {
        if let issue = check.issues.first {
          Label(issue, systemImage: "xmark.octagon.fill").foregroundStyle(.orange)
        } else if let warning = check.warnings.first {
          Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        } else {
          Label("Ready to export", systemImage: "checkmark.circle.fill").foregroundStyle(
            design.focus)
        }
        Spacer()
        Text("≈ " + ByteCountFormatter.string(fromByteCount: check.bytes, countStyle: .file))
          .monospacedDigit()
      } else {
        Label("Checking media and settings", systemImage: "ellipsis.circle")
        Spacer()
      }
    }
    .lineLimit(2).font(.callout).padding(.horizontal).padding(.vertical, 10)
    .background(.regularMaterial)
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          HStack {
            TextField("File name", text: $name)
            Text("." + options.container.rawValue).foregroundStyle(.secondary)
          }
          if !valid {
            Label(
              "Use a short file name without a leading dot, slash or colon.",
              systemImage: "exclamationmark.triangle")
          }
          #if os(iOS)
            if options.container.movie {
              Picker("Save to", selection: $toPhotos) {
                Text("Files").tag(false)
                Text("Photos").tag(true)
              }.pickerStyle(.segmented)
            }
          #endif
          Picker("Format", selection: $options.container) {
            ForEach(ExportOptions.Container.allCases, id: \.self) { container in
              if container.movie ? movie : audio {
                Text(container.rawValue.uppercased()).tag(container)
              }
            }
          }.pickerStyle(.segmented)
          LabeledContent(
            "Content",
            value: options.container.movie
              ? (audio ? "Picture and sound" : "Picture") : "Audio only")
        }
        Section {
          Picker("Export", selection: $partial) {
            Text("Full timeline").tag(false)
            Text("Range").tag(true)
          }.pickerStyle(.segmented)
          if partial {
            endpoint("In", frame: $first, limits: 0...last)
            endpoint("Out", frame: $last, limits: first...(end - 1))
          }
          LabeledContent(
            "Duration", value: stamp(Double(range?.count ?? end) / rate.fps, rate: rate)
          )
          .monospacedDigit()
        } footer: {
          if partial {
            Text(
              "The In and Out frames are both included. All active tracks play in this interval.")
          }
        }
        Section {
          presetMenu
          if options.container.movie {
            Picker("Video codec", selection: $options.codec) {
              ForEach(ExportOptions.Codec.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker("Size", selection: $options.size) {
              ForEach(ExportOptions.Size.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker("Frame rate", selection: $options.cadence) {
              ForEach(ExportOptions.Cadence.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if let size = options.canvas(format)?.size {
              Text(
                "\(Int(size.width)) × \(Int(size.height))  ·  \(options.cadence.rate(rate).label)"
              )
              .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
          }
          if audio {
            Picker("Audio rate", selection: $options.sampleRate) {
              Text("44.1 kHz").tag(44_100)
              Text("48 kHz").tag(48_000)
            }
            LabeledContent(
              "Stereo",
              value: options.container == .wav
                ? "16-bit PCM" : "AAC · \(options.quality.audioRate / 1000) kbps")
          }
          if options.container != .wav {
            Picker("Quality", selection: $options.quality) {
              ForEach(ExportOptions.Quality.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
          }
        } header: {
          Text("Encoding")
        }
        Section {
          if let check {
            ForEach(check.issues, id: \.self) {
              Label($0, systemImage: "xmark.octagon.fill").foregroundStyle(.orange)
            }
            ForEach(check.warnings, id: \.self) {
              Label($0, systemImage: "exclamationmark.triangle")
            }
            LabeledContent(
              "Estimated file size",
              value: ByteCountFormatter.string(fromByteCount: check.bytes, countStyle: .file))
            LabeledContent(
              "Estimated working space",
              value: ByteCountFormatter.string(fromByteCount: check.scratch, countStyle: .file))
          } else {
            ProgressView("Checking media and settings")
          }
        } header: {
          Text("Export checks")
        }
      }
      .formStyle(.grouped)
      .safeAreaInset(edge: .bottom, spacing: 0) { status }
      .navigationTitle("Export")
      #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
      #endif
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        ToolbarItem(placement: .confirmationAction) {
          Button(photoExport == nil ? "Export…" : "Save to Photos") {
            submit(
              ExportRequest(name: cleanName, photos: photoExport, options: options, range: range))
            dismiss()
          }.keyboardShortcut(.defaultAction).disabled(
            !valid || checked != key || check?.issues.isEmpty != true)
        }
      }
      .alert("Save preset", isPresented: $naming) {
        TextField("Preset name", text: $presetName)
        Button("Cancel", role: .cancel) {}
        Button("Save") {
          let title = String(presetName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
          guard !title.isEmpty else { return }
          var values = presets.filter { $0.name != title }
          values.insert(ExportPreset(name: title, options: options), at: 0)
          presets = values
        }.disabled(presetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      } message: {
        Text("A matching name updates the existing preset.")
      }
    }
    .tint(design.focus).preferredColorScheme(.dark)
    #if os(macOS)
      .frame(minWidth: 446, idealWidth: 490, minHeight: 480, idealHeight: 680)
    #endif
    .task(id: key) {
      let request = key
      do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
      // On Mac, staging shares the save volume. Its capacity is checked when
      // a location has been chosen, avoiding a check against the wrong disk.
      #if os(iOS)
        let folder = FileManager.default.temporaryDirectory
      #else
        let folder: URL? = nil
      #endif
      let report = await ExportCheck.inspect(
        clips, format: format, options: request.options, range: request.range, folder: folder)
      if !Task.isCancelled, key == request {
        check = report
        checked = request
      }
    }
  }

  private var presetMenu: some View {
    Menu {
      Button("Project defaults") { options = .defaults(clips) }
      ForEach(presets) { preset in
        Button(preset.name) { options = preset.options }
          .disabled(preset.options.container.movie ? !movie : !audio)
      }
      Divider()
      Button("Save current settings…") {
        presetName = ""
        naming = true
      }
      if !presets.isEmpty {
        Menu("Delete preset") {
          ForEach(presets) { preset in
            Button(preset.name, role: .destructive) { presets.removeAll { $0.id == preset.id } }
          }
        }
      }
    } label: {
      Label("Presets", systemImage: "slider.horizontal.3")
    }
  }

  private func endpoint(_ title: String, frame: Binding<Int>, limits: ClosedRange<Int>) -> some View
  {
    VStack(alignment: .leading, spacing: 4) {
      Stepper(value: frame, in: limits) {
        HStack {
          Text(title)
          Spacer()
          Text(stamp(Double(frame.wrappedValue) / rate.fps, rate: rate)).monospacedDigit()
        }
      }
      if limits.lowerBound < limits.upperBound {
        Slider(
          value: Binding(
            get: { Double(frame.wrappedValue) }, set: { frame.wrappedValue = Int($0.rounded()) }),
          in: Double(limits.lowerBound)...Double(limits.upperBound), step: 1
        )
        .accessibilityLabel("\(title) frame")
        .accessibilityValue("\(frame.wrappedValue)")
      }
    }
  }
}
