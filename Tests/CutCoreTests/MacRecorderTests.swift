#if os(macOS)
  import AVFoundation
  import Foundation
  import Testing
  @testable import StudioApp

  // Use the same ordered, bidirectional channel as the signed companion,
  // with no device access or system prompts.
  @MainActor private final class RecorderDouble {
    private var path: String?
    private var delayed = false
    let waiting = AsyncStream<Void>.makeStream()
    private var channel: RecorderChannel!

    func connect(_ peer: RecorderChannel) {
      channel = peer
      peer.start(receive: { [weak self] in self?.receive($0) }, disconnected: {})
    }

    private func receive(_ request: RecorderMessage) {
      switch request {
      case .inputs:
        channel.send(.started("Unrelated reply"))
        channel.send(.devices(AVAuthorizationStatus.authorized.rawValue, ["selected": "USB"]))
      case .prepare(let camera):
        channel.send(.prepared(camera == "preview" ? nil : "unavailable"))
      case .camera(let path, let microphone):
        #expect(microphone == nil)
        self.path = path
        channel.send(.started(nil))
      case .screen(let path, let display, let microphone):
        if display == 43 {
          delayed = true
          waiting.continuation.yield()
          return
        }
        #expect(display == 42 && microphone == "selected")
        self.path = path
        channel.send(.started(nil))
      case .voice(let path, let monitor, let limit):
        #expect(monitor && limit == 10)
        channel.send(.started(nil))
        channel.send(.meter(0.5, 0.75))
        channel.send(.finished("unrelated", "Wrong take"))
        channel.send(.finished(path, nil))
        channel.send(.finished(path, "Late callback"))
      case .stop(let close):
        if delayed {
          #expect(close)
          delayed = false
          channel.send(.started("Cancelled before capture"))
          return
        }
        guard let path else { return }
        if path.hasSuffix("interrupted.mov") {
          channel.close()
        } else {
          channel.send(.finished(path, nil))
        }
      default: Issue.record("Unexpected request from the recorder client")
      }
    }
  }

  @MainActor private func withRecorder(
    service: RecorderDouble? = nil, _ body: (MacRecorder) async throws -> Void
  ) async rethrows {
    let service = service ?? RecorderDouble()
    var sockets: [Int32] = [-1, -1]
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else {
      Issue.record("Failed to open local test sockets")
      return
    }
    let peer = RecorderChannel(fd: sockets[0])
    service.connect(peer)
    defer {
      peer.close()
      withExtendedLifetime(service) {}
    }
    try await body(MacRecorder(channel: RecorderChannel(fd: sockets[1])))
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
    @Test func authorizedSessionsNeverSendAnAccessRequest() async throws {
      for selection in ["", "selected", "selected"] {
        try await withRecorder { recorder in
          let input = try await RecordingMicrophone.authorize(selection, using: recorder)
          #expect(input?.deviceID == selection)
        }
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
        let mic = try await RecordingMicrophone.authorize("selected", using: recorder)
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
