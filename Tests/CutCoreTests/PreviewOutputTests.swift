#if os(macOS)
  import AVFoundation
  import Testing

  @testable import StudioApp

  struct PreviewOutputTests {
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
