import SwiftUI

struct CreatorPicturePanel: View {
  enum Mode: String, CaseIterable {
    case color = "Color"
    case motion = "Motion"
    case steady = "Steady"
    case speed = "Speed"
  }
  @ObservedObject var studio: Studio
  @State private var choices: [Int] = []
  @State private var selection: Int?
  @State private var loaded: Clip?
  @State private var draft = PictureSettings()
  @State private var mode: Mode = .color
  @State private var cursor = 0
  @State private var original = false
  @State private var savedGrade: PictureCorrection?
  @State private var plan = PictureRetime()
  @State private var hold = false
  @State private var ripple = true
  @State private var progress: Double?
  @State private var task: Task<Void, Never>?
  @State private var message: String?
  @State private var playing = false
  @Environment(\.accessibilityReduceMotion) private var reducedMotion

  private var current: Int? {
    guard let selection, studio.clips.indices.contains(selection), studio.clips[selection].hasVideo
    else { return nil }
    return selection
  }

  var body: some View {
    Group {
      if let i = current {
        let clip = studio.clips[i]
        GeometryReader { geo in
          if geo.size.height < 340 {
            HStack(spacing: 8) {
              preview(clip, i).frame(width: geo.size.width * 0.44)
              controls(clip, i)
            }
          } else {
            VStack(spacing: 0) {
              preview(clip, i).frame(height: min(265, max(148, geo.size.height * 0.35)))
              controls(clip, i)
            }
          }
        }
      } else {
        ContentUnavailableView(
          "No picture", systemImage: "film",
          description: Text("Add a video or photo to the timeline to begin."))
      }
    }
    .navigationTitle("Color and motion")
    .onChange(of: studio.playbackKey, initial: true) {
      choices = studio.clips.indices.filter { studio.clips[$0].hasVideo }
      let active = choices.first { studio.clips[$0].id == loaded?.id }
      if let i = active ?? (choices.contains(studio.selected) ? studio.selected : choices.first) {
        if loaded != studio.clips[i] {
          task?.cancel()
          load(i)
        } else {
          selection = i
        }
      } else {
        loaded = nil
        selection = nil
        task?.cancel()
      }
    }
    .onDisappear {
      playing = false
      task?.cancel()
    }
  }

  private func load(_ i: Int) {
    guard studio.clips.indices.contains(i) else { return }
    let c = studio.clips[i]
    selection = i
    loaded = c
    draft = c.picture
    cursor = min(max(0, studio.playheadFrame - c.position), c.frames - 1)
    playing = false
    original = false
    hold = false
    plan = PictureRetime(holdLength: max(1, Int((3 * c.rate.fps).rounded())))
    message = nil
  }

