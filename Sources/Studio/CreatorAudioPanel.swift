import AVFoundation
import SwiftUI

struct CreatorAudioPanel: View {
  @ObservedObject var studio: Studio
  @State private var search = ""
  var body: some View {
    List {
      Section {
        NavigationLink {
          VoiceoverPanel(studio: studio)
        } label: {
          Label("Record voiceover", systemImage: "mic.circle")
        }
        NavigationLink {
          LoudnessPanel(studio: studio)
        } label: {
          Label("Master loudness", systemImage: "waveform.path.ecg")
        }
        .disabled(!studio.imported || !studio.clips.contains { $0.hasAudio })
      }
      let index = studio.hasSelection ? studio.selected : -1
      if let c = studio.selectedClip, c.hasAudio {
        Section("Selected clip") { row(c) }
      }
      let choices = studio.clips.indices.filter {
        $0 != index && studio.clips[$0].hasAudio
          && (search.isEmpty || studio.clips[$0].title.localizedCaseInsensitiveContains(search))
      }.sorted { studio.clips[$0].position < studio.clips[$1].position }
      if !choices.isEmpty {
        Section("Other clips with sound") {
          ForEach(choices, id: \.self) { i in row(studio.clips[i]) }
        }
      }
    }
    .searchable(text: $search, prompt: "Find a recording")
    .navigationTitle("Sound studio")
  }
  private func row(_ c: Clip) -> some View {
    NavigationLink {
      ClipSoundEditor(studio: studio, clip: c, edit: c.audio)
    } label: {
      HStack {
        Image(systemName: "waveform").foregroundStyle(.mint)
        VStack(alignment: .leading, spacing: 5) {
          Text(c.title).lineLimit(2)
          Text(
            "\(studio.editing.tracks[c.layer].name) · \(stamp(Double(c.position)/c.rate.fps,rate:c.rate))"
          )
          .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
          if c.audio.active {
            Label("Processing on", systemImage: "checkmark.circle").font(.caption)
          }
        }
        Spacer()
        if !studio.unlocked(c.layer) {
          Image(systemName: "lock").accessibilityLabel("Track locked")
        }
      }.frame(minHeight: 44)
    }
  }
}

private struct LoudnessPanel: View {
  @ObservedObject var studio: Studio
  @State private var target = -16
  @State private var measured: MixMeasurement?
  @State private var issue: String?
  @State private var work: Task<Void, Never>?
  @State private var progress = 0.0
  @State private var lastVersion: Studio.PlaybackKey?
  var body: some View {
    Form {
      Section {
        Picker("Target", selection: $target) {
          ForEach([-14, -16, -18, -20, -23, -24], id: \.self) { Text("\($0) LUFS").tag($0) }
        }
        if work != nil {
          ProgressView(value: progress)
          Button("Cancel measurement") {
            work?.cancel()
            work = nil
          }
        } else {
          Button("Measure entire mix", systemImage: "waveform") { measure() }
        }
        if let issue { Text(issue).foregroundStyle(.secondary) }
      } footer: {
        Text(
          "Measures the current stereo mix with its volume curves, effects, mutes and solos. Normalization adjusts master gain with a −1 dBFS sample peak ceiling."
        )
      }
      if let measured, lastVersion == studio.playbackKey {
        Section("Measured mix") {
          if let value = measured.loudness,
            let gain = measured.suggestedGain(Double(target), current: studio.editing.masterGain)
          {
            let change = 20 * log10(gain / studio.editing.masterGain)
            LabeledContent("Integrated loudness", value: level(value) + " LUFS")
            LabeledContent("Sample peak", value: level(20 * log10(measured.peak)) + " dBFS")
            LabeledContent("Gain adjustment", value: level(change) + " dB")
            LabeledContent("Estimated result", value: level(value + change) + " LUFS")
            if value + change < Double(target) - 0.1 {
              Text(
                "The peak ceiling or gain limit leaves the result below target. Try compressing the loudest clip first."
              )
            }
            Button("Apply master gain") {
              if studio.setMasterGain(gain) {
                self.measured = nil
                issue = String(localized: "Master updated. Measure again to verify the new level.")
              }
            }.disabled(abs(change) < 0.01)
          } else {
            Text("No measurable audio. Check mutes and try again.")
          }
        }
      }
    }.formStyle(.grouped).navigationTitle("Master loudness").onDisappear { work?.cancel() }
  }
  private func level(_ number: Double) -> String {
    number.formatted(.number.precision(.fractionLength(1)))
  }
  private func measure() {
    let version = studio.playbackKey
    let clips = studio.clips
    guard !clips.contains(where: { $0.hasAudio && $0.media?.isOffline == true }) else {
      issue = String(localized: "Relink offline audio before measuring the full mix.")
      return
    }
    measured = nil
    issue = nil
    progress = 0
    work = Task {
      defer { if !Task.isCancelled { work = nil } }
      do {
        let value = try await MixAnalyzer().analyze(clips) { fraction in
          await MainActor.run { progress = fraction }
        }
        try Task.checkCancellation()
        guard version == studio.playbackKey else { return }
        measured = value
        lastVersion = version
      } catch is CancellationError {} catch { issue = error.localizedDescription }
    }
  }
}

