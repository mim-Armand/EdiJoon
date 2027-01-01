import AVFoundation
import ScreenCaptureKit

@MainActor final class RecordingScreen: NSObject {
  private var destination: URL?
  private var stream: SCStream?
  private var output: SCRecordingOutput?
  private var stopRequested = false
  private var stoppedBySystem = false
  private var completion: (@MainActor (Result<URL, Error>) -> Void)?
  private var earlyResult: Result<URL, Error>?

  func start(
    to url: URL, display: UInt32, microphone: String?,
    completion: @escaping @MainActor (Result<URL, Error>) -> Void
  ) async throws {
    guard destination == nil else { throw CocoaError(.fileWriteUnknown) }
    destination = url
    do {
      try Task.checkCancellation()
      let content = try await SCShareableContent.excludingDesktopWindows(
        false, onScreenWindowsOnly: true)
      try Task.checkCancellation()
      guard !stopRequested else { throw CancellationError() }
      guard let target = content.displays.first(where: { $0.displayID == display }) else {
        throw CocoaError(.fileReadUnknown)
      }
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
      try await source.startCapture()
      // The output can fail to open even though the stream started. In
      // that case the caller should receive a single failed start reply.
      if case .failure(let error) = earlyResult {
        try? await source.stopCapture()
        throw error
      }
      self.completion = completion
      if let earlyResult {
        finish(earlyResult)
      } else if stopRequested || Task.isCancelled {
        stopCapture()
      }
    } catch {
      reset()
      throw error
    }
  }

  func stop() {
    guard destination != nil, !stopRequested else { return }
    stopRequested = true
    // A request during startCapture must wait for the stream to be running.
    if completion != nil { stopCapture() }
  }

  private func stopCapture() {
    guard let stream, !stoppedBySystem else { return }
    stopRequested = true
    Task {
      do {
        try await stream.stopCapture()
        // The output delegate signals when the MP4 has finished writing.
      } catch {
        if self.stream === stream && !stoppedBySystem { finish(.failure(error)) }
      }
    }
  }

  private func finish(_ result: Result<URL, Error>) {
    // A delegate can fail before startCapture returns. Report that failure
    // just once, even if startCapture itself also throws.
    guard let completion else {
      if earlyResult == nil { earlyResult = result }
      return
    }
    reset()
    completion(result)
  }

  private func reset() {
    stream = nil
    output = nil
    destination = nil
    stopRequested = false
    stoppedBySystem = false
    completion = nil
    earlyResult = nil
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
      let active = completion == nil ? nil : stream
      finish(.failure(error))
      try? await active?.stopCapture()
    }
  }

  nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
    // Stopping from the menu bar is a normal finish. The MP4 can still
    // be flushing, so wait for the recording output delegate.
    Task { @MainActor in
      guard self.stream === stream else { return }
      if (error as? SCStreamError)?.code == .userStopped {
        stoppedBySystem = true
        stopRequested = true
      } else {
        finish(.failure(error))
      }
    }
  }
}
