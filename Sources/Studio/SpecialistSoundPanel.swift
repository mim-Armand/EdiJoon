import AVFoundation
import SwiftUI

struct SpecialistSoundPanel: View {
  @ObservedObject var studio: Studio
  @State private var queued = ""
  @State private var working = false
  @State private var search = ""
  private var sounds: [Clip] { studio.clips.filter(\.hasAudio) }
  var body: some View {
    List {
      if sounds.isEmpty {
        ContentUnavailableView(
          "No recordings", systemImage: "waveform",
          description: Text("Add a clip with sound to the timeline."))
      } else {
        let groups = Dictionary(grouping: sounds, by: { $0.audio.bus })
        Section {
          ForEach(SoundBus.allCases, id: \.self) { bus in
            if let clips = groups[bus] {
              if bus == .main {
                LabeledContent("Direct to main", value: "\(clips.count)")
              } else {
                SoundFader(studio: studio, route: studio.mixRoute(bus), members: clips)
              }
            }
          }
          Button {
            working = true
            let jobs = studio.stemVersions()
            Task { @MainActor in
              let queue = CreatorQueue.shared
              if await queue.enqueueVersions(jobs) {
                queued = "\(jobs.count) stems added to the render queue."
              } else {
                queued = queue.issue
              }
              working = false
            }
          } label: {
            Label(
              LocalizedStringKey(working ? "Preparing stems…" : "Queue WAV stems"),
              systemImage: "square.and.arrow.up")
          }
          .disabled(working || !studio.imported || sounds.contains { $0.media?.isOffline == true })
          if !queued.isEmpty { Text(queued).font(.footnote) }
        } header: {
          Text("Buses")
        } footer: {
          Text(
            "Each bus with audio gets a full-length 24-bit WAV. Stems keep track levels, solos and mutes."
          ).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
        }
        Section("Timing and routing") {
          if let clip = studio.selectedClip, clip.hasAudio, search.isEmpty {
            row(clip, selected: true)
          }
          ForEach(
            sounds.filter { clip in
              search.isEmpty
                ? clip.id != studio.selectedClip?.id
                : clip.title.localizedCaseInsensitiveContains(search)
            }
          ) { clip in row(clip, selected: false) }
        }
      }
    }
    .searchable(text: $search, prompt: "Find a recording")
    .navigationTitle("Precision audio")
  }

  private func row(_ clip: Clip, selected: Bool) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      NavigationLink {
        PrecisionEditor(studio: studio, clip: clip)
      } label: {
        VStack(alignment: .leading) {
          Text(clip.title).lineLimit(1)
          Text(
            "\(selected ? "Selected · " : "")\(clip.track) · \(CreatorClock.display(clip.position,rate:clip.rate)) · \(clip.audio.precision == nil ? "Sample timing" : "Timing adjusted")"
          )
          .font(.caption).foregroundStyle(.secondary)
        }
      }
      if studio.unlocked(clip.layer) {
        Picker(
          "Route to",
          selection: Binding(
            get: { clip.audio.bus }, set: { studio.routeSound(id: clip.id, to: $0) })
        ) {
          ForEach(SoundBus.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.menu)
      } else {
        Label("Track locked · \(clip.audio.bus.rawValue)", systemImage: "lock")
      }
    }.padding(.vertical, 4)
  }
}