private struct ClipSoundEditor: View {
  @ObservedObject var studio: Studio
  let clip: Clip
  @State var edit: CreatorAudioSettings
  @State private var selected = 0
  @State private var voice = -1
  @State private var reduction = 12.0
  @State private var duckTask: Task<Void, Never>?
  @State private var question = false
  @State private var message: String?
  @StateObject private var player = VoicePreview()
  @Environment(\.dismiss) private var dismiss
  private var buses: [EditTrack] {
    studio.editing.tracks.filter { t in
      t.layer != clip.layer && !t.mute
        && studio.clips.contains {
          $0.layer == t.layer && $0.hasAudio && $0.media?.isOffline == false
            && $0.interval.overlaps(clip.interval)
        }
    }
  }
  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button {
          if player.running { player.stop() } else { player.play(clip, edit: edit) }
        } label: {
          Label(
            player.running ? String(localized: "Stop") : String(localized: "Listen"),
            systemImage: player.running ? "stop.fill" : "play.fill")
        }.keyboardShortcut(.space, modifiers: [])
          .disabled(clip.media == nil || clip.media?.isOffline == true)
        Spacer()
        Toggle("Bypass", isOn: $edit.bypass).toggleStyle(.switch).fixedSize()
      }.padding()
      if let error = player.error { Text(error).font(.footnote).foregroundStyle(.orange) }
      Divider()
      Form {
        Section {
          Picker("Edit", selection: $selected) {
            Text("Levels").tag(0)
            Text("Cleanup").tag(1)
            Text("Tone").tag(2)
          }.pickerStyle(.segmented).labelsHidden()
        } footer: {
          Text(
            "Listen solos this recording. Switch Bypass while listening to compare with the original."
          )
        }
        switch selected {
        case 0:
          VolumeDrawing(clip: clip, edit: $edit)
          ducking
        case 1: cleanup
        default: tone
        }
        Button("Reset sound processing") { edit = edit.withoutEffects }
          .disabled(edit == edit.withoutEffects)
      }.formStyle(.grouped)
      if let message {
        Text(message).font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
      }
      if !studio.unlocked(clip.layer) {
        Label("Unlock the track to apply changes", systemImage: "lock").font(.footnote)
      }
      Button("Apply sound changes") {
        if studio.clips.first(where: { $0.id == clip.id }) == clip
          && studio.setSound(edit, id: clip.id)
        {
          dismiss()
        } else {
          message = String(localized: "Check the track lock and volume points.")
        }
      }.disabled(!studio.unlocked(clip.layer) || edit == clip.audio || duckTask != nil)
        .buttonStyle(.borderedProminent).controlSize(.large).padding(.vertical, 8)
    }
    .navigationTitle(clip.title)
    .onChange(of: edit) { old, new in
      var processed = new
      processed.bypass = old.bypass
      if old == processed {
        if new.hasSpecialistEdits {
          if player.running { player.play(clip, edit: new, resume: true) }
        } else {
          player.setBypass(new.bypass)
        }
      } else {
        player.stop()
      }
    }
    .onDisappear {
      player.stop()
      duckTask?.cancel()
    }
    .confirmationDialog("Replace this clip’s volume curve?", isPresented: $question) {
      Button("Replace with ducking") { duck() }
    }
  }
  @ViewBuilder private var ducking: some View {
    Section {
      if buses.isEmpty {
        Text("Place narration on another track over this clip to enable automatic ducking.")
      } else {
        Picker("Voice track", selection: $voice) {
          Text("Choose a track").tag(-1)
          ForEach(buses) { Text($0.name).tag($0.layer) }
        }
        control("Reduction", value: $reduction, limits: 3...30, unit: "dB")
        if duckTask != nil {
          ProgressView("Listening for speech levels")
          Button("Cancel") {
            duckTask?.cancel()
            duckTask = nil
          }
        } else {
          Button("Lower this clip under voice") {
            if edit.points.isEmpty { duck() } else { question = true }
          }.disabled(voice < 0)
        }
      }
    } header: {
      Text("Automatic ducking")
    } footer: {
      Text(
        "Choose an isolated dialogue track. Loud sections lower this recording, and pauses bring it back up. Adjust the generated points above."
      )
    }
  }
  private func duck() {
    let source = studio.clips.filter {
      $0.layer == voice && $0.hasAudio && $0.media?.isOffline == false
    }
    let start = Double(clip.position) / clip.rate.fps
    let offset = clip.sourceStart
    let length = clip.duration
    let amount = reduction
    message = nil
    duckTask = Task {
      defer { if !Task.isCancelled { duckTask = nil } }
      do {
        let stats = try await MixAnalyzer().analyze(source, range: start..<(start + length))
        try Task.checkCancellation()
        let ranges = stats.voice.map { ($0.lowerBound + offset)..<($0.upperBound + offset) }
        let points = CreatorAudioSettings.duck(ranges, in: offset..<(offset + length), by: amount)
        guard !points.isEmpty else {
          message = String(
            localized: "No voice levels found. Check the track level and solo settings.")
          return
        }
        guard points.count <= CreatorAudioSettings.pointLimit else {
          message = String(localized: "Too many changes. Split this clip into shorter sections.")
          return
        }
        edit.points = points
        message = "Added \(points.count) editable volume points."
      } catch is CancellationError {} catch { message = error.localizedDescription }
    }
  }
  private var cleanup: some View {
    Section {
      control("Noise floor", value: $edit.noise)
      Picker("Remove hum", selection: $edit.hum) {
        ForEach(CreatorAudioSettings.Hum.allCases, id: \.self) {
          Text(LocalizedStringKey($0.rawValue)).tag($0)
        }
      }.pickerStyle(.segmented)
      control("Reduce harsh S sounds", value: $edit.sibilance)
      control("Reduce room tail", value: $edit.room)
    } header: {
      Text("Voice cleanup")
    } footer: {
      Text(
        "Start small. Noise reduction softens the gaps between words. Room reduction shortens low-level reflections after speech."
      )
    }
  }
  private var tone: some View {
    Group {
      Section("Equalizer") {
        control("Bass", value: $edit.bass, limits: -12...12, unit: "dB")
        control("Presence", value: $edit.middle, limits: -12...12, unit: "dB")
        control("Treble", value: $edit.treble, limits: -12...12, unit: "dB")
      }
      Section("Dynamics") {
        control("Compression", value: $edit.compression)
        Toggle("Limit peaks to −1 dBFS", isOn: $edit.limit)
        Text(
          "The limiter acts on this recording. Check the master after adding overlapping tracks."
        ).font(.footnote)
      }
    }
  }
  private func control(
    _ label: String, value: Binding<Double>, limits: ClosedRange<Double> = 0...1, unit: String = "%"
  ) -> some View {
    VStack {
      LabeledContent(
        LocalizedStringKey(label),
        value: "\(Int((value.wrappedValue*(unit=="%" ? 100:1)).rounded())) \(unit)")
      Slider(value: value, in: limits, step: unit == "%" ? 0.01 : 1).accessibilityLabel(
        LocalizedStringKey(label))
    }
  }
}

