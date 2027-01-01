#if os(macOS)
  import Testing

  @testable import StudioApp

  struct VoiceInputTests {
    @Test func disabledOrInvalidHardwareCannotInstallATap() {
      #expect(MacRecording.voiceBufferSize(sampleRate: 48_000, channels: 0) == nil)
      let invalidRates: [Double] = [0, -1, 1, .infinity, .nan, .greatestFiniteMagnitude]
      for rate in invalidRates {
        #expect(MacRecording.voiceBufferSize(sampleRate: rate, channels: 1) == nil)
      }
    }

    @Test func bufferSizeIsMeasuredInFramesRegardlessOfChannelCount() {
      for channels in [UInt32(1), 2, 8, 32] {
        #expect(MacRecording.voiceBufferSize(sampleRate: 44_100, channels: channels) == 4_410)
        #expect(MacRecording.voiceBufferSize(sampleRate: 96_000, channels: channels) == 9_600)
      }
    }

    @Test func aRunningEngineThatNeverDeliversFramesTimesOut() {
      let start = ContinuousClock.now
      var progress = MacRecording.VoiceProgress(start: start)
      let starting = progress.isStalled(frames: 0, at: start + .milliseconds(9_999))
      let stalled = progress.isStalled(frames: 0, at: start + .seconds(10))
      #expect(!starting)
      #expect(stalled)
    }

    @Test func evenSilentFramesExtendTheDeadlineUntilDeliveryStops() {
      let start = ContinuousClock.now
      var progress = MacRecording.VoiceProgress(start: start)
      for second in 1...10 {
        let stalled = progress.isStalled(
          frames: Int64(second) * 48_000, at: start + .seconds(second))
        #expect(!stalled)
      }
      let waiting = progress.isStalled(frames: 480_000, at: start + .seconds(12))
      let stalled = progress.isStalled(frames: 480_000, at: start + .seconds(13))
      #expect(!waiting)
      #expect(stalled)
    }
  }
#endif
