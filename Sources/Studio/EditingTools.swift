import SwiftUI

enum StudioTool: String, CaseIterable, Identifiable {
  case home = "Editing tools"
  case media = "Media library"
  case scene = "Scene & range"
  case tracks = "Tracks & sync"
  case canvas = "Canvas"
  case picture = "Picture"
  case titles = "Titles & captions"
  case mixer = "Mixer"
  case project = "Project care"
  case capture = "Capture & proxies"
  case timing = "Slip & slide"
  case markers = "Markers & timecode"
  case reference = "Shuttle & compare"
  case color = "Color & motion"
  case audio = "Voice & sound"
  case sequences = "Sequences"
  case delivery = "Render queue"
  case layout = "Controls & layouts"
  case guide = "Practice & help"
  case angles = "Multicam"
  case nests = "Nested scenes"
  case compare = "Compare cuts"
  case imaging = "Advanced picture"
  case buses = "Advanced sound"
  case transcript = "Transcript edit"
  case selects = "Suggested rough cut"
  case privacy = "Privacy review"
  case feedback = "Frame feedback"
  case syncFolder = "Sync & handoff"
  case masters = "Masters & versions"
  case external = "External display"
  case batch = "Batch presets"
  var needsClips: Bool {
    [
      .titles, .scene, .mixer, .picture, .markers, .reference, .timing, .color, .compare, .nests,
      .imaging, .buses, .transcript, .privacy, .feedback,
    ].contains(self)
  }
  static let basic = Array(allCases.dropFirst().prefix(8))
  static let creator = Array(allCases.dropFirst(1 + basic.count).prefix(10))
  static let specialist = Array(allCases.dropFirst(1 + basic.count + creator.count))
  var groupIndex: Int {
    if Self.specialist.contains(self) { return 2 }
    return Self.creator.contains(self) ? 1 : 0
  }
  var id: Self { self }
  var icon: String {
    switch self {
    case .angles: "video.fill"
    case .nests: "rectangle.stack.badge.plus"
    case .compare: "rectangle.split.2x1"
    case .imaging: "scope"
    case .buses: "waveform.path"
    case .transcript: "text.alignleft"
    case .selects: "sparkles"
    case .privacy: "eye.slash"
    case .feedback: "pencil.tip"
    case .syncFolder: "folder.badge.person.crop"
    case .masters: "film.stack"
    case .external: "display.2"
    case .batch: "square.stack.3d.up"
    case .home: "square.grid.2x2"
    case .media: "rectangle.stack.badge.plus"
    case .scene: "selection.pin.in.out"
    case .tracks: "square.3.layers.3d"
    case .canvas: "aspectratio"
    case .picture: "crop.rotate"
    case .titles: "captions.bubble"
    case .mixer: "slider.vertical.3"
    case .project: "clock.arrow.circlepath"
    case .capture: "video.badge.plus"
    case .timing: "arrow.left.and.right"
    case .markers: "bookmark"
    case .reference: "rectangle.split.2x1"
    case .color: "dial.medium"
    case .audio: "waveform"
    case .sequences: "rectangle.stack"
    case .delivery: "square.and.arrow.up"
    case .layout: "keyboard"
    case .guide: "graduationcap"
    }
  }
  var detail: String {
    switch self {
    case .angles: "Sync angles and cut with a continuous soundtrack"
    case .nests: "Collapse shots and reuse editable scenes"
    case .compare: "Align versions and jump between changes"
    case .imaging: "Masks, tracking, speed ramps, scopes and LUTs"
    case .buses: "Subframe sync, buses and stem exports"
    case .transcript: "Move or remove spoken passages"
    case .selects: "Build a new cut from favorites or captions"
    case .privacy: "Check faces, private text and sensitive speech"
    case .feedback: "Draw, comment and resolve notes on versions"
    case .syncFolder: "Work offline, share versions and pass editing control"
    case .masters: "ProRes, image sequences, EDL and reframing"
    case .external: "Show the clean program on a second screen"
    case .batch: "Repeat edits, title styles and output settings"
    case .home: "Choose a tool"
    case .media: "Browse, set In and Out, or reuse a source"
    case .scene: "Select across cuts, group clips and mark an export"
    case .tracks: "Add layers, lock tracks or detach sound"
    case .canvas: "Size, aspect ratio and frame rate"
    case .picture: "Crop, reposition, layer and transition"
    case .titles: "Titles, credits, SRT and WebVTT"
    case .mixer: "Gain, pan, solo and peak levels"
    case .project: "Recover versions, relink files and review storage"
    case .capture: "Record, optimize playback and manage cache"
    case .timing: "Adjust source timing or trim neighboring shots"
    case .markers: "Jump to a frame or add notes and chapters"
    case .reference: "Review at speed, save a frame or wipe between stills"
    case .color: "Correct color, animate, stabilize or change speed"
    case .audio: "Record narration, duck music and clean up audio"
    case .sequences: "Duplicate a cut or switch to another version"
    case .delivery: "Export chapters or a compact project copy"
    case .layout: "Customize shortcuts and resize panels"
    case .guide: "Try a first edit and search commands"
    }
  }
}

