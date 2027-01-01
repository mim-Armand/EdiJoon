import AVFoundation
import Accelerate
import SwiftUI
import Synchronization

extension Studio {
  // The clip and its dedicated lane are one undo step. A failure leaves the
  // reviewed take available to retry or discard and the original cut untouched.
  @discardableResult
  func placeVoiceover(_ source: MediaSource, at start: Int) -> Bool {
    let layer = editing.tracks.count
    let art = nextSourceID
    let length = source.frameCount(at: rate)
    guard source.hasAudio, !source.hasVideo, !source.isOffline, layer < 32,
      imported || clips.isEmpty, clips.count < 4096, library.count < 4096,
      art < Int(Int32.max), start >= 0, start <= rate.frameLimit - Int(length)
    else { return false }
    var state = editing
    state.tracks.append(EditTrack(layer: layer, name: "Voiceover", content: .sound))
    let clip = Clip(
      id: nextClipID, art: art, title: source.name, duration: Double(length) / rate.fps, gain: 1,
      position: start, layer: layer, sourceFrames: length, media: source, rate: rate)
    sources[art] = source
    nextSourceID += 1
    guard publish(clips + [clip], state: state, canvas: format) else {
      sources[art] = nil
      nextSourceID = art
      return false
    }
    seek(Double(start) / rate.fps, preferring: clips.count - 1)
    return true
  }
}

private enum VoiceoverFailure: LocalizedError {
  case unavailable, permission, write, project
  var errorDescription: String? {
    switch self {
    case .unavailable: String(localized: "Connect a microphone and check its input settings.")
    case .permission:
      String(
        localized: "Allow microphone access for EdiJoon in Privacy & Security to record a take.")
    case .write:
      String(
        localized: "Recording stopped. Check the microphone and free space, then try a new take.")
    case .project:
      String(
        localized: "The take won’t fit in this project. Check the track, duration and media limits."
      )
    }
  }
}

#if os(iOS)
  // AVAudioEngine supplies the input in hardware format. The tap writes each
  // buffer on its own delivery queue. UI sampling is capped at ten times/sec.
  private final class VoiceTakeWriter: Sendable {
    private struct State {
      var file: AVAudioFile?
      var peak: Float = 0
      var frames: Int64 = 0
      var failed = false
    }
    private let storage: Mutex<State>
    init(file: AVAudioFile) { storage = Mutex(State(file: file)) }

    func accept(_ buffer: AVAudioPCMBuffer) {
      var peak: Float = 0
      if let channels = buffer.floatChannelData, buffer.frameLength > 0 {
        for i in 0..<Int(buffer.format.channelCount) {
          var sample: Float = 0
          let data = buffer.format.isInterleaved ? channels[0].advanced(by: i) : channels[i]
          vDSP_maxmgv(data, vDSP_Stride(buffer.stride), &sample, vDSP_Length(buffer.frameLength))
          peak = max(peak, sample)
        }
      }
      storage.withLock { state in
        guard !state.failed, let file = state.file else { return }
        do {
          try file.write(from: buffer)
          state.frames += Int64(buffer.frameLength)
          state.peak = max(state.peak, peak)
        } catch { state.failed = true }
      }
    }
    func read(close: Bool = false) -> (Int64, Float, Bool) {
      storage.withLock { state in
        defer { state.peak = 0 }
        if close {
          state.file?.close()
          state.file = nil
        }
        return (state.frames, state.peak, state.failed)
      }
    }
  }

#endif

@MainActor private final class Narration: ObservableObject {
  @Published var countdown: Int?
  @Published var recording = false
  @Published var saving = false
  @Published var monitor = false
  @Published var url: URL?
  @Published var elapsed = 0.0
  @Published var level: Float = 0
  @Published var problem: String?
  @Published var playing = false
  #if os(macOS)
    @Published private(set) var recoveredFile: URL?
    private var recorder: MacRecorder?
    private var discardPending = false
  #else
    private var engine: AVAudioEngine?
    private var writer: VoiceTakeWriter?
  #endif
  private var preview: AVAudioPlayer?
  private var work: Task<Void, Never>?
  #if os(iOS)
    private var pending: URL?
    private var usingSession = false
  #endif

