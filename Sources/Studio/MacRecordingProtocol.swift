#if os(macOS)
  import Foundation

  // Each connection owns one camera, screen or voice session. Only the
  // explicit authorization message may ask macOS for microphone access.
  enum MacRecording {
    // Only time the camera while it is free to deliver the next preview.
    // A busy editor may hold a frame for longer than the entire timeout.
    struct PreviewProgress {
      private(set) var receivedFrame = false
      private var waitingSince: ContinuousClock.Instant?

      mutating func sent() {
        receivedFrame = true
        waitingSince = nil
      }

      mutating func acknowledged(at time: ContinuousClock.Instant = .now) {
        waitingSince = time
      }

      func isStalled(at time: ContinuousClock.Instant = .now) -> Bool {
        guard let waitingSince else { return false }
        return waitingSince.duration(to: time) >= .seconds(6)
      }
    }

    /// Request 100 ms of frames per channel. A disabled input can report
    /// zero channels or a zero sample rate even when the output looks valid.
    static func voiceBufferSize(sampleRate: Double, channels: UInt32) -> UInt32? {
      guard channels > 0, sampleRate.isFinite, sampleRate > 0,
        let frames = UInt32(exactly: (sampleRate * 0.1).rounded()), frames > 0
      else { return nil }
      return frames
    }

    /// A running engine can stop delivering buffers. Count written frames
    /// so a silent microphone still counts as progress.
    struct VoiceProgress {
      private var frames: Int64 = 0
      private var lastProgress: ContinuousClock.Instant

      init(start: ContinuousClock.Instant = .now) { lastProgress = start }

      mutating func isStalled(frames: Int64, at now: ContinuousClock.Instant = .now) -> Bool {
        if frames > self.frames {
          self.frames = frames
          lastProgress = now
        }
        // Allow a slow input to negotiate its format before the first tap.
        return lastProgress.duration(to: now) >= .seconds(self.frames == 0 ? 10 : 3)
      }
    }

    /// CreatorFiles allocates an empty UUID directory for each recording.
    /// Rebuild the exact path from the trusted media root before inspecting
    /// it so aliases such as "other/../" cannot redirect the recorder.
    static func validateDestination(_ path: String, media: URL, ext: String) throws -> URL {
      guard !path.utf8.contains(0) else { throw CocoaError(.fileWriteNoPermission) }
      let candidate = URL(fileURLWithPath: path, isDirectory: false)
      guard let id = UUID(uuidString: candidate.deletingLastPathComponent().lastPathComponent)
      else { throw CocoaError(.fileWriteNoPermission) }
      let folder = media.appendingPathComponent(id.uuidString, isDirectory: true)
      let file = folder.appendingPathComponent(candidate.lastPathComponent, isDirectory: false)
      guard path == file.path, file.pathExtension == ext,
        try [media.deletingLastPathComponent(), media, folder].allSatisfy({ url in
          let props = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
          return props.isDirectory == true && props.isSymbolicLink == false
        }),
        try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty
      else { throw CocoaError(.fileWriteNoPermission) }
      return file
    }
  }
#endif
