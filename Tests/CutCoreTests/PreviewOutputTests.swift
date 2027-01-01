#if os(macOS)
  import AVFoundation
  import Testing

  @testable import StudioApp

  struct PreviewOutputTests {
    let speakers = PreviewRoute.Device(id: "out", name: "Speakers")
    let headphones = PreviewRoute.Device(id: "cable", name: "Headphones")

    @Test func outputOnlyDefaultIsUsedWithoutChangingDevices() {
      let route = PreviewRoute(
        devices: [speakers, headphones], system: headphones.id, choice: speakers.id,
        permission: .notDetermined)
      #expect(route.uid == headphones.id && route.followsSystem && !route.muted)
    }

    @Test func duplexDefaultRequiresAChoiceBeforeSendingSoundToSpeakers() {
      for choice in [nil, "duplex", "unplugged"] {
        let route = PreviewRoute(
          devices: [speakers], system: "duplex", choice: choice, permission: .notDetermined)
        #expect(route.uid == speakers.id && route.muted)
        #expect(!route.followsSystem && route.selected == nil)
      }
      let chosen = PreviewRoute(
        devices: [speakers, headphones], system: "duplex", choice: headphones.id,
        permission: .notDetermined)
      #expect(chosen.uid == headphones.id && !chosen.muted)
      let disconnected = PreviewRoute(
        devices: [speakers], system: "duplex", choice: chosen.selected,
        permission: .notDetermined)
      #expect(disconnected.muted)
    }

    @Test func unknownHardwareNeverFallsBackToAnUnverifiedDevice() {
      for system in [nil, "duplex"] {
        let route = PreviewRoute(
          devices: [], system: system, choice: speakers.id, permission: .notDetermined)
        #expect(route.uid == nil && route.muted && !route.followsSystem)
      }
    }

    @Test @MainActor func silentCutsDoNotRequirePlaybackHardware() async throws {
      let route = PreviewRoute(
        devices: [], system: "duplex", choice: nil, permission: .notDetermined)
      #expect(route.muted && route.uid == nil)
      let movie = try await MediaFixtures.movie()
      let cut = AVMutableComposition()
      try await cut.insertTimeRange(
        CMTimeRange(start: .zero, duration: try await movie.asset.load(.duration)), of: movie.asset,
        at: .zero)
      for track in cut.tracks where track.mediaType == .audio { cut.removeTrack(track) }
      let item = AVPlayerItem(asset: cut)
      #expect(!PreviewOutput.needsOutput(item))
      let player = try PreviewOutput.player(for: item)
      #expect(player.currentItem === item && player.audioOutputDeviceUniqueID == nil)
      let source = AVPlayerItem(asset: movie.asset)
      #expect(!PreviewOutput.needsOutput(source, hasAudio: false))
      #expect(PreviewOutput.needsOutput(source))
      let sound = try await MediaFixtures.audio()
      try await cut.insertTimeRange(
        CMTimeRange(start: .zero, duration: try await sound.asset.load(.duration)), of: sound.asset,
        at: .zero)
      #expect(PreviewOutput.needsOutput(AVPlayerItem(asset: cut)))
    }

    @Test func previewSelectionDoesNotAuthorizeTheSystemMixer() throws {
      let preview = PreviewRoute(
        devices: [speakers], system: "duplex", choice: speakers.id, permission: .notDetermined)
      #expect(!preview.muted)
      #expect(throws: AudioProcessingUnavailable.self) { try preview.checkProcessing() }
      for permission in [AVAuthorizationStatus.denied, .restricted, .authorized, .notDetermined] {
        let route = PreviewRoute(
          devices: [speakers], system: permission == .notDetermined ? speakers.id : "duplex",
          choice: nil, permission: permission)
        try route.checkProcessing()
      }
    }

    @Test func settledPermissionKeepsSystemSoundWithoutAnAdditionalPrompt() {
      for permission in [AVAuthorizationStatus.denied, .restricted, .authorized] {
        let route = PreviewRoute(
          devices: [], system: "duplex", choice: nil, permission: permission)
        #expect(route.followsSystem && !route.muted)
      }
    }

    @Test @MainActor func importingAndRevisingTheTimelineDoesNotAttachAnAudioDevice() async throws {
      let player = MediaPlayback()
      let studio = Studio(motion: true, independent: true)
      try studio.importMedia([try await MediaFixtures.audio()])
      await player.prepare(studio) { nil }
      #expect(player.hasPreparedMedia && player.player.currentItem == nil)
      try studio.importMedia([try await MediaFixtures.movie()])
      await player.prepare(studio) { nil }
      #expect(player.hasPreparedMedia && player.player.currentItem == nil)
      #expect(player.canvas != nil)
      player.reset()
      #expect(!player.hasPreparedMedia && player.player.currentItem == nil)
    }
  }
#endif
