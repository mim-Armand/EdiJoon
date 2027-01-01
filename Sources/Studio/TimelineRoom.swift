import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct TimelineRoom: View {
  @StateObject private var studio: Studio
  @StateObject var skim = Skimmer()
  @StateObject private var importer = MediaImport()
  @State private var photosAddToLibrary = false
  @State private var choosingPhotos = false
  @State private var photos: [PhotosPickerItem] = []
  @State private var photoProjectID: UUID?
  @StateObject private var projects = ProjectWorkspace()
  @AppStorage(ProjectWorkspace.autosaveKey) private var autosave = true
  @AppStorage(LensSettings.enabledKey) private var lensEnabled = true
  @AppStorage(LensSettings.strengthKey) private var lensStrength = 1.0
  @StateObject private var playback = MediaPlayback()
  @Environment(\.scenePhase) private var phase
  @State private var droppingFiles = false
  @State private var handledLaunchFiles = false
  let d: TimelineDesign = .tandem
  let desktop: Bool
  let capture: Bool
  let reviewing: Bool

  init(desktop: Bool = false, capture: Bool = false, reviewing: Bool = false) {
    self.desktop = desktop
    self.capture = capture
    self.reviewing = reviewing
    _studio = StateObject(wrappedValue: Studio(motion: true, independent: true, empty: !capture))
  }
  @State private var help = false
  @AppStorage("editor.keys") private var shortcuts = EditorKeys.defaults
  @AppStorage("editor.railScale") private var railScale = 1.0
  private var bindings: EditorKeys { EditorKeys(shortcuts) }
  @State private var tools: StudioTool?
  @State private var pendingLibraryImport: Bool?
  @State private var focusLayer = 0
  @AppStorage("editor.largeControls") private var largeControls = false
  @State private var placement: RangePlacement?
  @State private var precision: PrecisionEdit?
  @State private var pending: Int?
  @State private var loopSeconds = 1.0
  @State private var resumeLoop = false
  @State private var previousViewport: TimeViewport?
  @State private var layered = true
  @State private var audioExpanded = true
  @State private var showCuts = false
  @State private var focus = MonitorFocus()
  var solo: Bool { focus.pane != nil }
  @State private var pin: ReelFrame?
  @Environment(\.accessibilityReduceMotion) private var reduced
  private var workspace: some View {
    GeometryReader { geo in
      let compact = geo.size.width < 700
      let short = geo.size.height < 535
      let inset: CGFloat = compact ? 12 : 32
      let w = max(1, geo.size.width - 2 * inset)
      let gutter: CGFloat = compact ? 36 : 46
      let railW = max(1, w - gutter)
      let bottom: CGFloat = compact ? 10 : 16
      let enlarged = solo
      let head: CGFloat = short ? 40 : compact ? 54 : enlarged ? 50 : 60
      let bar: CGFloat = compact ? 96 : 58
      let nav: CGFloat = short ? 29 : enlarged ? 38 : compact ? 49 : 56
      let rows = short ? 2 : (compact ? 3 : 4)
      let pictures = studio.railRows(.picture, anchor: focusLayer, count: rows)
      let sounds = studio.railRows(.sound, anchor: focusLayer, count: rows)
      let extra = CGFloat(max(0, pictures.count - 2) * 38 + max(0, sounds.count - 2) * 24)
      let trackH = min(
        geo.size.height * (short ? 0.36 : 0.40),
        trackHeight(height: geo.size.height, short: short, compact: compact) + extra)
      let layout = RailLayout(
        design: d, width: railW, height: trackH,
        layerOverride: layered, independent: studio.independent,
        audioExpanded: audioExpanded, audioFocus: skim.audioFocus, pictureRows: pictures,
        soundRows: sounds, lockedRows: Set(studio.editing.tracks.filter(\.locked).map(\.layer)))
      let map = skim.map(studio, d, width: railW)
      let view = skim.pointer.map { x in
        let frame = map.frame(at: x)
        return ReelFrame(
          frame, in: studio.clips, skimLayer: skim.skimLayer, kind: skim.skimKind,
          lookup: studio.lookup)
      }
      let shots = ShotComparison(
        clips: studio.clips, playhead: studio.playheadFrame, preview: view, pin: pin?.time,
        pinIndex: pin?.index, program: studio.program, lookup: studio.lookup,
        playing: studio.playing)
      let shortBar: CGFloat = compact ? 47 : 50
      let controls = short ? shortBar : bar
      let mH =
        focus.fullWindow
        ? geo.size.height
        : max(56, geo.size.height - head - bottom - controls - nav - trackH - 8)
      ZStack(alignment: .top) {
        d.surface.ignoresSafeArea()
        VStack(spacing: 0) {
          if !focus.fullWindow { header(compact, w).frame(height: head) }
          PairedMonitor(
            d: d, shots: shots, studio: studio, livePlayer: playback.active ? playback.player : nil,
            canvas: playback.canvas,
            showCuts: showCuts, focus: $focus, placing: placement != nil,
            precision: studio.playing
              ? nil
              : precision.map {
                $0.frames(at: pending ?? $0.value, in: studio)
              },
            seek: { frame in
              idle()
              skim.clearRange()
              studio.seek(Double(frame.time) / studio.rate.fps, preferring: frame.index)
            }
          )
          .frame(width: focus.fullWindow || enlarged ? geo.size.width : w, height: mH)
          if !focus.fullWindow {
            Color.clear.frame(height: 8)
            HStack(spacing: 0) {
              TrackHeaders(layout: layout, width: gutter, video: toggleLayers, audio: toggleSound)
              FrameRail(studio: studio, skim: skim, d: d, layout: layout, map: map, preview: view)
                .frame(width: railW, height: trackH)
                .allowsHitTesting(precision == nil)
                .accessibilityHidden(precision != nil)
                .overlay(alignment: .topLeading) {
                  if let precision, precision.valid(in: studio) {
                    PrecisionSurface(
                      studio: studio, skim: skim, edit: precision,
                      proposed: pending ?? precision.value,
                      layout: layout, map: map, change: previewPrecision, commit: commitPrecision)
                  } else if let placement {
                    PlacementSurface(
                      studio: studio, skim: skim, placement: placement, layout: layout, map: map,
                      cancel: { self.placement = nil },
                      commit: { layer, start in place(placement, layer: layer, at: start) })
                  } else if skim.hasRange {
                    SelectionPalette(
                      selection: skim.selection, layout: layout, map: map,
                      studio: studio, apply: apply, move: beginMove, clear: deselect, ripple: ripple
                    )
                  } else if let view, let x = skim.pointer {
                    ReviewBubble(
                      d: d, f: view, x: x, width: railW, clips: studio.clips,
                      skimLayer: skim.skimLayer, kind: skim.skimKind, lookup: studio.lookup
                    )
                    .frame(height: 0, alignment: .bottom)
                    .transition(
                      reduced
                        ? .identity : .opacity.combined(with: .scale(scale: 0.91, anchor: .bottom)))
                  }
                }
                .animation(reduced ? nil : .smooth(duration: 0.13), value: view != nil)
                .animation(reduced ? nil : .smooth(duration: 0.14), value: skim.hasRange)
            }
            .animation(reduced ? nil : .smooth(duration: 0.16), value: skim.audioFocus)
            .environment(\.layoutDirection, .leftToRight)
            .zIndex(5)
            PictureNavigator(studio: studio, skim: skim, d: d, preview: view, height: nav)
              .frame(width: w, height: nav).environment(\.layoutDirection, .leftToRight)
              .disabled(pending != nil)
            Group {
              if let precision {
                PrecisionControls(
                  studio: studio, skim: skim, edit: precision, proposed: pending ?? precision.value,
                  compact: compact, short: short, radius: $loopSeconds, choose: choosePrecision,
                  commit: commitPrecision, loop: toggleLoop, closeGap: closeGap,
                  done: finishPrecision)
              } else {
                toolRow(compact: compact, short: short, width: w)
              }
            }.frame(width: w, height: controls)
            Spacer(minLength: 0)
          }
        }.foregroundStyle(d.ink)
        if focus.fullWindow {
          transport(compact: compact)
            .padding(.horizontal, compact ? 8 : 18).padding(.vertical, 3)
            .foregroundStyle(.white).background(.black.opacity(0.68), in: .capsule)
            .padding(.bottom, bottom)
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
      }
      .frame(width: geo.size.width, height: geo.size.height)
      .animation(reduced ? nil : .smooth(duration: 0.22), value: focus)
      .onChange(of: focus.fullWindow) {
        if focus.fullWindow {
          placement = nil
          skim.stop()
        }
      }
      .onChange(of: focus.pane) { _, pane in
        if pane != nil && precision != nil { idle() }
      }
      .onChange(of: loopSeconds) { if studio.playing && precision != nil { playLoop() } }
      .onChange(of: LensSettings.scale(enabled: lensEnabled, strength: lensStrength), initial: true)
      { _, value in
        skim.lensScale = value
      }
      .onAppear {
        skim.reduced = reduced
        // Opening and importing fit the entire timeline (TimeViewport's 1× default).
        // Only the illustrated capture starts zoomed in on an example cut.
        if capture {
          skim.setUp(studio, design: d, width: railW, reviewing: reviewing)
        }
      }
      .onChange(of: geo.size) { skim.stop() }
      .onChange(of: reduced) { skim.reduced = reduced }

    }
  }

  @ViewBuilder private var progress: some View {
    if let value = projects.collectionProgress {
      HStack(spacing: 10) {
        ProgressView(value: value).progressViewStyle(.linear).tint(d.focus).frame(width: 72)
        Text("Saving media")
        Text(value, format: .percent.precision(.fractionLength(0))).monospacedDigit()
      }.font(.callout).padding(.horizontal, 14).frame(height: 42)
        .background(.regularMaterial, in: .capsule).padding(.bottom, 32)
    } else if let operation = projects.operation {
      HStack(spacing: 10) {
        if let progress = projects.progress {
          ProgressView(value: progress).progressViewStyle(.linear).tint(d.focus).frame(width: 72)
          Text(progress, format: .percent.precision(.fractionLength(0))).monospacedDigit()
        } else {
          ProgressView().controlSize(.small)
        }
        Text(operation)
        if !projects.savingToPhotos {
          IconKey("xmark", "Cancel", hit: 32) { projects.cancel() }
        }
      }.font(.callout).padding(.horizontal, 14).frame(height: 42)
        .background(.regularMaterial, in: .capsule).padding(.bottom, 32)
    } else if importer.busy || playback.preparing {
      HStack(spacing: 10) {
        ProgressView().controlSize(.small)
        if importer.busy {
          Text("Importing \(importer.completed) of \(importer.total)").monospacedDigit()
          IconKey("xmark", "Cancel import", hit: 32) { importer.cancel() }
        } else {
          Text("Preparing playback")
        }
      }.font(.callout).padding(.horizontal, 14).frame(height: 40)
        .background(.regularMaterial, in: .capsule).padding(.bottom, 32)
    } else if let message = studio.notice {
      Text(message).font(.callout).padding(12).background(.regularMaterial, in: .capsule)
        .shadow(radius: 6).padding(.bottom, 32).allowsHitTesting(false)
    }
  }

  @ViewBuilder private var currentScreen: some View {
    switch projects.screen(for: studio) {
    case .welcome:
      WelcomeScreen(
        recents: projects.recents, draftFolder: projects.draftFolder,
        action: projectAction,
        openDraft: { projects.request(.open($0), studio: studio, skim: skim) },
        operation: $projects.management
      )
      .disabled(importer.busy)
    case .empty:
      #if os(iOS)
        EmptyProjectScreen(
          action: projectAction, studio: studio, tools: { openTools(.home) },
          importFiles: chooseFiles, importPhotos: choosePhotos
        )
        .disabled(importer.busy)
      #else
        EmptyProjectScreen(
          action: projectAction, studio: studio, tools: { openTools(.home) },
          importFiles: chooseFiles
        )
        .disabled(importer.busy)
      #endif
    case .timeline: workspace
    }
  }

  private func handleLaunch() {
    guard !capture, !handledLaunchFiles else { return }
    handledLaunchFiles = true
    let args = CommandLine.arguments.dropFirst()
    guard args.first == "--import" else { return }
    let files = args.dropFirst().prefix { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0) }
    if !files.isEmpty { loadFiles(files) }
  }

  var body: some View {
    currentScreen.environment(\.colorScheme, .dark)
      .disabled(projects.busy)
      .environment(\.largerEditorControls, largeControls)
      .overlay(alignment: .bottom) {
        progress.padding(.bottom, precision == nil ? 0 : 86)
      }
      .overlay(alignment: .topTrailing) { CaptureStopBadge(studio: studio) }
      .focusedSceneValue(\.pairedMonitor, monitorCommands)
      .onAppear(perform: handleLaunch)
      .transaction {
        if reduced || capture {
          $0.disablesAnimations = true
          $0.animation = nil
        }
      }
      .disabled(studio.sheet || help || projects.page != nil)
      .modifier(ProjectDialogs(workspace: projects, studio: studio, skim: skim))
      .onOpenURL { url in
        if url.isEdiJoonProject, !importer.busy {
          idle()
          projects.request(.open(url), studio: studio, skim: skim)
        }
      }
      .onChange(of: studio.projectID) {
        DisplayOutput.shared.stop()
        idle()
        // Files or a handoff can replace a document underneath a sheet. A
        // clip index, search result or pending import belongs to the old cut.
        pendingLibraryImport = nil
        projects.dismissPicker()
        photosAddToLibrary = false
        tools = nil
        studio.sheet = false
        pin = nil
        choosingPhotos = false
        photoProjectID = nil
        skim.stop()
        skim.clearRange()
        skim.viewport = TimeViewport()
        skim.moveTool = false
        focus = MonitorFocus()
        focusLayer = 0
      }
      #if os(macOS)
        .background {
          if !capture { ProjectWindow(workspace: projects, studio: studio, skim: skim) }
        }
        .overlay {
          if droppingFiles {
            RoundedRectangle(cornerRadius: 12).strokeBorder(d.focus, lineWidth: 3)
            .background(d.focus.opacity(0.08)).allowsHitTesting(false)
          }
        }
        .dropDestination(for: URL.self) { urls, _ in
          guard !importer.busy, !projects.busy, !urls.isEmpty, urls.allSatisfy(\.isFileURL) else {
            return false
          }
          if urls.count == 1, let file = urls.first, file.isEdiJoonProject {
            idle()
            projects.request(.open(file), studio: studio, skim: skim)
          } else {
            loadFiles(urls)
          }
          return true
        } isTargeted: {
          droppingFiles = $0
        }
      #endif
      .photosPicker(
        isPresented: $choosingPhotos, selection: $photos, maxSelectionCount: 4096,
        selectionBehavior: .ordered, matching: .any(of: [.videos, .images]),
        preferredItemEncoding: .current
      )
      .onChange(of: photos) { _, selection in
        guard !selection.isEmpty else { return }
        photos = []
        guard !projects.busy, photoProjectID == studio.projectID else { return }
        importer.loadPhotos(
          selection, into: studio, libraryOnly: photosAddToLibrary, imported: didImport)
        photosAddToLibrary = false
      }
      .fileImporter(
        isPresented: $projects.choosingFile,
        allowedContentTypes: (projects.fileRequest?.picker ?? .media).types,
        allowsMultipleSelection: projects.fileRequest?.picker == .media
      ) { [request = projects.fileRequest] result in
        guard let request = projects.finishPicker(request, for: studio) else { return }
        switch result {
        case .success(let files):
          guard let file = files.first else { return }
          switch request.picker {
          case .media: loadFiles(files, libraryOnly: request.libraryOnly)
          case .project: projects.request(.open(file), studio: studio, skim: skim)
          case .replacement(let id): projects.replace(file, id: id, studio: studio, skim: skim)
          }
        case .failure(let error):
          if (error as? CocoaError)?.code != .userCancelled {
            importer.problem = error.localizedDescription
          }
        }
      }
      .alert(
        importer.problem != nil ? "Import issue" : "Playback issue",
        isPresented: Binding(
          get: { importer.problem != nil || playback.problem != nil },
          set: {
            if !$0 {
              importer.problem = nil
              playback.problem = nil
            }
          }
        )
      ) {
        Button("OK", role: .cancel) {}
      } message: {
        Text(importer.problem ?? playback.problem ?? "")
      }
      .sheet(isPresented: $studio.sheet) { AgentReview(studio: studio) }
      .sheet(isPresented: $help) { guide }
      .sheet(item: $tools, onDismiss: afterTools) { panel in
        EditingTools(
          studio: studio, projects: projects, skim: skim, playback: playback, start: panel,
          close: { tools = nil },
          add: { photos in
            pendingLibraryImport = photos
            tools = nil
          }, play: toggle, focusLayer: $focusLayer)
      }
      .onChange(of: autosave, initial: true) {
        projects.configureAutosave(autosave && !capture, studio: studio, skim: skim)
      }
      .onChange(of: skim.keys) { projects.edited(studio, skim: skim) }
      .onChange(of: studio.revision) {
        if let precision, !precision.valid(in: studio) { idle() }
        projects.edited(studio, skim: skim)
        pin = nil
        placement = nil
        skim.clearRange()
        skim.stop()
        if let precision {
          skim.revealEdge(precision, in: studio)
        } else {
          skim.follow(studio)
        }
      }
      .onChange(of: studio.selectedClip?.layer) { _, layer in
        if !studio.playing, let layer { focusLayer = layer }
      }
      .onChange(of: studio.playheadFrame) {
        if precision == nil { skim.follow(studio) }
      }
      .onChange(of: projects.busy) {
        if !projects.busy { projects.edited(studio, skim: skim) }
      }
      #if os(macOS)
        .onReceive(MacPreviewOutput.shared.interrupted) { stopped in
          // The single Mac editor also hosts library and comparison previews.
          // Explain a lost route for any of them, but only reset its own player.
          if stopped.contains(where: { $0 === playback.player }) {
            studio.playing = false
            playback.reset()
          }
          playback.problem = MacPreviewOutput.OutputUnavailable().localizedDescription
        }
      #endif
      .onChange(of: phase) {
        if phase == .active {
          #if os(macOS)
            MacPreviewOutput.shared.refresh()
          #endif
          projects.edited(studio, skim: skim)
        }
        if phase == .background {
          resumeLoop = false
          studio.playing = false
          playback.pause()
          projects.background(studio, skim: skim)
        }
      }
      .onDisappear {
        DisplayOutput.shared.stop()
        importer.cancel()
        projects.cancel()
        resumeLoop = false
        studio.playing = false
        playback.reset()
      }
      .task(id: studio.playbackKey) {
        await playback.prepare(studio) { skim.selection.value }
      }
      .task(id: studio.playing) {
        guard studio.playing else {
          playback.pause()
          return
        }
        if studio.imported {
          if !playback.hasPreparedMedia && !playback.preparing {
            await playback.prepare(studio) { skim.selection.value }
          } else {
            playback.play(studio, selection: skim.selection.value)
          }
          return
        }
        if studio.time >= studio.duration { studio.seek(0) }
        let clock = ContinuousClock()
        var last = clock.now
        while studio.playing {
          do { try await Task.sleep(for: .milliseconds(32)) } catch { return }
          let now = clock.now
          let dt = (now - last).components
          let next = studio.time + Double(dt.seconds) + Double(dt.attoseconds) / 1e18
          if let loop = playback.loop, next * studio.rate.fps >= Double(loop.upperBound) {
            studio.seek(Double(loop.lowerBound) / studio.rate.fps)
          } else {
            skim.advancePlayback(studio, to: next)
          }
          last = now
        }
      }
  }
  private func openTools(_ panel: StudioTool) {
    guard !projects.busy, !importer.busy else { return }
    idle()
    tools = panel
  }
  private func afterTools() {
    studio.playing = false
    guard let photos = pendingLibraryImport else { return }
    pendingLibraryImport = nil
    guard !projects.busy, !importer.busy else { return }
    if photos {
      choosePhotos()
      photosAddToLibrary = true
    } else {
      projects.choose(.media, for: studio, libraryOnly: true)
    }
  }
  func projectAction(_ action: ProjectAction) {
    guard !projects.busy, !importer.busy else { return }
    idle()
    switch action {
    case .welcome: projects.request(.welcome, studio: studio, skim: skim)
    case .sample: projects.request(.sample, studio: studio, skim: skim)
    case .new: projects.request(.new, studio: studio, skim: skim)
    case .open:
      projects.choose(.project, for: studio)
    case .recents: projects.page = .recents
    case .recent(let entry): projects.request(.recent(entry), studio: studio, skim: skim)
    case .portable: if studio.imported { projects.page = .portable }
    case .save, .saveAs: projects.save(studio, skim: skim, asCopy: action == .saveAs)
    case .export: if studio.imported && !studio.clips.isEmpty { projects.page = .export }
    case .settings: projects.page = .settings
    }
  }
  func chooseFiles() {
    guard !projects.busy, !importer.busy else { return }
    idle()
    projects.choose(.media, for: studio)
  }
  func loadFiles(_ files: [URL], libraryOnly: Bool = false) {
    idle()
    importer.load(files, into: studio, libraryOnly: libraryOnly, imported: didImport)
  }
  func didImport() {
    skim.clearRange()
    skim.stop()
    skim.moveTool = false
    skim.viewport = TimeViewport()
    focus = MonitorFocus()
  }

  private func choosePhotos() {
    guard !projects.busy, !importer.busy else { return }
    idle()
    photosAddToLibrary = false
    photoProjectID = studio.projectID
    choosingPhotos = true
  }

  @ViewBuilder private var importChoices: some View {
    Button("Import from Photos", systemImage: "photo.on.rectangle", action: choosePhotos)
      .keyboardShortcut("i", modifiers: [.command, .shift])
    Button("Import from Files", systemImage: "folder", action: chooseFiles)
      .keyboardShortcut("i")
  }
  var monitorCommands: MonitorActions? {
    guard tools == nil, !help, !studio.sheet, !projects.busy, projects.page == nil, !importer.busy
    else {
      return nil
    }
    return MonitorActions(
      openTool: openTools, project: projectAction, screen: projects.screen(for: studio),
      canExport: studio.imported && !studio.clips.isEmpty, canCopyMedia: studio.imported,
      focus: focus,
      toggleProgram: toggleProgram,
      togglePane: { focus.toggle($0) }, toggleWindow: { focus.toggleWindow() },
      toggleSound: toggleSound, togglePin: togglePin,
      edit: skim.hasRange && placement == nil && !focus.fullWindow
        ? { action in
          if let range = skim.selection.value { apply(action, range) }
        } : nil,
      ripple: studio.independent && skim.hasRange && placement == nil && !focus.fullWindow
        ? { if let range = skim.selection.value { ripple(range, allLayers: false) } } : nil,
      adjust: precision != nil && pending == nil
        ? { delta in
          guard let precision, precision.limits.contains(precision.value + delta) else { return }
          commitPrecision(precision.value + delta)
        } : nil,
      paste: studio.clipboard != nil && precision == nil && placement == nil && !focus.fullWindow
        ? pasteAtPlayhead : nil)
  }
  func toggleProgram() {
    focus.toggle(focus.pane ?? .program)
  }
  func idle() {
    if precision != nil {
      if let previousViewport { skim.viewport = previousViewport }
      previousViewport = nil
      precision = nil
      pending = nil
      resumeLoop = false
      playback.loop = nil
      playback.pause()
    }
    placement = nil
    studio.playing = false
    skim.stop()
  }

  private func ripple(_ range: ClipRange, allLayers: Bool) {
    guard range == skim.selection.value, !skim.selection.active else { return }
    idle()
    if studio.ripple(range, allLayers: allLayers) {
      studio.announce("Ripple deleted \(range.frames.count) frames")
    } else {
      studio.announce("Check the track locks and available space for splits.")
    }
  }

  private func closeGap(_ layer: Int, _ frame: Int) {
    idle()
    if !studio.closeGap(on: layer, at: frame) { studio.announce("No gap to close on this lane") }
  }

  private func beginPrecision() {
    let clip = studio.clip
    let first = studio.playheadFrame - clip.position < clip.end - studio.playheadFrame
    choosePrecision(first ? .start : .end)
  }

  private func choosePrecision(_ tool: PrecisionTool) {
    let index = precision?.index ?? studio.selected
    guard studio.clips.indices.contains(index), studio.unlocked(studio.clips[index].layer) else {
      studio.announce("Unlock the track in Editing tools to make changes.")
      return
    }
    focusLayer = studio.clips[index].layer
    guard let edit = PrecisionEdit(tool, index: index, in: studio) else { return }
    idle()
    skim.clearRange()
    skim.moveTool = false
    focus = MonitorFocus()
    precision = edit
    previousViewport = skim.viewport
    let zoom = 0.40 * Double(studio.lookup.end) / Double(studio.clips[index].frames)
    if zoom > skim.viewport.zoom { skim.zoom(zoom / skim.viewport.zoom) }
    let point = edit.boundary - (tool.leading ? 0 : 1)
    studio.seek(Double(point) / studio.rate.fps, preferring: index)
    skim.center(Double(edit.boundary) / Double(max(1, studio.lookup.end)))
    if edit.limits.lowerBound == edit.limits.upperBound && (tool.roll || tool.cross) {
      studio.announce("Trim the adjoining shots to leave spare source frames, then close the gap.")
    }
  }

  private func previewPrecision(_ edit: PrecisionEdit, _ frame: Int) {
    guard edit.valid(in: studio), precision != nil else { return }
    if pending == nil {
      resumeLoop = studio.playing
      studio.playing = false
      playback.pause()
      precision = edit
    }
    if pending != frame { pending = frame }
  }

  private func commitPrecision(_ frame: Int?) {
    guard let edit = precision, edit.valid(in: studio) else { return }
    let resume = resumeLoop || studio.playing
    pending = nil
    resumeLoop = false
    if let frame, frame != edit.value {
      playback.pause()
      studio.playing = false
      if studio.applyPrecision(edit, value: frame) {
        guard let next = PrecisionEdit(edit.tool, index: edit.index, in: studio) else {
          idle()
          return
        }
        precision = next
      } else {
        studio.announce("That adjustment is outside the available footage.")
      }
    }
    if resume { playLoop() }
  }

  private func finishPrecision() {
    let target = precision
    idle()
    if let target, target.valid(in: studio) {
      let frame = target.boundary - (target.tool.leading ? 0 : 1)
      studio.seek(Double(frame) / studio.rate.fps, preferring: target.index)
      skim.follow(studio)
    }
  }

  private func toggleLoop() {
    guard pending == nil else { return }
    if studio.playing {
      studio.playing = false
      playback.pause()
    } else {
      playLoop()
    }
  }

  private func playLoop() {
    guard let range = precision?.loop(in: studio, seconds: loopSeconds) else { return }
    playback.pause()
    playback.loop = range
    studio.seek(Double(range.lowerBound) / studio.rate.fps)
    studio.playing = true
    if studio.imported { playback.play(studio, selection: nil) }
  }
  func toggle() {
    placement = nil
    skim.togglePlayback(studio)
  }
  func trackHeight(height: CGFloat, short: Bool, compact: Bool) -> CGFloat {
    let video: CGFloat =
      layered ? (solo ? 88 : compact ? 112 : 134) : (solo ? 54 : compact ? 79 : 92)
    let audio: CGFloat = audioExpanded ? 65 : 40
    return min(
      height * (short ? 0.36 : 0.334), (video + audio + 27) * min(1.3, max(0.8, railScale)))
  }
  func toggleLayers() {
    idle()
    withAnimation(reduced ? nil : .smooth(duration: 0.2)) { layered.toggle() }
  }
  func toggleSound() {
    idle()
    withAnimation(reduced ? nil : .smooth(duration: 0.2)) { audioExpanded.toggle() }
  }
  func togglePin() {
    idle()
    if pin == nil && focus.pane != .reference {
      showCuts = false
      focus = MonitorFocus()
    }
    pin =
      pin == nil
      ? ReelFrame(
        studio.playheadFrame, in: studio.clips, preferring: studio.selected, lookup: studio.lookup)
      : nil
    studio.announce(
      pin == nil ? "Reference released" : "Pinned " + stamp(studio.frameTime, rate: studio.rate))
  }
  func pairKey(
    _ symbol: String, _ title: String, _ key: KeyEquivalent?, active: Bool, small: Bool,
    perform: @escaping () -> Void
  ) -> some View {
    IconKey(symbol, title, size: 15, hit: small ? 32 : 34, action: perform)
      .foregroundStyle(active ? d.focus : d.ink.opacity(0.78))
      .background(active ? d.focus.opacity(0.12) : .clear, in: .rect(cornerRadius: 8))
      .accessibilityValue(active ? "On" : "Off")
      .keyboardShortcut(key.map { KeyboardShortcut($0, modifiers: []) })
  }
  func pairControls(_ compact: Bool) -> some View {
    HStack(spacing: compact ? 0 : 5) {
      pairKey(
        "rectangle.split.3x1", "Show OUT and IN frames", "i", active: showCuts, small: compact
      ) {
        idle()
        withAnimation(reduced ? nil : .smooth(duration: 0.22)) {
          focus = MonitorFocus()
          showCuts.toggle()
        }
      }
      if !compact {
        pairKey(
          pin == nil ? "pin" : "pin.fill", "Pin reference frame", nil, active: pin != nil,
          small: false
        ) { togglePin() }
      }
    }.padding(compact ? 0 : 3)
      .background(compact ? .clear : d.ink.opacity(0.05), in: .rect(cornerRadius: 11))
  }
  func header(_ compact: Bool, _ w: CGFloat) -> some View {
    HStack(spacing: compact ? 1 : 6) {
      if desktop {
        HStack(spacing: 8) {
          if capture {
            ForEach([0xff5f57, 0xfebc2e, 0x28c840], id: \.self) { n in
              Circle().fill(Color(hex: n)).frame(width: 12, height: 12)
            }
          }
        }.frame(width: 66, alignment: .leading)
      }
      Menu {
        Text((projects.name ?? "Untitled") + " · " + projects.status(studio, skim))
        if let format = studio.format { Text(format.label) }
        Divider()
        Button("Welcome to EdiJoon", systemImage: "house") { projectAction(.welcome) }
        Button("New Project", systemImage: "doc") { projectAction(.new) }
        Button("Open Project…", systemImage: "folder") { projectAction(.open) }
        Button("Open Recent…", systemImage: "clock.arrow.circlepath") { projectAction(.recents) }
        Button("Save Project", systemImage: "square.and.arrow.down") { projectAction(.save) }
        Button("Save Project As…", systemImage: "doc.on.doc") { projectAction(.saveAs) }
        if studio.imported {
          Button("Save a Copy with Media…", systemImage: "shippingbox") { projectAction(.portable) }
        }
        Divider()
        importChoices.disabled(importer.busy)
        Button("Export…", systemImage: "square.and.arrow.up") { projectAction(.export) }.disabled(
          !studio.imported || studio.clips.isEmpty)
        Menu("Editing tools", systemImage: "square.grid.2x2") {
          ForEach(StudioTool.allCases.dropFirst()) { item in
            Button(LocalizedStringKey(item.rawValue), systemImage: item.icon) { openTools(item) }
              .disabled(studio.clips.isEmpty && item.needsClips)
          }
        }
        Button("Settings…", systemImage: "gearshape") { projectAction(.settings) }
        if compact {
          Button("Gesture guide") {
            idle()
            help = true
          }
        }
        Divider()
        if solo { Button("Restore comparison") { toggleProgram() } }
        Menu("Maximize") {
          ForEach(MonitorPane.allCases, id: \.self) { pane in
            Button(pane.menuTitle) { focus.toggle(pane) }.disabled(pane == focus.pane)
          }
        }
        Button("Fill window") { focus.toggleWindow() }
        Divider()
        Button(layered ? "Collapse video layers" : "Expand video layers") { toggleLayers() }
        Button(audioExpanded ? "Collapse audio layers" : "Expand audio layers") { toggleSound() }
        if compact {
          Button(pin == nil ? "Pin current frame" : "Unpin reference") { togglePin() }
          if w <= 404 {
            Button("Redo") {
              idle()
              studio.redo()
            }.disabled(!studio.canRedo)
          }
        }
      } label: {
        HStack(spacing: 7) {
          if !compact || w > 324 {
            Image(systemName: "rectangle.split.3x1").foregroundStyle(d.focus)
          }
          Text(projects.name ?? "EdiJoon").font(.system(size: 14, weight: .semibold))
            .lineLimit(1).truncationMode(.middle).frame(
              maxWidth: projects.name == nil ? nil : compact ? 75 : 135)
          if projects.autosaveIssue != nil {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
              .accessibilityLabel("Autosave failed")
          } else if projects.dirty(studio, skim) {
            Circle().fill(d.focus).frame(width: 5, height: 5)
          }
          Image(systemName: "chevron.down").font(.system(size: 10, weight: .medium))
        }.padding(.horizontal, 10).frame(height: 32).background(
          d.ink.opacity(0.075), in: .rect(cornerRadius: 9))
      }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Project, viewer and timeline options")
      #if os(iOS)
        Menu {
          importChoices
        } label: {
          if compact || w < 800 {
            Image(systemName: "plus.square.fill").font(.system(size: 18, weight: .medium))
              .frame(width: 35, height: 44).foregroundStyle(d.focus).contentShape(.rect)
          } else {
            Label("Import", systemImage: "plus").font(.system(size: 13, weight: .semibold))
              .foregroundStyle(d.surface).padding(.horizontal, 15).frame(height: 36)
              .background(d.focus, in: .capsule)
          }
        }.buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
          .accessibilityLabel("Import video or audio").disabled(importer.busy)
      #else
        if compact || w < 800 {
          IconKey(
            "plus.square.fill", "Import video or audio", size: 18, hit: 35, action: chooseFiles
          )
          .foregroundStyle(d.focus).keyboardShortcut("i").disabled(importer.busy)
        } else {
          Pill("Import", "plus", bg: d.focus, ink: d.surface, action: chooseFiles)
            .keyboardShortcut("i").disabled(importer.busy)
        }
      #endif
      let drift = studio.selectedClip.flatMap { studio.syncOffsets[$0.id] }
      Button {
        openTools(drift == nil ? .home : .tracks)
      } label: {
        HStack(spacing: 6) {
          if let drift {
            Image(systemName: "link.badge.plus").foregroundStyle(.orange)
            if w > 995 {
              Text("Sound \(drift > 0 ? "+":"")\(drift)f").font(.subheadline.weight(.semibold))
            }
          } else {
            Image(systemName: "square.grid.2x2.fill")
            if w > 995 { Text("Tools").font(.subheadline.weight(.semibold)) }
          }
        }.padding(.horizontal, compact ? 7 : 11).frame(minHeight: 36)
          .foregroundStyle(d.focus).background(d.focus.opacity(0.12), in: .rect(cornerRadius: 10))
      }.buttonStyle(.plain).accessibilityLabel("Editing tools").accessibilityValue(
        drift.map { "Sound is \(abs($0)) frames \($0 < 0 ? "early" : "late")" } ?? ""
      ).help("Editing tools")
        .keyboardShortcut("t", modifiers: [.command, .shift])
      Spacer()
      if compact && w > 358 { pairControls(true) }
      IconKey("arrow.uturn.backward", "Undo", hit: 34) {
        idle()
        studio.undo()
      }.disabled(!studio.canUndo).keyboardShortcut("z")
      if !compact || w > 404 {
        IconKey("arrow.uturn.forward", "Redo", hit: 34) {
          idle()
          studio.redo()
        }.disabled(!studio.canRedo).keyboardShortcut("z", modifiers: [.command, .shift])
      }
      if !compact || (!studio.imported && w > 390) {
        IconKey("questionmark.circle", "Gesture guide", hit: 35) {
          idle()
          help = true
        }
      }
      if studio.imported {
        if compact || w < 820 {
          IconKey("square.and.arrow.up", "Export", hit: 35) { projectAction(.export) }
            .foregroundStyle(d.focus)
        } else {
          Pill("Export", "square.and.arrow.up", bg: d.focus, ink: d.surface) {
            projectAction(.export)
          }
        }
      }
      JoonButton(compact: compact, color: d.focus) {
        idle()
        studio.agent()
      }
    }.padding(.horizontal, compact ? 10 : 18)
      .overlay {
        if !compact { pairControls(false) }
      }
  }
  func toolRow(compact: Bool, short: Bool, width: CGFloat) -> some View {
    VStack(spacing: 0) {
      HStack(spacing: 2) {
        if !compact { editControls }
        if compact {
          if short && width <= 540 { transport(compact: true) } else { timer }
        }
        Spacer()
        if !compact || !short {
          if width > 350 { SnapKey(skim: skim) }
          zoomTools(compact: compact || width < 780)
        }
        if compact && short { editControls }
      }.frame(height: 46)
        .overlay {
          if !compact || (short && width > 540) { transport(compact: compact || width < 920) }
        }
      if compact && !short {
        HStack(spacing: 0) {
          editControls
          Spacer()
          transport(compact: true)
        }.frame(height: 44)
      }
    }
  }
  var timer: some View {
    HStack(spacing: 6) {
      Text(stamp(studio.frameTime, rate: studio.rate)).foregroundStyle(d.head).fontWeight(.semibold)
      Text("/").opacity(0.38)
      Text(stamp(studio.duration, rate: studio.rate)).opacity(0.68)
    }.font(.system(size: 12, design: .monospaced))
  }
  func transport(compact: Bool) -> some View {
    HStack(spacing: 0) {
      if !compact { timer.padding(.trailing, 13) }
      IconKey("backward.frame.fill", "Previous frame", size: 14, hit: 35) { step(-1) }
        .keyboardShortcut(.leftArrow, modifiers: [])
      IconKey(
        studio.playing ? "pause.fill" : "play.fill",
        studio.playing ? "Pause" : skim.hasRange ? "Play selection" : "Play", size: 18,
        hit: 40
      ) { toggle() }.keyboardShortcut(.space, modifiers: [])
      IconKey("forward.frame.fill", "Next frame", size: 14, hit: 35) { step(1) }.keyboardShortcut(
        .rightArrow, modifiers: [])
      #if os(macOS)
        if studio.imported { PreviewOutputMenu().padding(.leading, 6) }
      #endif
    }
  }
  func step(_ by: Int) {
    idle()
    studio.stepFrame(by)
  }
  func deselect() {
    idle()
    skim.clearRange()
  }
  func apply(_ action: RangeEdit, _ range: ClipRange) {
    guard !skim.selection.active, range == skim.selection.value, range.valid(in: studio) else {
      return
    }
    idle()
    if !studio.editRange(action, range) {
      switch action {
      case .cut, .delete:
        if !studio.unlocked(range.layer) {
          studio.announce("Unlock this track to edit it.")
          return
        }
      case .look, .gain:
        if studio.dividesFade(range) {
          studio.announce("Move the selection edge past the audio fade or shorten the fade first.")
          return
        }
      default: break
      }
      studio.announce("Can’t apply this edit to the selection")
      return
    }
    switch action {
    case .copy: studio.announce("Copied \(range.frames.count) frames")
    case .cut: studio.announce("Cut \(range.frames.count) frames")
    case .look(let look): studio.announce(look.title + " · \(range.frames.count) frames")
    case .gain(let gain):
      studio.announce("Volume \(Int((gain * 100).rounded()))% · \(range.frames.count) frames")
    default: break
    }
  }
  func beginMove(_ range: ClipRange) {
    guard !skim.selection.active, let fragment = RangeFragment(range, in: studio) else { return }
    idle()
    placement = RangePlacement(fragment: fragment, origin: range, revision: studio.revision)
  }
  func place(_ item: RangePlacement, layer: Int, at start: Int) {
    guard item.revision == studio.revision else {
      placement = nil
      return
    }
    if let origin = item.origin {
      apply(.move(layer: layer, position: start), origin)
    } else if studio.clipboard == item.fragment {
      idle()
      if !studio.paste(layer: layer, at: start) { studio.announce("No room to paste here") }
    }
  }
  func beginPaste() {
    guard let fragment = studio.clipboard else { return }
    deselect()
    placement = RangePlacement(fragment: fragment, origin: nil, revision: studio.revision)
  }
  func pasteAtPlayhead() {
    guard placement == nil, !skim.selection.active, let f = studio.clipboard else { return }
    let position =
      studio.time >= studio.duration
      ? studio.lookup.end : studio.playheadFrame
    if let layer = ([f.layer] + Array(studio.editing.tracks.indices)).first(where: {
      studio.fits(f, layer: $0, at: position)
    }) {
      idle()
      if !studio.paste(layer: layer, at: position) { studio.announce("Unable to paste") }
    } else {
      beginPaste()
      studio.announce("No track has room here. Choose another spot.")
    }
  }

  @ViewBuilder var editControls: some View {
    HStack(spacing: 0) {
      if let fragment = studio.clipboard, placement == nil {
        Menu {
          Button("Paste at playhead") { pasteAtPlayhead() }
          Button("Choose destination") { beginPaste() }
          ForEach([PlacementMode.insert, .overwrite, .replace]) { mode in
            Button(
              mode == .replace ? "Replace selected clip" : mode.rawValue + " on selected track"
            ) {
              let layer = studio.selectedClip?.layer ?? fragment.layer
              idle()
              if !studio.pasteSelection(mode: mode, layer: layer) {
                studio.announce("Check track locks, media type and available frames.")
              }
            }.disabled(mode == .replace && !studio.hasSelection)
          }
          Button("Append to end") {
            idle()
            if !studio.paste(
              layer: fragment.layer, at: studio.lookup.end)
            {
              studio.announce("Unable to append")
            }
          }
        } label: {
          Image(systemName: "doc.on.clipboard").foregroundStyle(d.focus)
            .frame(width: 34, height: 36).contentShape(.rect)
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
          .help("Paste \(fragment.frames) frames")
          .accessibilityLabel("Paste \(fragment.frames) frames")
      }
      if skim.hasRange {
        RangeTools(
          rate: studio.rate, selection: skim.selection, escape: !solo && placement == nil,
          jump: { range, frame in
            idle()
            guard range.valid(in: studio) else { return }
            studio.seek(Double(frame) / studio.rate.fps, preferring: range.index)
          },
          clear: deselect)
      } else {
        clipControls
      }
    }
  }
  var clipControls: some View {
    let f = ReelFrame(
      studio.playheadFrame, in: studio.clips, preferring: studio.selected, lookup: studio.lookup)
    let overSelection = studio.hasSelection && studio.clip.contains(studio.playheadFrame)
    let marked = skim.keys[f.art]?.contains(f.frame) ?? false
    return HStack(spacing: 1) {
      IconKey("arrow.left.and.right", "Move clip tool", size: 16, hit: 36) {
        idle()
        skim.moveTool.toggle()
        if skim.moveTool {
          studio.announce("Drag a picture or standalone recording along its row or between layers")
        }
      }.foregroundStyle(skim.moveTool ? d.surface : d.ink)
        .background(skim.moveTool ? d.focus : .clear, in: .rect(cornerRadius: 8))
        .accessibilityValue(skim.moveTool ? "On" : "Off").keyboardShortcut(
          bindings[1], modifiers: [])
      IconKey("scissors", "Split at playhead", hit: 36) {
        idle()
        studio.split()
      }.disabled(!overSelection).keyboardShortcut(bindings[0], modifiers: [])
      IconKey("timeline.selection", "Trim, roll and fade", hit: 36, action: beginPrecision)
        .disabled(!studio.independent || !studio.hasSelection).keyboardShortcut(
          bindings[3], modifiers: [])
      IconKey(marked ? "diamond.fill" : "diamond", "Toggle priority frame", hit: 36) {
        idle()
        skim.mark(studio.clip, at: f.frame)
        studio.announce(marked ? "Frame unmarked" : "Priority frame marked")
      }.foregroundStyle(marked ? d.focus : d.ink).disabled(!overSelection || !studio.clip.hasVideo)
        .keyboardShortcut(bindings[2], modifiers: [])
      Menu {
        Toggle("Snapping", isOn: $skim.snapping)
        ForEach(studio.editing.tracks.indices, id: \.self) { layer in
          if let gap = studio.gap(on: layer, at: studio.playheadFrame) {
            Button("Close V\(layer + 1)/A\(layer + 1) gap · \(gap.count)f") {
              closeGap(layer, gap.lowerBound)
            }
          }
        }
        if let clip = studio.selectedClip {
          Text("\(clip.title) · \(clip.track)")
          Button("Tracks and sync") { openTools(.tracks) }
          Button("Select a scene") { openTools(.scene) }
          TrackMoveMenu(studio: studio, clip: clip) { layer in
            idle()
            if studio.place(id: clip.id, layer: layer, at: clip.position) { focusLayer = layer }
          }
          Button("Nudge one frame earlier") {
            idle()
            studio.move(-1)
          }.disabled(studio.nudgeTarget(index: studio.selected, direction: -1) == nil)
          Button("Nudge one frame later") {
            idle()
            studio.move(1)
          }.disabled(studio.nudgeTarget(index: studio.selected, direction: 1) == nil)
          Divider()
          Button("Trim, roll and fade", action: beginPrecision)
            .disabled(!studio.independent)
          if studio.independent && clip.hasAudio && !clip.audioFrames.isEmpty {
            Button("Fade in") { choosePrecision(.fadeIn) }
            Button("Fade out") { choosePrecision(.fadeOut) }
          }
          Button("Trim last 15 frames") {
            idle()
            studio.trim(15 / studio.rate.fps)
          }
          Button(clip.gain == 0 ? "Unmute shot" : "Mute shot") {
            idle()
            studio.toggleMute()
          }.disabled(!clip.hasAudio)
          Button("Remove shot", role: .destructive) {
            idle()
            studio.remove()
          }.disabled(!studio.unlocked(clip.layer))
        }
      } label: {
        Image(systemName: "ellipsis").frame(width: 34, height: 36).contentShape(.rect)
      }
      .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel(
        "More clip tools"
      )
    }
  }
  func zoom(_ scale: Double) {
    studio.playing = false
    skim.zoom(scale)
  }
  func zoomTools(compact: Bool) -> some View {
    HStack(spacing: 0) {
      IconKey("minus", "Zoom out", size: 12, hit: 34) { zoom(1 / 1.6) }.disabled(
        skim.viewport.zoom < 1.001
      ).keyboardShortcut("-")
      if !compact {
        Slider(
          value: Binding(
            get: { log2(skim.viewport.zoom) }, set: { zoom(pow(2, $0) / skim.viewport.zoom) }),
          in: 0...log2(48)
        )
        .tint(d.focus).frame(width: 88).accessibilityLabel("Timeline zoom")
      }
      IconKey("plus", "Zoom in", size: 12, hit: 34) { zoom(1.6) }.disabled(
        skim.viewport.zoom >= 48
      ).keyboardShortcut("=")
      Button {
        zoom(1 / skim.viewport.zoom)
      } label: {
        Text(String(format: "%.1f×", skim.viewport.zoom)).font(
          .system(size: 12, weight: .medium, design: .monospaced)
        )
        .frame(width: 54, height: 29).background(d.ink.opacity(0.07), in: .rect(cornerRadius: 7))
      }.buttonStyle(.plain).help("Fit full timeline").accessibilityLabel("Fit full timeline")
        .keyboardShortcut("0")
    }
  }
  var guide: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        HStack {
          Text("Editing in EdiJoon").font(.title.bold())
          Spacer()
          IconKey("xmark", "Close") { help = false }
        }
        Divider()
        helpRow(
          "plus.square", "Import video or audio",
          "Choose Photos or Files, or drop files into the Mac editor. The first import replaces the sample reel. Use Editing tools to browse the library, choose an excerpt, set the canvas or add tracks. Undo reverses a batch. Keep originals available for reopening."
        )
        helpRow(
          "folder", "Projects and export",
          "Use Open Recent to find autosaved drafts. Save (⌘S) links to your originals. Choose Save a Copy with Media to move an edit between devices, or Export (⌘E) to render the movie with sound."
        )
        helpRow(
          "gearshape", "Timeline settings",
          "Use Settings (⌘,) to turn fish-eye magnification off or adjust its strength. The precision hairline and frame previews still work when it is off."
        )
        helpRow(
          "arrow.up.left.and.arrow.down.right", "Maximize a view",
          "Double-tap the playhead or reference picture, or press 1 or 2. Choose Fill window or press ⇧F to hide the timeline. Esc steps back. Tap OUT or IN to jump to the cut."
        )
        helpRow(
          "waveform", "Audio and video rows",
          "V1 and A1 share one lane, as do V2 and A2. A standalone recording occupies its lane until you move it. Double-tap and drag the waveform or use Move. Fold video (L) and audio (W) separately. Hover over a waveform for more room."
        )
        helpRow(
          "rectangle.split.3x1", "Compare frames",
          "Tap the OUT / IN button to see the previous shot’s last frame and the next shot’s first frame. Tap either boundary to seek. Pin the current frame for reference while you move elsewhere. Skimming temporarily replaces the reference."
        )
        helpRow(
          "rectangle.3.group", "Picture overview",
          "Drag the highlighted range to pan. Drag its ends to zoom. Double-tap the picture strip to fit the whole edit."
        )
        helpRow(
          "square.3.layers.3d", "Independent layers",
          "Drag a shot’s grip left or right, or drop it on the other row. V2 plays above V1. During an overlap the reference shows V1. Tap a covered clip to edit it. A red outline means the row is occupied. Press L to collapse the layers without changing the edit."
        )
        helpRow(
          "viewfinder", "Preview",
          "Hover or hold a shot for a third of a second. Small movements inspect individual frames. Click or lift inside to set the playhead. Leave the strip to cancel."
        )
        helpRow(
          "selection.pin.in.out", "Select part of a clip",
          "Drag across a picture or waveform. Drag either gold handle to refine the range. Press Play to preview it or tap Clear to deselect."
        )
        helpRow(
          "scissors", "Edit the selection",
          "Cut and Delete leave a gap. Copy keeps the original. Paste at the playhead, choose a destination, or append. Move lets you tap or drag to free space. Picture and sound move together."
        )
        helpRow(
          "arrow.left.to.line", "Ripple delete",
          "Select a range and choose Ripple. Remove time on one lane or across all tracks, including hidden tracks. To close an existing gap, seek into it and open More clip tools."
        )
        helpRow(
          "timeline.selection", "Trim, roll and fade",
          "Tap a clip and choose Trim (T). Drag the highlighted handle or slide anywhere on the tracks. Use − and + for single frames. Open the tool menu to roll a shared cut or shape an audio fade. Roll and Crossfade need spare footage on adjoining clips."
        )
        helpRow(
          "repeat", "Check a cut",
          "While trimming, tap Loop or press Space. Set the time on either side in the trim menu. Drag to adjust the edit and the loop resumes when you release. Done returns to the timeline."
        )
        helpRow(
          "arrow.right.and.line.vertical.and.arrow.left", "Snap while editing",
          "A gold line marks alignment with another edge, the playhead or a priority frame. Toggle snapping with the arrow button or S. Hold Shift on Mac for a temporary override."
        )
        helpRow(
          "wand.and.stars", "Apply effects",
          "Select the picture to change its color or select the waveform to change its gain. Effects apply to the selected frames only. Undo reverses the entire edit."
        )
        helpRow(
          "hand.draw", "Pan and zoom",
          "Drag the ruler, a gap or the overview to pan. On Mac, scroll or hold Option while dragging. Pinch or hold ⌘ while scrolling to zoom. Tap the zoom value to fit."
        )
        helpRow(
          "arrow.left.and.right", "Move a shot",
          "Double-tap and drag, or hold a shot’s small striped grip. With a mouse, drag the grip directly. The Move tool lets you drag anywhere on a shot."
        )
        helpRow(
          "diamond", "Mark a frame",
          "Add a diamond to keep this frame in the filmstrip when room allows. Narrow shots favor the endpoint closest to the saved playhead."
        )
        ForEach(EditorKeys.names.indices, id: \.self) { index in
          LabeledContent(
            LocalizedStringKey(EditorKeys.names[index]),
            value: String(bindings.letters[index]).uppercased())
        }.font(.callout)
      }.padding(24)
    }
    #if os(macOS)
      .frame(width: 540, height: 550)
    #endif
  }
  func helpRow(_ symbol: String, _ title: String, _ note: String) -> some View {
    HStack(alignment: .top, spacing: 13) {
      Image(systemName: symbol).frame(width: 24)
      VStack(alignment: .leading, spacing: 5) {
        Text(LocalizedStringKey(title)).font(.headline)
        Text(
          NSLocalizedString(note, comment: "").replacingOccurrences(
            of: "(T)", with: "(" + String(bindings.letters[3]).uppercased() + ")")
        ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

private struct RangeTools: View {
  let rate: FrameRate
  @ObservedObject var selection: RangeSelection
  let escape: Bool
  let jump: (ClipRange, Int) -> Void
  let clear: () -> Void
  var body: some View {
    if let range = selection.value {
      HStack(spacing: 0) {
        IconKey("backward.end.fill", "Go to first selected frame", size: 12, hit: 34) {
          jump(range, range.frames.lowerBound)
        }
        Text("\(range.rowName)  \(range.frames.count)f")
          .font(.system(size: 12, weight: .semibold, design: .monospaced))
          .accessibilityLabel("\(range.rowName), \(range.frames.count) frames selected")
          .help(
            "\(stamp(Double(range.frames.lowerBound) / rate.fps, rate: rate)) – \(stamp(Double(range.frames.upperBound - 1) / rate.fps, rate: rate))"
          )
        IconKey("forward.end.fill", "Go to last selected frame", size: 12, hit: 34) {
          jump(range, range.frames.upperBound - 1)
        }
        IconKey("xmark", "Clear selection", size: 13, hit: 34, action: clear)
          .keyboardShortcut(escape ? .cancelAction : nil)
      }.foregroundStyle(Color(hex: 0xffd765))
        .background(Color(hex: 0x332d20), in: .rect(cornerRadius: 9))
    }
  }
}
