import AVFoundation
import Foundation
import Security

// This is an embedded, per-application service, not a registered Mach service.
// Accept only the enclosing editor binary, including for locally signed builds.
private final class Listener: NSObject, NSXPCListenerDelegate {
  private let editor = Bundle(
    url: Bundle.main.bundleURL.deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent())

  func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection)
    -> Bool
  {
    guard let editor, let identifier = editor.bundleIdentifier,
      let requirement = signingRequirement(editor.bundleURL)
    else { return false }
    connection.setCodeSigningRequirement(requirement)
    let session = Session(connection: connection, editor: identifier)
    connection.exportedInterface = NSXPCInterface(with: RecorderCommands.self)
    connection.remoteObjectInterface = NSXPCInterface(with: RecorderEvents.self)
    connection.exportedObject = session
    connection.invalidationHandler = { session.stop(close: true) }
    connection.interruptionHandler = { [weak connection] in connection?.invalidate() }
    connection.resume()
    return true
  }

  private func signingRequirement(_ app: URL) -> String? {
    var code: SecStaticCode?
    var info: CFDictionary?
    guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
      SecCodeCopySigningInformation(code, [], &info) == errSecSuccess,
      let hash = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data,
      !hash.isEmpty
    else { return nil }
    return "cdhash H\"" + hash.map { String(format: "%02x", $0) }.joined() + "\""
  }
}

private final class Session: NSObject, RecorderCommands {
  private weak var connection: NSXPCConnection?
  private let media: URL
  @MainActor private var camera: RecordingCamera?
  @MainActor private var screen: RecordingScreen?
  @MainActor private var voice: RecordingVoice?
  @MainActor private var closed = false
  @MainActor private var destination: URL?
  @MainActor private var activity: NSObjectProtocol?

  init(connection: NSXPCConnection, editor: String) {
    self.connection = connection
    media = URL.applicationSupportDirectory.appendingPathComponent(editor, isDirectory: true)
      .appendingPathComponent("Creator/Media", isDirectory: true)
  }

  private var events: RecorderEvents? {
    connection?.remoteObjectProxy as? RecorderEvents
  }

  func inputs(reply: @escaping (Int, [String: String]) -> Void) {
    let status = AVCaptureDevice.authorizationStatus(for: .audio)
    var names: [String: String] = [:]
    if status == .authorized {
      let devices = AVCaptureDevice.DiscoverySession(
        deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
      for device in devices.devices { names[device.uniqueID] = device.localizedName }
    }
    reply(status.rawValue, names)
  }

  func microphoneAccess(reply: @escaping (Bool) -> Void) {
    AVCaptureDevice.requestAccess(for: .audio, completionHandler: reply)
  }

  func prepare(camera id: String, reply: @escaping (String?) -> Void) {
    Task { @MainActor [self] in
      do {
        guard !closed, camera == nil, destination == nil else { throw CocoaError(.userCancelled) }
        let capture = RecordingCamera { [weak self] frame, ack in
          guard
            let proxy = self?.connection?.remoteObjectProxyWithErrorHandler({ _ in ack() })
              as? RecorderEvents
          else {
            ack()
            return
          }
          proxy.frame(frame, reply: ack)
        }
        camera = capture
        activity = ProcessInfo.processInfo.beginActivity(
          options: .userInitiated, reason: "Camera preview")
        try await capture.prepare(camera: id)
        guard !closed else { throw CancellationError() }
        reply(nil)
      } catch {
        shutdown()
        reply(
          (error as? CocoaError)?.code == .fileReadNoPermission
            ? "cameraAccess" : error.localizedDescription)
      }
    }
  }

  @MainActor private func begin(_ path: String, ext: String) throws -> URL {
    guard !closed, destination == nil else { throw CocoaError(.fileWriteNoPermission) }
    let file = try MacRecording.validateDestination(path, media: media, ext: ext)
    if activity == nil {
      activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Recording")
    }
    destination = file
    return file
  }

  func recordCamera(to path: String, microphone: String?, reply: @escaping (String?) -> Void) {
    Task { @MainActor [self] in
      do {
        guard let camera else { throw CocoaError(.featureUnsupported) }
        let file = try begin(path, ext: "mov")
        camera.start(to: file, microphone: microphone) { [self] result in
          Task { @MainActor in finish(file, result: result) }
        }
        reply(nil)
      } catch { reply(error.localizedDescription) }
    }
  }

  func recordScreen(
    to path: String, display: UInt32, microphone: String?, reply: @escaping (String?) -> Void
  ) {
    Task { @MainActor [self] in
      do {
        let file = try begin(path, ext: "mp4")
        let capture = RecordingScreen()
        screen = capture
        do {
          try await capture.start(to: file, display: display, microphone: microphone) {
            [self] result in
            finish(file, result: result)
          }
        } catch {
          clearTake()
          throw error
        }
        reply(nil)
      } catch { reply(error.localizedDescription) }
    }
  }

  func recordVoice(
    to path: String, monitor: Bool, limit: Double, reply: @escaping (String?) -> Void
  ) {
    Task { @MainActor [self] in
      do {
        let file = try begin(path, ext: "caf")
        let capture = RecordingVoice()
        voice = capture
        do {
          try capture.start(
            to: file, monitor: monitor, limit: limit,
            level: { [weak self] seconds, peak in self?.events?.meter(seconds, peak: peak) },
            completion: { [self] result in finish(file, result: result) })
        } catch {
          clearTake()
          throw error
        }
        reply(nil)
      } catch { reply(error.localizedDescription) }
    }
  }

  @MainActor private func finish(_ file: URL, result: Result<URL, Error>) {
    guard file == destination else { return }
    clearTake()
    switch result {
    case .success: events?.finished(file.path, problem: nil)
    case .failure(let error): events?.finished(file.path, problem: error.localizedDescription)
    }
  }

  @MainActor private func clearTake() {
    destination = nil
    screen = nil
    voice = nil
    if camera == nil || closed { endActivity() }
  }

  @MainActor private func endActivity() {
    if let activity { ProcessInfo.processInfo.endActivity(activity) }
    activity = nil
  }

  @MainActor private func shutdown() {
    closed = true
    camera?.stop(close: true)
    screen?.stop()
    voice?.stop()
    if destination == nil { endActivity() }
  }

  func stop(close: Bool) {
    Task { @MainActor [self] in
      if close {
        shutdown()
      } else {
        camera?.stop(close: false)
        screen?.stop()
        voice?.stop()
      }
    }
  }
}

private let delegate = Listener()
private let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
