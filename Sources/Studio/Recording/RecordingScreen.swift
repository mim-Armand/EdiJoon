#if os(macOS)
  import AVFoundation
  @preconcurrency import ScreenCaptureKit

  @MainActor final class RecordingScreen: NSObject, MacRecording.Screen {
    struct DisplayUnavailable: LocalizedError {
      var errorDescription: String? {
        String(
          localized:
            "The selected display is unavailable. Unlock your Mac or choose another display and try again."
        )
      }
    }

    typealias DiscoveryReply = @MainActor ([SCDisplay]?, Error?) -> Void
    private let discover: (@escaping DiscoveryReply) -> Void
    private var discovering: DiscoveryReply?
    private var destination: URL?
    private var stream: SCStream?
    private var output: SCRecordingOutput?
    private var stopRequested = false
    private var stoppedBySystem = false
    private var stopError: Error?
    private var finalization: Task<Void, Never>?
    private var starting: CheckedContinuation<Void, Error>?
    private var completion: (@MainActor (Result<URL, Error>) -> Void)?

    init(
      discover: @escaping (@escaping DiscoveryReply) -> Void = { reply in
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) {
          content, error in
          Task { @MainActor in reply(content?.displays, error) }
        }
      }
    ) {
      self.discover = discover
    }

    // ScreenCaptureKit can't cancel discovery. Give each request its own
    // reply so Stop can release the editor and any late callback is harmless.
    private func shareableDisplays() async throws -> [SCDisplay] {
      defer { discovering = nil }
      return try await withCheckedThrowingContinuation { continuation in
        var pending: CheckedContinuation<[SCDisplay], Error>? = continuation
        let reply: DiscoveryReply = { displays, error in
          guard let current = pending else { return }
          pending = nil
          if let error {
            current.resume(throwing: error)
          } else if let displays {
            current.resume(returning: displays)
          } else {
            current.resume(throwing: DisplayUnavailable())
          }
        }
        discovering = reply
        discover(reply)
      }
    }

    func start(
      to url: URL, display: UInt32, authorizeMicrophone: MacRecording.AuthorizeMicrophone,
      completion: @escaping @MainActor (Result<URL, Error>) -> Void
    ) async throws {
      guard destination == nil else { throw CocoaError(.fileWriteUnknown) }
      destination = url
      do {
        try Task.checkCancellation()
        let displays = try await shareableDisplays()
        try Task.checkCancellation()
        guard !stopRequested else { throw CancellationError() }
        guard let target = displays.first(where: { $0.displayID == display }) else {
          throw DisplayUnavailable()
        }
        // Ask about audio only after screen access and the selected display
        // are confirmed. Stop can arrive while the permission sheet is up.
        let microphone = try await authorizeMicrophone()?.deviceID
        try Task.checkCancellation()
        guard !stopRequested else { throw CancellationError() }
        let filter = SCContentFilter(display: target, excludingWindows: [])
        let config = SCStreamConfiguration()
        let scale = min(
          Double(filter.pointPixelScale), 3840 / Double(max(1, max(target.width, target.height))))
        config.width = max(2, Int(Double(target.width) * scale / 2) * 2)
        config.height = max(2, Int(Double(target.height) * scale / 2) * 2)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.capturesAudio = false
        config.captureMicrophone = false
        if let microphone {
          guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw CocoaError(.fileReadNoPermission)
          }
          if !microphone.isEmpty {
            guard AVCaptureDevice(uniqueID: microphone)?.hasMediaType(.audio) == true else {
              throw CocoaError(.fileReadUnknown)
            }
            config.microphoneCaptureDeviceID = microphone
          }
          config.captureMicrophone = true
        }
        let source = SCStream(filter: filter, configuration: config, delegate: self)
        let settings = SCRecordingOutputConfiguration()
        guard settings.availableOutputFileTypes.contains(.mp4) else {
          throw CocoaError(.featureUnsupported)
        }
        settings.outputFileType = .mp4
        settings.outputURL = url
        let output = SCRecordingOutput(configuration: settings, delegate: self)
        try source.addRecordingOutput(output)
        self.output = output
        stream = source
        try Task.checkCancellation()
        self.completion = completion
        // A terminal output callback can arrive before the stream's start
        // reply. Either path can settle the pending request, exactly once.
        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
          starting = reply
          source.startCapture { [weak self, weak source] error in
            Task { @MainActor in
              guard let source else { return }
              guard let self, self.stream === source else {
                if error == nil { try? await source.stopCapture() }
                return
              }
              guard let starting = self.starting else { return }
              if let error {
                self.finish(.failure(self.stopError ?? error))
                return
              }
              self.starting = nil
              starting.resume()
              if self.stopRequested { self.stopCapture() }
            }
          }
        }
        if Task.isCancelled, stream === source { stop() }
      } catch {
        if destination == url { reset() }
        throw error
      }
    }

    func stop() {
      guard destination != nil, !stopRequested else { return }
      stopRequested = true
      if let discovering {
        discovering(nil, CancellationError())
        return
      }
      waitForOutput()
      // A request during startCapture must wait for the stream to be running.
      if starting == nil { stopCapture() }
    }

    private func stopCapture() {
      guard let stream, !stoppedBySystem else { return }
      stream.stopCapture { [weak self, weak stream] error in
        Task { @MainActor in
          guard let self, let stream, self.stream === stream, let error else { return }
          self.stopError = self.stopError ?? error
        }
      }
    }

    // Stopping the stream and closing the MP4 are separate operations. Give
    // the file delegate time to finish even if stopping the stream failed.
    private func waitForOutput() {
      guard let stream, finalization == nil else { return }
      finalization = Task { [weak self, weak stream] in
        do { try await Task.sleep(for: .seconds(25)) } catch { return }
        guard let self, let stream, self.stream === stream else { return }
        if !self.stoppedBySystem { Task { try? await stream.stopCapture() } }
        self.finish(.failure(self.stopError ?? CocoaError(.fileWriteUnknown)))
      }
    }

    private func finish(_ result: Result<URL, Error>) {
      guard let completion else { return }
      let pending = starting
      reset()
      if let pending, case .failure(let error) = result {
        pending.resume(throwing: error)
        return
      }
      pending?.resume()
      completion(result)
    }

    private func reset() {
      finalization?.cancel()
      finalization = nil
      stopError = nil
      starting = nil
      stream = nil
      output = nil
      destination = nil
      stopRequested = false
      stoppedBySystem = false
      completion = nil
    }
  }

  extension RecordingScreen: SCStreamDelegate, SCRecordingOutputDelegate {
    nonisolated func recordingOutputDidFinishRecording(_ output: SCRecordingOutput) {
      Task { @MainActor in
        guard self.output === output, let destination else { return }
        finish(.success(destination))
      }
    }

    nonisolated func recordingOutput(_ output: SCRecordingOutput, didFailWithError error: Error) {
      Task { @MainActor in
        guard self.output === output else { return }
        let active = stopRequested ? nil : stream
        finish(.failure(error))
        try? await active?.stopCapture()
      }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
      Task { @MainActor in
        guard self.stream === stream else { return }
        stoppedBySystem = true
        stopRequested = true
        // A menu bar stop is normal. Preserve other stream errors if the
        // recording output never reports a definitive success or failure.
        if (error as? SCStreamError)?.code != .userStopped { stopError = error }
        waitForOutput()
      }
    }
  }
#endif
