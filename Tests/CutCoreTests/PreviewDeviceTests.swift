#if os(macOS)
  import AVFoundation
  import Testing
  @testable import StudioApp

  @Test @MainActor func onlySoundtracksNeedAnOutput() throws {
    let video = AVMutableComposition()
    _ = try #require(
      video.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid))
    #expect(!PreviewOutput.needsOutput(AVPlayerItem(asset: video)))
    _ = try #require(
      video.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
    #expect(PreviewOutput.needsOutput(AVPlayerItem(asset: video)))

    let file = AVPlayerItem(url: URL(fileURLWithPath: "/Silent.mov"))
    #expect(!PreviewOutput.needsOutput(file, hasAudio: false))
    #expect(PreviewOutput.needsOutput(file))
  }

  @Test @MainActor func outputRecoveryRestoresPausedItemsAndRespectsResets() {
    let previews = PreviewConnections()
    let kept = AVPlayer()
    let reset = AVPlayer()
    let item = AVPlayerItem(asset: AVMutableComposition())
    previews.connect(kept, uid: nil)
    previews.connect(reset, uid: nil)
    kept.replaceCurrentItem(with: item)
    reset.replaceCurrentItem(with: AVPlayerItem(asset: AVMutableComposition()))
    previews.suspend()
    previews.suspend()
    #expect(previews.suspended)
    #expect(kept.currentItem == nil && reset.currentItem == nil)
    previews.disconnect(reset)
    previews.route(to: nil)
    #expect(!previews.suspended)
    #expect(kept.currentItem === item && kept.rate == 0)
    #expect(reset.currentItem == nil)
  }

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