  private func preview(_ clip: Clip, _ index: Int) -> some View {
    VStack(spacing: 2) {
      CompositePreview(
        studio: studio, frame: clip.position + cursor, editingIndex: index,
        proposal: original ? PictureSettings() : draft, guides: mode == .steady && !original,
        bypassLook: original
      )
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(.black)
      .overlay(alignment: .topLeading) {
        if original {
          Text("Original").font(.caption.bold()).padding(5).background(
            .black.opacity(0.7), in: .capsule
          ).padding(6)
        }
      }
      HStack(spacing: 10) {
        Button {
          playing.toggle()
        } label: {
          Image(systemName: playing ? "pause.fill" : "play.fill").frame(width: 32, height: 40)
        }.disabled(clip.frames < 2 || (mode == .speed && hold)).accessibilityLabel(
          playing ? "Pause picture preview" : "Play picture preview")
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
        .accessibilityLabel("Preview frame").accessibilityValue("\(cursor+1) of \(clip.frames)")
        Text(stamp(Double(cursor) / clip.rate.fps, rate: clip.rate)).font(
          .caption.monospacedDigit())
        Toggle(isOn: $original) {
          Image(systemName: "rectangle.split.2x1").frame(minWidth: 26, minHeight: 30)
        }
        .toggleStyle(.button).accessibilityLabel("Show original framing and color")
        .help("Compare with original")
      }.padding(.horizontal, 12)
    }
    .disabled(progress != nil)
    .onChange(of: plan) { playing = false }
    .task(id: playing) {
      guard playing else { return }
      let backwards = mode == .speed && plan.reverse
      if backwards && cursor == 0 { cursor = clip.frames - 1 }
      if !backwards && cursor >= clip.frames - 1 { cursor = 0 }
      let start = cursor
      let clock = ContinuousClock()
      let began = clock.now
      while playing && !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(reducedMotion ? 100 : 50)) } catch { return }
        let elapsed = began.duration(to: clock.now).components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        let step = mode == .speed && !hold ? plan.speed : 1
        let elapsedFrames = Int(seconds * clip.rate.fps * step)
        let next = backwards ? start - elapsedFrames : start + elapsedFrames
        cursor = max(0, min(clip.frames - 1, next))
        if backwards ? next <= 0 : next >= clip.frames - 1 {
          playing = false
        }
      }
    }
  }

  private func controls(_ clip: Clip, _ index: Int) -> some View {
    VStack(spacing: 4) {
      Picker("Adjustment", selection: $mode) {
        ForEach(Mode.allCases, id: \.self) { section in
          Text(LocalizedStringKey(section.rawValue)).tag(section)
        }
      }.pickerStyle(.segmented).labelsHidden().padding(.horizontal, 14).padding(.top, 4)
        .disabled(progress != nil)
        .onChange(of: mode) {
          playing = false
          message = nil
          original = false
        }
      Form {
        Section {
          NavigationLink {
            PictureChoices(studio: studio, choices: choices, selection: index, choose: load)
          } label: {
            Label("V\(clip.layer+1) · \(clip.title)", systemImage: "film").lineLimit(1)
              .truncationMode(.middle)
          }.disabled(draft != clip.picture)
          if !studio.unlocked(clip.layer) {
            Label("Unlock this track to apply edits.", systemImage: "lock")
          }
          if clip.trackHidden {
            Label("Show this track to see your changes.", systemImage: "eye.slash")
          }
          if draft != clip.picture {
            Button("Discard pending changes") {
              draft = clip.picture
              message = nil
            }
          }
        }
        switch mode {
        case .color: color
        case .motion: MotionControls(clip: clip, draft: $draft, cursor: $cursor, playing: $playing)
        case .steady: stability(clip)
        case .speed: speed(clip)
        }
      }.formStyle(.grouped).disabled(progress != nil)
      if let progress {
        HStack {
          ProgressView(value: progress).accessibilityLabel(
            mode == .speed ? "Rendering" : "Analyzing")
          Button("Cancel") { task?.cancel() }
        }.padding(.horizontal)
      } else {
        if let message { Text(LocalizedStringKey(message)).font(.footnote).padding(.horizontal) }
        let rendering = mode == .speed && draft == clip.picture
        Button(
          rendering
            ? (hold ? "Create freeze frame" : "Apply speed change") : "Apply picture changes"
        ) {
          playing = false
          original = false
          if rendering {
            render(clip)
          } else if studio.setPicture(draft, index: index) {
            loaded = studio.clips[index]
            message = "Changes applied."
          } else {
            message = "Check your picture settings and track lock."
          }
        }.buttonStyle(.borderedProminent).controlSize(.large)
          .disabled(
            !studio.unlocked(clip.layer) || !draft.isValid
              || (rendering ? !canRender(clip) : draft == clip.picture)
          )
          .keyboardShortcut(.defaultAction)
      }
    }.padding(.bottom, 8)
  }

  private func grade<T>(_ key: WritableKeyPath<PictureCorrection, T>) -> Binding<T> {
    Binding(
      get: { (draft.correction ?? PictureCorrection())[keyPath: key] },
      set: { value in
        var next = draft.correction ?? PictureCorrection()
        next[keyPath: key] = value
        draft.correction = next == PictureCorrection() ? nil : next
        original = false
        message = nil
      })
  }

  @ViewBuilder private var color: some View {
    Section {
      Toggle("Bypass correction", isOn: grade(\.bypass))
      HStack {
        Button("Copy") {
          savedGrade = draft.correction
          message = "Correction copied. Choose another clip to paste."
        }.disabled(draft.correction == nil)
        Spacer()
        Button("Paste") {
          draft.correction = savedGrade
          original = false
          message = nil
        }.disabled(savedGrade == nil)
        Spacer()
        Button("Reset") {
          draft.correction = nil
          message = nil
        }.disabled(draft.correction == nil)
      }.buttonStyle(.bordered)
    }
    Section("Light") {
      Adjustment("Exposure", grade(\.exposure), -4...4, unit: " EV")
      Adjustment("Contrast", grade(\.contrast), 0...2)
      Adjustment("Shadows", grade(\.shadows), 0...1)
      Adjustment("Highlights", grade(\.highlights), 0...1)
    }
    Section("White balance and color") {
      Adjustment("Temperature", grade(\.temperature), 2000...12000, unit: " K", step: 25)
      Adjustment("Tint", grade(\.tint), -100...100, step: 1)
      Adjustment("Saturation", grade(\.saturation), 0...2)
    }
  }

  private func steady(_ key: WritableKeyPath<PictureStability, Double>) -> Binding<Double> {
    Binding(
      get: { (draft.stability ?? PictureStability())[keyPath: key] },
      set: { value in
        var next = draft.stability ?? PictureStability()
        next[keyPath: key] = value
        draft.stability = next.angle == 0 && next.offsets.isEmpty ? nil : next
        message = nil
        original = false
      })
  }

  @ViewBuilder private func stability(_ clip: Clip) -> some View {
    let settings = draft.stability ?? PictureStability()
    let size = clip.media?.format?.size ?? studio.pictureCanvas
    let zoom = settings.zoom(for: draft.crop(size).size)
    Section {
      Adjustment("Horizon", steady(\.angle), -15...15, unit: "°", step: 0.1)
      LabeledContent(
        "Visible width", value: (1 / zoom).formatted(.percent.precision(.fractionLength(1))))
      LabeledContent(
        "Automatic zoom", value: zoom.formatted(.percent.precision(.fractionLength(1))))
    } footer: {
      Text(
        "The preview shows the crop needed to keep edges out of view. Use the comparison button to check the original."
      )
    }
    Section("Stabilization") {
      if !settings.offsets.isEmpty {
        Adjustment("Amount", steady(\.amount), 0...1)
      }
      if available(clip) && clip.frames > 1 {
        Button(settings.offsets.isEmpty ? "Analyze camera motion" : "Analyze again") {
          analyze(clip)
        }
      } else {
        Text("Choose an available video to analyze camera shake.")
      }
      Button("Reset horizon and stabilization") {
        draft.stability = nil
        message = nil
      }.disabled(draft.stability == nil)
    }
  }

  private func available(_ clip: Clip) -> Bool {
    clip.media?.isStill == false && clip.media?.isOffline == false
  }
  private func resolvedPlan(_ clip: Clip) -> PictureRetime {
    var value = plan
    value.hold = hold ? min(clip.frames - 1, cursor) : nil
    return value
  }
  private func canRender(_ clip: Clip) -> Bool {
    guard available(clip), hold || plan.reverse || plan.speed != 1 else { return false }
    let length = resolvedPlan(clip).outputFrames(for: clip)
    let delta = length - clip.frames
    guard !studio.retimeTouchesLinkedClips(clip, shiftLater: ripple && delta != 0), length > 0,
      length <= studio.rate.frameLimit - clip.position
    else { return false }
    if delta <= 0 { return true }
    return !studio.clips.contains { c in
      c.layer == clip.layer && c.position >= clip.end
        && (ripple ? c.end > clip.rate.frameLimit - delta : c.position < clip.position + length)
    }
  }

  @ViewBuilder private func speed(_ clip: Clip) -> some View {
    let length = resolvedPlan(clip).outputFrames(for: clip)
    Section {
      if available(clip) {
        Toggle("Freeze current frame", isOn: $hold).onChange(of: hold) { playing = false }
        if hold {
          FrameEntry(title: "Freeze frame", value: displayFrame, limits: 1...clip.frames)
          FrameEntry(
            title: "Duration in frames", value: $plan.holdLength, limits: 1...clip.rate.frameLimit)
          Text("Hold frame \(cursor+1) as a silent shot.").foregroundStyle(.secondary)
        } else {
          Adjustment("Playback speed", $plan.speed, 0.25...4, unit: "×", step: 0.05)
          HStack {
            ForEach([0.5, 1.0, 2.0, 4.0], id: \.self) { value in
              Button("\(value.formatted())×") { plan.speed = value }
            }
          }.buttonStyle(.bordered)
          Toggle("Reverse picture and sound", isOn: $plan.reverse)
          if clip.hasAudio { Toggle("Preserve pitch", isOn: $plan.preservePitch) }
        }
        LabeledContent(
          "New duration", value: stamp(Double(length) / clip.rate.fps, rate: clip.rate))
        if length != clip.frames {
          Toggle("Shift later clips on this track", isOn: $ripple)
        }
        if (hold || plan.speed != 1 || plan.reverse) && !canRender(clip) {
          if studio.retimeTouchesLinkedClips(clip, shiftLater: ripple && length != clip.frames) {
            Text("Relink detached sound or ungroup affected clips before changing their timing.")
              .foregroundStyle(.orange)
          } else {
            Text(CreatorPictureError.noSpace.localizedDescription).foregroundStyle(.orange)
          }
        }
        Button("Reset speed") {
          plan = PictureRetime(holdLength: max(1, Int((3 * clip.rate.fps).rounded())))
          hold = false
        }
      } else {
        Text("Select an available movie for speed, reverse or a freeze frame.")
      }
    } footer: {
      Text(
        "Preview is picture only. Applying creates a local movie from this shot. The original stays in Media library. Undo restores it on the timeline."
      )
    }
  }

  private var displayFrame: Binding<Int> {
    Binding(get: { cursor + 1 }, set: { cursor = $0 - 1 })
  }

  @MainActor private func update(_ value: Double) { progress = value }
  private func analyze(_ clip: Clip) {
    playing = false
    progress = 0
    message = nil
    task = Task { @MainActor in
      defer {
        progress = nil
        task = nil
      }
      do {
        var next = try await PictureStability.analyze(clip: clip) { value in await update(value) }
        try Task.checkCancellation()
        next.angle = draft.stability?.angle ?? 0
        next.amount = draft.stability?.amount ?? 0.75
        draft.stability = next
        original = false
        message = "Motion analyzed. Play to preview the crop."
      } catch is CancellationError {} catch { message = error.localizedDescription }
    }
  }

  private func render(_ clip: Clip) {
    let version = studio.revision
    let request = resolvedPlan(clip)
    progress = 0
    message = nil
    task = Task { @MainActor in
      defer {
        progress = nil
        task = nil
      }
      do {
        let stem = hold ? "Freeze" : request.reverse ? "Reverse" : "Speed"
        let destination = try CreatorFiles.newFile(ext: "mov", stem: stem + " " + clip.title)
        var committed = false
        defer {
          if !committed {
            try? FileManager.default.removeItem(at: destination)
            try? FileManager.default.removeItem(at: destination.deletingLastPathComponent())
          }
        }
        let source = try await PictureRetimer().write(clip, plan: request, to: destination) {
          value in await update(value)
        }
        try Task.checkCancellation()
        guard studio.revision == version else { throw CreatorPictureError.changed }
        guard
          studio.installRetime(
            source, replacing: clip, plan: request, ripple: ripple, revision: version)
        else { throw CreatorPictureError.noSpace }
        committed = true
        if let index = studio.clips.firstIndex(where: { $0.id == clip.id }) { load(index) }
        message = "Movie created. The original remains in Media library."
      } catch is CancellationError {} catch { message = error.localizedDescription }
    }
  }
}

