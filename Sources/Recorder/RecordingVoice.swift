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

  func install(on input: AVAudioInputNode, format: AVAudioFormat) {
    // The input is already connected to the mixer in its hardware format.
    let frames = AVAudioFrameCount((format.sampleRate * 0.1).rounded())
    input.installTap(onBus: 0, bufferSize: frames, format: nil) { [self] buffer, _ in
      accept(buffer)
    }
  }

  private func accept(_ buffer: AVAudioPCMBuffer) {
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

@MainActor final class RecordingVoice {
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
    let format = input.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0 else { throw CocoaError(.fileReadUnknown) }
    let file = try AVAudioFile(
      forWriting: url, settings: format.settings, commonFormat: format.commonFormat,
      interleaved: format.isInterleaved)
    let writer = VoiceTakeWriter(file: file)
    engine.connect(input, to: engine.mainMixerNode, format: format)
    engine.mainMixerNode.outputVolume = monitor ? 0.5 : 0
    writer.install(on: input, format: format)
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
      while !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        guard let self, self.writer === writer else { return }
        let reading = writer.read()
        let elapsed = Double(reading.frames) / format.sampleRate
        level(elapsed, reading.peak)
        if reading.failed || !engine.isRunning || elapsed >= limit - 0.15 {
          self.stop(interrupted: !engine.isRunning || reading.failed)
          return
        }
      }
    }
  }

  func stop(interrupted: Bool = false) {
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
