#if os(macOS)
  import Foundation
  import IOSurface

  // Each connection owns one camera, screen or voice session. Only the
  // explicit authorization message may ask macOS for microphone access.
  enum MacRecording {
    static let service = "com.github.mim-Armand.EdiJoon.Recorder"
  }

  @objc(EJRecorder) protocol RecorderCommands {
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