  func record(limit: Double) {
    guard !recording, !saving, countdown == nil, url == nil else { return }
    #if os(iOS)
      if AVAudioSession.sharedInstance().mode == .videoRecording {
        problem = String(localized: "Stop screen recording before recording a voiceover.")
        return
      }
    #endif
    problem = nil
    #if os(macOS)
      recoveredFile = nil
    #endif
    countdown = 3
    work = Task { [self] in
      do {
        #if os(macOS)
          let session = MacRecorder()
          _ = try await RecordingMicrophone.authorize("", using: session)
        #else
          guard await AVCaptureDevice.requestAccess(for: .audio) else {
            countdown = nil
            problem = VoiceoverFailure.permission.localizedDescription
            return
          }
        #endif
        for number in [3, 2, 1] {
          try Task.checkCancellation()
          countdown = number
          try await Task.sleep(for: .seconds(1))
        }
        #if os(macOS)
          try Task.checkCancellation()
        #else
          countdown = nil
        #endif
        #if os(iOS)
          let session = AVAudioSession.sharedInstance()
          try session.setCategory(.playAndRecord, mode: .default, options: [])
          usingSession = true
          try session.setActive(true)
          if monitor
            && !session.currentRoute.outputs.contains(where: {
              [.headphones, .bluetoothA2DP, .bluetoothLE, .bluetoothHFP].contains($0.portType)
            })
          {
            monitor = false
            problem = String(localized: "Monitoring is off because headphones are unavailable.")
          }
          let engine = AVAudioEngine()
          let input = engine.inputNode
          let format = input.outputFormat(forBus: 0)
          guard format.sampleRate > 0, format.channelCount > 0 else {
            throw VoiceoverFailure.unavailable
          }
          let destination = try CreatorFiles.newFile(ext: "caf", stem: "Voiceover")
          pending = destination
          let file = try AVAudioFile(
            forWriting: destination, settings: format.settings, commonFormat: format.commonFormat,
            interleaved: format.isInterleaved)
          let writer = VoiceTakeWriter(file: file)
          engine.connect(input, to: engine.mainMixerNode, format: format)
          engine.mainMixerNode.outputVolume = monitor ? 0.5 : 0
          input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
            writer.accept(buffer)
          }
          self.writer = writer
          self.engine = engine
          engine.prepare()
          try engine.start()
          recording = true
          while recording {
            try await Task.sleep(for: .milliseconds(100))
            let reading = writer.read()
            elapsed = Double(reading.0) / format.sampleRate
            level = reading.1
            if reading.2 { throw VoiceoverFailure.write }
            if !engine.isRunning || elapsed >= limit - 0.15 {
              stop()
              return
            }
          }
        #else
          let file = try CreatorFiles.newFile(ext: "caf", stem: "Voiceover")
          recorder = session
          discardPending = false
          session.level = { [weak self] elapsed, level in
            self?.elapsed = elapsed
            self?.level = level
          }
          session.voice(
            to: file, monitor: monitor, limit: limit,
            started: { [weak self] in
              self?.countdown = nil
              self?.recording = true
            }
          ) { [self] result in
            countdown = nil
            recorder = nil
            recording = false
            saving = false
            level = 0
            if discardPending {
              try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            } else {
              do { url = try result.get() } catch {
                if MacRecorder.hasData(file) {
                  if let frames = try? AVAudioFile(forReading: file).length, frames > 0 {
                    url = file
                    problem = VoiceoverFailure.write.localizedDescription
                  } else {
                    // Leave partial bytes untouched if the file could not be finalized.
                    recoveredFile = file
                    problem = String(
                      localized:
                        "The interrupted voiceover could not be opened. Its file was kept for recovery."
                    )
                  }
                } else {
                  try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
                  problem = error.localizedDescription
                }
              }
            }
          }
        #endif
      } catch is CancellationError {
      } catch {
        guard !Task.isCancelled else { return }
        discard()
        problem = error.localizedDescription
      }
    }
  }

  func stop() {
    work?.cancel()
    work = nil
    #if os(macOS)
      if let recorder {
        if countdown != nil { discardPending = true }
        saving = true
        recorder.stop()
      }
    #else
      if let engine {
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
      }
      engine = nil
      let reading = writer?.read(close: true)
      writer = nil
      if usingSession {
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        try? session.setCategory(.playback, mode: .moviePlayback)
        usingSession = false
      }
      if let pending {
        if let reading, !reading.2, reading.0 > 0 {
          url = pending
        } else {
          try? FileManager.default.removeItem(at: pending.deletingLastPathComponent())
          problem = VoiceoverFailure.write.localizedDescription
        }
        self.pending = nil
      }
    #endif
    countdown = nil
    recording = false
    level = 0
    preview?.stop()
    preview = nil
    playing = false
  }
  func discard() {
    #if os(macOS)
      discardPending = true
    #endif
    stop()
    if let url { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    url = nil
    elapsed = 0
  }
  func play() {
    if playing {
      stop()
      return
    }
    guard let url else { return }
    do {
      #if os(iOS)
        try AVAudioSession.sharedInstance().prepareEditorPlayback()
      #endif
      let player = try AVAudioPlayer(contentsOf: url)
      guard player.play() else { throw VoiceoverFailure.unavailable }
      preview = player
      playing = true
      work = Task {
        while player.isPlaying {
          do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
        }
        playing = false
      }
    } catch { problem = error.localizedDescription }
  }
  func insert(_ studio: Studio, start: Int, done: @escaping () -> Void) {
    guard let url, !saving else { return }
    stop()
    saving = true
    let version = studio.revision
    let project = studio.projectID
    work = Task {
      defer { saving = false }
      do {
        let recording = try await MediaSource.open(url)
        try Task.checkCancellation()
        guard studio.projectID == project, studio.revision == version,
          studio.placeVoiceover(recording, at: start)
        else { throw VoiceoverFailure.project }
        self.url = nil
        done()
      } catch is CancellationError {} catch { problem = error.localizedDescription }
    }
  }
}

