#if os(macOS)
  import AVFoundation
  import Accelerate
  import Synchronization

  // Keep the tap on the audio delivery queue. Only peak readings and elapsed
  // time cross back to the main actor, at most ten times a second.
  private final class VoiceTakeWriter: Sendable {
    private struct State {
      var file: AVAudioFile?
      var peak: Float = 0
      var frames: Int64 = 0
      var failed = false
    }
    private let storage: Mutex<State>
    init(file: AVAudioFile) { storage = Mutex(State(file: file)) }

    func install(on input: AVAudioInputNode, bufferSize: AVAudioFrameCount) {
      // The input is already connected to the mixer in its hardware format.
      input.installTap(onBus: 0, bufferSize: bufferSize, format: nil) { [self] buffer, _ in
        accept(buffer)
      }
    }

    private func accept(_ buffer: AVAudioPCMBuffer) {
      guard buffer.frameLength > 0 else { return }
      var peak: Float = 0
      if let channels = buffer.floatChannelData {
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

    func read(close: Bool = false) -> (frames: Int64, peak: Float, failed: Bool) {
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

  @MainActor final class RecordingVoice: MacRecording.Voice {
    private var engine: AVAudioEngine?
    private var writer: VoiceTakeWriter?
    private var sampling: Task<Void, Never>?
    private var configurationObserver: NSObjectProtocol?
    private var destination: URL?
    private var completion: (@MainActor (Result<URL, Error>) -> Void)?

    func start(
      to url: URL, monitor: Bool, limit: Double,
      level: @escaping @MainActor (Double, Float) -> Void,
      completion: @escaping @MainActor (Result<URL, Error>) -> Void
    ) throws {
      try Task.checkCancellation()
      guard engine == nil, limit.isFinite, limit > 0 else { throw CocoaError(.fileWriteUnknown) }
      guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
        throw CocoaError(.fileReadNoPermission)
      }
      let engine = AVAudioEngine()
      let input = engine.inputNode
      let hardware = input.inputFormat(forBus: 0)
      guard
        let bufferSize = MacRecording.voiceBufferSize(
          sampleRate: hardware.sampleRate, channels: hardware.channelCount)
      else { throw CocoaError(.fileReadUnknown) }
      // Input nodes cannot convert formats. Reject a route change between
      // these reads before connecting a stale format to the engine.
      let format = input.outputFormat(forBus: 0)
      guard format.sampleRate == hardware.sampleRate, format.channelCount == hardware.channelCount
      else { throw CocoaError(.fileReadUnknown) }
      let file = try AVAudioFile(
        forWriting: url, settings: format.settings, commonFormat: format.commonFormat,
        interleaved: format.isInterleaved)
      let writer = VoiceTakeWriter(file: file)
      engine.connect(input, to: engine.mainMixerNode, format: format)
      engine.mainMixerNode.outputVolume = monitor ? 0.5 : 0
      writer.install(on: input, bufferSize: bufferSize)
      self.writer = writer
      self.engine = engine
      destination = url
      engine.prepare()
      do {
        try engine.start()
      } catch {
        stop()
        throw error
      }
      self.completion = completion
      configurationObserver = NotificationCenter.default.addObserver(
        forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
      ) { [weak self] _ in
        Task { @MainActor in
          guard self?.writer === writer else { return }
          self?.stop(interrupted: true)
        }
      }
      sampling = Task { [weak self] in
        var progress = MacRecording.VoiceProgress()
        while !Task.isCancelled {
          do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
          guard let self, self.writer === writer else { return }
          let reading = writer.read()
          let elapsed = Double(reading.frames) / format.sampleRate
          level(elapsed, reading.peak)
          let interrupted =
            reading.failed || !engine.isRunning || progress.isStalled(frames: reading.frames)
          if interrupted || elapsed >= limit - 0.15 {
            self.stop(interrupted: interrupted)
            return
          }
        }
      }
    }

    func stop() { stop(interrupted: false) }

    private func stop(interrupted: Bool) {
      guard let engine, let writer, let destination else { return }
      sampling?.cancel()
      sampling = nil
      if let configurationObserver {
        NotificationCenter.default.removeObserver(configurationObserver)
        self.configurationObserver = nil
      }
      engine.stop()
      engine.inputNode.removeTap(onBus: 0)
      let reading = writer.read(close: true)
      let done = completion
      completion = nil
      self.engine = nil
      self.writer = nil
      self.destination = nil
      if !interrupted, !reading.failed, reading.frames > 0 {
        done?(.success(destination))
      } else {
        done?(.failure(CocoaError(.fileWriteUnknown)))
      }
    }
  }
#endif