private struct VolumeDrawing: View {
  let clip: Clip
  @Binding var edit: CreatorAudioSettings
  @State private var cursor = 0
  @State private var value = 0.0
  @State private var drawing: Int?
  private var fps: Double { clip.rate.fps }
  private var second: Double { clip.sourceStart + Double(cursor) / fps }
  private var length: Double { Double(max(1, clip.frames - 1)) / fps }
  private func frame(_ p: VolumePoint) -> Int {
    Int(((p.second - clip.sourceStart) * fps).rounded())
  }
  private var visible: [VolumePoint] {
    edit.points.filter { (0..<clip.frames).contains(frame($0)) }
  }
  var body: some View {
    Section {
      GeometryReader { g in
        let width = g.size.width
        let height = g.size.height
        let points = visible
        let leftDB = edit.decibels(at: clip.sourceStart)
        let rightDB = edit.decibels(at: clip.sourceStart + length)
        Canvas { context, _ in
          func x(_ p: VolumePoint) -> CGFloat {
            min(width, max(0, width * (p.second - clip.sourceStart) / length))
          }
          func y(_ db: Double) -> CGFloat { height * (12 - db) / 72 }
          for line in [0.0, -12, -24, -36, -48] {
            var path = Path()
            path.move(to: .init(x: 0, y: y(line)))
            path.addLine(to: .init(x: width, y: y(line)))
            context.stroke(path, with: .color(.white.opacity(line == 0 ? 0.4 : 0.14)), lineWidth: 1)
          }
          var path = Path()
          path.move(to: .init(x: 0, y: y(leftDB)))
          for p in points { path.addLine(to: .init(x: x(p), y: y(p.dB))) }
          path.addLine(to: .init(x: width, y: y(rightDB)))
          context.stroke(path, with: .color(.mint), lineWidth: 2.5)
          for p in points {
            context.fill(
              Path(ellipseIn: CGRect(x: x(p) - 4, y: y(p.dB) - 4, width: 8, height: 8)),
              with: .color(.mint))
          }
          let at = width * Double(cursor) / fps / length
          context.fill(Path(CGRect(x: at, y: 0, width: 1.5, height: height)), with: .color(.white))
        }.background(.black.opacity(0.5), in: .rect(cornerRadius: 8)).contentShape(.rect)
          .gesture(
            DragGesture(minimumDistance: 0).onChanged { gesture in
              guard width > 0, height > 0 else { return }
              let fraction = min(1, max(0, gesture.location.x / width))
              let frame = Int((fraction * Double(clip.frames - 1)).rounded())
              if let previous = drawing, previous != frame,
                abs(previous - frame) < max(2, clip.frames / 100)
              {
                return
              }
              let v = min(12, max(-60, 12 - 72 * gesture.location.y / height)).rounded()
              cursor = frame
              value = v
              drawing = frame
              edit.put(
                VolumePoint(second: clip.sourceStart + Double(frame) / fps, dB: v),
                tolerance: 0.5 / fps)
            }.onEnded { _ in drawing = nil }
          )
          .accessibilityHidden(true)
      }.frame(height: 140)
      FrameEntry(title: "Frame", value: $cursor, limits: 0...max(0, clip.frames - 1))
      LabeledContent("Volume", value: "\(Int(value)) dB")
      Slider(value: $value, in: -60...12, step: 1).accessibilityLabel("Volume point in decibels")
      Button("Set point") { edit.put(.init(second: second, dB: value), tolerance: 0.5 / fps) }
      Menu("Edit a point · \(visible.count)") {
        ForEach(visible, id: \.self) { p in
          Button("Frame \(frame(p)) · \(Int(p.dB.rounded())) dB") {
            cursor = min(clip.frames - 1, max(0, frame(p)))
            value = p.dB
          }
        }
      }.disabled(visible.isEmpty)
      Button("Remove point at cursor") {
        edit.points.removeAll { abs($0.second - second) <= 0.5 / fps }
      }
      .disabled(!visible.contains { abs($0.second - second) <= 0.5 / fps })
      Button("Clear volume curve", role: .destructive) { edit.points = [] }.disabled(
        edit.points.isEmpty)
    } header: {
      Text("Volume automation")
    } footer: {
      Text(
        "Draw a curve or set individual points. The first and last levels extend to the ends of this recording."
      )
    }
  }
}

