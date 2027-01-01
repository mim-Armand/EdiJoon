#if os(macOS)
  import AVFoundation
  import Synchronization

  /// Owns a single camera preview and any successive movie takes. Only the
  /// session queue changes the capture graph, including during shutdown.
  final class RecordingCamera: NSObject, @unchecked Sendable {
    private let queue = DispatchQueue(label: "EdiJoon.camera", qos: .userInitiated)
    private let session: AVCaptureSession
    private let movie = AVCaptureMovieFileOutput()
    private let preview = AVCaptureVideoDataOutput()
    private var coordinator: AVCaptureDevice.RotationCoordinator?
    private var previewRotation: NSKeyValueObservation?
    private var audioInput: AVCaptureDeviceInput?
    private var started: (@MainActor () -> Void)?
    private var completion: MacRecording.Completion?
    private var stopRequested = false
    private var closed = false

    // AVFoundation renders directly into the layer. The data output only
    // checks for live video, without retaining or converting any frames.
    let previewLayer: AVCaptureVideoPreviewLayer
    private let previewQueue = DispatchQueue(label: "EdiJoon.camera.preview", qos: .userInitiated)
    private let frames = Mutex(MacRecording.PreviewProgress())
    var progress: MacRecording.PreviewProgress { frames.withLock { $0 } }

    override init() {
      let session = AVCaptureSession()
      self.session = session
      previewLayer = AVCaptureVideoPreviewLayer(session: session)
      super.init()
      previewLayer.videoGravity = .resizeAspect
    }

    func prepare(camera: String) async throws {
      try Task.checkCancellation()
      guard await AVCaptureDevice.requestAccess(for: .video) else {
        throw CocoaError(.fileReadNoPermission)
      }
      try Task.checkCancellation()
      try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
        queue.async { [self] in
          do {
            guard !closed, session.inputs.isEmpty,
              let device = AVCaptureDevice(uniqueID: camera), device.hasMediaType(.video),
              !device.hasMediaType(.audio), !device.hasMediaType(.muxed)
            else { throw CocoaError(.featureUnsupported) }
            try configure(device)
            try configurePreview(device)
            session.startRunning()
            guard session.isRunning else { throw CocoaError(.featureUnsupported) }
            done.resume()
          } catch { done.resume(throwing: error) }
        }
      }
      if Task.isCancelled {
        stop(close: true)
        throw CancellationError()
      }
    }

    private func configure(_ device: AVCaptureDevice) throws {
      // Constructing an input can itself request permission. The device has
      // already been checked for audio ports before we get here.
      let video = try AVCaptureDeviceInput(device: device)
      session.beginConfiguration()
      defer { session.commitConfiguration() }
      if session.canSetSessionPreset(.high) { session.sessionPreset = .high }
      guard session.canAddInput(video) else { throw CocoaError(.featureUnsupported) }
      session.addInput(video)
      guard session.canAddOutput(movie) else { throw CocoaError(.featureUnsupported) }
      session.addOutput(movie)
      guard session.canAddOutput(preview) else { throw CocoaError(.featureUnsupported) }
      session.addOutput(preview)
      let nv12 = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
      if preview.availableVideoPixelFormatTypes.contains(nv12) {
        preview.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: nv12]
      }
      preview.alwaysDiscardsLateVideoFrames = true
      preview.setSampleBufferDelegate(self, queue: previewQueue)
    }

    private func configurePreview(_ device: AVCaptureDevice) throws {
      let rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
      coordinator = rotation
      guard let link = previewLayer.connection, link.isEnabled else {
        throw CocoaError(.featureUnsupported)
      }
      // The preview angle updates as the layer joins the view hierarchy
      // and can differ from the movie output's capture angle.
      previewRotation = rotation.observe(
        \.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]
      ) { [weak link] _, change in
        guard let angle = change.newValue else { return }
        DispatchQueue.main.async {
          guard let link, link.isVideoRotationAngleSupported(angle) else { return }
          link.videoRotationAngle = angle
        }
      }
    }

    private func attachMicrophone(_ id: String) throws {
      guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
        throw CocoaError(.fileReadNoPermission)
      }
      let device = id.isEmpty ? AVCaptureDevice.default(for: .audio) : AVCaptureDevice(uniqueID: id)
      guard let device, device.hasMediaType(.audio), !device.hasMediaType(.video) else {
        throw CocoaError(.featureUnsupported)
      }
      let input = try AVCaptureDeviceInput(device: device)
      guard session.canAddInput(input) else { throw CocoaError(.featureUnsupported) }
      session.beginConfiguration()
      session.addInput(input)
      audioInput = input
      session.commitConfiguration()
      guard movie.connection(with: .audio)?.isEnabled == true else {
        throw CocoaError(.featureUnsupported)
      }
    }

    private func detachMicrophone() {
      guard let audioInput else { return }
      session.beginConfiguration()
      session.removeInput(audioInput)
      self.audioInput = nil
      session.commitConfiguration()
    }

    func start(
      to url: URL, microphone: String?, started: @escaping @MainActor () -> Void,
      completion: @escaping MacRecording.Completion
    ) {
      queue.async { [self] in
        guard !closed, session.isRunning, self.completion == nil, !movie.isRecording,
          url.isFileURL
        else {
          Task { @MainActor in completion(.failure(CocoaError(.featureUnsupported))) }
          return
        }
        do {
          if let microphone { try attachMicrophone(microphone) }
          guard session.isRunning, let video = movie.connection(with: .video), video.isEnabled else {
            throw CocoaError(.featureUnsupported)
          }
          if let angle = coordinator?.videoRotationAngleForHorizonLevelCapture,
            video.isVideoRotationAngleSupported(angle)
          {
            video.videoRotationAngle = angle
          }
          stopRequested = false
          self.started = started
          self.completion = completion
          movie.startRecording(to: url, recordingDelegate: self)
        } catch {
          detachMicrophone()
          Task { @MainActor in completion(.failure(error)) }
        }
      }
    }

    func stop(close: Bool) {
      queue.async { [self] in
        stopRequested = true
        if movie.isRecording { movie.stopRecording() }
        if close {
          closed = true
          preview.setSampleBufferDelegate(nil, queue: nil)
          // Leave capture connections in place until the file is finalized.
          if completion == nil { session.stopRunning() }
        }
      }
    }

    // A missing file callback must not keep the camera or microphone running.
    func abort() {
      queue.async { [self] in
        closed = true
        started = nil
        completion = nil
        preview.setSampleBufferDelegate(nil, queue: nil)
        session.stopRunning()
        detachMicrophone()
      }
    }
  }

  extension RecordingCamera: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(
      _ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL,
      from connections: [AVCaptureConnection]
    ) {
      // Stop can arrive before the movie output first reports isRecording.
      queue.async { [self] in
        if stopRequested {
          if movie.isRecording { movie.stopRecording() }
        } else if let started {
          Task { @MainActor in started() }
        }
        started = nil
      }
    }

    func fileOutput(
      _ output: AVCaptureFileOutput, didFinishRecordingTo url: URL,
      from connections: [AVCaptureConnection], error: Error?
    ) {
      queue.async { [self] in
        detachMicrophone()
        if closed { session.stopRunning() }
        started = nil
        let done = completion
        completion = nil
        let saved = (error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool
        Task { @MainActor in
          if let error, saved != true { done?(.failure(error)) } else { done?(.success(url)) }
        }
      }
    }
  }

  extension RecordingCamera: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(
      _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
      from connection: AVCaptureConnection
    ) {
      if sampleBuffer.imageBuffer != nil { frames.withLock { $0.received() } }
    }
  }
#endif