private struct SoundFader: View {
  @ObservedObject var studio: Studio
  let route: SoundRoute
  let members: [Clip]
  @State private var drag: Double?
  var body: some View {
    let locked = members.contains { !studio.unlocked($0.layer) }
    VStack(alignment: .leading) {
      HStack {
        Text("\(route.bus.rawValue) · \(members.count)").font(.headline)
        Spacer()
        Text((drag ?? route.gain).formatted(.percent)).monospacedDigit()
        Button {
          var mix = route
          mix.muted.toggle()
          studio.adjustBus(mix)
        } label: {
          Image(systemName: route.muted ? "speaker.slash.fill" : "speaker.wave.2")
            .frame(minWidth: 40, minHeight: 40)
        }.buttonStyle(.borderless).accessibilityLabel(
          route.muted ? "Unmute \(route.bus.rawValue)" : "Mute \(route.bus.rawValue)")
      }
      Slider(value: Binding(get: { drag ?? route.gain }, set: { drag = $0 }), in: 0...2, step: 0.01)
      { editing in
        if !editing, let drag {
          var mix = route
          mix.gain = drag
          studio.adjustBus(mix)
          self.drag = nil
        }
      }.accessibilityLabel("\(route.bus.rawValue) level")
      if locked {
        Label("Unlock the member tracks to mix this group.", systemImage: "lock").font(.caption)
      }
    }.disabled(locked)
  }
}

private struct TimingInput {
  var rate = 48_000
  var head = 0
  var tail = 0
  var delay = 0
  func count(_ clip: Clip) -> Int { max(1, Int((clip.duration * Double(rate)).rounded())) }
  mutating func read(_ clip: Clip) {
    if let value = clip.audio.precision {
      rate = value.rate
      delay = value.delay
      head = min(
        count(clip) - 1,
        max(0, Int((((value.lower ?? 0) - clip.sourceStart) * Double(rate)).rounded())))
      tail = min(
        count(clip) - head - 1,
        max(
          0,
          Int(
            ((clip.sourceStart + clip.duration - (value.upper ?? 86400)) * Double(rate)).rounded()))
      )
    }
  }
  func mix(_ clip: Clip) -> CreatorAudioSettings {
    var result = clip.audio
    result.precision =
      head == 0 && tail == 0 && delay == 0
      ? nil
      : SampleTiming(
        rate: rate, delay: delay,
        lower: head == 0 && delay == 0 ? nil : clip.sourceStart + Double(head) / Double(rate),
        upper: tail == 0 && delay == 0
          ? nil : min(86400, clip.sourceStart + clip.duration - Double(tail) / Double(rate)))
    return result
  }
}