@MainActor private final class VoicePreview: ObservableObject {
  private var player: AVPlayer?
  private var work: Task<Void, Never>?
  private var mix: AVAudioMix?
  @Published var running = false
  @Published var error: String?
  func stop() {
    work?.cancel()
    player?.pause()
    player = nil
    mix = nil
    work = nil
    running = false
  }
  func setBypass(_ bypass: Bool) { player?.currentItem?.audioMix = bypass ? nil : mix }
  func play(_ clip: Clip, edit: CreatorAudioSettings, resume: Bool = false) {
    let start = resume ? player?.currentTime() : nil
    stop()
    var solo = clip
    solo.position = 0
    solo.trackMuted = false
    solo.mixScale = 1
    solo.pan = 0
    solo.gain = 1
    solo.fadeIn = 0
    solo.fadeOut = 0
    solo.crossfade = 0
    solo.audio = edit
    if !edit.hasSpecialistEdits { solo.audio.bypass = false }
    error = nil
    running = true
    work = Task {
      do {
        let value = try await MediaComposer().build([solo], audioOnly: true)
        try Task.checkCancellation()
        #if os(iOS)
          try AVAudioSession.sharedInstance().prepareEditorPlayback()
        #endif
        let item = AVPlayerItem(asset: value.asset)
        mix = value.audioMix
        item.audioMix = edit.bypass && !edit.hasSpecialistEdits ? nil : mix
        let next = try PreviewOutput.player(for: item)
        player = next
        if let start, start.isNumeric {
          await next.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero)
          try Task.checkCancellation()
        }
        next.play()
        while next.currentItem === item && item.status != .failed {
          try await Task.sleep(for: .milliseconds(140))
          if next.rate == 0 && item.status == .readyToPlay { break }
        }
        if let failure = item.error { throw failure }
        stop()
      } catch is CancellationError {} catch {
        self.error = error.localizedDescription
        stop()
      }
    }
  }
}
