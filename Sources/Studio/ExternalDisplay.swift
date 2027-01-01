import AVFoundation
import SwiftUI

/// The transport, control overlays and audio output stay on the editing screen.
/// A second muted player reuses the prepared composition and proxy lease.
private struct ProgramFeed: View {
  @ObservedObject var studio: Studio
  @ObservedObject var playback: MediaPlayback
  @State private var monitor = AVPlayer()
  @State private var ready = false
  var body: some View {
    ZStack {
      Color.black
      if playback.active && ready {
        PlaybackSurface(player: monitor)
      } else if !studio.clips.isEmpty {
        if studio.imported {
          CompositePreview(studio: studio, frame: studio.playheadFrame).aspectRatio(
            studio.pictureCanvas, contentMode: .fit)
        } else {
          MediaPicture(
            frame: ReelFrame(studio.playheadFrame, in: studio.clips, lookup: studio.lookup)
          ).aspectRatio(studio.pictureCanvas, contentMode: .fit)
        }
      }
    }.ignoresSafeArea()
      .task(id: playback.active ? playback.player.currentItem.map(ObjectIdentifier.init) : nil) {
        guard playback.active, let item = playback.player.currentItem, playback.canvas != nil else {
          reset()
          return
        }
        let feed = AVPlayerItem(asset: item.asset)
        feed.videoComposition = item.videoComposition
        monitor.isMuted = true
        do {
          try PreviewOutput.attach(feed, to: monitor)
        } catch {
          reset()
          playback.problem = error.localizedDescription
          return
        }
        defer { if monitor.currentItem === feed || monitor.currentItem == nil { reset() } }
        while !Task.isCancelled && playback.player.currentItem === item {
          if feed.status == .failed { return }
          if feed.status == .readyToPlay {
            let clock = playback.player.currentTime()
            let drift = abs((monitor.currentTime() - clock).seconds)
            if !ready || drift > 0.09 {
              await monitor.seek(to: clock, toleranceBefore: .zero, toleranceAfter: .zero)
              guard !Task.isCancelled else { return }
              ready = true
            }
            if playback.player.rate != monitor.rate { monitor.rate = playback.player.rate }
          }
          try? await Task.sleep(for: .milliseconds(ready ? 200 : 40))
        }
      }.onDisappear { reset() }
  }
  private func reset() {
    monitor.pause()
    PreviewOutput.detach(monitor)
    ready = false
  }
}

@MainActor final class DisplayOutput: ObservableObject {
  static let shared = DisplayOutput()
  @Published private(set) var active = false
  #if os(macOS)
    private var window: NSWindow?
    private var token: NSObjectProtocol?
    var screen: NSScreen? {
      let current = NSApp.mainWindow?.screen ?? NSScreen.main
      return NSScreen.screens.first { $0 != current }
    }
    func start(_ studio: Studio, _ playback: MediaPlayback) {
      stop()
      guard let target = screen else { return }
      let panel = NSWindow(
        contentRect: target.frame, styleMask: .borderless, backing: .buffered, defer: false)
      panel.isReleasedWhenClosed = false
      panel.backgroundColor = .black
      panel.ignoresMouseEvents = true
      panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
      panel.contentViewController = NSHostingController(
        rootView: ProgramFeed(studio: studio, playback: playback))
      panel.setFrame(target.frame, display: true)
      panel.level = .statusBar
      panel.orderFrontRegardless()
      window = panel
      active = true
      token = NotificationCenter.default.addObserver(
        forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
      ) { [weak self] _ in
        Task { @MainActor in self?.stop() }
      }
    }
    func stop() {
      if let token {
        NotificationCenter.default.removeObserver(token)
        self.token = nil
      }
      window?.orderOut(nil)
      window?.contentViewController = nil
      window = nil
      active = false
    }
  #else
    @Published var scene: UIWindowScene?
    private var window: UIWindow?
    func start(_ studio: Studio, _ playback: MediaPlayback) {
      stop()
      guard let scene else { return }
      let panel = UIWindow(windowScene: scene)
      panel.rootViewController = UIHostingController(
        rootView: ProgramFeed(studio: studio, playback: playback))
      panel.isHidden = false
      window = panel
      active = true
    }
    func stop() {
      window?.isHidden = true
      window?.rootViewController = nil
      window = nil
      active = false
    }
  #endif
}

#if os(iOS)
  final class MonitorApplication: NSObject, UIApplicationDelegate {
    func application(
      _ application: UIApplication, configurationForConnecting session: UISceneSession,
      options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
      let config = UISceneConfiguration(name: nil, sessionRole: session.role)
      if session.role == .windowExternalDisplayNonInteractive {
        config.delegateClass = MonitorScene.self
      }
      return config
    }
  }
  final class MonitorScene: NSObject, UIWindowSceneDelegate {
    func scene(
      _ scene: UIScene, willConnectTo session: UISceneSession,
      options connectionOptions: UIScene.ConnectionOptions
    ) {
      guard session.role == .windowExternalDisplayNonInteractive,
        let scene = scene as? UIWindowScene
      else { return }
      DisplayOutput.shared.scene = scene
    }
    func sceneDidDisconnect(_ scene: UIScene) {
      if scene === DisplayOutput.shared.scene {
        DisplayOutput.shared.stop()
        DisplayOutput.shared.scene = nil
      }
    }
  }
#endif

struct MonitorPanel: View {
  @ObservedObject var studio: Studio
  let playback: MediaPlayback
  @ObservedObject private var monitor = DisplayOutput.shared
  @State private var target = ""
  private func update() {
    #if os(macOS)
      target = monitor.screen?.localizedName ?? ""
    #else
      target = monitor.scene == nil ? "" : String(localized: "Connected display")
    #endif
  }
  var body: some View {
    Form {
      Section {
        if target.isEmpty {
          ContentUnavailableView(
            "Connect a second screen", systemImage: "display.2",
            description: Text(
              "Use an extended display. Screen mirroring also shows the editing controls."))
        } else {
          Label(target, systemImage: "display")
          Toggle(
            "Show clean program",
            isOn: Binding(
              get: { monitor.active },
              set: { on in
                if on { monitor.start(studio, playback) } else { monitor.stop() }
              })
          ).toggleStyle(.switch)
        }
      } header: {
        Text("Video output")
      } footer: {
        Text(
          "The second screen shows only the picture. Sound, transport controls and meters stay here. Preview quality follows playback settings."
        )
      }
    }.formStyle(.grouped).navigationTitle("External display").onAppear { update() }
      #if os(macOS)
        .onReceive(
          NotificationCenter.default.publisher(
            for: NSApplication.didChangeScreenParametersNotification)
        ) { _ in update() }
      #else
        .onChange(of: monitor.scene) { update() }
      #endif
  }
}
