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
    var level: ((Double, Float) -> Void)?
    weak var preview: CALayer?

    private struct Failure: LocalizedError {
      let message: String
      var errorDescription: String? { message }
    }

    init(connection: NSXPCConnection = NSXPCConnection(serviceName: MacRecording.service)) {
      self.connection = connection
      events.owner = self
      connection.remoteObjectInterface = NSXPCInterface(with: RecorderCommands.self)
      connection.exportedInterface = NSXPCInterface(with: RecorderEvents.self)
      connection.exportedObject = events
      connection.interruptionHandler = { [weak connection] in connection?.invalidate() }
      connection.invalidationHandler = { [weak self] in
        Task { @MainActor in
          guard let self, let take = self.take else { return }
          self.complete(
            take.url.path,
            problem: String(
              localized: "Recording was interrupted. Check available storage and try again."))
        }
      }
      connection.resume()
    }

    deinit { connection.invalidate() }

    static func requestMicrophone() async throws -> Bool {
      let recorder = MacRecorder()
      defer { recorder.connection.invalidate() }
      return try await recorder.request { remote, reply in remote.microphoneAccess(reply: reply) }
    }

    private func request<T>(_ send: (RecorderCommands, @escaping (T) -> Void) -> Void) async throws
      -> T
    {
      try Task.checkCancellation()
      return try await withCheckedThrowingContinuation { continuation in
        let proxy = connection.remoteObjectProxyWithErrorHandler { error in
          continuation.resume(throwing: error)
        }
        guard let remote = proxy as? RecorderCommands else {
          continuation.resume(throwing: CocoaError(.featureUnsupported))
          return
        }
        send(remote) { continuation.resume(returning: $0) }
      }
    }

    func prepare(camera: String) async throws {
      let issue: String? = try await request { remote, reply in
        remote.prepare(camera: camera, reply: reply)
      }
      if let issue { throw Failure(message: issue) }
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
      take = (url, completion)
      do {
        let issue: String? = try await request { remote, reply in
          remote.recordScreen(
            to: url.path, display: display, microphone: microphone?.deviceID, reply: reply)
        }
        if let issue { throw Failure(message: issue) }
      } catch {
        take = nil
        throw error
      }
    }

    func voice(
      to url: URL, monitor: Bool, limit: Double,
      completion: @escaping @MainActor (Result<URL, Error>) -> Void
    ) {
      begin(url, completion: completion) { remote, reply in
        remote.recordVoice(to: url.path, monitor: monitor, limit: limit, reply: reply)
      }
    }

    private func begin(
      _ url: URL, completion: @escaping @MainActor (Result<URL, Error>) -> Void,
      send: (RecorderCommands, @escaping (String?) -> Void) -> Void
    ) {
      guard !closing, take == nil else {
        completion(.failure(CocoaError(.userCancelled)))
        return
      }
      take = (url, completion)
      let proxy = connection.remoteObjectProxyWithErrorHandler { [weak self] error in
        Task { @MainActor in self?.complete(url.path, problem: error.localizedDescription) }
      }
      guard let remote = proxy as? RecorderCommands else {
        complete(url.path, problem: CocoaError(.featureUnsupported).localizedDescription)
        return
      }
      send(remote) { [weak self] problem in
        guard let problem else { return }
        Task { @MainActor in self?.complete(url.path, problem: problem) }
      }
    }

    private func complete(_ path: String, problem: String?) {
      guard let take, path == take.url.path else { return }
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
