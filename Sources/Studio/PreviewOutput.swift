import AVFoundation

/// Bind the output before attaching a soundtrack. On a combined device,
/// even a paused item can open both sides of the interface in Core Audio.
@MainActor enum PreviewOutput {
  static func player(for item: AVPlayerItem) throws -> AVPlayer {
    let player = AVPlayer()
    try attach(item, to: player)
    return player
  }

  static func attach(_ item: AVPlayerItem, to player: AVPlayer) throws {
    #if os(macOS)
      try MacPreviewOutput.shared.connect(player)
      item.allowedAudioSpatializationFormats = []
    #endif
    player.replaceCurrentItem(with: item)
  }

  #if os(macOS)
    // AVAssetReader's PCM outputs can also create an audio queue. Unlike
    // AVPlayer, readers have no output UID, so use file-based processing.
    nonisolated static var requiresOfflineAudio: Bool {
      requiresOfflineAudio(
        status: AVCaptureDevice.authorizationStatus(for: .audio),
        device: { try PreviewDevice.current() })
    }

    nonisolated static func requiresOfflineAudio(
      status: AVAuthorizationStatus, device: () throws -> PreviewDevice
    ) -> Bool {
      guard status == .notDetermined else { return false }
      return (try? device().hasInputs) ?? true
    }
  #endif
}

#if os(macOS)
  import CoreAudio
  import Foundation

  struct PreviewDevice: Equatable {
    let id: AudioDeviceID
    let uid: String
    let hasInputs: Bool

    struct Unavailable: LocalizedError {
      var errorDescription: String? {
        String(
          localized: "The audio output is unavailable. Reconnect the device and try playback again."
        )
      }
    }

    static func hasStreams(_ id: AudioDeviceID, _ scope: AudioObjectPropertyScope) throws -> Bool {
      var address = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyStreams, mScope: scope,
        mElement: kAudioObjectPropertyElementMain)
      var size: UInt32 = 0
      guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr else {
        throw Unavailable()
      }
      return size > 0
    }

    static func current() throws -> Self {
      guard let output = try AudioHardwareSystem.shared.defaultOutputDevice,
        try hasStreams(output.id, kAudioObjectPropertyScopeOutput)
      else { throw Unavailable() }
      return try Self(
        id: output.id, uid: output.uid,
        hasInputs: hasStreams(output.id, kAudioObjectPropertyScopeInput))
    }
  }

  /// A private multi-output device mirrors just the playback channels of
  /// its one member. A regular aggregate would include the microphone.
  final class PlaybackDevice {
    let source: PreviewDevice
    let uid: String
    private let aggregate: AudioDeviceID

    init(_ source: PreviewDevice) throws {
      self.source = source
      guard source.hasInputs else {
        uid = source.uid
        aggregate = kAudioObjectUnknown
        return
      }
      uid = "com.github.mim-Armand.EdiJoon.Playback.\(UUID().uuidString)"
      var device: AudioDeviceID = kAudioObjectUnknown
      let description: [String: Any] = [
        kAudioAggregateDeviceNameKey: "EdiJoon Playback",
        kAudioAggregateDeviceUIDKey: uid,
        kAudioAggregateDeviceIsPrivateKey: 1,
        kAudioAggregateDeviceIsStackedKey: 1,
        kAudioAggregateDeviceMainSubDeviceKey: source.uid,
        kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: source.uid]],
      ]
      guard AudioHardwareCreateAggregateDevice(description as CFDictionary, &device) == noErr,
        device != kAudioObjectUnknown
      else { throw PreviewDevice.Unavailable() }
      do {
        guard try !PreviewDevice.hasStreams(device, kAudioObjectPropertyScopeInput),
          try PreviewDevice.hasStreams(device, kAudioObjectPropertyScopeOutput)
        else { throw PreviewDevice.Unavailable() }
      } catch {
        AudioHardwareDestroyAggregateDevice(device)
        throw error
      }
      aggregate = device
    }

    deinit {
      if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate) }
    }
  }

  @MainActor private final class MacPreviewOutput {
    static let shared = MacPreviewOutput()
    private var route: PlaybackDevice?
    private let players = NSHashTable<AVPlayer>.weakObjects()
    private lazy var changed: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
      Task { @MainActor in self?.refresh() }
    }

    private init() {
      var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      AudioObjectAddPropertyListenerBlock(
        AudioObjectID(kAudioObjectSystemObject), &address, .main, changed)
    }

    private func observe(_ route: PlaybackDevice?, adding: Bool) {
      guard let route else { return }
      for scope in [kAudioObjectPropertyScopeInput, kAudioObjectPropertyScopeOutput] {
        var address = AudioObjectPropertyAddress(
          mSelector: kAudioDevicePropertyStreams, mScope: scope,
          mElement: kAudioObjectPropertyElementMain)
        if adding {
          AudioObjectAddPropertyListenerBlock(route.source.id, &address, .main, changed)
        } else {
          AudioObjectRemovePropertyListenerBlock(route.source.id, &address, .main, changed)
        }
      }
    }

    private func refresh() {
      guard route != nil else { return }
      do { try update() } catch {
        // Never fall back to an unknown device while consent is undecided.
        for player in players.allObjects {
          player.pause()
          player.replaceCurrentItem(with: nil)
        }
      }
    }

    private func update() throws {
      let next: PlaybackDevice?
      if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
        let source = try PreviewDevice.current()
        if route?.source == source { return }
        next = try PlaybackDevice(source)
      } else {
        guard route != nil else { return }
        next = nil
      }
      observe(route, adding: false)
      for player in players.allObjects { player.audioOutputDeviceUniqueID = next?.uid }
      route = next
      observe(route, adding: true)
    }

    func connect(_ player: AVPlayer) throws {
      try update()
      player.audioOutputDeviceUniqueID = route?.uid
      players.add(player)
    }
  }
#endif
