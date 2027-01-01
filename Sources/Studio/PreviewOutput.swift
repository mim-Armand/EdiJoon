import AVFoundation

/// Bind the output before attaching a soundtrack. On a combined device,
/// even a paused item can open both sides of the interface in Core Audio.
@MainActor enum PreviewOutput {
  static func player(for item: AVPlayerItem, hasAudio: Bool = true) throws -> AVPlayer {
    let player = AVPlayer()
    try attach(item, to: player, hasAudio: hasAudio)
    return player
  }

  static func attach(_ item: AVPlayerItem, to player: AVPlayer, hasAudio: Bool = true) throws {
    #if os(macOS)
      if needsOutput(item, hasAudio: hasAudio) {
        try MacPreviewOutput.shared.connect(player)
        item.allowedAudioSpatializationFormats = []
      } else {
        detach(player)
      }
    #endif
    player.replaceCurrentItem(with: item)
  }

  static func detach(_ player: AVPlayer) {
    player.replaceCurrentItem(with: nil)
    #if os(macOS)
      MacPreviewOutput.shared.disconnect(player)
    #endif
  }

  #if os(macOS)
    static func needsOutput(_ item: AVPlayerItem, hasAudio: Bool = true) -> Bool {
      // Compositions are in memory. Use the importer's metadata for file URLs.
      if let composition = item.asset as? AVComposition {
        return composition.tracks.contains { $0.mediaType == .audio }
      }
      return hasAudio
    }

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

  /// An output can disappear briefly during a device switch. Keep the
  /// soundtrack detached until the replacement output has been verified.
  @MainActor final class PreviewConnections {
    private final class Connection {
      var item: AVPlayerItem?
      var time = CMTime.invalid
    }

    private let connections = NSMapTable<AVPlayer, Connection>.weakToStrongObjects()
    private(set) var suspended = false

    func connect(_ player: AVPlayer, uid: String?) {
      player.audioOutputDeviceUniqueID = uid
      connections.setObject(Connection(), forKey: player)
    }

    func disconnect(_ player: AVPlayer) {
      connections.removeObject(forKey: player)
      player.audioOutputDeviceUniqueID = nil
    }

    func suspend() {
      suspended = true
      for case let player as AVPlayer in connections.keyEnumerator().allObjects {
        guard let entry = connections.object(forKey: player), let item = player.currentItem else {
          continue
        }
        player.pause()
        entry.time = player.currentTime()
        entry.item = item
        player.replaceCurrentItem(with: nil)
      }
    }

    func route(to uid: String?) {
      suspended = false
      for case let player as AVPlayer in connections.keyEnumerator().allObjects {
        player.audioOutputDeviceUniqueID = uid
        guard let entry = connections.object(forKey: player), let item = entry.item else {
          continue
        }
        entry.item = nil
        player.pause()
        player.replaceCurrentItem(with: item)
        if entry.time.isNumeric {
          player.seek(to: entry.time, toleranceBefore: .zero, toleranceAfter: .zero)
        }
      }
    }
  }

  @MainActor private final class MacPreviewOutput {
    static let shared = MacPreviewOutput()
    private var route: PlaybackDevice?
    private let players = PreviewConnections()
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
      do { try update() } catch { players.suspend() }
    }

    private func update() throws {
      let next: PlaybackDevice?
      if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
        let source = try PreviewDevice.current()
        if route?.source == source && !players.suspended { return }
        next = try PlaybackDevice(source)
      } else {
        guard route != nil else { return }
        next = nil
      }
      observe(route, adding: false)
      players.route(to: next?.uid)
      route = next
      observe(route, adding: true)
    }

    func connect(_ player: AVPlayer) throws {
      try update()
      players.connect(player, uid: route?.uid)
    }

    func disconnect(_ player: AVPlayer) { players.disconnect(player) }
  }
#endif
