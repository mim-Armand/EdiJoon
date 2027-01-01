#if os(macOS)
  import AVFoundation
  import Testing

  @testable import StudioApp

  @MainActor struct MicrophoneIntentTests {
    @Test func onlyOptedInAndAuthorizedRecordersCanListMicrophones() {
      for enabled in [false, true] {
        for status in [AVAuthorizationStatus.notDetermined, .denied, .restricted, .authorized] {
          var discovered = false
          let choices = RecordingMicrophone.choices(
            enabled: enabled,
            status: {
              #expect(enabled)
              return status
            },
            discover: {
              discovered = true
              return ["usb": "USB mic"]
            })
          let expected = enabled && status == .authorized
          #expect(discovered == expected)
          #expect(choices == (expected ? ["usb": "USB mic"] : [:]))
        }
      }
    }

    @Test func silentTakeNeverChecksOrRequestsMicrophoneAccess() async throws {
      let input = try await RecordingMicrophone.authorize(
        nil,
        status: {
          Issue.record("Unexpected authorization lookup")
          return .notDetermined
        },
        request: {
          Issue.record("Unexpected microphone prompt")
          return true
        })
      #expect(input == nil)
    }

    @Test func recordingRequestsOnceAndKeepsTheDefaultDevice() async throws {
      var requests = 0
      let input = try await RecordingMicrophone.authorize(
        "", status: { .notDetermined },
        request: {
          requests += 1
          return true
        })
      #expect(requests == 1)
      #expect(input?.deviceID == "")
    }

    @Test func authorizedRecordingKeepsTheSelectedDeviceWithoutPrompting() async throws {
      let input = try await RecordingMicrophone.authorize(
        "external", status: { .authorized },
        request: {
          Issue.record("Access was already granted")
          return false
        })
      #expect(input?.deviceID == "external")
    }

    @Test func refusingAccessStopsTheTakeWithoutRetrying() async {
      for status in [AVAuthorizationStatus.denied, .restricted, .notDetermined] {
        var requests = 0
        await #expect(throws: (any Error).self) {
          try await RecordingMicrophone.authorize(
            "external", status: { status },
            request: {
              requests += 1
              return false
            })
        }
        #expect(requests == (status == .notDetermined ? 1 : 0))
      }
    }

    @Test func cancellingBeforeOrDuringPermissionCannotStartATake() async {
      for cancelFirst in [true, false] {
        let pending = Task { @MainActor in
          if cancelFirst { withUnsafeCurrentTask { $0?.cancel() } }
          return try await RecordingMicrophone.authorize(
            "", status: { .notDetermined },
            request: {
              #expect(!cancelFirst)
              withUnsafeCurrentTask { $0?.cancel() }
              return true
            })
        }
        await #expect(throws: CancellationError.self) { try await pending.value }
      }
    }
  }
#endif
