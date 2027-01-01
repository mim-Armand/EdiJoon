#if os(macOS)
  import Foundation
  import IOSurface

  // Each connection owns one camera, screen or voice session. Only the
  // explicit authorization message may ask macOS for microphone access.
  enum MacRecording {
    static let service = "com.github.mim-Armand.EdiJoon.Recorder"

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

  @objc(EJRecorder) protocol RecorderCommands {
    func inputs(reply: @escaping (Int, [String: String]) -> Void)
    func microphoneAccess(reply: @escaping (Bool) -> Void)
    func prepare(camera: String, reply: @escaping (String?) -> Void)
    func recordCamera(to path: String, microphone: String?, reply: @escaping (String?) -> Void)
    func recordScreen(
      to path: String, display: UInt32, microphone: String?, reply: @escaping (String?) -> Void)
    func recordVoice(
      to path: String, monitor: Bool, limit: Double, reply: @escaping (String?) -> Void)
    func stop(close: Bool)
  }

  @objc(EJRecorderEvents) protocol RecorderEvents {
    func frame(_ surface: IOSurface, reply: @escaping () -> Void)
    func meter(_ seconds: Double, peak: Float)
    func finished(_ path: String, problem: String?)
  }
#endif
