import AVKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum CreatorRender {
  @MainActor static func item(for clips: [Clip], format: VideoFormat?) async throws -> AVPlayerItem
  {
    let mix = try await MediaComposer().build(clips, format: format)
    try Task.checkCancellation()
    let item = AVPlayerItem(asset: mix.asset)
    item.videoComposition = mix.videoComposition
    item.audioMix = mix.audioMix
    return item
  }

  static func image(_ snapshot: ProjectSnapshot, full: Bool) async throws -> Data {
    let frameRange = snapshot.playhead..<(snapshot.playhead + 1)
    if ExportCheck.needsRefresh(snapshot.clips, frames: frameRange, picture: true, sound: false) {
      throw WorkshopError.sceneRefresh
    }
    for c in snapshot.clips where c.contains(snapshot.playhead) && c.hasVideo && !c.trackHidden {
      if let source = c.media,
        source.isOffline || !FileManager.default.isReadableFile(atPath: source.url.path)
      {
        throw MissingMedia(id: c.art, name: source.name)
      }
    }
    let mix = try await MediaComposer().build(
      snapshot.clips, format: snapshot.format, exporting: true)
    guard let video = mix.videoComposition else { throw CocoaError(.fileReadUnsupportedScheme) }
    let generator = AVAssetImageGenerator(asset: mix.asset)
    generator.videoComposition = video
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    if !full { generator.maximumSize = CGSize(width: 1440, height: 1440) }
    let clock = snapshot.format?.rate ?? .standard
    let (frame, _) = try await generator.image(at: clock.time(snapshot.playhead))
    try Task.checkCancellation()
    return try encode(frame, full: full)
  }

  static func encode(_ frame: CGImage, full: Bool) throws -> Data {
    let data = NSMutableData()
    let type = full ? UTType.png : UTType.jpeg
    guard let output = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(
      output, frame, full ? nil : [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary
    )
    guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
    return data as Data
  }

  static func thumbnail(_ data: Data) -> CGImage? {
    guard let input = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return CGImageSourceCreateThumbnailAtIndex(
      input, 0,
      [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: 1440,
        kCGImageSourceShouldCacheImmediately: true,
      ] as CFDictionary)
  }
}

struct FrameDocument: FileDocument {
  static var readableContentTypes: [UTType] { [.png, .plainText] }
  let data: Data
  init(_ data: Data) { self.data = data }
  init(configuration: ReadConfiguration) throws {
    data = configuration.file.regularFileContents ?? Data()
  }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: data)
  }
}

