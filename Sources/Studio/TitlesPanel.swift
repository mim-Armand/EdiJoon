import SwiftUI
import UniformTypeIdentifiers

struct TitlesPanel: View {
  @ObservedObject var studio: Studio
  @State private var draft: TextOverlay?
  @State private var searching = ""
  @State private var picking = false
  @State private var saving = false
  @State private var document: CaptionDocument?
  @State private var format: CaptionFile.Format = .srt
  @State private var message: String?
  @State private var importing = false

  private var cues: [TextOverlay] {
    studio.overlays.filter { $0.kind == .caption }
  }

  var body: some View {
    List {
      Section {
        Menu {
          ForEach(TextOverlay.Kind.allCases, id: \.self) { kind in
            Button(kind.rawValue) {
              let start = min(studio.lookup.end - 1, max(0, studio.playheadFrame))
              let end = min(studio.lookup.end, start + max(1, Int((studio.rate.fps * 3).rounded())))
              draft = TextOverlay.make(kind, from: start, to: end)
            }
          }
        } label: {
          Label("Add at playhead", systemImage: "plus.circle.fill")
        }
        .disabled(studio.lookup.end == 0)
        Button("Import SRT or WebVTT", systemImage: "square.and.arrow.down") { picking = true }
          .disabled(importing || studio.lookup.end == 0)
        if importing { ProgressView("Reading subtitles") }
        if !cues.isEmpty {
          Menu("Export captions", systemImage: "square.and.arrow.up") {
            ForEach(CaptionFile.Format.allCases, id: \.self) { type in
              Button(type == .srt ? "SubRip (.srt)" : "WebVTT (.vtt)") {
                document = CaptionDocument(
                  CaptionFile.encode(cues, format: type, rate: studio.rate))
                format = type
                saving = true
              }
            }
          }
          Toggle(
            "Burn in all captions",
            isOn: Binding(
              get: { cues.allSatisfy(\.burn) },
              set: { burn in
                var changed = studio.overlays
                for i in changed.indices where changed[i].kind == .caption {
                  changed[i].burn = burn
                }
                _ = studio.setOverlays(changed)
              }))
        }
      } footer: {
        Text(
          "Burned-in captions appear during playback and in the movie. Both subtitle formats include every caption."
        )
      }
      Section("Titles and captions · \(studio.overlays.count)") {
        let rows = studio.overlays.filter {
          searching.isEmpty || $0.text.localizedCaseInsensitiveContains(searching)
        }.sorted { $0.start < $1.start }
        if rows.isEmpty {
          Text(
            studio.overlays.isEmpty
              ? "Add timed text or import captions to start." : "No matching text."
          ).foregroundStyle(.secondary)
        }
        ForEach(rows) { cue in
          Button {
            draft = cue
          } label: {
            VStack(alignment: .leading, spacing: 6) {
              HStack {
                Text(cue.kind.rawValue).foregroundStyle(.secondary)
                Spacer()
                if !cue.burn { Label("File only", systemImage: "doc.text") }
                Text(stamp(Double(cue.start) / studio.rate.fps, rate: studio.rate))
                  .monospacedDigit()
              }.font(.caption)
              Text(cue.text).lineLimit(2).multilineTextAlignment(.leading)
              if cue.end > studio.lookup.end {
                Label("Past end of timeline", systemImage: "exclamationmark.triangle")
                  .foregroundStyle(.orange).font(.caption)
              }
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
          }.buttonStyle(.plain)
            .contextMenu {
              Button("Go to start") { studio.seek(Double(cue.start) / studio.rate.fps) }
                .disabled(cue.start >= studio.lookup.end)
              Button("Remove", role: .destructive) {
                _ = studio.setOverlays(studio.overlays.filter { $0.id != cue.id })
              }
            }
        }
      }
    }
    .navigationTitle("Titles and captions")
    .searchable(text: $searching, prompt: "Find text")
    .navigationDestination(item: $draft) { item in
      OverlayEditor(studio: studio, item: item)
    }
    .fileImporter(isPresented: $picking, allowedContentTypes: CaptionDocument.readableContentTypes)
    { result in
      do {
        let url = try result.get()
        let id = studio.projectID
        let rate = studio.rate
        importing = true
        Task { @MainActor in
          defer { importing = false }
          do {
            let values = try await Task.detached(priority: .userInitiated) {
              try CaptionFile.read(url, rate: rate)
            }.value
            guard studio.projectID == id, studio.rate == rate else { return }
            if studio.overlays.count + values.count > 10000 {
              message = CaptionError.count.localizedDescription
            } else if !studio.setOverlays(studio.overlays + values) {
              message = "Check that the cues contain text and fit within the 24-hour project limit."
            }
          } catch { message = error.localizedDescription }
        }
      } catch { message = error.localizedDescription }
    }
    .fileExporter(
      isPresented: $saving, document: document, contentType: format.type,
      defaultFilename: "Captions.\(format.rawValue)"
    ) { result in
      if case .failure(let error) = result { message = error.localizedDescription }
    }
    .alert(
      "Captions", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })
    ) {
      Button("OK") { message = nil }
    } message: {
      Text(message ?? "")
    }
  }
}

