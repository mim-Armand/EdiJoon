import AVFoundation
import SwiftUI

/// The editor owns transport intent, while AVPlayer owns elapsed time and
/// synchronizes audio with the displayed pixels. All callbacks are invalidated
/// together so a late seek, error or end notification cannot affect a new cut.
@MainActor final class MediaPlayback: ObservableObject {
  let player = AVPlayer()
  @Published private(set) var active = false
  @Published private(set) var canvas: CGSize?
  @Published private(set) var preparing = false
  @Published var problem: String?
  private let composer = MediaComposer()
  private var revision: UInt64?
  private var epoch = 0
  private var generation = 0
  private weak var project: Studio?
  private var clock: Any?
  private var notifications: [NSObjectProtocol] = []
  private var status: NSKeyValueObservation?
  private var rate: NSKeyValueObservation?

  func pause() {
    epoch &+= 1
    player.pause()
    player.currentItem?.cancelPendingSeeks()
    if let clock {
      player.removeTimeObserver(clock)
      self.clock = nil
    }
    status = nil
    rate = nil
    for observer in notifications { NotificationCenter.default.removeObserver(observer) }
    notifications.removeAll()
    if active { active = false }
  }

  func reset() {
    generation &+= 1
    pause()
    player.replaceCurrentItem(with: nil)
    revision = nil
    if canvas != nil { canvas = nil }
    preparing = false
  }

  func prepare(_ studio: Studio, selection: () -> ClipRange?) async {
    reset()
    guard studio.imported else { return }
    let version = studio.revision
    let request = generation
    preparing = true
    defer { if generation == request { preparing = false } }
    do {
      let timeline = try await composer.build(studio.clips)
      guard generation == request, !Task.isCancelled, version == studio.revision else { return }
      let item = AVPlayerItem(asset: timeline.asset)
      canvas = timeline.videoComposition?.renderSize
      item.videoComposition = timeline.videoComposition
      item.audioMix = timeline.audioMix
      player.replaceCurrentItem(with: item)
      revision = version
      preparing = false
      if studio.playing { play(studio, selection: selection()) }
    } catch {
      guard generation == request, !Task.isCancelled, version == studio.revision else { return }
      fail(studio, error.localizedDescription)
    }
  }

  private func fail(_ studio: Studio, _ message: String) {
    reset()
    studio.playing = false
    problem = message
  }

  func play(_ studio: Studio, selection: ClipRange?) {
    guard studio.playing, studio.imported, !active, !preparing,
      studio.revision == revision, let item = player.currentItem
    else { return }
    #if os(iOS)
      do {
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.playback, mode: .moviePlayback)
        try audio.setActive(true)
      } catch {
        fail(studio, error.localizedDescription)
        return
      }
    #endif
    let range = selection.flatMap { $0.valid(in: studio) ? $0 : nil }
    let end = range?.frames.upperBound ?? studio.lookup.end
    if studio.time >= studio.duration { studio.seek(0) }
    let first = range?.frames.lowerBound ?? studio.playheadFrame
    let fps = CMTimeScale(Studio.fps)
    item.forwardPlaybackEndTime = CMTime(value: Int64(end), timescale: fps)
    project = studio
    active = true
    epoch &+= 1
    let token = epoch
    let version = studio.revision
    func current(_ instance: MediaPlayback, _ project: Studio) -> Bool {
      token == instance.epoch && project.playing && version == project.revision
    }
    let finish: @MainActor () -> Void = { [weak self] in
      guard let self, let studio = self.project, current(self, studio) else { return }
      self.pause()
      studio.playing = false
      studio.seek(Double(range == nil ? end : end - 1) / Studio.fps, preferring: range?.index)
    }
    notifications.append(
      NotificationCenter.default.addObserver(
        forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
      ) { _ in Task { @MainActor in finish() } })
    notifications.append(
      NotificationCenter.default.addObserver(
        forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main
      ) { [weak self] note in
        let reason = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?
          .localizedDescription
        Task { @MainActor in
          guard let self, let studio = self.project, current(self, studio) else { return }
          self.fail(studio, reason ?? "Playback stopped. Check that the source file is available.")
        }
      })
    status = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
      guard item.status == .failed else { return }
      let message = item.error?.localizedDescription ?? "This media could not be played."
      Task { @MainActor in
        guard let self, let studio = self.project, current(self, studio) else { return }
        self.fail(studio, message)
      }
    }
    player.seek(
      to: CMTime(value: Int64(first), timescale: fps), toleranceBefore: .zero,
      toleranceAfter: .zero
    ) { [weak self] success in
      Task { @MainActor in
        guard let self, let studio = self.project, current(self, studio) else { return }
        guard success else {
          self.fail(studio, "Could not seek to the requested frame.")
          return
        }
        self.clock = self.player.addPeriodicTimeObserver(
          forInterval: CMTime(value: 1, timescale: fps), queue: .main
        ) { [weak self] time in
          MainActor.assumeIsolated {
            guard let self, let studio = self.project, current(self, studio), time.isNumeric else {
              return
            }
            let frame = Int(time.convertScale(fps, method: .roundTowardZero).value)
            if frame >= end {
              finish()
            } else if frame >= first && frame != studio.playheadFrame {
              studio.seek(Double(frame) / Studio.fps, preferring: range?.index)
            }
          }
        }
        self.player.play()
        self.rate = self.player.observe(\.timeControlStatus, options: [.new]) {
          [weak self] player, _ in
          guard player.timeControlStatus == .paused else { return }
          Task { @MainActor in
            guard let self, let studio = self.project, current(self, studio) else { return }
            if player.currentTime() >= item.forwardPlaybackEndTime {
              finish()
            } else {
              self.pause()
              studio.playing = false
            }
          }
        }
      }
    }
  }
}

#if os(macOS)
  private final class PlayerSurface: NSView {
    let video = AVPlayerLayer()
    override init(frame: CGRect) {
      super.init(frame: frame)
      layer = video
      wantsLayer = true
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }

  struct PlaybackSurface: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> NSView {
      let view = PlayerSurface()
      view.video.player = player
      return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
  }
#else
  private final class PlayerSurface: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
  }

  struct PlaybackSurface: UIViewRepresentable {
    let player: AVPlayer
    func makeUIView(context: Context) -> UIView {
      let view = PlayerSurface()
      (view.layer as? AVPlayerLayer)?.player = player
      return view
    }
    func updateUIView(_ view: UIView, context: Context) {}
  }
#endif
