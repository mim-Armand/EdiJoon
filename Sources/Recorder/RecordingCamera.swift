import AVFoundation
import IOSurface
import VideoToolbox

/// Owns a single camera preview and any successive movie takes. Only the
/// session queue changes the capture graph, including during shutdown.
final class RecordingCamera: NSObject, @unchecked Sendable {
  private let queue = DispatchQueue(label: "EdiJoon.camera", qos: .userInitiated)
  private let session = AVCaptureSession()
  private let movie = AVCaptureMovieFileOutput()
  private let preview = AVCaptureVideoDataOutput()
  private var coordinator: AVCaptureDevice.RotationCoordinator?
  private var audioInput: AVCaptureDeviceInput?
  private var started: (() -> Void)?
  private var completion: ((Result<URL, Error>) -> Void)?
  private var stopRequested = false
  private var closed = false

  // The preview queue owns the converter and the outstanding buffer. The
  // editor can fall behind without holding any of the camera's own buffers.
  private let previewQueue = DispatchQueue(label: "EdiJoon.camera.preview", qos: .userInitiated)
  private let frame: (IOSurface, @escaping () -> Void) -> Void
  private var transfer: VTPixelTransferSession?
  private var pool: CVPixelBufferPool?
  private var dimensions: CGSize = .zero
  private var outstanding: CVPixelBuffer?

  init(frame: @escaping (IOSurface, @escaping () -> Void) -> Void) {
    self.frame = frame
    super.init()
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
    let rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
    coordinator = rotation
    let angle = rotation.videoRotationAngleForHorizonLevelCapture
    if let link = preview.connection(with: .video), link.isVideoRotationAngleSupported(angle) {
      link.videoRotationAngle = angle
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
    to url: URL, microphone: String?, started: @escaping () -> Void,
    completion: @escaping (Result<URL, Error>) -> Void
  ) {
    queue.async { [self] in
      guard !closed, session.isRunning, self.completion == nil, !movie.isRecording,
        url.isFileURL
      else {
        completion(.failure(CocoaError(.featureUnsupported)))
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
        completion(.failure(error))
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
      } else {
        started?()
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
      if let error, saved != true { done?(.failure(error)) } else { done?(.success(url)) }
    }
  }
}

extension RecordingCamera: AVCaptureVideoDataOutputSampleBufferDelegate {
  func captureOutput(
    _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
    from connection: AVCaptureConnection
  ) {
    guard outstanding == nil, let image = sampleBuffer.imageBuffer,
      let buffer = previewBuffer(for: image),
      let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue()
    else { return }
    outstanding = buffer
    frame(surface as IOSurface) { [weak self] in
      self?.previewQueue.async { [weak self] in self?.outstanding = nil }
    }
  }

  /// Downscale only the display branch. Limit the pool too, since the
  /// display layer can keep a surface in use even after acknowledging it.
  private func previewBuffer(for source: CVPixelBuffer) -> CVPixelBuffer? {
    if transfer == nil {
      VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer)
    }
    guard let transfer else { return nil }
    let width = CVPixelBufferGetWidth(source)
    let height = CVPixelBufferGetHeight(source)
    let size = CGSize(width: width, height: height)
    if pool == nil || dimensions != size {
      let scale = min(1, 768.0 / Double(max(width, height)))
      let settings: [String: Any] = [
        kCVPixelBufferWidthKey as String: max(1, Int((Double(width) * scale).rounded())),
        kCVPixelBufferHeightKey as String: max(1, Int((Double(height) * scale).rounded())),
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
      ]
      guard CVPixelBufferPoolCreate(nil, nil, settings as CFDictionary, &pool) == kCVReturnSuccess
      else { return nil }
      dimensions = size
    }
    let limits = [kCVPixelBufferPoolAllocationThresholdKey as String: 4] as CFDictionary
    var target: CVPixelBuffer?
    guard let pool,
      CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limits, &target)
        == kCVReturnSuccess,
      let target,
      VTPixelTransferSessionTransferImage(transfer, from: source, to: target) == noErr
    else { return nil }
    return target
  }
}