private struct Adjustment: View {
  let title: LocalizedStringKey
  @Binding var value: Double
  let range: ClosedRange<Double>
  let unit: String
  let step: Double
  init(
    _ title: LocalizedStringKey, _ value: Binding<Double>, _ range: ClosedRange<Double>,
    unit: String = "", step: Double = 0.01
  ) {
    self.title = title
    _value = value
    self.range = range
    self.unit = unit
    self.step = step
  }
  private var label: String { value.formatted(.number.precision(.fractionLength(0...2))) + unit }
  var body: some View {
    VStack(spacing: 4) {
      HStack {
        Text(title)
        Spacer()
        Text(label).monospacedDigit().foregroundStyle(.secondary)
      }
      Slider(value: $value, in: range, step: step)
        .accessibilityLabel(Text(title)).accessibilityValue(label)
    }.accessibilityElement(children: .combine)
  }
}

private struct MotionControls: View {
  let clip: Clip
  @Binding var draft: PictureSettings
  @Binding var cursor: Int
  @Binding var playing: Bool
  @State private var moving = false
  @State private var destination = 0
  private var time: Double { Double(clip.sourceOffset + cursor) / clip.rate.fps }
  private var keys: [PictureKeyframe] { draft.keyframes ?? [] }
  private func frame(_ point: PictureKeyframe) -> Int {
    Int((point.time * clip.rate.fps).rounded()) - clip.sourceOffset
  }
  private var current: Int? { keys.firstIndex { frame($0) == cursor } }
  private var visible: [PictureKeyframe] { keys.filter { (0..<clip.frames).contains(frame($0)) } }
  private var previous: PictureKeyframe? { visible.last { frame($0) < cursor } }
  private var next: PictureKeyframe? { visible.first { frame($0) > cursor } }

