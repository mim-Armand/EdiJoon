import SwiftUI

struct MonitorActions {
  let openTool: (StudioTool) -> Void
  let project: (ProjectAction) -> Void
  let screen: ProjectWorkspace.Screen
  let canExport: Bool
  let canCopyMedia: Bool
  let focus: MonitorFocus
  let toggleProgram: () -> Void
  let togglePane: (MonitorPane) -> Void
  let toggleWindow: () -> Void
  let toggleSound: () -> Void
  let togglePin: () -> Void
  let edit: ((RangeEdit) -> Void)?
  let ripple: (() -> Void)?
  let adjust: ((Int) -> Void)?
  let paste: (() -> Void)?
}

private struct MonitorKey: FocusedValueKey {
  typealias Value = MonitorActions
}

extension FocusedValues {
  var pairedMonitor: MonitorActions? {
    get { self[MonitorKey.self] }
    set { self[MonitorKey.self] = newValue }
  }
}

@MainActor struct MonitorCommands: Commands {
  @ObservedObject private var recents = RecentProjects.shared
  @FocusedValue(\.pairedMonitor) var monitor
  var body: some Commands {
    #if os(macOS)
      CommandGroup(replacing: .newItem) {
        Button("Welcome to EdiJoon") { monitor?.project(.welcome) }
          .disabled(monitor == nil || monitor?.screen == .welcome)
        Divider()
        Button("New Project") { monitor?.project(.new) }.keyboardShortcut("n")
          .disabled(monitor == nil)
        Button("Open Project…") { monitor?.project(.open) }.keyboardShortcut("o")
          .disabled(monitor == nil)
        Menu("Open Recent") {
          ForEach(recents.entries) { entry in
            Button(entry.title + " — " + entry.detail) { monitor?.project(.recent(entry)) }
          }
          if !recents.entries.isEmpty { Divider() }
          Button("Recent Projects and Drafts…") { monitor?.project(.recents) }
        }.disabled(monitor == nil)
        Button("Open Sample Project") { monitor?.project(.sample) }.disabled(monitor == nil)
        Divider()
        Button("Save Project") { monitor?.project(.save) }.keyboardShortcut("s")
          .disabled(monitor == nil || monitor?.screen == .welcome)
        Button("Save Project As…") { monitor?.project(.saveAs) }
          .keyboardShortcut("s", modifiers: [.command, .shift]).disabled(
            monitor == nil || monitor?.screen == .welcome)
        Button("Save a Copy with Media…") { monitor?.project(.portable) }
          .disabled(monitor?.canCopyMedia != true)
        Divider()
        Button("Export…") { monitor?.project(.export) }.keyboardShortcut("e")
          .disabled(monitor?.canExport != true)
      }
      CommandGroup(replacing: .appSettings) {
        Button("Settings…") { monitor?.project(.settings) }.keyboardShortcut(",")
          .disabled(monitor == nil)
      }
      CommandGroup(replacing: .help) {
        Button("Support") { NSWorkspace.shared.open(EdiJoonLinks.support) }
        Button("Privacy Policy") { NSWorkspace.shared.open(EdiJoonLinks.privacyPolicy) }
      }
      // Route the standard editing shortcuts to the timeline only while its
      // window is focused. Text editors in sheets keep the system pasteboard.
      if let monitor, monitor.screen == .timeline {
        CommandGroup(replacing: .pasteboard) {
          Button("Cut selection") { monitor.edit?(.cut) }.keyboardShortcut("x").disabled(
            monitor.edit == nil)
          Button("Copy selection") { monitor.edit?(.copy) }.keyboardShortcut("c").disabled(
            monitor.edit == nil)
          Button("Paste at playhead") { monitor.paste?() }.keyboardShortcut("v").disabled(
            monitor.paste == nil)
          Button("Delete selection") { monitor.edit?(.delete) }
            .keyboardShortcut(.delete, modifiers: []).disabled(monitor.edit == nil)
          Button("Ripple delete on this lane") { monitor.ripple?() }
            .keyboardShortcut(.delete, modifiers: [.shift]).disabled(monitor.ripple == nil)
          if let adjust = monitor.adjust {
            Divider()
            Button("Decrease by one frame") { adjust(-1) }.keyboardShortcut(
              .leftArrow, modifiers: [])
            Button("Increase by one frame") { adjust(1) }.keyboardShortcut(
              .rightArrow, modifiers: [])
          }
        }
      }
    #endif
    CommandMenu("Tools") {
      ForEach(Array(StudioTool.basic.enumerated()), id: \.offset) { index, tool in
        Button(LocalizedStringKey(tool.rawValue)) { monitor?.openTool(tool) }
          .keyboardShortcut(
            KeyEquivalent(Character(String(index + 1))), modifiers: [.command, .option]
          )
          .disabled(
            monitor == nil || monitor?.screen == .welcome
              || (monitor?.screen != .timeline
                && tool.needsClips)
          )
      }
      Divider()
      ForEach(StudioTool.creator) { tool in
        Button(LocalizedStringKey(tool.rawValue)) { monitor?.openTool(tool) }
          .disabled(
            monitor == nil || monitor?.screen == .welcome
              || (monitor?.screen != .timeline && tool.needsClips))
      }
      Menu("Studio") {
        ForEach(StudioTool.specialist) { tool in
          Button(LocalizedStringKey(tool.rawValue)) { monitor?.openTool(tool) }
            .disabled(
              monitor == nil || monitor?.screen == .welcome
                || (monitor?.screen != .timeline && tool.needsClips))
        }
      }
    }
    CommandMenu("Monitor") {
      Button(monitor?.focus.pane == nil ? "Enlarge program" : "Restore comparison") {
        monitor?.toggleProgram()
      }.keyboardShortcut("f", modifiers: []).disabled(monitor?.screen != .timeline)
      if let monitor, monitor.screen == .timeline {
        Button(monitor.focus.fullWindow ? "Show timeline" : "Fill window") {
          monitor.toggleWindow()
        }.keyboardShortcut("f", modifiers: .shift)
        Divider()
        ForEach(Array(MonitorPane.allCases.enumerated()), id: \.offset) { index, pane in
          Button(monitor.focus.pane == pane ? "Restore comparison" : "Maximize " + pane.title) {
            monitor.togglePane(pane)
          }
          .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: [])
        }
      }
      Divider()
      Button("Toggle reference pin") { monitor?.togglePin() }
        .keyboardShortcut("p", modifiers: []).disabled(monitor?.screen != .timeline)
      Button("Toggle audio layers") {
        monitor?.toggleSound()
      }
      .keyboardShortcut("w", modifiers: []).disabled(monitor?.screen != .timeline)
    }
  }
}

