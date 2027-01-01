#if os(macOS)
  import AVFoundation
  import IOSurface
  import SwiftUI

  /// The editor can play audio but cannot open a microphone. Each explicit
  /// capture session has its own private connection, including during preview.
  @MainActor final class MacRecorder {
    private let connection: NSXPCConnection
    private let events = Events()
    private var take: (url: URL, completion: @MainActor (Result<URL, Error>) -> Void)?
    private var closing = false
    private var startingScreen = false
    private var timeout: Task<Void, Never>?
    var level: ((Double, Float) -> Void)?
    var previewLost: (() -> Void)?
    weak var preview: CALayer?

    private struct Failure: LocalizedError {
      let message: String
      var errorDescription: String? { message }
    }

    struct Interrupted: LocalizedError {
      var errorDescription: String? {
        String(localized: "Recording was interrupted. Check available storage and try again.")
      }
    }

    init(connection: NSXPCConnection = NSXPCConnection(serviceName: MacRecording.service)) {
      self.connection = connection
      events.owner = self
      connection.remoteObjectInterface = NSXPCInterface(with: RecorderCommands.self)
      connection.exportedInterface = NSXPCInterface(with: RecorderEvents.self)
      connection.exportedObject = events
      connection.interruptionHandler = { [weak connection] in connection?.invalidate() }
      connection.invalidationHandler = { [weak self] in
        Task { @MainActor in self?.interrupted() }
      }
      connection.resume()
    }

    deinit {
      timeout?.cancel()
      connection.invalidate()
    }

    static func hasData(_ file: URL) -> Bool {
      guard
        let info = try? file.resourceValues(forKeys: [
          .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey,
        ])
      else { return false }
      return info.isRegularFile == true && info.isSymbolicLink == false && (info.fileSize ?? 0) > 0
    }

    private func interrupted() {
      if !closing { previewLost?() }
      closing = true
      // The pending start request receives its own error from NSXPC.
      guard !startingScreen, let take else { return }
      timeout?.cancel()
      self.take = nil
      take.completion(.failure(Interrupted()))
    }

    func inputs() async throws -> (status: AVAuthorizationStatus, devices: [String: String]) {
      let result: (Int, [String: String]) = try await request { remote, reply in
        remote.inputs { status, names in reply((status, names)) }
      }
      return (AVAuthorizationStatus(rawValue: result.0) ?? .restricted, result.1)
    }

    static func requestMicrophone() async throws -> Bool {
      let recorder = MacRecorder()
      defer { recorder.connection.invalidate() }
      return try await recorder.request { remote, reply in remote.microphoneAccess(reply: reply) }
    }

    private func request<T>(_ send: (RecorderCommands, @escaping (T) -> Void) -> Void) async throws
      -> T
    {
      try Task.checkCancellation()
      return try await withTaskCancellationHandler {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
          let proxy = connection.remoteObjectProxyWithErrorHandler { _ in
            continuation.resume(throwing: Interrupted())
          }
          guard let remote = proxy as? RecorderCommands else {
            continuation.resume(throwing: CocoaError(.featureUnsupported))
            return
          }
          send(remote) { continuation.resume(returning: $0) }
        }
      } onCancel: {
        // Signal the service while its permission or display query is still
        // suspended. A capture already finalizing keeps its completion path.
        Task { @MainActor in self.stop(close: true) }
      }
    }

    func prepare(camera: String) async throws {
      let issue: String? = try await request { remote, reply in
        remote.prepare(camera: camera, reply: reply)
      }
      if let issue {
        if issue == "cameraAccess" {
          throw Failure(
            message: String(localized: "Allow access in Privacy & Security to use this input."))
        }
        throw Failure(message: issue)
      }
    }

    // Register completion before sending start, so a very short or interrupted
    // take cannot finish before its owner has installed the callback.
    func start(
      to url: URL, microphone: RecordingMicrophone?,
      completion: @escaping @MainActor (Result<URL, Error>) -> Void
    ) {
      begin(url, completion: completion) { remote, reply in
        remote.recordCamera(to: url.path, microphone: microphone?.deviceID, reply: reply)
      }
    }

    func screen(
      to url: URL, display: UInt32, microphone: RecordingMicrophone?,
      completion: @escaping @MainActor (Result<URL, Error>) -> Void
    ) async throws {
      startingScreen = true
      defer { startingScreen = false }
      take = (url, completion)
      do {
        let issue: String? = try await request { remote, reply in
          remote.recordScreen(
            to: url.path, display: display, microphone: microphone?.deviceID, reply: reply)
        }
        if let issue { throw Failure(message: issue) }
        if closing && !Task.isCancelled { throw Interrupted() }
      } catch {
        take = nil
        throw error
      }
    }

    func voice(
      to url: URL, monitor: Bool, limit: Double,
      started: @escaping @MainActor () -> Void = {},
      completion: @escaping @MainActor (Result<URL, Error>) -> Void
    ) {
      begin(url, started: started, completion: completion) { remote, reply in
        remote.recordVoice(to: url.path, monitor: monitor, limit: limit, reply: reply)
      }
    }

    private func begin(
      _ url: URL, started: @escaping @MainActor () -> Void = {},
      completion: @escaping @MainActor (Result<URL, Error>) -> Void,
      send: (RecorderCommands, @escaping (String?) -> Void) -> Void
    ) {
      guard !closing, take == nil else {
        completion(.failure(CocoaError(.userCancelled)))
        return
      }
      take = (url, completion)
      let proxy = connection.remoteObjectProxyWithErrorHandler { [weak self] _ in
        Task { @MainActor in self?.interrupted() }
      }
      guard let remote = proxy as? RecorderCommands else {
        complete(url.path, problem: CocoaError(.featureUnsupported).localizedDescription)
        return
      }
      send(remote) { [weak self] problem in
        Task { @MainActor in
          guard let self, self.take?.url == url else { return }
          if let problem {
            self.complete(url.path, problem: problem)
          } else if self.timeout == nil {
            started()
          }
        }
      }
    }

    private func complete(_ path: String, problem: String?) {
      guard let take, path == take.url.path else { return }
      timeout?.cancel()
      timeout = nil
      self.take = nil
      if closing { connection.invalidate() }
      if let problem {
        take.completion(.failure(Failure(message: problem)))
      } else {
        take.completion(.success(take.url))
      }
    }

    func stop(close: Bool = false) {
      guard !closing else { return }
      closing = close
      (connection.remoteObjectProxy as? RecorderCommands)?.stop(close: close)
      if close && take == nil { connection.invalidate() }
      guard let url = take?.url, timeout == nil else { return }
      // A disconnected output or wedged file delegate must not leave the
      // panel in "saving" indefinitely. Preserve any bytes already written.
      timeout = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(30)) } catch { return }
        guard let self, self.take?.url == url else { return }
        self.connection.invalidate()
        self.interrupted()
      }
    }

    private final class Events: NSObject, RecorderEvents {
      @MainActor weak var owner: MacRecorder?

      func frame(_ surface: IOSurface, reply: @escaping () -> Void) {
        Task { @MainActor in
          defer { reply() }
          guard let layer = owner?.preview else { return }
          CATransaction.begin()
          CATransaction.setDisableActions(true)
          layer.contents = surface
          CATransaction.commit()
        }
      }
      func meter(_ seconds: Double, peak: Float) {
        Task { @MainActor in owner?.level?(seconds, peak) }
      }
      func finished(_ path: String, problem: String?) {
        Task { @MainActor in owner?.complete(path, problem: problem) }
      }
    }
  }

  struct CameraPreview: NSViewRepresentable {
    let recorder: MacRecorder
    func makeNSView(context: Context) -> NSView {
      let view = NSView()
      let layer = CALayer()
      layer.contentsGravity = .resizeAspect
      view.layer = layer
      view.wantsLayer = true
      recorder.preview = layer
      return view
    }
    func updateNSView(_ view: NSView, context: Context) { recorder.preview = view.layer }
  }
#endif
