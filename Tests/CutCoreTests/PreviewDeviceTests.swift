#if os(macOS)
  import AVFoundation
  import Testing
  @testable import StudioApp

  @Test func undecidedAudioAccessUsesFilesForDuplexAndUnknownDevices() throws {
    let duplex = PreviewDevice(id: 1, uid: "test-duplex", hasInputs: true)
    let speakers = PreviewDevice(id: 2, uid: "test-output", hasInputs: false)
    #expect(PreviewOutput.requiresOfflineAudio(status: .notDetermined) { duplex })
    #expect(
      PreviewOutput.requiresOfflineAudio(status: .notDetermined) {
        throw PreviewDevice.Unavailable()
      })
    #expect(!PreviewOutput.requiresOfflineAudio(status: .notDetermined) { speakers })
    let route = try PlaybackDevice(speakers)
    #expect(route.uid == speakers.uid)
  }

  @Test func decidedMicrophoneAccessDoesNotRequireHardwareDiscoveryForProcessing() {
    for status: AVAuthorizationStatus in [.authorized, .denied, .restricted] {
      let needsFiles = PreviewOutput.requiresOfflineAudio(status: status) {
        Issue.record("Processing should not have queried the audio device")
        throw PreviewDevice.Unavailable()
      }
      #expect(!needsFiles)
    }
  }
#endif