struct VoiceoverPanel: View {
  @ObservedObject var studio: Studio
  @StateObject private var take = Narration()
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var phase
  @State private var confirm = false
  var body: some View {
    Form {
      Section {
        LabeledContent(
          "Start at",
          value: stamp(Double(studio.playheadFrame) / studio.rate.fps, rate: studio.rate))
        Toggle("Monitor input through headphones", isOn: $take.monitor)
          .disabled(take.countdown != nil || take.recording || take.url != nil)
        Text("Wear headphones to avoid feedback. Monitoring starts with the recording.").font(
          .footnote
        ).foregroundStyle(.secondary)
      }
      Section {
        VStack(spacing: 16) {
          Image(systemName: take.recording ? "waveform" : "mic.fill").font(.title)
            .foregroundStyle(take.recording ? Color.orange : Color.secondary)
          Text(take.countdown.map { String($0) } ?? stamp(take.elapsed, rate: studio.rate))
            .font(.largeTitle.monospacedDigit()).accessibilityLabel(
              take.countdown == nil ? "Take duration" : "Recording countdown"
            )
            .accessibilityValue(
              take.countdown.map { String($0) } ?? stamp(take.elapsed, rate: studio.rate))
          let db = max(-60, 20 * log10(Double(max(0.00001, take.level))))
          ProgressView(value: min(1, max(0, (db + 60) / 60))).tint(db > -1 ? .orange : .mint)
            .accessibilityLabel("Microphone level").accessibilityValue("\(Int(db)) decibels")
          Text(take.level >= 0.99 ? "Peak · move back from the microphone" : "\(Int(db)) dBFS")
            .font(.footnote.monospacedDigit())
        }.frame(maxWidth: .infinity).padding(.vertical, 12)
        if take.countdown != nil || take.recording {
          Button(take.recording ? "Stop recording" : "Cancel countdown", systemImage: "stop.fill") {
            take.stop()
          }
          .keyboardShortcut(.space, modifiers: [])
        } else if take.url == nil {
          Button("Record after 3 seconds", systemImage: "record.circle") {
            take.record(
              limit: Double(studio.rate.frameLimit - studio.playheadFrame) / studio.rate.fps)
          }.disabled(!available || take.saving)
        } else {
          Button(
            take.playing ? "Stop listening" : "Listen to take",
            systemImage: take.playing ? "stop.fill" : "play.fill"
          ) { take.play() }.disabled(take.saving)
          Button("Add to new voiceover track", systemImage: "plus.circle") {
            take.insert(studio, start: studio.playheadFrame) { dismiss() }
          }.disabled(take.saving)
          Button("Discard and retake", role: .destructive) { confirm = true }.disabled(take.saving)
        }
        if let problem = take.problem { Text(problem).foregroundStyle(.orange) }
        #if os(macOS)
          if let file = take.recoveredFile {
            Button("Show interrupted take in Finder") {
              NSWorkspace.shared.activateFileViewerSelecting([file])
            }
          }
        #endif
      } footer: {
        if !available {
          Text(
            "Choose an imported project with space for a new track and at least one second left on the project clock."
          )
        } else {
          Text("Listen and add your take before leaving this panel. Unused takes are discarded.")
        }
      }
    }.formStyle(.grouped).navigationTitle("Voiceover")
      .confirmationDialog("Discard this take?", isPresented: $confirm) {
        Button("Discard and retake", role: .destructive) { take.discard() }
      }
      .onChange(of: phase) { _, new in if new == .background { take.stop() } }
      #if os(iOS)
        // Mac RecordingVoice observes configuration changes on its own engine.
        .onReceive(NotificationCenter.default.publisher(for: .AVAudioEngineConfigurationChange)) {
          _ in
          if take.recording { take.stop() }
        }
      #endif
      .onDisappear { take.discard() }
  }
  private var available: Bool {
    (studio.imported || studio.clips.isEmpty) && studio.editing.tracks.count < 32
      && studio.clips.count < 4096
      && studio.rate.frameLimit - studio.playheadFrame > Int(studio.rate.fps)
  }
}