private struct OverlayEditor: View {
  @ObservedObject var studio: Studio
  @State var item: TextOverlay
  @State private var split: Int = 0
  @State private var failed = false
  @Environment(\.dismiss) private var dismiss
  private var original: TextOverlay? { studio.overlays.first { $0.id == item.id } }
  private var maximum: Int { max(1, studio.lookup.end, original?.end ?? 0) }
  private var valid: Bool { item.isValid && item.end <= maximum }
  private var next: TextOverlay? {
    studio.overlays.filter { $0.id != item.id && $0.kind == .caption && $0.start >= item.start }.min
    { $0.start < $1.start }
  }

  var body: some View {
    VStack(spacing: 0) {
      CompositePreview(
        studio: studio, frame: min(max(0, studio.lookup.end - 1), item.start), text: item,
        guides: true
      )
      .frame(maxWidth: .infinity, minHeight: 70, idealHeight: 155, maxHeight: 200).background(
        .black)
      Form {
        Section {
          TextField("Enter text", text: $item.text, axis: .vertical)
            .lineLimit(2...7).textFieldStyle(.roundedBorder)
          if item.text.utf8.count > 8192 {
            Label("Shorten this text to 8 KB or less.", systemImage: "exclamationmark.triangle")
          }
          if item.kind == .caption { Toggle("Burn into movie", isOn: $item.burn) }
        }
        timing
        Section("Appearance") {
          Picker("Font", selection: $item.font) {
            ForEach(TextOverlay.Typeface.allCases, id: \.self) { Text($0.rawValue).tag($0) }
          }
          Picker("Alignment", selection: $item.alignment) {
            ForEach(TextOverlay.Alignment.allCases, id: \.self) { Text($0.rawValue).tag($0) }
          }.pickerStyle(.segmented)
          PictureSlider("Text size", value: $item.size, range: 0.02...0.24)
          PictureSlider("Vertical position", value: $item.y)
          PictureSlider("Safe margin", value: $item.margin, range: 0...0.25)
          PictureColorPicker(title: "Text color", selection: $item.ink)
          PictureColorPicker(title: "Background", selection: $item.background)
          PictureSlider("Background opacity", value: $item.backgroundOpacity)
        }
        if original != nil {
          Button("Remove \(item.kind.rawValue.lowercased())", role: .destructive) { commit([]) }
        }
      }.formStyle(.grouped)
      if failed { Text("Couldn’t save this change. Check cue length and timing.").font(.footnote) }
      Button(original == nil ? "Add \(item.kind.rawValue.lowercased())" : "Save changes") {
        commit([item])
      }
      .disabled(!valid || original == item).buttonStyle(.borderedProminent).controlSize(.large)
      .keyboardShortcut("s", modifiers: [.command, .shift])
      .padding(.vertical, 8)
    }.navigationTitle(item.kind.rawValue)
      .onAppear {
        let frame = studio.playheadFrame
        split = item.start < frame && frame < item.end ? frame : (item.start + item.end) / 2
      }
  }

  private var timing: some View {
    Section("Timing · \(studio.rate.label)") {
      frameControl("Start", value: $item.start, range: 0...(maximum - 1))
      frameControl("End", value: $item.end, range: 1...maximum)
      if item.end <= item.start {
        Label("End must be later than start.", systemImage: "exclamationmark.triangle")
          .foregroundStyle(.orange)
      } else {
        Text(
          "\(item.end-item.start) frames · \((Double(item.end-item.start)/studio.rate.fps).formatted(.number.precision(.fractionLength(1...3)))) s"
        )
        .font(.footnote).foregroundStyle(.secondary)
      }
      if item.kind == .caption, original != nil {
        if item.end > item.start + 1 {
          let range = (item.start + 1)...(item.end - 1)
          frameControl(
            "Split at",
            value: Binding(
              get: { min(range.upperBound, max(range.lowerBound, split)) }, set: { split = $0 }),
            range: range)
          Button("Split caption") {
            if let parts = CaptionFile.split(
              item, at: min(range.upperBound, max(range.lowerBound, split)))
            {
              commit(parts)
            }
          }.disabled(!valid)
        }
        if let next {
          Button("Merge with next caption") {
            guard let joined = CaptionFile.merge(item, next) else {
              failed = true
              return
            }
            commit([joined], alsoRemoving: next.id)
          }.disabled(!valid)
          Text(next.text).lineLimit(2).font(.caption)
        }
      }
    }
  }

  private func frameControl(_ label: String, value: Binding<Int>, range: ClosedRange<Int>)
    -> some View
  {
    VStack(alignment: .leading) {
      Stepper(
        "\(label)  \(stamp(Double(value.wrappedValue)/studio.rate.fps,rate:studio.rate))",
        value: value, in: range
      )
      .monospacedDigit()
      if range.lowerBound != range.upperBound {
        Slider(
          value: Binding(
            get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0.rounded()) }),
          in: Double(range.lowerBound)...Double(range.upperBound), step: 1
        )
        .accessibilityLabel(label + " frame").accessibilityValue("\(value.wrappedValue)")
      }
    }
  }

  private func commit(_ values: [TextOverlay], alsoRemoving: UUID? = nil) {
    var revised = studio.overlays.filter { $0.id != alsoRemoving }
    if let i = revised.firstIndex(where: { $0.id == item.id }) {
      revised.replaceSubrange(i...i, with: values)
    } else {
      revised.append(contentsOf: values)
    }
    if studio.setOverlays(revised) { dismiss() } else { failed = true }
  }
}
