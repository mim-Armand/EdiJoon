#if os(macOS)
  import AVFoundation
  import Foundation
  import Testing
  @testable import StudioApp

  // Exercise the real NSXPCInterface and state changes without accessing any
  // recording device. Each test gets an anonymous, in-process listener.
  private final class RecorderDouble: NSObject, NSXPCListenerDelegate, RecorderCommands {
    private weak var connection: NSXPCConnection?
    private var path: String?
    private var delayedStart: ((String?) -> Void)?
    let waiting = AsyncStream<Void>.makeStream()
    private var events: RecorderEvents? { connection?.remoteObjectProxy as? RecorderEvents }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection client: NSXPCConnection)
      -> Bool
    {
      connection = client
      client.exportedInterface = NSXPCInterface(with: RecorderCommands.self)
      client.remoteObjectInterface = NSXPCInterface(with: RecorderEvents.self)
      client.exportedObject = self
      client.resume()
      return true
    }

    func inputs(reply: @escaping (Int, [String: String]) -> Void) {
      reply(AVAuthorizationStatus.authorized.rawValue, ["selected": "USB"])
    }
    func microphoneAccess(reply: @escaping (Bool) -> Void) {
      Issue.record("The preview or transport requested a microphone")
      reply(false)
    }

    func prepare(camera: String, reply: @escaping (String?) -> Void) {
      reply(camera == "preview" ? nil : "unavailable")
    }

    func recordCamera(to path: String, microphone: String?, reply: @escaping (String?) -> Void) {
      guard microphone == nil else {
        reply("Unexpected microphone")
        return
      }
      self.path = path
      reply(nil)
    }

    func recordScreen(
      to path: String, display: UInt32, microphone: String?, reply: @escaping (String?) -> Void
    ) {
      if display == 43 {
        delayedStart = reply
        waiting.continuation.yield()
        return
      }
      guard display == 42, microphone == "selected" else {
        reply("Wrong input")
        return
      }
      self.path = path
      reply(nil)
    }

    func recordVoice(
      to path: String, monitor: Bool, limit: Double, reply: @escaping (String?) -> Void
    ) {
      guard monitor, limit == 10 else {
        reply("Wrong recording settings")
        return
      }
      reply(nil)
      events?.meter(0.5, peak: 0.75)
      events?.finished("unrelated", problem: "Wrong take")
      events?.finished(path, problem: nil)
      events?.finished(path, problem: "Late callback")
    }

    func stop(close: Bool) {
      if let delayedStart {
        #expect(close)
        self.delayedStart = nil
        delayedStart("Cancelled before capture")
        return
      }
      guard let path else { return }
      if path.hasSuffix("interrupted.mov") {
        connection?.invalidate()
      } else {
        events?.finished(path, problem: nil)
      }
    }
  }

  @MainActor private func withRecorder(
    service: RecorderDouble = RecorderDouble(), _ body: (MacRecorder) async throws -> Void
  ) async rethrows {
    let listener = NSXPCListener.anonymous()
    listener.delegate = service
    listener.resume()
    defer {
      listener.invalidate()
      withExtendedLifetime(service) {}
    }
    let recorder = MacRecorder(connection: NSXPCConnection(listenerEndpoint: listener.endpoint))
    try await body(recorder)
  }

  @Suite(.timeLimit(.minutes(1))) @MainActor struct MacRecorderTests {
    @Test func dismissalStopsPendingScreenAccessBeforeItCanRecord() async {
      let service = RecorderDouble()
      await withRecorder(service: service) { recorder in
        let task = Task {
          try await recorder.screen(
            to: URL(fileURLWithPath: "/test/never.mp4"), display: 43, microphone: nil
          ) { _ in
            Issue.record("Unexpected take after dismissal")
          }
        }
        for await _ in service.waiting.stream { break }
        task.cancel()
        switch await task.result {
        case .success: Issue.record("Cancelled screen capture started")
        case .failure(let error): #expect(error.localizedDescription == "Cancelled before capture")
        }
      }
    }

    @Test func devicesAndPermissionAreQueriedInTheRecorder() async throws {
      try await withRecorder { recorder in
        let inputs = try await recorder.inputs()
        #expect(inputs.status == .authorized && inputs.devices == ["selected": "USB"])
      }
    }
    @Test func previewAndSilentTakeDoNotRequestAccess() async throws {
      try await withRecorder { recorder in
        try await recorder.prepare(camera: "preview")
        let url = URL(fileURLWithPath: "/test/camera.mov")
        let result: URL = try await withCheckedThrowingContinuation { done in
          recorder.start(to: url, microphone: nil) { done.resume(with: $0) }
          recorder.stop(close: true)
        }
        #expect(result == url)
      }
    }

    @Test func invalidationFinishesTakeWithAnError() async throws {
      try await withRecorder { recorder in
        try await recorder.prepare(camera: "preview")
        let result: Result<URL, Error> = await withCheckedContinuation { done in
          recorder.start(to: URL(fileURLWithPath: "/test/interrupted.mov"), microphone: nil) {
            done.resume(returning: $0)
          }
          recorder.stop()
        }
        #expect(throws: (any Error).self) { try result.get() }
      }
    }

    @Test func screenRecordingPreservesTheOptedInDevice() async throws {
      try await withRecorder { recorder in
        let mic = try await RecordingMicrophone.authorize("selected", status: { .authorized })
        let url = URL(fileURLWithPath: "/test/screen.mp4")
        let (stream, continuation) = AsyncStream<Result<URL, Error>>.makeStream()
        try await recorder.screen(to: url, display: 42, microphone: mic) {
          continuation.yield($0)
          continuation.finish()
        }
        recorder.stop()
        var results: [URL] = []
        for await result in stream { results.append(try result.get()) }
        #expect(results == [url])
      }
    }

    @Test func voiceLevelsAndCompletionBelongToOneTake() async throws {
      try await withRecorder { recorder in
        var measured = false
        recorder.level = { seconds, peak in measured = seconds == 0.5 && peak == 0.75 }
        let url = URL(fileURLWithPath: "/test/take.caf")
        let result: URL = try await withCheckedThrowingContinuation { done in
          recorder.voice(to: url, monitor: true, limit: 10) { done.resume(with: $0) }
        }
        #expect(measured)
        #expect(result == url)
      }
    }
  }
#endif
