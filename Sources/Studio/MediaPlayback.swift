import AVFoundation
import SwiftUI

/// The editor owns transport intent, while AVPlayer owns elapsed time and
/// synchronizes audio with the displayed pixels. All callbacks are invalidated
/// together so a late seek, error or end notification cannot affect a new cut.
@MainActor final class MediaPlayback: ObservableObject {
  let player = AVPlayer()
  private var pendingItem: AVPlayerItem?
  var hasPreparedMedia: Bool { pendingItem != nil || player.currentItem != nil }
  @Published private(set) var active = false
  @Published private(set) var canvas: CGSize?
  @Published private(set) var preparing = false
  @Published var problem: String?
  /// Owned by the trim controls. Preparing a new revision must not drop
  /// an active audition, but every playback pass captures immutable bounds.
  var loop: Range<Int>?
  private let composer = MediaComposer()
  private var offlineAudio = false
  private var preview: PreviewPlan?
  private var adaptedRevision: Studio.PlaybackKey?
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
    pendingItem = nil
    preview = nil
    revision = nil
    offlineAudio = false
    if canvas != nil { canvas = nil }
    preparing = false
  }

  func prepare(_ studio: Studio, selection: () -> ClipRange?) async {
    reset()
    guard studio.imported, !studio.clips.isEmpty else { return }
    if studio.clips.allSatisfy({ !$0.hasVideo && $0.media?.isOffline == true }) {
      offlineAudio = true
      if studio.playing { play(studio, selection: nil) }
      return
    }
    let version = studio.revision
    let request = generation
    preparing = true
    defer { if generation == request { preparing = false } }
    do {
      let clips = studio.clips
      let format = studio.format
      let plan = try await PreviewPlan.make(
        clips: clips, format: format, stalled: adaptedRevision == studio.playbackKey)
      let timeline: MediaComposition
      do {
        timeline = try await composer.build(clips, format: plan.format, previews: plan.urls)
        guard generation == request, !Task.isCancelled, version == studio.revision else { return }
        preview = plan
      } catch {
        try Task.checkCancellation()
        guard !plan.leases.isEmpty else { throw error }
        timeline = try await composer.build(clips, format: format)
      }
      guard generation == request, !Task.isCancelled, version == studio.revision else { return }
      let item = AVPlayerItem(asset: timeline.asset)
      canvas = timeline.videoComposition?.renderSize
      item.videoComposition = timeline.videoComposition
      item.audioMix = timeline.audioMix
      #if os(macOS)
        // A paused timeline uses the still renderer. Keep the assembled item
        // and its proxy leases ready without opening any playback hardware.
        pendingItem = item
      #else
        try PreviewOutput.attach(item, to: player)
      #endif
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

  func play(_ studio: Studio, selection: ClipRange?, repeating: Bool = false) {
    if offlineAudio, studio.playing {
      studio.playing = false
      problem = String(localized: "Relink missing audio in Project care before playback.")
      return
    }
    guard studio.playing, studio.imported, !active, !preparing,
      studio.revision == revision
    else { return }
    #if os(macOS)
      if pendingItem == nil && !repeating {
        MacPreviewOutput.shared.refresh()
        guard player.currentItem != nil else {
          fail(studio, MacPreviewOutput.OutputUnavailable().localizedDescription)
          return
        }
      }
    #endif
    if let pendingItem {
      do {
        try PreviewOutput.attach(pendingItem, to: player)
        self.pendingItem = nil
      } catch {
        fail(studio, error.localizedDescription)
        return
      }
    }
    guard let item = player.currentItem else { return }
    #if os(iOS)
      if !repeating {
        do {
          try AVAudioSession.sharedInstance().prepareEditorPlayback()
        } catch {
          fail(studio, error.localizedDescription)
          return
        }
      }
    #endif
    let range = selection.flatMap { $0.valid(in: studio) ? $0 : nil }
    let repeatFrames = loop.flatMap {
      !$0.isEmpty && $0.lowerBound >= 0 && $0.upperBound <= studio.lookup.end ? $0 : nil
    }
    let end = repeatFrames?.upperBound ?? range?.frames.upperBound ?? studio.lookup.end
    if studio.time >= studio.duration { studio.seek(0) }
    let first = repeatFrames?.lowerBound ?? range?.frames.lowerBound ?? studio.playheadFrame
    let clockRate = studio.rate
    item.forwardPlaybackEndTime = clockRate.time(end)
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
      // End notifications, time observations and rate changes can all fire
      // together. Invalidate this pass before the seek, retaining the item
      // and its composition. A delayed pause from the old pass is now inert.
      self.pause()
      if let repeatFrames, self.loop == repeatFrames {
        studio.seek(Double(first) / clockRate.fps)
        self.play(studio, selection: nil, repeating: true)
        return
      }
      studio.playing = false
      studio.seek(Double(range == nil ? end : end - 1) / clockRate.fps, preferring: range?.index)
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
          self.fail(
            studio,
            reason
              ?? String(localized: "Playback stopped. Check that the source file is available."))
        }
      })
    let key = studio.playbackKey
    if adaptedRevision != key,
      UserDefaults.standard.string(forKey: MediaPreviewCache.playbackPreference)
        != MediaPreviewCache.Policy.originals.rawValue
    {
      notifications.append(
        NotificationCenter.default.addObserver(
          forName: AVPlayerItem.playbackStalledNotification, object: item, queue: .main
        ) { [weak self] _ in
          Task { @MainActor in
            guard let self, let studio = self.project, current(self, studio),
              studio.playbackKey == key, self.adaptedRevision != key
            else { return }
            self.adaptedRevision = key
            await self.prepare(studio) { selection }
          }
        })
    }
    status = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
      guard item.status == .failed else { return }
      let message =
        item.error?.localizedDescription ?? String(localized: "This media could not be played.")
      Task { @MainActor in
        guard let self, let studio = self.project, current(self, studio) else { return }
        self.fail(studio, message)
      }
    }
    player.seek(
      to: clockRate.time(first), toleranceBefore: .zero,
      toleranceAfter: .zero
    ) { [weak self] success in
      Task { @MainActor in
        guard let self, let studio = self.project, current(self, studio) else { return }
        guard success else {
          self.fail(studio, String(localized: "Could not seek to the requested frame."))
          return
        }
        self.clock = self.player.addPeriodicTimeObserver(
          forInterval: clockRate.frameDuration, queue: .main
        ) { [weak self] time in
          MainActor.assumeIsolated {
            guard let self, let studio = self.project, current(self, studio), time.isNumeric else {
              return
            }
            let frame = clockRate.frame(at: time)
            if frame >= end {
              finish()
            } else if frame >= first && frame != studio.playheadFrame {
              studio.seek(Double(frame) / clockRate.fps, preferring: range?.index)
            }
          }
        }
        self.player.play()
        self.rate = self.player.observe(\.timeControlStatus, options: [.new]) {
          [weak self] player, _ in
          guard player.timeControlStatus == .paused else { return }
          Task { @MainActor in
            guard let self, let studio = self.project, current(self, studio),
              player.timeControlStatus == .paused
            else { return }
            // The player can report paused just before the end notification,
            // rounded to a hardware audio tick inside the final frame.
            if player.currentTime() >= item.forwardPlaybackEndTime
              || (repeatFrames != nil && player.currentTime() >= clockRate.time(end - 1))
            {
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

#if os(iOS)
  extension AVAudioSession {
    func prepareEditorPlayback() throws {
      // Keep the selected microphone route while ReplayKit is recording.
      if category != .playAndRecord || mode != .videoRecording {
        try setCategory(.playback, mode: .moviePlayback)
      }
      try setActive(true)
    }
  }
#endif
