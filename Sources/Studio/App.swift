import SwiftUI

enum Concept: Int, CaseIterable, Identifiable {
  case cutline = 1
  case orbit, script, duet, mixer, canvas, precision, story, poster, grade, compare, pulse
  var id: Int { rawValue }
  var name: String { String(describing: self).capitalized }
  var number: String { String(format: "%02d", id) }
  var light: Bool { [.script, .duet, .story, .poster].contains(self) }
  var first: Int {
    switch self {
    case .orbit, .poster: 3
    case .mixer, .pulse: 2
    case .grade, .script: 4
    case .compare: 5
    default: 1
    }
  }
}

struct Editor: View {
  @StateObject private var studio = Studio()
  @State var design: Concept = .cutline
  var capture = false
  var desktop = false
  @Environment(\.accessibilityReduceMotion) private var reduced
  var body: some View {
    GeometryReader { g in
      let phone = g.size.width < 690
      VStack(spacing: 0) {
        header(phone: phone)
        Group {
          if g.size.height < 590 && design != .poster {
            ScrollView { workspace.frame(height: 616) }
          } else {
            workspace
          }
        }.id(design).frame(maxWidth: .infinity, maxHeight: .infinity)
          .transition(reduced ? .identity : .opacity.combined(with: .scale(scale: 0.986)))
      }.background((design.light ? Color(hex: 0xf6f6f4) : Color.night).ignoresSafeArea())
        .overlay(alignment: .bottom) {
          if let text = studio.notice {
            Text(text).font(.system(size: 14, weight: .medium)).padding(14)
              .background(.regularMaterial, in: .capsule).shadow(radius: 10).padding(.bottom, 48)
              .allowsHitTesting(false)
          }
        }
    }.environment(\.colorScheme, design.light ? .light : .dark)
      .sheet(isPresented: $studio.sheet) { AgentReview(studio: studio) }
      .onChange(of: studio.sheet) { if studio.sheet { studio.playing = false } }
      .task(id: studio.playing) {
        guard studio.playing else { return }
        if studio.time >= studio.duration { studio.seek(0) }
        let clock = ContinuousClock()
        var last = clock.now
        while studio.playing {
          do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
          let now = clock.now
          let dt = (now - last).components
          studio.seek(studio.time + Double(dt.seconds) + Double(dt.attoseconds) / 1e18)
          last = now
          if studio.time >= studio.duration { studio.playing = false }
        }
      }
      .onAppear { selectSample(design) }
      .transaction {
        if reduced || capture {
          $0.disablesAnimations = true
          $0.animation = nil
        }
      }
  }
  func selectSample(_ c: Concept) {
    if studio.revision == 0, let i = studio.clips.firstIndex(where: { $0.art == c.first }) {
      studio.select(i)
    }
  }
  func choose(_ c: Concept) {
    guard c != design else { return }
    studio.playing = false
    withAnimation(.smooth(duration: 0.28)) {
      design = c
      selectSample(c)
    }
  }
  func header(phone: Bool) -> some View {
    HStack(spacing: phone ? 0 : 8) {
      if desktop {
        HStack(spacing: 8) {
          if capture {
            ForEach([0xff5f57, 0xfebc2e, 0x28c840], id: \.self) { n in
              Circle().fill(Color(hex: n)).frame(width: 12, height: 12)
            }
          }
        }.frame(width: 65, alignment: .leading)
      }
      Menu {
        ForEach(Concept.allCases) { c in
          Button {
            choose(c)
          } label: {
            if c == design {
              Label("\(c.number)   \(c.name)", systemImage: "checkmark")
            } else {
              Text("\(c.number)   \(c.name)")
            }
          }
        }
      } label: {
        HStack(spacing: 8) {
          Image(systemName: "square.grid.2x2").font(.system(size: 14, weight: .semibold))
          Text(design.number).monospacedDigit().opacity(0.6)
          Text(design.name).fontWeight(.semibold)
          Image(systemName: "chevron.down").font(.caption2)
        }.font(.system(size: 14)).padding(.horizontal, 11).frame(height: 34)
          .background(.primary.opacity(0.065), in: .capsule)
      }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Choose design, \(design.name)")
      if !phone {
        IconKey("chevron.left", "Previous design", size: 12, hit: 28) {
          choose(Concept.allCases[(design.id + 10) % 12])
        }.keyboardShortcut("[", modifiers: [.command, .shift])
        IconKey("chevron.right", "Next design", size: 12, hit: 28) {
          choose(Concept.allCases[design.id % 12])
        }.keyboardShortcut("]", modifiers: [.command, .shift])
      }
      Spacer()
      IconKey("arrow.uturn.backward", "Undo", hit: 36, action: studio.undo).disabled(
        !studio.canUndo
      ).keyboardShortcut("z")
      IconKey("arrow.uturn.forward", "Redo", hit: 36, action: studio.redo).disabled(!studio.canRedo)
        .keyboardShortcut("z", modifiers: [.command, .shift])
      if !phone { Divider().frame(height: 18).padding(.horizontal, 6) }
      Pill(
        "Joon", "sparkles", bg: design.light ? Color(hex: 0x26252b) : Color.white.opacity(0.115),
        ink: .white, action: studio.agent
      ).keyboardShortcut("j")
    }.padding(.horizontal, phone ? 12 : 18).frame(height: phone ? 54 : 58)
      .overlay {
        if !phone {
          HStack(spacing: 9) {
            Text("Northbound").font(.system(size: 15, weight: .semibold))
            Text("4K  ·  30 fps").foregroundStyle(.secondary).font(.system(size: 12))
          }.allowsHitTesting(false)
        }
      }
  }
  @ViewBuilder var workspace: some View {
    switch design {
    case .cutline: CutlineEditor(studio: studio)
    case .orbit: OrbitEditor(studio: studio)
    case .script: ScriptEditor(studio: studio)
    case .duet: DuetEditor(studio: studio)
    case .mixer: MixerEditor(studio: studio)
    case .canvas: CanvasEditor(studio: studio)
    case .precision: PrecisionEditor(studio: studio)
    case .story: StoryEditor(studio: studio)
    case .poster: PosterEditor(studio: studio)
    case .grade: GradeEditor(studio: studio)
    case .compare: CompareEditor(studio: studio)
    case .pulse: PulseEditor(studio: studio)
    }
  }
}

