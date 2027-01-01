import AVFoundation

/// Attach the item only after choosing the output. Even a paused player can
/// open the default audio device as soon as it receives a soundtrack.
@MainActor enum PreviewOutput {
  static func player(for item: AVPlayerItem) throws -> AVPlayer {
    #if os(macOS)
      let player = AVPlayer()
      try attach(item, to: player)
      return player
    #else
      return AVPlayer(playerItem: item)
    #endif
  }

  static func attach(_ item: AVPlayerItem, to player: AVPlayer) throws {
    #if os(macOS)
      let output = MacPreviewOutput.shared
      try output.connect(player)
      // Keep the editor's stereo mix intact on spatial-capable devices.
      item.allowedAudioSpatializationFormats = []
    #endif
    player.replaceCurrentItem(with: item)
  }
}

#if os(macOS)
  import CoreAudio
  import SwiftUI

  /// Some USB interfaces expose recording and playback on one Core Audio
  /// device. While permission is undecided, even AVPlayer's spatial-audio
  /// setup can trigger microphone consent on such an interface.
  struct PreviewRoute: Equatable {
    struct Device: Identifiable, Equatable {
      let id: String
      let name: String
    }

    let devices: [Device]
    let system: String?
    let selected: String?
    let followsSystem: Bool

    init(
      devices: [Device], system: String?, choice: String?, permission: AVAuthorizationStatus
    ) {
      self.devices = devices
      self.system = system
      followsSystem =
        permission == .authorized || permission == .denied
        || permission == .restricted || devices.contains { $0.id == system }
      selected = followsSystem ? nil : devices.first { $0.id == choice }?.id
    }

    // Keep the playback clock running, but do not send sound to a different
    // device (particularly speakers) until the editor chooses it.
    var muted: Bool { !followsSystem && selected == nil }
    var uid: String? { followsSystem ? system : (selected ?? devices.first?.id) }

    // AVAssetReader's PCM pipeline can initialize an AudioQueue on the
    // system device. Unlike AVPlayer, it has no per-instance device override.
    func checkProcessing() throws {
      guard followsSystem else { throw AudioProcessingUnavailable() }
    }
  }

  struct AudioProcessingUnavailable: LocalizedError {
    var errorDescription: String? {
      String(
        localized:
          "To process audio without microphone access, select an output-only device such as Mac speakers in System Settings → Sound, then try again."
      )
    }
  }

  @MainActor final class MacPreviewOutput: ObservableObject {
    static let shared = MacPreviewOutput()
    @Published private(set) var route: PreviewRoute
    private let players = NSHashTable<AVPlayer>.weakObjects()
    private let silenced = NSHashTable<AVPlayer>.weakObjects()

    private init() {
      route = Self.read(choice: nil)
      let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        Task { @MainActor in self?.refresh() }
      }
      for selector in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices] {
        var address = Self.property(selector)
        AudioObjectAddPropertyListenerBlock(
          AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
      }
    }

    nonisolated private static func property(
      _ selector: AudioObjectPropertySelector,
      _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
      AudioObjectPropertyAddress(
        mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    nonisolated private static func text(_ id: AudioObjectID, _ key: AudioObjectPropertySelector)
      -> String?
    {
      var address = property(key)
      var value: Unmanaged<CFString>?
      var size = UInt32(MemoryLayout.size(ofValue: value))
      guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr,
        let value
      else { return nil }
      return value.takeRetainedValue() as String
    }

    nonisolated private static func streams(_ id: AudioObjectID, _ scope: AudioObjectPropertyScope)
      -> UInt32?
    {
      var address = property(kAudioDevicePropertyStreams, scope)
      var size: UInt32 = 0
      guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr else { return nil }
      return size
    }

    nonisolated static func checkProcessing() throws {
      // Check on the worker immediately before starting a decoder. A preview
      // selection does not change the device the system will use here.
      guard AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined else { return }
      try read(choice: nil).checkProcessing()
    }

    nonisolated private static func read(choice: String?) -> PreviewRoute {
      let system = AudioObjectID(kAudioObjectSystemObject)
      var address = property(kAudioHardwarePropertyDefaultOutputDevice)
      var output = AudioObjectID(kAudioObjectUnknown)
      var size = UInt32(MemoryLayout.size(ofValue: output))
      let found = AudioObjectGetPropertyData(system, &address, 0, nil, &size, &output) == noErr
      let uid = found ? text(output, kAudioDevicePropertyDeviceUID) : nil
      let permission = AVCaptureDevice.authorizationStatus(for: .audio)
      var devices: [PreviewRoute.Device] = []
      address = property(kAudioHardwarePropertyDevices)
      if permission == .notDetermined,
        AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0
      {
        let stride = MemoryLayout<AudioObjectID>.stride
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / stride)
        if AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr {
          for id in ids.prefix(Int(size) / stride) {
            guard streams(id, kAudioObjectPropertyScopeInput) == 0,
              let out = streams(id, kAudioObjectPropertyScopeOutput), out > 0,
              let key = text(id, kAudioDevicePropertyDeviceUID), !key.isEmpty,
              let name = text(id, kAudioObjectPropertyName)
            else { continue }
            devices.append(.init(id: key, name: name))
          }
        }
      }
      return PreviewRoute(devices: devices, system: uid, choice: choice, permission: permission)
    }

    func select(_ uid: String?) {
      update(Self.read(choice: uid))
    }

    func refresh() {
      update(Self.read(choice: route.selected))
    }

    private func update(_ next: PreviewRoute) {
      guard next != route else { return }
      route = next
      for player in players.allObjects {
        if next.uid == nil && !next.followsSystem {
          player.pause()
          player.replaceCurrentItem(with: nil)
        } else {
          apply(to: player)
        }
      }
    }

    private func apply(to player: AVPlayer) {
      if player.currentItem == nil {
        player.audioOutputDeviceUniqueID = route.uid
      }
      if route.muted && !player.isMuted {
        player.isMuted = true
        silenced.add(player)
      }
      if player.currentItem != nil && player.audioOutputDeviceUniqueID != route.uid {
        player.audioOutputDeviceUniqueID = route.uid
      }
      if !route.muted && silenced.contains(player) {
        player.isMuted = false
        silenced.remove(player)
      }
    }

    func connect(_ player: AVPlayer) throws {
      refresh()
      guard route.uid != nil || route.followsSystem else { throw OutputUnavailable() }
      players.add(player)
      apply(to: player)
    }

    private struct OutputUnavailable: LocalizedError {
      var errorDescription: String? {
        String(
          localized:
            "Connect an output-only device or select one in Sound settings to preview audio.")
      }
    }
  }

  struct PreviewOutputChoices: View {
    @ObservedObject private var output = MacPreviewOutput.shared
    var body: some View {
      if output.route.devices.isEmpty {
        Text("Connect an output-only device or select one in Sound settings to preview audio.")
      } else {
        Text("Choose a playback-only output to keep the microphone off.")
        Picker(
          "Preview sound", selection: Binding(get: { output.route.selected }, set: output.select)
        ) {
          Text("Sound off").tag(String?.none)
          ForEach(output.route.devices) { device in
            Text(verbatim: device.name).tag(Optional(device.id))
              .accessibilityIdentifier("previewOutputDevice")
          }
        }.pickerStyle(.inline)
      }
    }
  }

  struct PreviewOutputMenu: View {
    @ObservedObject private var output = MacPreviewOutput.shared
    var body: some View {
      let route = output.route
      if !route.followsSystem {
        Menu {
          PreviewOutputChoices()
        } label: {
          Label(
            route.muted ? "Sound off" : "Preview sound",
            systemImage: route.muted ? "speaker.slash.fill" : "speaker.wave.2.fill"
          )
          .foregroundStyle(route.muted ? Color.orange : Color.mint)
        }.menuStyle(.borderlessButton).fixedSize()
          .help("Choose a playback-only output to keep the microphone off.")
      }
    }
  }
#endif
