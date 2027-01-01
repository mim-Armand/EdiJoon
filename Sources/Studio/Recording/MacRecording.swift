#if os(macOS)
  import AVFoundation

  enum MacRecording {
    typealias Completion = @MainActor (Result<URL, Error>) -> Void
    typealias AuthorizeMicrophone = @MainActor () async throws -> RecordingMicrophone?

    @MainActor protocol Camera: AnyObject {
      var previewLayer: AVCaptureVideoPreviewLayer { get }
      var progress: PreviewProgress { get }
      func prepare(camera: String) async throws
      func start(
        to url: URL, microphone: String?, started: @escaping @MainActor () -> Void,
        completion: @escaping Completion)
      func stop(close: Bool)
      func abort()
    }

    @MainActor protocol Screen: AnyObject {
      func start(
        to url: URL, display: UInt32, authorizeMicrophone: AuthorizeMicrophone,
        completion: @escaping Completion
      ) async throws
      func stop()
    }

    @MainActor protocol Voice: AnyObject {
      func start(
        to url: URL, monitor: Bool, limit: Double,
        level: @escaping @MainActor (Double, Float) -> Void, completion: @escaping Completion
      ) throws
      func stop()
    }

    // The capture queue tracks frames independently of the editor's UI.
    struct PreviewProgress {
      private var lastFrame: ContinuousClock.Instant?
      var receivedFrame: Bool { lastFrame != nil }

      mutating func received(at time: ContinuousClock.Instant = .now) {
        lastFrame = time
      }

      func isStalled(at time: ContinuousClock.Instant = .now) -> Bool {
        guard let lastFrame else { return false }
        return lastFrame.duration(to: time) >= .seconds(6)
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

  // Declare conformance here so the main-actor interface doesn't infer
  // isolation for the camera's capture and preview delegate queues.
  extension RecordingCamera: MacRecording.Camera {}
#endif