struct MonitorActions {
  let focus: MonitorFocus
  let tandem: Bool
  let available: Set<MonitorPane>
  let toggleProgram: () -> Void
  let togglePane: (MonitorPane) -> Void
  let toggleWindow: () -> Void
  let toggleSound: () -> Void
  let togglePin: () -> Void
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
    CommandMenu("Monitor") {
      Button(monitor?.focus.pane == nil ? "Enlarge program" : "Restore comparison") {
        monitor?.toggleProgram()
      }.keyboardShortcut("f", modifiers: []).disabled(monitor == nil)
      if let monitor, monitor.tandem {
        Button(monitor.focus.fullWindow ? "Show timeline" : "Fill window") {
          monitor.toggleWindow()
        }.keyboardShortcut("f", modifiers: .shift)
        Divider()
        ForEach(Array(MonitorPane.allCases.enumerated()), id: \.offset) { index, pane in
          Button(monitor.focus.pane == pane ? "Restore comparison" : "Maximize " + pane.title) {
            monitor.togglePane(pane)
          }
          .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: [])
          .disabled(!monitor.available.contains(pane) && monitor.focus.pane != pane)
        }
      }
      Divider()
      Button("Toggle reference pin") { monitor?.togglePin() }
        .keyboardShortcut("p", modifiers: []).disabled(monitor == nil)
      Button("Toggle waveform") { monitor?.toggleSound() }
        .keyboardShortcut("w", modifiers: []).disabled(monitor == nil)
    }
  }
}

struct StudioScene: App {
  private var timeline: TimelineDesign {
    let args = CommandLine.arguments
    let old = args.contains("--timeline")
    let group = old ? TimelineDesign.original : TimelineDesign.paired
    guard let i = args.firstIndex(of: old ? "--timeline" : "--paired"), i + 1 < args.count,
      let n = Int(args[i + 1]), (1...group.count).contains(n)
    else { return group[0] }
    return group[n - 1]
  }
  @ViewBuilder private func content(desktop: Bool) -> some View {
    if CommandLine.arguments.contains("--design") {
      Editor(design: initialDesign, desktop: desktop)
    } else {
      TimelineRoom(design: timeline, desktop: desktop)
    }
  }
  private var initialDesign: Concept {
    let args = CommandLine.arguments
    guard let i = args.firstIndex(of: "--design"), i + 1 < args.count,
      let n = Int(args[i + 1]), let c = Concept(rawValue: n)
    else { return .cutline }
    return c
  }
  var body: some Scene {
    #if os(macOS)
      Window("EdiJoon", id: "editor") {
        content(desktop: true).ignoresSafeArea().frame(
          minWidth: 1060, minHeight: 690)
      }.windowStyle(.hiddenTitleBar).defaultSize(width: 1280, height: 800).commands {
        MonitorCommands()
      }
    #else
      WindowGroup { content(desktop: false) }.commands { MonitorCommands() }
    #endif
  }
}

@main struct EdiJoon {
  @MainActor static func main() {
    #if os(macOS)
      let args = CommandLine.arguments
      if args.count >= 3, ["--render", "--timelines", "--fusions"].contains(args[1]) {
        Capture.run(
          folder: args[2], only: args.dropFirst(3).compactMap(Int.init),
          timelines: args[1] != "--render", paired: args[1] == "--fusions")
        return
      }
    #endif
    StudioScene.main()
  }
}