/// AVPlayer owns sound and elapsed time for forward shuttle. Reverse stepping
/// uses a latest-frame preview on assets that cannot decode continuous reverse.
struct ReferencePanel: View {
  @ObservedObject var studio: Studio
  @State private var selected: UUID?
  @State private var wipe = true
  @State private var split = 0.5
  @State private var stored: CGImage?
  @State private var note = ""
  @State private var error = ""
  private struct ShuttleKey: Equatable {
    let rate: Double
    let player: ObjectIdentifier?
  }
  @State private var speed = 0.0
  @State private var player: AVPlayer?
  @State private var pendingItem: AVPlayerItem?
  @State private var saving = false
  @State private var file: FrameDocument?
  @State private var presenting = false
  @State private var task: Task<Void, Never>?
  private var references: [SavedStill] { studio.editing.comparisons ?? [] }
  private var end: Int { max(0, studio.lookup.end - 1) }
  private var selectedImage: SavedStill? { references.first { $0.id == selected } }
  @ViewBuilder private var current: some View {
    if let player, speed > 0 && studio.format != nil {
      PlaybackSurface(player: player)
    } else if studio.needsCompositing {
      CompositePreview(studio: studio, frame: studio.playheadFrame)
    } else {
      MediaPicture(
        frame: ReelFrame(studio.playheadFrame, in: studio.clips, lookup: studio.lookup),
        quality: .viewer, trackingEdge: true
      ).aspectRatio(studio.pictureCanvas, contentMode: .fit)
    }
  }
  @ViewBuilder private var viewer: some View {
    GeometryReader { g in
      if let stored, selectedImage != nil {
        let still = Image(decorative: stored, scale: 1).resizable().scaledToFit()
        if wipe {
          ZStack(alignment: .leading) {
            current.frame(width: g.size.width, height: g.size.height)
            still.frame(width: g.size.width, height: g.size.height).background(.black)
              .mask(alignment: .leading) { Rectangle().frame(width: g.size.width * split) }
            Rectangle().fill(.white).frame(width: 2).offset(x: g.size.width * split)
          }.contentShape(.rect).gesture(
            DragGesture(minimumDistance: 0).onChanged {
              split = max(0, min(1, $0.location.x / max(1, g.size.width)))
            })
        } else {
          HStack(spacing: 4) {
            still.frame(width: max(1, g.size.width / 2 - 2))
            current.frame(width: max(1, g.size.width / 2 - 2))
          }
        }
      } else {
        current.frame(width: g.size.width, height: g.size.height)
      }
    }.frame(height: 195).background(.black).clipShape(.rect(cornerRadius: 12))
  }
  var body: some View {
    ScrollView {
      VStack(spacing: 14) {
        viewer.environment(\.layoutDirection, .leftToRight)
        if selectedImage != nil {
          Toggle("Wipe comparison", isOn: $wipe).toggleStyle(.switch)
          if wipe {
            Slider(value: $split).accessibilityLabel("Wipe position").environment(
              \.layoutDirection, .leftToRight)
          }
        }
        Text(CreatorClock.display(studio.playheadFrame, rate: studio.rate)).font(
          .title3.monospacedDigit())
        Slider(
          value: Binding(
            get: { Double(studio.playheadFrame) },
            set: {
              speed = 0
              studio.jump(Int($0.rounded()))
            }), in: 0...Double(max(1, end)), step: 1
        )
        .accessibilityLabel("Playhead").environment(\.layoutDirection, .leftToRight)
        HStack {
          ForEach([-4, -2, -1, 0, 1, 2, 4], id: \.self) { rate in
            Button {
              speed = Double(rate)
            } label: {
              Group { if rate == 0 { Image(systemName: "pause.fill") } else { Text("\(rate)×") } }
                .font(.callout.monospacedDigit()).frame(maxWidth: .infinity, minHeight: 44)
                .background(
                  speed == Double(rate) ? Color.ice.opacity(0.22) : Color.white.opacity(0.055),
                  in: .rect(cornerRadius: 9))
            }.buttonStyle(.plain).accessibilityLabel(rate == 0 ? "Pause" : "Shuttle \(rate) times")
          }
        }.environment(\.layoutDirection, .leftToRight)
        HStack {
          Button("Previous marker", systemImage: "backward.end") {
            speed = 0
            studio.jumpBoundary(next: false, notesOnly: true)
          }
          Spacer()
          Button("Next marker", systemImage: "forward.end") {
            speed = 0
            studio.jumpBoundary(next: true, notesOnly: true)
          }
        }
        Divider()
        if studio.imported, studio.clips.contains(where: \.hasVideo) {
          TextField("Reference name", text: $note).textFieldStyle(.roundedBorder)
          HStack {
            Button("Keep still", systemImage: "pin") { render(full: false) }.disabled(
              references.count >= 16)
            Spacer()
            if saving { ProgressView().controlSize(.small) }
            Button("Export PNG", systemImage: "square.and.arrow.up") { render(full: true) }
          }.buttonStyle(.bordered).disabled(saving || studio.clips.isEmpty)
        } else {
          Text("Import a video or photo to save reference stills.").foregroundStyle(.secondary)
        }
        if !error.isEmpty { Text(error).foregroundStyle(.orange) }
        ForEach(references) { ref in
          HStack {
            Button {
              selected = ref.id == selected ? nil : ref.id
            } label: {
              Label(ref.title, systemImage: selected == ref.id ? "checkmark.circle.fill" : "photo")
                .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
            }.buttonStyle(.plain)
            Button("Delete still", systemImage: "trash", role: .destructive) {
              var state = studio.editing
              state.comparisons?.removeAll { $0.id == ref.id }
              studio.setState(state)
              if selected == ref.id { selected = nil }
            }.labelStyle(.iconOnly)
          }
        }
      }.padding()
    }.navigationTitle("Shuttle & compare")
      .onDisappear {
        speed = 0
        player?.pause()
        task?.cancel()
      }
      .task(id: selected) {
        stored = nil
        guard let image = selectedImage else { return }
        let cg = await Task.detached(priority: .userInitiated) {
          CreatorRender.thumbnail(image.jpeg)
        }.value
        if !Task.isCancelled { stored = cg }
      }
      .task(id: studio.playbackKey) {
        speed = 0
        player?.pause()
        player = nil
        pendingItem = nil
        if studio.imported, !studio.clips.isEmpty {
          do {
            let item = try await CreatorRender.item(for: studio.clips, format: studio.format)
            guard !Task.isCancelled else { return }
            // A paused comparison and reverse stepping need only the still
            // renderer. Attaching the mix can open a combined audio device.
            pendingItem = item
            player = AVPlayer()
          } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
      }
      .task(id: ShuttleKey(rate: speed, player: player.map(ObjectIdentifier.init))) {
        await shuttle(speed)
      }
      .fileExporter(
        isPresented: $presenting, document: file, contentType: .png,
        defaultFilename: "Frame-\(studio.playheadFrame)"
      ) { result in
        if case .failure(let failure) = result { error = failure.localizedDescription }
        file = nil
      }
  }

  @MainActor private func shuttle(_ rate: Double) async {
    player?.pause()
    guard rate != 0 else { return }
    let fps = studio.rate.fps
    let initial = studio.playheadFrame
    let start = ContinuousClock.now
    let playback = rate > 0 ? player : nil
    if let playback {
      do {
        #if os(iOS)
          try AVAudioSession.sharedInstance().prepareEditorPlayback()
        #endif
        if let pendingItem {
          try PreviewOutput.attach(pendingItem, to: playback)
          self.pendingItem = nil
          self.error = ""
        }
      } catch {
        self.error = error.localizedDescription
        speed = 0
        return
      }
      guard playback.currentItem != nil else {
        speed = 0
        return
      }
      await playback.seek(
        to: studio.rate.time(initial), toleranceBefore: .zero, toleranceAfter: .zero)
      guard !Task.isCancelled else { return }
      if playback.currentItem != nil { playback.playImmediately(atRate: Float(rate)) }
    }
    while !Task.isCancelled {
      do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
      let elapsed = (ContinuousClock.now - start).components
      let dt = Double(elapsed.seconds) + Double(elapsed.attoseconds) * 1e-18
      let sec = playback?.currentTime().seconds ?? (Double(initial) / fps + dt * rate)
      if let playback, playback.currentItem == nil {
        speed = 0
        return
      }
      guard sec.isFinite, playback?.currentItem?.status != .failed else {
        speed = 0
        return
      }
      let frame = Int((sec * fps).rounded())
      studio.jump(frame)
      if playback?.timeControlStatus == .paused || (rate > 0 && frame >= end)
        || (rate < 0 && frame <= 0)
      {
        speed = 0
        return
      }
    }
  }

  private func render(full: Bool) {
    speed = 0
    saving = true
    error = ""
    let snap = studio.snapshotForSaving()
    let key = studio.projectID
    let revision = studio.revision
    task = Task { @MainActor in
      defer { saving = false }
      do {
        let data = try await CreatorRender.image(snap, full: full)
        guard !Task.isCancelled, studio.projectID == key, studio.revision == revision else {
          return
        }
        if full {
          file = FrameDocument(data)
          presenting = true
        } else {
          let label =
            note.isEmpty
            ? CreatorClock.display(snap.playhead, rate: studio.rate) : String(note.prefix(128))
          let still = SavedStill(title: label, jpeg: data)
          var state = studio.editing
          state.comparisons = (state.comparisons ?? []) + [still]
          guard studio.setState(state) else { throw CocoaError(.fileWriteOutOfSpace) }
          selected = still.id
          note = ""
        }
      } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
  }
}