private struct PrecisionEditor: View {
  @ObservedObject var studio: Studio
  let clip: Clip
  @State private var input = TimingInput()
  @State private var preview: Studio?
  @State private var issue = ""
  @State private var native: Int?
  @State private var fromEnd = false
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    let samples = input.count(clip)
    let mix = input.mix(clip)
    let editable =
      studio.unlocked(clip.layer) && studio.clips.first(where: { $0.id == clip.id }) == clip
    Form {
      Section {
        Picker(
          "Samples per second",
          selection: Binding(
            get: { input.rate },
            set: { newRate in
              let ratio = Double(newRate) / Double(input.rate)
              input.rate = newRate
              let limit = input.count(clip) - 1
              input.head = min(limit, Int((Double(input.head) * ratio).rounded()))
              input.tail = min(limit - input.head, Int((Double(input.tail) * ratio).rounded()))
              input.delay = Int((Double(input.delay) * ratio).rounded())
            })
        ) {
          ForEach(
            Set([44100, 48000, 88200, 96000, 192000, native ?? 48000, input.rate]).sorted(),
            id: \.self
          ) { rate in
            Text("\(rate) Hz\(native == rate ? " · source" : "")").tag(rate)
          }
        }
        entry("Trim start", value: $input.head, limits: 0...max(0, samples - input.tail - 1))
        entry("Trim end", value: $input.tail, limits: 0...max(0, samples - input.head - 1))
        entry(
          "Sync", value: $input.delay,
          limits: (1 - samples + input.tail)...max(0, samples - 1 - input.head))
        LabeledContent(
          "Sync offset",
          value:
            "\((Double(input.delay)*1000/Double(input.rate)).formatted(.number.precision(.fractionLength(4)))) ms"
        )
        if let source = clip.media, let envelope = source.waveform.envelope {
          TimingWaveform(envelope: envelope, clip: clip, mix: mix)
        }
        Button("Reset timing") { input = TimingInput(rate: input.rate) }
      } header: {
        Text("Samples")
      } footer: {
        Text(
          "Positive sync delays sound. Negative sync advances it. Trimmed samples become silence. Picture and edit points stay fixed."
        )
      }
      Section {
        Picker("Listen from", selection: $fromEnd) {
          Text("Start").tag(false)
          Text("End").tag(true)
        }.pickerStyle(.segmented)
        if let preview {
          ReviewPlayer(
            studio: preview,
            start: fromEnd ? max(clip.position, clip.end - Int(clip.rate.fps * 2)) : clip.position
          )
          .id(fromEnd)
        }
        Button("Preview timing in the mix") {
          do {
            let draft = try studio.auditionCopy()
            guard mix == clip.audio || draft.setSound(mix, id: clip.id) else {
              throw CocoaError(.validationMissingMandatoryProperty)
            }
            preview = draft
          } catch { issue = "Check the timing and unlock this track." }
        }.disabled(!editable || !studio.imported)
        Button("Apply timing") {
          if studio.setSound(mix, id: clip.id) {
            dismiss()
          } else {
            issue = "Check the timing and unlock this track."
          }
        }.buttonStyle(.borderedProminent).disabled(!editable || mix == clip.audio)
        if !editable { Text("Reopen this clip after unlocking its track.") }
        if !issue.isEmpty { Text(issue) }
      }
    }.formStyle(.grouped)
      .navigationTitle(clip.title)
      .onChange(of: mix) { _, _ in
        preview = nil
        issue = ""
      }
      .task(id: clip.id) {
        input.read(clip)
        guard let source = clip.media, !source.isOffline else { return }
        source.waveform.start(source)
        if let track = try? await source.asset.loadTracks(withMediaType: .audio).first,
          let format = try? await track.load(.formatDescriptions).first,
          let rate = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee.mSampleRate,
          (8000...384000).contains(rate), !Task.isCancelled
        {
          native = Int(rate.rounded())
          if clip.audio.precision == nil && input.head == 0 && input.tail == 0 && input.delay == 0 {
            input.rate = native ?? 48000
          }
        }
      }
  }
  private func entry(_ title: String, value: Binding<Int>, limits: ClosedRange<Int>) -> some View {
    let bounded = Binding<Int>(
      get: { value.wrappedValue },
      set: {
        value.wrappedValue = min(limits.upperBound, max(limits.lowerBound, $0))
        let count = input.count(clip)
        input.delay = min(count - input.head - 1, max(input.tail + 1 - count, input.delay))
      })
    return HStack {
      Text(title)
      Spacer()
      TextField(title, value: bounded, format: .number.grouping(.never))
        .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).monospacedDigit()
        .frame(maxWidth: 105).accessibilityLabel("\(title) in samples")
      Stepper(title, value: bounded, in: limits).labelsHidden()
    }.frame(minHeight: 42)
  }
}

private struct TimingWaveform: View {
  let envelope: AudioEnvelope
  let clip: Clip
  let mix: CreatorAudioSettings
  var body: some View {
    Canvas { context, size in
      let step = clip.duration / Double(max(1, size.width))
      var path = Path()
      for x in 0..<Int(size.width) {
        let t = clip.sourceStart + Double(x) * step - mix.delaySeconds
        let a = max(t, mix.precision?.lower ?? clip.sourceStart)
        let b = min(t + step, mix.precision?.upper ?? clip.sourceStart + clip.duration)
        guard a < b else { continue }
        let h = max(0.6, envelope.peak(from: a, to: b) * size.height * 0.5)
        path.move(to: CGPoint(x: Double(x), y: size.height / 2 - h))
        path.addLine(to: CGPoint(x: Double(x), y: size.height / 2 + h))
      }
      context.stroke(path, with: .color(.accentColor), lineWidth: 1)
    }.frame(height: 64).background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
      .accessibilityLabel("Trimmed recording waveform")
  }
}
