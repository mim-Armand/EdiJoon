#if os(macOS)
  import AVFoundation
  import Foundation
  import ScreenCaptureKit
  import Testing
  @testable import StudioApp

  // Exercise the editor's real take and cancellation logic without opening
  // capture devices or changing any system permissions.
  @MainActor private final class CameraDouble: MacRecording.Camera {
    lazy var previewLayer = AVCaptureVideoPreviewLayer(session: AVCaptureSession())
    var progress = MacRecording.PreviewProgress()
    var starts: [@MainActor () -> Void] = []
    var finishes: [MacRecording.Completion] = []
    var stops: [Bool] = []
    var microphones: [String?] = []

    func prepare(camera: String) async throws {
      if camera == "denied" { throw CocoaError(.fileReadNoPermission) }
      progress.received()
    }

    func start(
      to url: URL, microphone: String?, started: @escaping @MainActor () -> Void,
      completion: @escaping MacRecording.Completion
    ) {
      microphones.append(microphone)
      starts.append(started)
      finishes.append(completion)
    }

    func stop(close: Bool) { stops.append(close) }
    func abort() { Issue.record("Unexpected camera timeout") }
  }

  @MainActor private final class ScreenDouble: MacRecording.Screen {
    var microphone: String?
    var finish: (() -> Void)?

    func start(
      to url: URL, display: UInt32, authorizeMicrophone: MacRecording.AuthorizeMicrophone,
      completion: @escaping MacRecording.Completion
    ) async throws {
      microphone = try await authorizeMicrophone()?.deviceID
      if display == 44 {
        completion(.success(url))
      } else {
        finish = { completion(.success(url)) }
      }
    }

    func stop() { finish?() }
  }

  @MainActor private final class VoiceDouble: MacRecording.Voice {
    var update: (@MainActor (Double, Float) -> Void)?
    var finish: (() -> Void)?
    func start(
      to url: URL, monitor: Bool, limit: Double,
      level: @escaping @MainActor (Double, Float) -> Void,
      completion: @escaping MacRecording.Completion
    ) throws {
      guard limit > 0 else { throw CocoaError(.fileWriteUnknown) }
      #expect(monitor && limit == 10)
      update = level
      finish = { completion(.success(url)) }
    }
    func stop() { finish?() }
  }

  @MainActor private struct Session {
    let media: URL
    let camera = CameraDouble()
    let screen = ScreenDouble()
    let voice = VoiceDouble()

    func recorder() -> MacRecorder {
      MacRecorder(
        media: media, makeCamera: { camera }, makeScreen: { screen }, makeVoice: { voice })
    }

    func file(_ name: String) throws -> URL {
      let folder = media.appendingPathComponent(UUID().uuidString, isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      return folder.appendingPathComponent(name)
    }
  }

  @MainActor private func withRecorder(_ body: (MacRecorder, Session) async throws -> Void)
    async throws
  {
    let scratch =
      ProcessInfo.processInfo.environment["EDIJOON_SCRATCH"].map {
        URL(fileURLWithPath: $0, isDirectory: true)
      } ?? FileManager.default.temporaryDirectory
    let root = scratch.appendingPathComponent("Recorder-\(UUID())", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let session = Session(media: root.appendingPathComponent("Creator/Media", isDirectory: true))
    let recorder = session.recorder()
    defer { recorder.stop(close: true) }
    try await body(recorder, session)
  }

  @Suite(.timeLimit(.minutes(1))) @MainActor struct MacRecorderTests {
    @Test(arguments: [true, false])
    func deniedOrMissingDisplaySkipsMicrophoneAndAllowsRetry(denied: Bool) async throws {
      try await withRecorder { _, session in
        let screen = RecordingScreen { reply in
          if denied {
            let error = NSError(
              domain: SCStreamError.errorDomain, code: SCStreamError.Code.userDeclined.rawValue)
            reply(nil, error)
          } else {
            reply([], nil)
          }
        }
        var firstAttempt = true
        let recorder = MacRecorder(
          media: session.media,
          makeScreen: {
            if !firstAttempt { return session.screen }
            firstAttempt = false
            return screen
          })
        let file = try session.file("Screen.mp4")
        var requests = 0
        let authorize: MacRecording.AuthorizeMicrophone = {
          requests += 1
          return try await RecordingMicrophone.authorize(
            "selected", status: { .notDetermined }, request: { true })
        }
        do {
          try await recorder.screen(to: file, display: 44, authorizeMicrophone: authorize) { _ in
            Issue.record("Unexpected completion after failed display discovery")
          }
          Issue.record("Unexpected start without a display")
        } catch {
          if denied {
            #expect(
              error.localizedDescription
                == String(
                  localized:
                    "Allow EdiJoon in Privacy & Security → Screen & System Audio Recording, then reopen EdiJoon and try again."
                ))
          } else {
            #expect((error as? CocoaError)?.code == .fileReadUnknown)
          }
        }
        #expect(requests == 0)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        var result: Result<URL, Error>?
        try await recorder.screen(to: file, display: 44, authorizeMicrophone: authorize) {
          result = $0
        }
        #expect(requests == 1)
        #expect(session.screen.microphone == "selected")
        #expect(try result?.get() == file)
      }
    }

    @Test func dismissalStopsPendingScreenAccessBeforeItCanRecord() async throws {
      try await withRecorder { _, session in
        let waiting = AsyncStream<RecordingScreen.DiscoveryReply>.makeStream()
        let screen = RecordingScreen { reply in waiting.continuation.yield(reply) }
        let recorder = MacRecorder(media: session.media, makeScreen: { screen })
        let file = try session.file("Screen.mp4")
        let task = Task {
          try await recorder.screen(
            to: file, display: 43,
            authorizeMicrophone: {
              Issue.record("Requested microphone access before discovery finished")
              return nil
            }
          ) { _ in
            Issue.record("Unexpected take after dismissal")
          }
        }
        var replies = waiting.stream.makeAsyncIterator()
        let callback = await replies.next()
        let reply = try #require(callback)
        #expect(MacRecorder.isCapturing)
        // Fail promptly if cancellation ever starts waiting for discovery again.
        let fallback = Task {
          try await Task.sleep(for: .seconds(2))
          Issue.record("Cancellation waited for display discovery")
          reply(nil, CocoaError(.fileReadUnknown))
        }
        defer { fallback.cancel() }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        reply(nil, CocoaError(.fileReadUnknown))
        #expect(!FileManager.default.fileExists(atPath: file.path))
      }
    }

    @Test func previewAndSilentTakeFinishAfterClosingThePanel() async throws {
      try await withRecorder { recorder, session in
        try await recorder.prepare(camera: "preview")
        let url = try session.file("Camera.mov")
        var results: [Result<URL, Error>] = []
        recorder.start(
          to: url, microphone: nil, started: { Issue.record("Late start after stop") }
        ) { results.append($0) }
        recorder.stop(close: true)
        #expect(MacRecorder.isCapturing)
        #expect(session.camera.stops == [true])
        #expect(session.camera.microphones == [nil])
        try #require(session.camera.starts.count == 1 && session.camera.finishes.count == 1)
        session.camera.starts[0]()
        session.camera.finishes[0](.success(url))
        session.camera.finishes[0](.failure(CocoaError(.fileWriteUnknown)))
        #expect(try results.map { try $0.get() } == [url])
      }
    }

    @Test func lateCameraCallbacksDoNotAffectTheNextTake() async throws {
      try await withRecorder { recorder, session in
        try await recorder.prepare(camera: "preview")
        let first = try session.file("Camera.mov")
        let second = try session.file("Camera.mov")
        var results: [Result<URL, Error>] = []
        recorder.start(to: first, microphone: nil) { results.append($0) }
        recorder.stop()
        try #require(session.camera.finishes.count == 1)
        session.camera.finishes[0](.failure(CocoaError(.fileWriteUnknown)))
        recorder.start(to: second, microphone: nil) { results.append($0) }
        session.camera.finishes[0](.success(first))
        recorder.stop()
        try #require(session.camera.finishes.count == 2)
        session.camera.finishes[1](.success(second))
        try #require(results.count == 2)
        #expect(throws: CocoaError.self) { try results[0].get() }
        #expect(try results[1].get() == second)
      }
    }

    @Test func cameraPermissionFailureClosesThePreview() async throws {
      try await withRecorder { recorder, session in
        await #expect(throws: (any Error).self) { try await recorder.prepare(camera: "denied") }
        #expect(session.camera.stops == [true])
        let url = try session.file("Camera.mov")
        var result: Result<URL, Error>?
        recorder.start(to: url, microphone: nil) { result = $0 }
        #expect(throws: MacRecorder.Interrupted.self) { try result?.get() }
        #expect(session.camera.starts.isEmpty)
      }
    }

    @Test(arguments: [UInt32(42), 44])
    func screenPreservesTheSelectedInputEvenIfOutputFinishesDuringStartup(display: UInt32)
      async throws
    {
      try await withRecorder { recorder, session in
        let mic = try await RecordingMicrophone.authorize(
          "selected", status: { .authorized }, request: { false })
        let file = try session.file("Screen.mp4")
        var results: [Result<URL, Error>] = []
        try await recorder.screen(to: file, display: display, microphone: mic) { results.append($0) }
        recorder.stop()
        #expect(session.screen.microphone == "selected")
        #expect(try results.map { try $0.get() } == [file])
      }
    }

    @Test func voiceStartupFailureAllowsRetryAndStaleLevelsAreIgnored() async throws {
      try await withRecorder { recorder, session in
        var measured: [Double] = []
        recorder.level = { seconds, peak in
          #expect(peak == 0.75)
          measured.append(seconds)
        }
        let file = try session.file("Voiceover.caf")
        var results: [Result<URL, Error>] = []
        var started = 0
        for limit in [0.0, 10.0] {
          recorder.voice(
            to: file, monitor: true, limit: limit, started: { started += 1 }
          ) { results.append($0) }
        }
        session.voice.update?(0.5, 0.75)
        recorder.stop()
        session.voice.update?(1.5, 0.25)
        session.voice.finish?()
        #expect(started == 1)
        #expect(measured == [0.5])
        try #require(results.count == 2)
        #expect(throws: CocoaError.self) { try results[0].get() }
        #expect(try results[1].get() == file)
      }
    }

    @Test func occupiedDestinationIsRejectedBeforeStartingCapture() async throws {
      try await withRecorder { recorder, session in
        let file = try session.file("Screen.mp4")
        try Data([42]).write(to: file)
        await #expect(throws: CocoaError.self) {
          try await recorder.screen(to: file, display: 42, microphone: nil) { _ in
            Issue.record("Unexpected callback for occupied destination")
          }
        }
        #expect(session.screen.finish == nil)
        #expect(try Data(contentsOf: file) == Data([42]))
      }
    }

    @Test func stalledPreviewResetsOnlyOnARealFrame() {
      let now = ContinuousClock.now
      var preview = MacRecording.PreviewProgress()
      #expect(!preview.receivedFrame)
      preview.received(at: now)
      #expect(preview.receivedFrame)
      #expect(!preview.isStalled(at: now + .seconds(5)))
      #expect(preview.isStalled(at: now + .seconds(6)))
      preview.received(at: now + .seconds(10))
      #expect(!preview.isStalled(at: now + .seconds(15)))
    }
  }
#endif