  private func insert(_ mark: PictureKeyframe) {
    var proposed = keys
    proposed.removeAll { frame($0) == cursor || frame($0) == frame(mark) }
    proposed.append(mark)
    draft.keyframes = proposed.sorted { $0.time < $1.time }
  }
  private func control<T>(_ key: WritableKeyPath<PictureKeyframe, T>) -> Binding<T> {
    Binding(
      get: { draft.motion(at: time)[keyPath: key] },
      set: { value in
        playing = false
        var next = draft.motion(at: time)
        next[keyPath: key] = value
        insert(next)
      })
  }

  var body: some View {
    Section {
      FrameEntry(
        title: "Preview frame",
        value: Binding(
          get: { cursor + 1 }, set: { cursor = $0 - 1 }), limits: 1...clip.frames)
      HStack {
        Button {
          if let previous { cursor = frame(previous) }
        } label: {
          Image(systemName: "backward.end.fill")
        }
        .disabled(previous == nil).accessibilityLabel("Previous keyframe")
        Spacer()
        Button {
          if let current {
            var points = keys
            points.remove(at: current)
            draft.keyframes = points.isEmpty ? nil : points
          } else {
            insert(draft.motion(at: time))
          }
        } label: {
          Label(
            current == nil ? "Add keyframe" : "Delete keyframe",
            systemImage: current == nil ? "diamond" : "diamond.fill")
        }.disabled(current == nil && keys.count >= 2048)
        Spacer()
        Button {
          if let next { cursor = frame(next) }
        } label: {
          Image(systemName: "forward.end.fill")
        }
        .disabled(next == nil).accessibilityLabel("Next keyframe")
      }.buttonStyle(.borderless)
      if current != nil {
        Toggle("Ease into next keyframe", isOn: control(\.eased))
        if moving {
          FrameEntry(
            title: "New frame",
            value: Binding(
              get: { destination + 1 }, set: { destination = $0 - 1 }), limits: 1...clip.frames)
          Button("Move keyframe here") {
            var next = draft.motion(at: time)
            next.time = Double(clip.sourceOffset + destination) / clip.rate.fps
            insert(next)
            cursor = destination
            moving = false
          }.disabled(destination == cursor || visible.contains(where: { frame($0) == destination }))
        } else {
          Button("Change keyframe time") {
            destination = cursor
            moving = true
          }
        }
      }
    } footer: {
      Text(
        "\(visible.count) keyframes in this clip. Moving a slider adds a keyframe at the preview position. Values adjust the existing framing."
      )
    }.disabled(playing).onChange(of: cursor) { moving = false }
    Section("Transform at frame \(cursor + 1)") {
      Adjustment("Horizontal", control(\.x), -1...1)
      Adjustment("Vertical", control(\.y), -1...1)
      Adjustment("Scale", control(\.scale), 0.05...8, unit: "×")
      Adjustment("Rotation", control(\.rotation), -720...720, unit: "°", step: 1)
      Adjustment("Opacity", control(\.opacity), 0...1)
      Adjustment("Effect strength", control(\.strength), 0...1)
    }.disabled(playing || (current == nil && keys.count >= 2048))
  }
}
