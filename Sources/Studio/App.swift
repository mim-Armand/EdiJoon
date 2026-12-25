import SwiftUI

struct MonitorActions {
  let project: (ProjectAction) -> Void
  let canExport: Bool
  let focus: MonitorFocus
  let toggleProgram: () -> Void
  let togglePane: (MonitorPane) -> Void
  let toggleWindow: () -> Void
  let toggleSound: () -> Void
  let togglePin: () -> Void
  let edit: ((RangeEdit) -> Void)?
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

struct MonitorCommands: Commands {
  @FocusedValue(\.pairedMonitor) var monitor
  var body: some Commands {
    #if os(macOS)
      CommandGroup(replacing: .newItem) {
        Button("New Project") { monitor?.project(.new) }.keyboardShortcut("n")
          .disabled(monitor == nil)
        Button("Open Project…") { monitor?.project(.open) }.keyboardShortcut("o")
          .disabled(monitor == nil)
        Divider()
        Button("Save Project") { monitor?.project(.save) }.keyboardShortcut("s")
          .disabled(monitor == nil)
        Button("Save Project As…") { monitor?.project(.saveAs) }
          .keyboardShortcut("s", modifiers: [.command, .shift]).disabled(monitor == nil)
        Divider()
        Button("Export…") { monitor?.project(.export) }.keyboardShortcut("e")
          .disabled(monitor?.canExport != true)
      }
      CommandGroup(replacing: .appSettings) {
        Button("Settings…") { monitor?.project(.settings) }.keyboardShortcut(",")
          .disabled(monitor == nil)
      }
      // Route the standard editing shortcuts to the timeline only while its
      // window is focused. Text editors in sheets keep the system pasteboard.
      if let monitor {
        CommandGroup(replacing: .pasteboard) {
          Button("Cut selection") { monitor.edit?(.cut) }.keyboardShortcut("x").disabled(
            monitor.edit == nil)
          Button("Copy selection") { monitor.edit?(.copy) }.keyboardShortcut("c").disabled(
            monitor.edit == nil)
          Button("Paste at playhead") { monitor.paste?() }.keyboardShortcut("v").disabled(
            monitor.paste == nil)
          Button("Delete selection") { monitor.edit?(.delete) }
            .keyboardShortcut(.delete, modifiers: []).disabled(monitor.edit == nil)
        }
      }
    #endif
    CommandMenu("Monitor") {
      Button(monitor?.focus.pane == nil ? "Enlarge program" : "Restore comparison") {
        monitor?.toggleProgram()
      }.keyboardShortcut("f", modifiers: []).disabled(monitor == nil)
      if let monitor {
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
        .keyboardShortcut("p", modifiers: []).disabled(monitor == nil)
      Button("Toggle audio layers") {
        monitor?.toggleSound()
      }
      .keyboardShortcut("w", modifiers: []).disabled(monitor == nil)
    }
  }
}

struct StudioScene: App {
  var body: some Scene {
    #if os(macOS)
      Window("EdiJoon", id: "editor") {
        TimelineRoom(desktop: true).ignoresSafeArea().frame(
          minWidth: 1060, minHeight: 690)
      }.windowStyle(.hiddenTitleBar).defaultSize(width: 1280, height: 800).commands {
        MonitorCommands()
      }
    #else
      WindowGroup { TimelineRoom(desktop: false) }.commands { MonitorCommands() }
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
    StudioScene.main()
  }
}