struct EditingTools: View {
  @ObservedObject var studio: Studio
  let projects: ProjectWorkspace
  let skim: Skimmer
  let playback: MediaPlayback
  let start: StudioTool
  let close: () -> Void
  let add: (Bool) -> Void
  let play: () -> Void
  @Binding var focusLayer: Int
  @State private var path: [StudioTool] = []
  @AppStorage("editor.largeControls") private var large = false
  @State private var group = 0
  @State private var appeared = false
  @State private var searching = false
  @State private var query = ""
  @FocusState private var searchFocused: Bool
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  private let accent = TimelineDesign.tandem.focus

  private var results: [StudioTool] {
    if searching {
      return StudioTool.allCases.filter { $0 != .home && $0.matchesTask(query) }
    }
    return group == 2 ? StudioTool.specialist : group == 1 ? StudioTool.creator : StudioTool.basic
  }

  private var searchField: some View {
    HStack {
      Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
      TextField("Search by task", text: $query)
        .textFieldStyle(.plain).focused($searchFocused)
        .accessibilityIdentifier("toolSearch")
        .autocorrectionDisabled()
        .onSubmit {
          let matches = results
          if matches.count == 1, let tool = matches.first, !tool.needsClips || !studio.clips.isEmpty
          {
            path.append(tool)
          }
        }
      if !query.isEmpty {
        Button {
          query = ""
          searchFocused = true
        } label: {
          Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44).contentShape(.rect)
        }.buttonStyle(.plain).accessibilityLabel("Clear search")
      }
    }
    .padding(.horizontal, 12).frame(minHeight: 44)
    .background(.white.opacity(0.08), in: .rect(cornerRadius: 12))
    .padding(.horizontal, 18).padding(.vertical, 6)
    .background(.regularMaterial)
    .defaultFocus($searchFocused, true)
    .task {
      // Let the replacement scroll view install its text field before
      // requesting first responder on macOS.
      await Task.yield()
      if !Task.isCancelled && path.isEmpty { searchFocused = true }
    }
    .task(id: query) {
      guard voiceOver, !query.isEmpty else { return }
      do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
      guard searchFocused, path.isEmpty else { return }
      let matches = results
      let message =
        matches.isEmpty
        ? String(localized: "No matching tools")
        : String(localized: "Matching tools: \(matches.count)")
      AccessibilityNotification.Announcement(message).post()
    }
  }

  var body: some View {
    NavigationStack(path: $path) {
      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          if !searching, let clip = studio.selectedClip {
            HStack(spacing: 14) {
              MediaPicture(
                frame: ReelFrame(
                  edge: clip, index: studio.selected,
                  time: max(clip.position, min(clip.end - 1, studio.playheadFrame))),
                quality: .thumbnail
              )
              .frame(width: 94, height: 58).clipShape(.rect(cornerRadius: 8))
              VStack(alignment: .leading, spacing: 4) {
                Text(clip.title).font(.headline).lineLimit(1).truncationMode(.middle)
                Text("\(studio.editing.tracks[clip.layer].name) · \(clip.frames) frames")
                  .font(.subheadline).foregroundStyle(.secondary)
              }
              Spacer()
              if studio.canUndo {
                Button("Undo", systemImage: "arrow.uturn.backward") { studio.undo() }.labelStyle(
                  .iconOnly
                ).frame(minWidth: 44, minHeight: 44)
              }
            }
            Divider()
          }
          if !searching {
            Picker("Tools", selection: $group) {
              Text("Edit").tag(0)
              Text("Create").tag(1)
              Text("Studio").tag(2)
            }.pickerStyle(.segmented).padding(.bottom, 4)
          }
          let items = results
          if items.isEmpty {
            ContentUnavailableView("No matching tools", systemImage: "magnifyingglass")
          } else if searching, studio.clips.isEmpty, items.allSatisfy(\.needsClips) {
            Label("Add a clip to the timeline to use these tools.", systemImage: "film")
              .font(.subheadline).foregroundStyle(.secondary)
          }
          LazyVGrid(
            columns: [
              GridItem(.adaptive(minimum: 260, maximum: 560), spacing: 10, alignment: .top)
            ], spacing: 10
          ) {
            ForEach(items) { item in
              NavigationLink(value: item) {
                HStack(spacing: 12) {
                  Image(systemName: item.icon).font(.title3).frame(width: 36, height: 40)
                    .foregroundStyle(accent)
                  VStack(alignment: .leading, spacing: 4) {
                    Text(LocalizedStringKey(item.rawValue)).font(.headline)
                    Text(LocalizedStringKey(item.detail)).font(.subheadline).foregroundStyle(
                      .secondary
                    ).fixedSize(
                      horizontal: false, vertical: true)
                  }
                  Spacer(minLength: 0)
                  Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }.padding(.horizontal, 12).padding(.vertical, 8).frame(
                  maxWidth: .infinity, minHeight: large ? 96 : 68, alignment: .leading
                )
                .background(.white.opacity(0.065), in: .rect(cornerRadius: 13)).contentShape(.rect)
              }.buttonStyle(.plain).accessibilityElement(children: .combine)
                .disabled(
                  studio.clips.isEmpty && item.needsClips)
            }
          }
          if !searching {
            Toggle("Larger editing controls", isOn: $large).toggleStyle(.switch)
              .padding(.horizontal, 6).padding(.vertical, 8)
          }
        }.padding(18)
      }
      .id(searching)
      .safeAreaInset(edge: .top, spacing: 0) { if searching { searchField } }
      .navigationTitle("Editing tools")
      #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
      #endif
      .navigationDestination(for: StudioTool.self) { item in destination(item) }
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      HStack {
        if path.isEmpty {
          if searching {
            Button("Cancel") {
              searching = false
              query = ""
            }.buttonStyle(.plain).frame(minHeight: 44)
          } else {
            Button("Find a command", systemImage: "magnifyingglass") {
              searching = true
            }.buttonStyle(.plain).keyboardShortcut("f").frame(minHeight: 44)
          }
        } else {
          Button("All tools", systemImage: "square.grid.2x2") {
            studio.playing = false
            if let last = path.last {
              group = last.groupIndex
            }
            query = ""
            searching = false
            path = []
          }.buttonStyle(.plain)
        }
        Spacer()
        Button("Done", action: close).font(.headline).buttonStyle(.borderedProminent)
          .keyboardShortcut(.cancelAction).foregroundStyle(Color.night)
      }.padding(.horizontal, 20).frame(minHeight: 54).background(.regularMaterial)
    }
    .tint(accent).preferredColorScheme(.dark)
    .controlSize(large ? .large : .regular)
    .onAppear {
      if !appeared {
        appeared = true
        if start != .home {
          group = start.groupIndex
          path = [start]
        }
      }
    }
    .onDisappear { studio.playing = false }
    #if os(macOS)
      .frame(minWidth: 610, idealWidth: 730, minHeight: 500, idealHeight: 680)
    #endif
  }

  @ViewBuilder func destination(_ item: StudioTool) -> some View {
    switch item {
    case .angles: MulticamPanel(studio: studio)
    case .nests: NestedPanel(studio: studio)
    case .compare: ComparePanel(studio: studio)
    case .imaging: SpecialistPicturePanel(studio: studio)
    case .buses: SpecialistSoundPanel(studio: studio)
    case .transcript: TranscriptEditPanel(studio: studio)
    case .selects: RoughCutPanel(studio: studio)
    case .privacy: PrivacyPanel(studio: studio)
    case .feedback: FeedbackPanel(studio: studio)
    case .syncFolder: ExchangePanel(studio: studio, projects: projects, skim: skim, close: close)
    case .masters: SpecialistDeliveryPanel(studio: studio, skim: skim)
    case .external: MonitorPanel(studio: studio, playback: playback)
    case .batch: BatchPanel(studio: studio)
    case .home: EmptyView()
    case .capture: CreatorMediaPanel(studio: studio)
    case .timing: TimingPanel(studio: studio)
    case .markers: MarkerPanel(studio: studio, close: close)
    case .reference: ReferencePanel(studio: studio)
    case .color: CreatorPicturePanel(studio: studio)
    case .audio: CreatorAudioPanel(studio: studio)
    case .sequences: SequencePanel(studio: studio)
    case .delivery: DeliveryPanel(studio: studio, skim: skim)
    case .layout: ControlsPanel()
    case .guide: PracticePanel(hasClips: !studio.clips.isEmpty)
    case .media: LibraryPanel(studio: studio, add: add, close: close)
    case .tracks: TracksPanel(studio: studio, focusLayer: $focusLayer, close: close)
    case .scene: ScenePanel(studio: studio, close: close)
    case .canvas: CanvasPanel(studio: studio)
    case .picture: PicturePanel(studio: studio)
    case .titles: TitlesPanel(studio: studio)
    case .mixer: MixerPanel(studio: studio, togglePlayback: play)
    case .project: ProjectCarePanel(workspace: projects, studio: studio, skim: skim, close: close)
    }
  }
}

