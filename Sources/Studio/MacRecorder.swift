#if os(macOS)
  import AVFoundation
  import SwiftUI

  /// macOS checks the responsible app's entitlements. Launch the signed
  /// recorder independently, so playback never needs microphone capability.
  @MainActor final class MacRecorder {
    private var channel: RecorderChannel?
    private var pending: RecorderMessage?
    private var reply: CheckedContinuation<RecorderMessage, Error>?
    private static let sessions = NSHashTable<MacRecorder>(options: [
      .weakMemory, .objectPointerPersonality,
    ])
    static var isCapturing: Bool { sessions.allObjects.contains { $0.take != nil } }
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

    init(channel: RecorderChannel? = nil) {
      Self.sessions.add(self)
      if let channel { attach(channel) }
    }

    deinit {
      timeout?.cancel()
      channel?.close()
    }

    private func connect() async throws {
      guard channel == nil else { return }
      let helper: (url: URL, hash: Data)
      do {
        helper = try await Task.detached(priority: .userInitiated) {
          try RecorderRuntime.prepare()
        }.value
      } catch {
        throw Failure(
          message: String(
            localized:
              "EdiJoon couldn’t prepare its built-in recorder. Reopen EdiJoon and check available storage."
          ))
      }
      try Task.checkCancellation()
      guard !closing, timeout == nil else { throw CancellationError() }
      let id = UUID()
      let listener = try RecorderSocket.listen(id: id)
      defer {
        Darwin.close(listener)
        RecorderSocket.remove(id: id)
      }
      let config = NSWorkspace.OpenConfiguration()
      config.activates = false
      config.addsToRecentItems = false
      config.createsNewApplicationInstance = true
      config.allowsRunningApplicationSubstitution = false
      config.arguments = [id.uuidString, String(getpid())]
      let app = try await NSWorkspace.shared.openApplication(at: helper.url, configuration: config)
      let pid = app.processIdentifier
      do {
        let socket = try await Task.detached(priority: .userInitiated) {
          try RecorderSocket.accept(listener, from: helper.hash, pid: pid)
        }.value
        let link = RecorderChannel(fd: socket)
        guard !Task.isCancelled, !closing else {
          link.close()
          throw CancellationError()
        }
        attach(link)
      } catch {
        // This instance was launched for this request only. It has received
        // no recording commands and may still be waiting for authentication.
        if !app.isTerminated { app.terminate() }
        guard !Task.isCancelled, !closing else { throw CancellationError() }
        throw Failure(
          message: String(
            localized:
              "EdiJoon couldn’t connect to its recorder. If you moved or updated EdiJoon, quit and reopen it."
          ))
      }
    }

    private func attach(_ channel: RecorderChannel) {
      self.channel = channel
      channel.start(
        receive: { [weak self] in self?.receive($0) },
        disconnected: { [weak self] in self?.interrupted() })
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
      reply?.resume(throwing: Interrupted())
      reply = nil
      guard !startingScreen, let take else { return }
      timeout?.cancel()
      self.take = nil
      take.completion(.failure(Interrupted()))
    }

    func inputs() async throws -> (status: AVAuthorizationStatus, devices: [String: String]) {
      guard case .devices(let status, let devices) = try await request(.inputs) else {
        throw Interrupted()
      }
      return (AVAuthorizationStatus(rawValue: status) ?? .restricted, devices)
    }

    func requestMicrophone() async throws -> Bool {
      guard case .allowed(let granted) = try await request(.access) else { throw Interrupted() }
      return granted
    }

    func screenPreview(display: UInt32) async throws -> CGImage {
      guard case .image(let data) = try await request(.screenPreview(display)), let data,
        let image = NSBitmapImageRep(data: data)?.cgImage
      else {
        throw Failure(
          message: String(
            localized:
              "Allow EdiJoon Recorder in Privacy & Security → Screen & System Audio Recording to preview your display."
          ))
      }
      return image
    }

    private func request(_ message: RecorderMessage) async throws -> RecorderMessage {
      try Task.checkCancellation()
      guard !closing, pending == nil, started == nil else { throw Interrupted() }
      pending = message
      defer { pending = nil }
      try await connect()
      try Task.checkCancellation()
      guard let channel, !closing, timeout == nil else { throw CancellationError() }
      return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          reply = continuation
          channel.send(message)
        }
      } onCancel: {
        Task { @MainActor in self.stop(close: true) }
      }
    }

    func prepare(camera: String) async throws {
      guard case .prepared(let issue) = try await request(.prepare(camera)) else {
        throw Interrupted()
      }
      if let issue {
        if issue == "cameraAccess" {
          throw Failure(
            message: String(
              localized: "Allow EdiJoon Recorder in Privacy & Security → Camera to use this input.")
          )
        }
        throw Failure(message: issue)
      }
    }

    func start(
      to url: URL, microphone: RecordingMicrophone?,
      started: @escaping @MainActor () -> Void = {},
      completion: @escaping @MainActor (Result<URL, Error>) -> Void
    ) {
      begin(url, .camera(url.path, microphone?.deviceID), started: started, completion: completion)
    }

    func screen(
      to url: URL, display: UInt32, microphone: RecordingMicrophone?,
      completion: @escaping @MainActor (Result<URL, Error>) -> Void
    ) async throws {
      guard !closing, take == nil else { throw Interrupted() }
      startingScreen = true
      defer { startingScreen = false }
      take = (url, completion)
      do {
        guard
          case .started(let issue) = try await request(
            .screen(url.path, display, microphone?.deviceID))
        else { throw Interrupted() }
        if let issue {
          if issue == "screenAccess" {
            throw Failure(
              message: String(
                localized:
                  "Allow EdiJoon Recorder in Privacy & Security → Screen & System Audio Recording, then try again."
              ))
          }
          throw Failure(message: issue)
        }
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
      begin(url, .voice(url.path, monitor, limit), started: started, completion: completion)
    }

    private func begin(
      _ url: URL, _ message: RecorderMessage, started: @escaping @MainActor () -> Void,
      completion: @escaping @MainActor (Result<URL, Error>) -> Void
    ) {
      // Camera preview and voiceover authorization already established
      // the session. Never spawn another helper while starting a take.
      guard !closing, pending == nil, take == nil, let channel else {
        completion(.failure(Interrupted()))
        return
      }
      take = (url, completion)
      self.started = started
      channel.send(message)
    }

    private var started: (@MainActor () -> Void)?
    private func receive(_ event: RecorderMessage) {
      switch event {
      case .frame(let width, let height, let data):
        defer { channel?.send(.ack) }
        guard let preview,
          let surface = RecorderFrame.unpack(width: width, height: height, data: data)
        else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        preview.contents = surface
        CATransaction.commit()
      case .meter(let elapsed, let peak): level?(elapsed, peak)
      case .finished(let path, let issue): complete(path, problem: issue)
      case .previewLost:
        previewLost?()
        stop(close: true)
      case .started(let issue) where started != nil:
        let ready = started
        started = nil
        guard let take else { return }
        if let issue { complete(take.url.path, problem: issue) } else if timeout == nil { ready?() }
      default:
        switch (pending, event) {
        case (.inputs, .devices), (.access, .allowed), (.prepare, .prepared),
          (.screenPreview, .image), (.screen, .started):
          reply?.resume(returning: event)
        default: return
        }
        reply = nil
      }
    }

    private func complete(_ path: String, problem: String?) {
      guard let take, path == take.url.path else { return }
      timeout?.cancel()
      timeout = nil
      started = nil
      self.take = nil
      if closing { channel?.close() }
      if let problem {
        take.completion(.failure(Failure(message: problem)))
      } else {
        take.completion(.success(take.url))
      }
    }

    func stop(close: Bool = false) {
      guard !closing else { return }
      closing = close
      channel?.send(.stop(close))
      if close && take == nil { channel?.close() }
      guard let url = take?.url, timeout == nil else { return }
      timeout = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(30)) } catch { return }
        guard let self, self.take?.url == url else { return }
        self.channel?.close()
        self.interrupted()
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
