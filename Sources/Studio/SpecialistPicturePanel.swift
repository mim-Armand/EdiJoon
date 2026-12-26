import SwiftUI
import UniformTypeIdentifiers

struct SpecialistPicturePanel: View {
  enum Mode: String, CaseIterable {
    case mask = "Mask"
    case blur = "Blur"
    case ramp = "Speed"
    case color = "Color"
  }

  @ObservedObject var studio: Studio
  @State private var mode: Mode = .mask
  @State private var choices: [Int] = []
  @State private var index: Int?
  @State private var loaded: Clip?
  @State private var edits = SpecialistPicture()
  @State private var original = false
  @State private var cursor = 0
  @State private var vertex = 0
  @State private var regionID: UUID?
  @State private var scope: PictureScope = .waveform
  @State private var inputProfile = ""
  @State private var importing = false
  @State private var playing = false
  @State private var ramp = SpeedRamp()
  @State private var selectedPoint = 1
  @State private var blend = true
  @State private var preservePitch = true
  @State private var ripple = true
  @State private var message: String?
  @State private var progress: Double?
  @State private var task: Task<Void, Never>?
  @State private var output: SpecialistPictureFrame.Output?
  @State private var updates: AsyncStream<SpecialistPictureFrame>.Continuation?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Group {
      if let index, studio.clips.indices.contains(index), let clip = loaded, let media = clip.media
      {
        GeometryReader { geo in
          if geo.size.height < 390 || geo.size.width >= 810 {
            HStack(spacing: 0) {
              preview(clip, media).frame(width: geo.size.width * 0.47)
              controls(clip, index)
            }
          } else {
            VStack(spacing: 0) {
              preview(clip, media).frame(height: min(325, max(154, geo.size.height * 0.38)))
              controls(clip, index)
            }
          }
        }
        .task(id: media.id) {
          inputProfile = ""
          let value = await PictureProfile.inspect(media)
          if !Task.isCancelled { inputProfile = value }
        }
      } else {
        ContentUnavailableView(
          "No available picture", systemImage: "film",
          description: Text("Add a video or photo to the timeline, or relink the source file."))
      }
    }
    .navigationTitle("Advanced picture")
    .onChange(of: studio.playbackKey, initial: true) {
      choices = studio.clips.indices.filter {
        studio.clips[$0].hasVideo && studio.clips[$0].media?.isOffline == false
      }
      let active = choices.first { studio.clips[$0].id == loaded?.id }
      if let i = active ?? (choices.contains(studio.selected) ? studio.selected : choices.first) {
        if loaded != studio.clips[i] {
          task?.cancel()
          load(i)
        } else {
          index = i
        }
      } else {
        task?.cancel()
        loaded = nil
        index = nil
      }
    }
    .onChange(of: mode) {
      playing = false
      original = false
      message = nil
    }
    .onDisappear {
      playing = false
      task?.cancel()
    }
    .fileImporter(
      isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "cube") ?? .data]
    ) { result in
      switch result {
      case .success(let url): importCube(url)
      case .failure(let error): message = error.localizedDescription
      }
    }
  }

  private func load(_ index: Int) {
    guard studio.clips.indices.contains(index) else { return }
    let clip = studio.clips[index]
    self.index = index
    loaded = clip
    edits = clip.picture.specialist ?? SpecialistPicture()
    regionID = edits.regions.first?.id
    cursor = min(clip.frames - 1, max(0, studio.playheadFrame - clip.position))
    vertex = 0
    selectedPoint = 1
    ramp = SpeedRamp()
    playing = false
    original = false
    message = nil
  }

  private func seconds(_ clip: Clip) -> Double { clip.sourceStart + Double(cursor) / clip.rate.fps }

  private func preview(_ clip: Clip, _ media: MediaSource) -> some View {
    let size = media.format?.size ?? CGSize(width: 16, height: 9)
    let current = output?.id == media.id ? output : nil
    let request = SpecialistPictureFrame(
      media: media, rate: clip.rate,
      frame: clip.sourceOffset + cursor, seconds: seconds(clip), settings: clip.picture,
      look: clip.look,
      edits: edits, original: original, scope: mode == .color ? scope : nil)
    return VStack(spacing: 2) {
      SpecialistPictureCanvas(
        image: current?.image, mode: mode, original: original,
        time: seconds(clip), start: clip.sourceStart, end: clip.sourceStart + clip.duration,
        edits: $edits, selected: $regionID, vertex: $vertex
      )
      .aspectRatio(size.width / size.height, contentMode: .fit)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(.black)
      .overlay(alignment: .topLeading) {
        if original {
          Text("Original").font(.caption.bold()).foregroundStyle(.white).padding(5)
            .background(.black.opacity(0.7), in: .capsule).padding(6).allowsHitTesting(false)
        }
      }
      .allowsHitTesting(!playing)
      HStack(spacing: 8) {
        Button {
          playing.toggle()
        } label: {
          Image(systemName: playing ? "pause.fill" : "play.fill").frame(width: 30, height: 36)
        }.disabled(clip.frames < 2 || media.isStill)
          .accessibilityLabel(playing ? "Pause preview" : "Play preview")
        Slider(
          value: Binding(
            get: { Double(cursor) },
            set: {
              playing = false
              cursor = Int($0.rounded())
            }),
          in: 0...Double(max(1, clip.frames - 1)), step: 1
        )
        .disabled(clip.frames < 2)
        .accessibilityLabel("Source frame").accessibilityValue("\(cursor + 1) of \(clip.frames)")
        Text(stamp(Double(cursor) / clip.rate.fps, rate: clip.rate))
          .font(.caption.monospacedDigit()).lineLimit(1)
        Toggle(isOn: $original) {
          Image(systemName: "rectangle.split.2x1").frame(minWidth: 26, minHeight: 30)
        }
        .toggleStyle(.button).accessibilityLabel("Compare with original").help(
          "Compare with original")
      }.padding(.horizontal, 10)
    }
    .disabled(progress != nil)
    .onChange(of: request) { updates?.yield(request) }
    .task(id: media.id) {
      let (stream, sink) = AsyncStream<SpecialistPictureFrame>.makeStream(
        bufferingPolicy: .bufferingNewest(1))
      updates = sink
      defer { sink.finish() }
      sink.yield(request)
      for await frame in stream {
        guard !Task.isCancelled else { return }
        let image = await frame.render()
        if !Task.isCancelled { output = image }
      }
    }
    .onChange(of: ramp) { playing = false }
    .task(id: playing) {
      guard playing else { return }
      if cursor >= clip.frames - 1 { cursor = 0 }
      let curve = mode == .ramp && ramp.isValid ? ramp : nil
      let offset = Double(cursor) / Double(clip.frames)
      let start = curve?.outputFraction(offset) ?? offset
      let duration = clip.duration * (curve?.durationFactor ?? 1)
      let began = ContinuousClock.now
      while playing && !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(reduceMotion ? 100 : 40)) } catch { return }
        let elapsed = began.duration(to: .now).components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        let fraction = min(1, start + seconds / duration)
        let position = curve?.sourceFraction(fraction) ?? fraction
        cursor = max(0, min(clip.frames - 1, Int(position * Double(clip.frames))))
        if fraction >= 1 { playing = false }
      }
    }
  }

  private var pending: Bool {
    (edits.active ? edits : nil) != loaded?.picture.specialist
  }

  private func controls(_ clip: Clip, _ index: Int) -> some View {
    let locked = !studio.unlocked(clip.layer)
    let rendering = mode == .ramp && !pending
    return VStack(spacing: 6) {
      Picker("Tool", selection: $mode) {
        ForEach(Mode.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
      }.pickerStyle(.segmented).labelsHidden().padding(.horizontal, 10).disabled(progress != nil)
      Form {
        Section {
          NavigationLink {
            PictureChoices(studio: studio, choices: choices, selection: index, choose: load)
          } label: {
            Label("V\(clip.layer + 1) · \(clip.title)", systemImage: "film")
              .lineLimit(1).truncationMode(.middle)
          }.disabled(pending)
          if locked { Label("Unlock the track to apply edits.", systemImage: "lock") }
          if clip.trackHidden {
            Label("This track is hidden in the timeline.", systemImage: "eye.slash")
          }
        }
        switch mode {
        case .mask: maskControls
        case .blur: blurControls(clip)
        case .color: colorControls
        case .ramp: speedControls(clip)
        }
      }
      .formStyle(.grouped).disabled(progress != nil)
      if let message { Text(LocalizedStringKey(message)).font(.footnote).padding(.horizontal) }
      if let progress {
        HStack {
          ProgressView(value: progress).accessibilityLabel("Processing picture")
          Button("Cancel") { task?.cancel() }
        }.padding(.horizontal)
      } else {
        HStack {
          if pending {
            Button("Revert") {
              edits = clip.picture.specialist ?? SpecialistPicture()
              regionID = edits.regions.first?.id
              vertex = 0
              message = nil
            }
          }
          Button(rendering ? "Apply speed ramp" : "Apply picture changes") {
            playing = false
            original = false
            if rendering {
              render(clip)
            } else {
              var picture = clip.picture
              picture.specialist = edits.active ? edits : nil
              if picture.isValid && studio.setPicture(picture, index: index) {
                loaded = studio.clips[index]
                message = "Picture changes applied."
              } else {
                message = "Check your picture settings and track lock."
              }
            }
          }
          .buttonStyle(.borderedProminent).controlSize(.large)
          .disabled(locked || (rendering ? !canRender(clip) : !pending || !edits.isValid))
          .keyboardShortcut(.defaultAction)
        }
      }
    }.padding(.vertical, 6)
  }

  @ViewBuilder private var maskControls: some View {
    Section {
      if !edits.mask.isEmpty {
        if edits.mask.indices.contains(vertex) {
          Stepper(
            "Point \(vertex + 1) of \(edits.mask.count)", value: $vertex,
            in: 0...(edits.mask.count - 1))
          DisclosureGroup("Position") {
            slider("Horizontal", vertexBinding(\.x))
            slider("Vertical", vertexBinding(\.y))
          }
        }
        if edits.mask.count >= 3 {
          Toggle("Invert mask", isOn: $edits.inverted)
          slider("Feather", $edits.feather, 0...0.2, step: 0.0025)
        } else {
          Text("Add at least three points to close the mask.").foregroundStyle(.secondary)
        }
      }
      HStack {
        Button("Add point") {
          edits.mask.append(CGPoint(x: 0.5, y: 0.5))
          vertex = edits.mask.count - 1
        }.disabled(edits.mask.count >= 128)
        if !edits.mask.isEmpty {
          Button("Delete point") {
            guard edits.mask.indices.contains(vertex) else { return }
            edits.mask.remove(at: vertex)
            vertex = max(0, vertex - 1)
          }
          Button("Clear") {
            edits.mask = []
            vertex = 0
          }
        }
      }.buttonStyle(.bordered)
    } header: {
      Text("Draw a mask")
    } footer: {
      Text(
        "Tap the picture to add points. Drag a point to refine the outline. The checkerboard shows transparency before framing."
      )
    }
    Section {
      Toggle("Remove green background", isOn: $edits.keyGreen)
      if edits.keyGreen {
        slider("Threshold", $edits.threshold, 0...0.95)
        slider("Softness", $edits.softness, 0.01...1)
      }
    }
  }

  private func vertexBinding(_ key: WritableKeyPath<CGPoint, CGFloat>) -> Binding<Double> {
    Binding(
      get: { edits.mask.indices.contains(vertex) ? edits.mask[vertex][keyPath: key] : 0 },
      set: { if edits.mask.indices.contains(vertex) { edits.mask[vertex][keyPath: key] = $0 } })
  }

  private func slider(
    _ title: LocalizedStringKey, _ value: Binding<Double>,
    _ range: ClosedRange<Double> = 0...1, step: Double = 0.01, percent: Bool = true
  ) -> some View {
    let text =
      percent
      ? value.wrappedValue.formatted(.percent.precision(.fractionLength(0...2)))
      : value.wrappedValue.formatted(.number.precision(.fractionLength(1...2))) + "×"
    return VStack(alignment: .leading, spacing: 3) {
      LabeledContent(title, value: text).monospacedDigit()
      Slider(value: value, in: range, step: step).accessibilityLabel(Text(title))
        .accessibilityValue(text)
    }
  }

  private var selectedRegion: SubjectRegion? { edits.regions.first { $0.id == regionID } }

  @ViewBuilder private func blurControls(_ clip: Clip) -> some View {
    Section {
      if !edits.regions.isEmpty {
        Picker("Region", selection: $regionID) {
          Text("New region").tag(UUID?.none)
          ForEach(Array(edits.regions.enumerated()), id: \.element.id) { i, region in
            Text("Blur \(i + 1)").tag(Optional(region.id))
          }
        }
      }
      if let region = selectedRegion {
        let time = seconds(clip)
        if region.start <= time, time < region.end {
          if clip.media?.isStill == false && cursor < clip.frames - 1 {
            Button("Track forward from here", systemImage: "viewfinder") { track(clip, region) }
          }
          Stepper(
            "Frame \(cursor + 1) of \(clip.frames)", value: $cursor, in: 0...(clip.frames - 1))
          DisclosureGroup("Correct position and size") {
            slider("Left", boxBinding(clip, \.origin.x))
            slider("Top", boxBinding(clip, \.origin.y))
            slider("Width", boxBinding(clip, \.size.width), 0.01...1)
            slider("Height", boxBinding(clip, \.size.height), 0.01...1)
          }
          if region.keys.count > 1 {
            LabeledContent("Tracking points", value: "\(region.keys.count)")
            if region.keys.contains(where: { abs($0.time - time) < 0.00001 }) {
              Button("Remove point at this frame") {
                if let i = edits.regions.firstIndex(where: { $0.id == region.id }) {
                  edits.regions[i].keys.removeAll { abs($0.time - time) < 0.00001 }
                }
              }
            }
          }
        } else {
          Text("Outside the active blur range.").foregroundStyle(.secondary)
          Button("Go to region") {
            cursor = max(
              0,
              min(
                clip.frames - 1,
                Int(((region.start - clip.sourceStart) * clip.rate.fps).rounded(.up))))
          }.disabled(
            region.end <= clip.sourceStart || region.start >= clip.sourceStart + clip.duration)
        }
        slider("Blur radius", $edits.blur, 0.005...0.15, step: 0.005)
        Button("Remove region", role: .destructive) {
          edits.regions.removeAll { $0.id == region.id }
          regionID = edits.regions.first?.id
        }
      } else {
        Button("Add centered blur", systemImage: "plus.rectangle") {
          let key = SubjectKey(
            time: seconds(clip), rect: CGRect(x: 0.35, y: 0.35, width: 0.3, height: 0.3))
          let region = SubjectRegion(
            start: clip.sourceStart, end: clip.sourceStart + clip.duration, keys: [key])
          edits.regions.append(region)
          regionID = region.id
        }.disabled(edits.regions.count >= 32)
      }
    } header: {
      Text("Tracked blur")
    } footer: {
      Text(
        "Drag a box around the subject. Redraw the selected box to correct a frame. Tracking replaces later points in this shot. Review the entire shot before sharing."
      )
    }
  }

  private func boxBinding(_ clip: Clip, _ key: WritableKeyPath<CGRect, CGFloat>) -> Binding<Double>
  {
    Binding(
      get: {
        guard let region = selectedRegion else { return 0 }
        return Double(region.rect(at: seconds(clip))[keyPath: key])
      },
      set: { value in
        guard let i = edits.regions.firstIndex(where: { $0.id == regionID }) else { return }
        let t = seconds(clip)
        var box = edits.regions[i].rect(at: t)
        box[keyPath: key] = value
        box.origin.x = min(1 - box.width, box.minX)
        box.origin.y = min(1 - box.height, box.minY)
        edits.regions[i].correct(SubjectKey(time: t, rect: box))
      })
  }

  @ViewBuilder private var colorControls: some View {
    Section {
      Picker("Scope", selection: $scope) {
        ForEach(PictureScope.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
      }
      PictureScopeView(scope: scope, image: output?.scope)
    } footer: {
      Text("Samples the selected source with its grade, before framing and compositing.")
    }
    Section {
      if let lut = edits.lut {
        LabeledContent(lut.name, value: "\(lut.dimension)³")
        slider("Strength", $edits.strength)
        Button("Remove LUT") { edits.lut = nil }
      }
      Button("Import .cube LUT", systemImage: "square.and.arrow.down") { importing = true }
    } header: {
      Text("Lookup table")
    } footer: {
      Text("Use a 3D table in the 0–1 range. The project keeps a copy.")
    }
    Section {
      LabeledContent("Source", value: inputProfile.isEmpty ? "Reading…" : inputProfile)
      Picker("Interpret as", selection: $edits.input) {
        ForEach(SpecialistPicture.Conversion.allCases, id: \.self) {
          Text(LocalizedStringKey($0.rawValue)).tag($0)
        }
      }
      Toggle(
        "Tone map to SDR",
        isOn: Binding(
          get: { edits.headroom > 1 }, set: { edits.headroom = $0 ? 4 : 1 }))
      if edits.headroom > 1 {
        slider("Source headroom", $edits.headroom, 1.25...16, step: 0.25, percent: false)
      }
    } header: {
      Text("Color management")
    } footer: {
      Text(
        "Override the input profile only for missing or incorrect tags. Preview and scopes use SDR. To retain HDR highlights, leave tone mapping off and choose the HEVC Main 10 HLG master on a supported device."
      )
    }
  }

  private var plan: PictureRetime {
    PictureRetime(preservePitch: preservePitch, ramp: ramp, blend: blend)
  }

  private func canRender(_ clip: Clip) -> Bool {
    let length = plan.outputFrames(for: clip)
    let delta = length - clip.frames
    guard clip.media?.isStill == false, clip.frames > 1, length > 0,
      length <= clip.rate.frameLimit - clip.position,
      !studio.retimeTouchesLinkedClips(clip, shiftLater: ripple && delta != 0)
    else { return false }
    return delta <= 0
      || !studio.clips.contains { c in
        c.layer == clip.layer && c.position >= clip.end
          && (ripple ? c.end > clip.rate.frameLimit - delta : c.position < clip.position + length)
      }
  }

  @ViewBuilder private func speedControls(_ clip: Clip) -> some View {
    if clip.media?.isStill == false && clip.frames > 1 {
      Section {
        SpeedRampGraph(
          ramp: $ramp, selected: $selectedPoint, position: Double(cursor) / Double(clip.frames - 1))
        if ramp.points.indices.contains(selectedPoint) {
          Stepper(
            "Point \(selectedPoint + 1) of \(ramp.points.count)", value: $selectedPoint,
            in: 0...(ramp.points.count - 1))
          slider("Speed", pointBinding(\.speed), 0.25...4, step: 0.05, percent: false)
          if selectedPoint > 0 && selectedPoint < ramp.points.count - 1 {
            let low = ramp.points[selectedPoint - 1].x + 0.015
            let high = ramp.points[selectedPoint + 1].x - 0.015
            if low + 0.005 <= high {
              slider("Position", pointBinding(\.x), low...high, step: 0.005)
            }
            Button("Remove point") {
              ramp.points.remove(at: selectedPoint)
              selectedPoint -= 1
            }
          }
        }
        HStack {
          Button("Add at playhead") {
            let x = Double(cursor) / Double(clip.frames - 1)
            guard let i = ramp.points.firstIndex(where: { $0.x > x }) else { return }
            ramp.points.insert(.init(x: x, speed: 1), at: i)
            selectedPoint = i
          }.disabled(
            ramp.points.count >= 16
              || ramp.points.contains {
                abs($0.x - Double(cursor) / Double(clip.frames - 1)) < 0.025
              })
          Button("Reset") {
            ramp = SpeedRamp()
            selectedPoint = 1
          }
        }.buttonStyle(.bordered)
      } header: {
        Text("Speed curve")
      } footer: {
        Text(
          "Tap to add a point. Drag up to accelerate or down to slow the shot. The preview follows the curve without sound."
        )
      }
      Section {
        let length = plan.outputFrames(for: clip)
        Toggle("Blend adjacent frames", isOn: $blend)
        if clip.hasAudio { Toggle("Preserve pitch", isOn: $preservePitch) }
        if length != clip.frames { Toggle("Shift later clips on this track", isOn: $ripple) }
        LabeledContent(
          "New duration", value: stamp(Double(length) / clip.rate.fps, rate: clip.rate))
        if !canRender(clip) {
          Text("Check for linked or grouped clips, overlapping shots and the timeline limit.")
            .foregroundStyle(.orange)
        }
      } footer: {
        Text(
          "Creates a local SDR movie from this shot. The original remains in Media library. Undo restores it on the timeline."
        )
      }
    } else {
      Text("Choose a movie with at least two frames to vary its speed.")
    }
  }

  private func pointBinding(_ key: WritableKeyPath<SpeedRamp.Point, Double>) -> Binding<Double> {
    Binding(
      get: {
        ramp.points.indices.contains(selectedPoint) ? ramp.points[selectedPoint][keyPath: key] : 1
      },
      set: {
        if ramp.points.indices.contains(selectedPoint) {
          ramp.points[selectedPoint][keyPath: key] = $0
        }
      })
  }

  @MainActor private func update(_ value: Double) { progress = value }

  private func start(_ perform: @escaping @MainActor () async throws -> Void) {
    guard task == nil else { return }
    playing = false
    progress = 0
    message = nil
    task = Task { @MainActor in
      defer {
        progress = nil
        task = nil
      }
      do { try await perform() } catch is CancellationError {} catch {
        if !Task.isCancelled { message = error.localizedDescription }
      }
    }
  }

  private func track(_ clip: Clip, _ region: SubjectRegion) {
    let time = seconds(clip)
    let frame = cursor
    let end = min(region.end, clip.sourceStart + clip.duration)
    start {
      let keys = try await SubjectTracker.track(clip, from: frame, rect: region.rect(at: time)) {
        value in
        await update(value)
      }
      try Task.checkCancellation()
      guard let i = edits.regions.firstIndex(where: { $0.id == region.id }) else {
        throw CreatorPictureError.changed
      }
      var next = region
      next.keys =
        region.keys.filter { $0.time < time - 0.00001 } + keys.filter { $0.time < end }
        + region.keys.filter { $0.time >= end }
      guard next.isValid else { throw CreatorPictureError.analysis }
      edits.regions[i] = next
      original = false
      let last = keys.last?.time ?? time
      let lastFrame = min(
        clip.frames - 1, Int(((min(last, end) - clip.sourceStart) * clip.rate.fps).rounded()))
      if last + 1.01 / clip.rate.fps < end {
        cursor = max(0, lastFrame)
        message = "Tracking stopped at frame \(cursor + 1). Redraw the box and track again."
      } else {
        message = "Tracking complete. Play through the shot and correct any drift."
      }
    }
  }

  private func importCube(_ url: URL) {
    start {
      let cube = try await PictureCube.read(url)
      try Task.checkCancellation()
      edits.lut = cube
      edits.strength = 1
      original = false
    }
  }

  private func render(_ clip: Clip) {
    let version = studio.revision
    let request = plan
    start {
      let destination = try CreatorFiles.newFile(ext: "mov", stem: "Ramp " + clip.title)
      var committed = false
      defer {
        if !committed {
          try? FileManager.default.removeItem(at: destination)
          try? FileManager.default.removeItem(at: destination.deletingLastPathComponent())
        }
      }
      let source = try await PictureRetimer().write(clip, plan: request, to: destination) { value in
        await update(value)
      }
      try Task.checkCancellation()
      guard studio.revision == version else { throw CreatorPictureError.changed }
      guard
        studio.installRetime(
          source, replacing: clip, plan: request, ripple: ripple, revision: version)
      else { throw CreatorPictureError.noSpace }
      committed = true
      if let i = studio.clips.firstIndex(where: { $0.id == clip.id }) { load(i) }
      message = "Speed ramp applied. The original remains in Media library."
    }
  }
}