#if os(macOS)
  /// A single SwiftUI editor window handles both the close button and Quit.
  /// Return immediately while a save panel or an asynchronous save is pending.
  @MainActor final class ProjectApplication: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
      let saved = UserDefaults.standard.string(forKey: JoonMascot.key)
      JoonDock.apply(saved.flatMap(JoonMascot.init(rawValue:)) ?? .all)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
      guard let editor = ProjectWindow.Bridge.active else { return .terminateNow }
      return editor.canLeave(quitting: true) ? .terminateNow : .terminateCancel
    }
  }

  struct ProjectWindow: NSViewRepresentable {
    let workspace: ProjectWorkspace
    let studio: Studio
    let skim: Skimmer

    func makeNSView(context: Context) -> Bridge {
      Bridge(workspace: workspace, studio: studio, skim: skim)
    }
    func updateNSView(_ view: Bridge, context: Context) {}

    final class Bridge: NSView, NSWindowDelegate {
      static weak var active: Bridge?
      private weak var original: NSWindowDelegate?
      private let workspace: ProjectWorkspace
      private let studio: Studio
      private let skim: Skimmer
      private var authorized = false

      init(workspace: ProjectWorkspace, studio: Studio, skim: Skimmer) {
        self.workspace = workspace
        self.studio = studio
        self.skim = skim
        super.init(frame: .zero)
      }
      required init?(coder: NSCoder) { nil }

      override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let window, window.delegate === self {
          window.delegate = original
          if Self.active === self { Self.active = nil }
        }
        super.viewWillMove(toWindow: newWindow)
      }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, window.delegate !== self else { return }
        Self.active = self
        original = window.delegate
        window.delegate = self
      }

      // Keep SwiftUI in charge of sizing, focus and all other window events.
      override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || original?.responds(to: selector) == true
      }
      override func forwardingTarget(for selector: Selector!) -> Any? {
        original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
      }

      func windowShouldClose(_ sender: NSWindow) -> Bool {
        canLeave(quitting: false) && (original?.windowShouldClose?(sender) ?? true)
      }

      func canLeave(quitting: Bool) -> Bool {
        guard !MacRecorder.isCapturing else {
          studio.announce("Stop recording and wait for your take to save before closing.")
          NSSound.beep()
          return false
        }
        if authorized { return true }
        guard !workspace.busy else {
          studio.announce("Finish or cancel the current operation before closing.")
          NSSound.beep()
          return false
        }
        guard workspace.dirty(studio, skim) || workspace.autosaving else { return true }
        guard let window, window.attachedSheet == nil else { return false }
        window.makeKeyAndOrderFront(nil)
        workspace.request(
          .finish { [weak self] in
            guard let self, let window = self.window else { return }
            self.authorized = true
            if quitting { NSApp.terminate(nil) } else { window.performClose(nil) }
            self.authorized = false
          }, studio: studio, skim: skim)
        return false
      }
    }
  }
#endif

struct StudioScene: App {
  #if os(macOS)
    @NSApplicationDelegateAdaptor(ProjectApplication.self) private var appDelegate
  #else
    @UIApplicationDelegateAdaptor(MonitorApplication.self) private var monitorDelegate
    @Environment(\.scenePhase) private var phase
  #endif
  var body: some Scene {
    #if os(macOS)
      Window("EdiJoon", id: "editor") {
        TimelineRoom(desktop: true).ignoresSafeArea().frame(
          minWidth: 1060, minHeight: 690)
      }.windowStyle(.hiddenTitleBar).defaultSize(width: 1280, height: 800).commands {
        MonitorCommands()
      }
    #else
      WindowGroup { TimelineRoom(desktop: false) }
        .commands { MonitorCommands() }
        .onChange(of: phase, initial: true) { _, state in
          let app = UIApplication.shared
          if state == .active, app.supportsAlternateIcons {
            JoonIconChange.shared.reconcile(iconName: app.alternateIconName)
          }
        }
    #endif
  }
}

@main struct EdiJoon {
  @MainActor static func main() {
    #if os(macOS)
      let args = CommandLine.arguments
      if args.count == 3, args[1] == "--render" {
        Capture.run(folder: args[2])
        return
      }
    #endif
    #if os(macOS) && SWIFT_PACKAGE
      // Interactive editing needs the signed Mac app and its entitlements.
      print("Use Scripts/build.sh bundle to build the Mac app with audio and recording support.")
    #else
      StudioScene.main()
    #endif
  }
}