struct CanvasPanel: View {
  @ObservedObject var studio: Studio
  @State private var aspect = 0
  @State private var longEdge = 1920
  @State private var clock = FrameRate.standard
  @State private var message = ""
  private let aspects = ["16:9", "9:16", "1:1", "4:3", "3:4", "4:5", "2.39:1"]
  private var dimensions: CGSize {
    let value = [16.0 / 9, 9.0 / 16, 1, 4.0 / 3, 3.0 / 4, 0.8, 2.39][aspect]
    let long = Double(longEdge)
    func even(_ v: Double) -> CGFloat { (v / 2).rounded() * 2 }
    return CGSize(width: even(long * min(1, value)), height: even(long / max(1, value)))
  }
  private func apply() {
    if clock != studio.rate,
      studio.library.values.contains(where: ProjectFile.needsOriginalDuration)
    {
      message = "Relink older offline media before changing the frame rate."
      return
    }
    let output = VideoFormat(rate: clock, size: dimensions)
    message =
      studio.setCanvas(output)
      ? "Applied \(output.label)."
      : (studio.format == output
        ? "The canvas already matches."
        : "This rate would collapse a short edit. Choose a higher rate.")
  }
  private var rates: [FrameRate] {
    var values = [24, 25, 30, 48, 50, 60].map { FrameRate(numerator: Int32($0), denominator: 1) }
    values += [24000, 30000, 60000].map { FrameRate(numerator: Int32($0), denominator: 1001) }
    if !values.contains(studio.rate) { values.append(studio.rate) }
    return values.sorted { $0.fps < $1.fps }
  }
  var body: some View {
    Form {
      Section("Current canvas") {
        Text(studio.format?.label ?? "Match the first picture")
        if !message.isEmpty { Text(message).font(.callout) }
        Button("Match source automatically") {
          message =
            studio.setCanvas(nil)
            ? "Automatic canvas restored."
            : "Already automatic or the footage cannot fit that rate."
        }.disabled(!studio.editing.customCanvas)
      }
      Section("Custom canvas") {
        ZStack {
          RoundedRectangle(cornerRadius: 8).fill(.black)
          Rectangle().fill(TimelineDesign.tandem.focus.opacity(0.14))
            .aspectRatio(dimensions, contentMode: .fit).overlay(
              Rectangle().stroke(TimelineDesign.tandem.focus, lineWidth: 1.5)
            )
            .padding(10)
          Text("\(Int(dimensions.width)) × \(Int(dimensions.height))").font(
            .callout.monospacedDigit())
        }.frame(height: 124).accessibilityElement(children: .combine)
        Picker("Aspect ratio", selection: $aspect) {
          ForEach(aspects.indices, id: \.self) { Text(aspects[$0]).tag($0) }
        }
        Picker("Long edge", selection: $longEdge) {
          ForEach([720, 1080, 1280, 1920, 2048, 2560, 3840, 4096], id: \.self) {
            Text("\($0) px").tag($0)
          }
        }
        Picker("Frame rate", selection: $clock) {
          ForEach(rates, id: \.self) { Text($0.label).tag($0) }
        }
        Text(
          "Changing the frame rate rounds edit boundaries to the new clock. Undo restores the previous timing."
        )
        .foregroundStyle(.secondary)
        #if os(macOS)
          Button("Apply canvas", action: apply)
        #endif

      }
    }.formStyle(.grouped).navigationTitle("Canvas")
      #if os(iOS)
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("Apply", action: apply).accessibilityLabel("Apply canvas")
          }
        }
      #endif
      .onAppear {
        clock = studio.rate
        if let size = studio.format?.size {
          let ratio = size.width / size.height
          let ratios = [16.0 / 9, 9.0 / 16, 1, 4.0 / 3, 3.0 / 4, 0.8, 2.39]
          aspect = ratios.indices.min { abs(ratios[$0] - ratio) < abs(ratios[$1] - ratio) } ?? 0
          let edge = Int(max(size.width, size.height))
          if [720, 1080, 1280, 1920, 2048, 2560, 3840, 4096].contains(edge) { longEdge = edge }
        }
      }
  }
}
