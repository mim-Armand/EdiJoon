import SwiftUI

struct TimelineRoom: View {
  @StateObject var studio = Studio(motion: true, independent: true)
  @StateObject var skim = Skimmer()
  @State var design: TimelineDesign = .tandem
  var desktop = false
  var capture = false
  var reviewing = false
  @State private var help = false
  @State private var archive = false
  @State private var layerOverride: Bool?
  @State private var soundOverride: Bool?
  @State private var audioExpanded = true
  @State private var showCuts = false
  @State private var focus = MonitorFocus()
  var solo: Bool { focus.pane != nil }
  @State private var pin: ReelFrame?
  var layered: Bool { d.isPaired ? layerOverride ?? d.startsLayered : d.startsLayered }
  var sound: Bool { d == .tandem || (soundOverride ?? d.startsWithSound) }

  @Environment(\.accessibilityReduceMotion) private var reduced
  var d: TimelineDesign { design }
  var body: some View {
    GeometryReader { geo in
      let compact = geo.size.width < 700
      let short = geo.size.height < 535
      let inset: CGFloat =
        compact ? (d == .tandem ? 12 : layered ? 21 : 14) : (d.immersive ? 22 : 32)
      let w = max(1, geo.size.width - 2 * inset)
      let gutter: CGFloat = d == .tandem ? (compact ? 36 : 46) : 0
      let railW = max(1, w - gutter)
      let bottom: CGFloat = compact ? 10 : 16
      let enlarged = solo && d == .tandem
      let head: CGFloat = short ? 40 : compact ? 54 : enlarged ? 50 : 60
      let bar: CGFloat = compact ? 96 : 58
      let nav: CGFloat =
        d.isPaired
        ? (short ? 29 : enlarged ? 38 : compact ? 49 : (d == .balance || d == .switcher ? 68 : 56))
        : (d == .navigator ? 64 : 26)
      let trackH = trackHeight(height: geo.size.height, short: short, compact: compact)
      let layout = RailLayout(
        design: d, width: railW, height: trackH,
        layerOverride: d.isPaired ? layerOverride : nil,
        soundOverride: d.isPaired ? sound : nil, independent: studio.independent,
        audioExpanded: audioExpanded, audioFocus: skim.audioFocus)
      let map = skim.map(studio, d, width: railW)
      let parked = ReelFrame(studio.playheadFrame, in: studio.clips)
      let view = skim.pointer.map { x in
        let frame = map.frame(at: x)
        return ReelFrame(frame, in: studio.clips, skimLayer: skim.skimLayer)
      }
      let shots = ShotComparison(
        clips: studio.clips, playhead: parked.time, preview: view, pin: pin?.time,
        pinIndex: pin?.index, program: studio.program)
      let shortBar: CGFloat = compact ? 47 : 50
      let controls = short ? shortBar : bar
      let mH =
        focus.fullWindow
        ? geo.size.height
        : max(56, geo.size.height - head - bottom - controls - nav - trackH - 8)
      ZStack(alignment: .top) {
        d.surface.ignoresSafeArea()
        if d.immersive && !solo {
          MotionFrame(art: parked.art, frame: parked.frame).frame(
            width: geo.size.width, height: geo.size.height
          )
          .overlay(
            LinearGradient(
              stops: [
                .init(color: .black.opacity(0.65), location: 0),
                .init(color: .clear, location: 0.26), .init(color: .clear, location: 0.53),
                .init(color: .black.opacity(0.85), location: 0.83),
                .init(color: .black, location: 1),
              ], startPoint: .top, endPoint: .bottom))
        }
        VStack(spacing: 0) {
          if !focus.fullWindow { header(compact, w).frame(height: head) }
          if !focus.fullWindow && d.isPaired && d.barPlacement == .abovePicture {
            navigator(height: nav, width: w, preview: view)
          }
          Group {
            if d.isPaired {
              PairedMonitor(
                d: d, shots: shots,
                clips: studio.clips, showCuts: showCuts, focus: $focus,
                seek: { frame in
                  idle()
                  skim.clearRange()
                  studio.seek(Double(frame.time) / Studio.fps, preferring: frame.index)
                },
                pickReference: { frame in
                  idle()
                  pin = pin == frame ? nil : frame
                })
            } else if d == .theatre {
              Color.clear.contentShape(.rect).onTapGesture { toggle() }
            } else {
              TimelineMonitor(
                studio: studio, design: d, preview: view, picture: parked, phone: compact
              ) { frame in
                idle()
                skim.clearRange()
                studio.seek(Double(frame) / Studio.fps)
              }
            }
          }.frame(width: focus.fullWindow || enlarged ? geo.size.width : w, height: mH).id(d)
            .transition(reduced ? .identity : .opacity.combined(with: .scale(scale: 0.99)))
          if !focus.fullWindow {
            Color.clear.frame(height: 8)
            if d.barPlacement == .aboveTracks { navigator(height: nav, width: w, preview: view) }
            HStack(spacing: 0) {
              if d == .tandem {
                TrackHeaders(layout: layout, width: gutter, video: toggleLayers, audio: toggleSound)
              }
              FrameRail(studio: studio, skim: skim, d: d, layout: layout, map: map, preview: view)
                .frame(width: railW, height: trackH)
                .overlay(alignment: .topLeading) {
                  if let view, let x = skim.pointer {
                    ReviewBubble(
                      d: d, f: view, x: x, width: railW, clips: studio.clips,
                      skimLayer: skim.skimLayer,
                      clearance: bubbleClearance(width: w, height: mH, nav: nav)
                    )
                    .frame(height: 0, alignment: .bottom)
                    .transition(
                      reduced
                        ? .identity : .opacity.combined(with: .scale(scale: 0.91, anchor: .bottom)))
                  }
                }
                .animation(reduced ? nil : .smooth(duration: 0.13), value: view != nil)
            }
            .animation(reduced ? nil : .smooth(duration: 0.16), value: skim.audioFocus)
            .zIndex(5)
            if d.barPlacement == .belowTracks { navigator(height: nav, width: w, preview: view) }
            toolRow(compact: compact, short: short, width: w).frame(width: w, height: controls)
            Spacer(minLength: 0)
          }
        }.foregroundStyle(d.ink)
        if focus.fullWindow {
          transport(compact: compact)
            .padding(.horizontal, compact ? 8 : 18).padding(.vertical, 3)
            .foregroundStyle(.white).background(.black.opacity(0.68), in: .capsule)
            .padding(.bottom, bottom)
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
      }
      .frame(width: geo.size.width, height: geo.size.height)
      .animation(reduced ? nil : .smooth(duration: 0.22), value: focus)
      .focusedSceneValue(\.pairedMonitor, monitorCommands)
      .onChange(of: focus.fullWindow) { if focus.fullWindow { skim.stop() } }
      .onAppear {
        skim.reduced = reduced
        skim.setUp(studio, design: d, width: railW, reviewing: reviewing)
      }
      .onChange(of: geo.size) { skim.stop() }
      .onChange(of: reduced) { skim.reduced = reduced }
      .onChange(of: d) {
        skim.setUp(studio, design: d, width: railW, reviewing: reviewing, selectSample: false)
      }
      .overlay(alignment: .bottom) {
        if let message = studio.notice {
          Text(message).font(.callout).padding(12).background(.regularMaterial, in: .capsule)
            .shadow(radius: 6).padding(.bottom, 32).allowsHitTesting(false)
        }
      }
    }.environment(\.colorScheme, d.light ? .light : .dark)
      .transaction {
        if reduced || capture {
          $0.disablesAnimations = true
          $0.animation = nil
        }
      }
      .disabled(studio.sheet || help || archive)
      .sheet(isPresented: $studio.sheet) { AgentReview(studio: studio) }
      .sheet(isPresented: $help) { guide }
      .sheet(isPresented: $archive) {
        VStack(spacing: 0) {
          HStack {
            Text("Earlier studies").font(.headline)
            Spacer()
            Button("Done") { archive = false }
          }.padding(12)
          Editor(design: .grade)
        }
        #if os(macOS)
          .frame(width: 1080, height: 710)
        #endif
      }
      .onChange(of: studio.revision) {
        pin = nil
        skim.clearRange()
        skim.stop()
        skim.follow(studio)
      }
      .onChange(of: studio.playheadFrame) { skim.follow(studio) }
      .task(id: studio.playing) {
        guard studio.playing else { return }
        if studio.time >= studio.duration { studio.seek(0) }
        let clock = ContinuousClock()
        var last = clock.now
        while studio.playing {
          do { try await Task.sleep(for: .milliseconds(32)) } catch { return }
          let now = clock.now
          let dt = (now - last).components
          let next = studio.time + Double(dt.seconds) + Double(dt.attoseconds) / 1e18
          if let range = skim.selection.value, range.valid(in: studio) {
            let last = Double(range.frames.upperBound - 1) / Studio.fps
            studio.seek(min(last, next), preferring: range.index)
            if next >= last { studio.playing = false }
          } else {
            studio.seek(next)
          }
          last = now
          if studio.time >= studio.duration { studio.playing = false }
        }
      }
  }
  var monitorCommands: MonitorActions? {
    guard d.isPaired, !archive, !help, !studio.sheet else { return nil }
    return MonitorActions(
      focus: focus, tandem: d == .tandem, toggleProgram: toggleProgram,
      togglePane: { focus.toggle($0) }, toggleWindow: { focus.toggleWindow() },
      toggleSound: toggleSound, togglePin: togglePin)
  }
  func toggleProgram() {
    focus.toggle(focus.pane ?? .program)
  }
  func idle() {
    studio.playing = false
    skim.stop()
  }
  func toggle() {
    skim.stop()
    if !studio.playing, let range = skim.selection.value, range.valid(in: studio) {
      studio.seek(Double(range.frames.lowerBound) / Studio.fps, preferring: range.index)
    }
    studio.playing.toggle()
  }
  func choose(_ next: TimelineDesign) {
    guard d != next else { return }
    idle()
    withAnimation(reduced ? nil : .smooth(duration: 0.22)) {
      showCuts = false
      focus = MonitorFocus()
      design = next
    }
  }
  func bubbleClearance(width: CGFloat, height: CGFloat, nav: CGFloat) -> CGFloat {
    if d.barPlacement == .aboveTracks { return nav }
    if d == .shelf && !showCuts && !solo {
      return ShelfLayout(width: width, height: height).clearance
    }
    return 0
  }
  func trackHeight(height: CGFloat, short: Bool, compact: Bool) -> CGFloat {
    if !d.isPaired {
      let desired: CGFloat = [203, 171, 143, 278, 184, 169, 112, 231, 158][d.id]
      return short ? max(96, min(150, desired * 0.68)) : min(desired, height * 0.345)
    }
    if d == .tandem {
      let video: CGFloat =
        layered ? (solo ? 88 : compact ? 112 : 134) : (solo ? 54 : compact ? 79 : 92)
      let audio: CGFloat = audioExpanded ? 65 : 40
      return min(height * (short ? 0.36 : 0.334), video + audio + 27)
    }
    if short { return min(height * 0.30, layered ? 119 : 100) }
    let video: CGFloat = layered ? (compact ? 126 : 143) : (d == .cinema ? 79 : compact ? 94 : 100)
    let waveform: CGFloat = sound ? (d == .balance ? 54 : layered ? 31 : 39) : 0
    return min(height * 0.316, video + waveform + 27)
  }
  @ViewBuilder func navigator(height: CGFloat, width: CGFloat, preview: ReelFrame?) -> some View {
    if d.isPaired {
      PictureNavigator(studio: studio, skim: skim, d: d, preview: preview, height: height)
        .frame(width: width, height: height)
    } else {
      overview(width: width, large: d == .navigator).frame(height: height)
    }
  }
  func toggleLayers() {
    idle()
    withAnimation(reduced ? nil : .smooth(duration: 0.2)) { layerOverride = !layered }
  }
  func toggleSound() {
    idle()
    withAnimation(reduced ? nil : .smooth(duration: 0.2)) {
      if d == .tandem { audioExpanded.toggle() } else { soundOverride = !sound }
    }
  }
  func togglePin() {
    idle()
    if pin == nil && focus.pane != .reference {
      showCuts = false
      focus = MonitorFocus()
    }
    pin =
      pin == nil
      ? ReelFrame(studio.playheadFrame, in: studio.clips, preferring: studio.selected) : nil
    studio.announce(pin == nil ? "Reference released" : "Pinned " + stamp(studio.frameTime))
  }
  func pairKey(
    _ symbol: String, _ title: String, _ key: KeyEquivalent?, active: Bool, small: Bool,
    perform: @escaping () -> Void
  ) -> some View {
    IconKey(symbol, title, size: 15, hit: small ? 32 : 34, action: perform)
      .foregroundStyle(active ? d.focus : d.ink.opacity(0.78))
      .background(active ? d.focus.opacity(0.12) : .clear, in: .rect(cornerRadius: 8))
      .accessibilityValue(active ? "On" : "Off")
      .keyboardShortcut(key.map { KeyboardShortcut($0, modifiers: []) })
  }
  func pairControls(_ compact: Bool) -> some View {
    HStack(spacing: compact ? 0 : 5) {
      pairKey(
        "rectangle.split.3x1", "Show OUT and IN frames", "i", active: showCuts, small: compact
      ) {
        idle()
        withAnimation(reduced ? nil : .smooth(duration: 0.22)) {
          focus = MonitorFocus()
          showCuts.toggle()
        }
      }
      if d != .tandem {
        pairKey(
          "square.3.layers.3d", "Show independent layers", "l", active: layered, small: compact
        ) {
          toggleLayers()
        }
      }
      if !compact {
        if d != .tandem {
          pairKey("waveform", "Show waveform", nil, active: sound, small: false) { toggleSound() }
        }
        pairKey(
          pin == nil ? "pin" : "pin.fill", "Pin reference frame", nil, active: pin != nil,
          small: false
        ) { togglePin() }
      }
    }.padding(compact ? 0 : 3)
      .background(compact ? .clear : d.ink.opacity(0.05), in: .rect(cornerRadius: 11))
  }
  func header(_ compact: Bool, _ w: CGFloat) -> some View {
    HStack(spacing: compact ? 1 : 6) {
      if desktop {
        HStack(spacing: 8) {
          if capture {
            ForEach([0xff5f57, 0xfebc2e, 0x28c840], id: \.self) { n in
              Circle().fill(Color(hex: n)).frame(width: 12, height: 12)
            }
          }
        }.frame(width: 66, alignment: .leading)
      }
      Menu {
        ForEach(d.group) { item in
          Button {
            choose(item)
          } label: {
            if item == d {
              Label(item.number + "   " + item.name, systemImage: "checkmark")
            } else {
              Text(item.number + "   " + item.name)
            }
          }
        }
        Divider()
        Menu(d.isPaired ? "Original 9 timelines" : "12 paired views") {
          ForEach(d.isPaired ? TimelineDesign.original : TimelineDesign.paired) { item in
            Button(item.number + "   " + item.name) { choose(item) }
          }
        }
        if d.isPaired {
          Divider()
          if d == .tandem {
            if solo { Button("Restore comparison") { toggleProgram() } }
            Menu("Maximize") {
              ForEach(MonitorPane.allCases, id: \.self) { pane in
                Button(pane.menuTitle) { focus.toggle(pane) }
                  .disabled(pane == focus.pane)
              }
            }
            Button("Fill window") { focus.toggleWindow() }
          } else {
            Button(solo ? "Restore comparison" : "Enlarge program") { toggleProgram() }
          }
        }
        if d.isPaired && compact {
          if d == .tandem {
            Button(layered ? "Collapse video layers" : "Expand video layers") { toggleLayers() }
            Button(audioExpanded ? "Collapse audio layers" : "Expand audio layers") {
              toggleSound()
            }
          } else {
            Button(sound ? "Hide waveform" : "Show waveform") { toggleSound() }
          }
          Button(pin == nil ? "Pin current frame" : "Unpin reference") { togglePin() }
          if w <= 404 {
            Button("Redo") {
              idle()
              studio.redo()
            }.disabled(!studio.canRedo)
          }
        }
        Button("Earlier studies") {
          idle()
          archive = true
        }
      } label: {
        HStack(spacing: 7) {
          if !compact || w > 324 {
            Image(systemName: "rectangle.split.3x1").foregroundStyle(d.focus)
          }
          Text(d.number).font(.system(size: 12, weight: .medium, design: .monospaced)).opacity(0.65)
          Text(d.name).font(.system(size: 14, weight: .semibold))
          Image(systemName: "chevron.down").font(.system(size: 10, weight: .medium))
        }.padding(.horizontal, 10).frame(height: 32).background(
          d.ink.opacity(0.075), in: .rect(cornerRadius: 9))
      }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Timeline design, " + d.name)
      if !compact {
        IconKey("chevron.left", "Previous timeline", size: 12, hit: 25) {
          choose(d.adjacent(-1))
        }.keyboardShortcut("[", modifiers: [.command, .shift])
        IconKey("chevron.right", "Next timeline", size: 12, hit: 25) {
          choose(d.adjacent(1))
        }.keyboardShortcut("]", modifiers: [.command, .shift])
      }
      Spacer()
      if d.isPaired && compact { pairControls(true) }
      IconKey("arrow.uturn.backward", "Undo", hit: 34) {
        idle()
        studio.undo()
      }.disabled(!studio.canUndo).keyboardShortcut("z")
      if !compact || w > (d.isPaired ? 404 : 350) {
        IconKey("arrow.uturn.forward", "Redo", hit: 34) {
          idle()
          studio.redo()
        }.disabled(!studio.canRedo).keyboardShortcut("z", modifiers: [.command, .shift])
      }
      IconKey("questionmark.circle", "Gesture guide", hit: 35) {
        idle()
        help = true
      }
      if compact {
        IconKey("sparkles", "Review with Joon", hit: 35) {
          idle()
          studio.agent()
        }.foregroundStyle(d.focus)
      } else {
        Pill("Joon", "sparkles", bg: d.focus.opacity(0.13), ink: d.focus) {
          idle()
          studio.agent()
        }.keyboardShortcut("j")
      }
    }.padding(.horizontal, compact ? 10 : 18)
      .overlay {
        if d.isPaired && !compact {
          pairControls(false)
        } else if w > 800 {
          HStack(spacing: 10) {
            Text("Passages").font(.system(size: 15, weight: .semibold))
            Text("•").opacity(0.38)
            Text("30 fps").font(.system(size: 12)).opacity(0.6)
          }
        }
      }
  }
  func toolRow(compact: Bool, short: Bool, width: CGFloat) -> some View {
    VStack(spacing: 0) {
      HStack(spacing: 2) {
        if !compact { editControls }
        if compact {
          if short && width <= 470 { transport(compact: true) } else { timer }
        }
        Spacer()
        if !compact || !short { zoomTools(compact: compact) }
        if compact && short { editControls }
      }.frame(height: 46)
        .overlay { if !compact || (short && width > 470) { transport(compact: compact) } }
      if compact && !short {
        HStack(spacing: 0) {
          editControls
          Spacer()
          transport(compact: true)
        }.frame(height: 44)
      }
    }
  }
  var timer: some View {
    HStack(spacing: 6) {
      Text(stamp(studio.frameTime)).foregroundStyle(d.head).fontWeight(.semibold)
      Text("/").opacity(0.38)
      Text(stamp(studio.duration)).opacity(0.68)
    }.font(.system(size: 12, design: .monospaced))
  }
  func transport(compact: Bool) -> some View {
    HStack(spacing: 0) {
      if !compact { timer.padding(.trailing, 13) }
      IconKey("backward.frame.fill", "Previous frame", size: 14, hit: 35) { step(-1) }
        .keyboardShortcut(.leftArrow, modifiers: [])
      IconKey(
        studio.playing ? "pause.fill" : "play.fill",
        studio.playing ? "Pause" : skim.hasRange ? "Play selection" : "Play", size: 18,
        hit: 40
      ) { toggle() }.keyboardShortcut(.space, modifiers: [])
      IconKey("forward.frame.fill", "Next frame", size: 14, hit: 35) { step(1) }.keyboardShortcut(
        .rightArrow, modifiers: [])
    }
  }
  func step(_ by: Int) {
    idle()
    studio.stepFrame(by)
  }
  @ViewBuilder var editControls: some View {
    if skim.hasRange {
      RangeTools(
        selection: skim.selection, escape: !solo,
        jump: { range, frame in
          idle()
          guard range.valid(in: studio) else { return }
          studio.seek(Double(frame) / Studio.fps, preferring: range.index)
        },
        clear: {
          idle()
          skim.clearRange()
        })
    } else {
      clipControls
    }
  }
  var clipControls: some View {
    let f = ReelFrame(studio.playheadFrame, in: studio.clips, preferring: studio.selected)
    let overSelection = studio.hasSelection && studio.clip.contains(studio.playheadFrame)
    let marked = skim.keys[f.art]?.contains(f.frame) ?? false
    return HStack(spacing: 1) {
      IconKey("arrow.left.and.right", "Move clip tool", size: 16, hit: 36) {
        idle()
        skim.moveTool.toggle()
        if skim.moveTool {
          studio.announce(layered ? "Drag a shot in time or between layers" : "Drag a shot in time")
        }
      }.foregroundStyle(skim.moveTool ? d.surface : d.ink)
        .background(skim.moveTool ? d.focus : .clear, in: .rect(cornerRadius: 8))
        .accessibilityValue(skim.moveTool ? "On" : "Off").keyboardShortcut("m", modifiers: [])
      IconKey("scissors", "Split at playhead", hit: 36) {
        idle()
        studio.split()
      }.disabled(!overSelection).keyboardShortcut("b", modifiers: [])
      IconKey(marked ? "diamond.fill" : "diamond", "Toggle priority frame", hit: 36) {
        idle()
        skim.mark(studio.clip, at: f.frame)
        studio.announce(marked ? "Frame unmarked" : "Priority frame marked")
      }.foregroundStyle(marked ? d.focus : d.ink).disabled(!overSelection).keyboardShortcut(
        "k", modifiers: [])
      Menu {
        if let clip = studio.selectedClip {
          let other = 1 - clip.layer
          Text("\(clip.title) · V\(clip.layer + 1)")
          Button("Move to V\(other + 1) at same time") {
            idle()
            studio.place(id: clip.id, layer: other, at: clip.position)
          }.disabled(!studio.canPlace(id: clip.id, layer: other, at: clip.position))
          Button("Nudge one frame earlier") {
            idle()
            studio.move(-1)
          }.disabled(studio.nudgeTarget(index: studio.selected, direction: -1) == nil)
          Button("Nudge one frame later") {
            idle()
            studio.move(1)
          }.disabled(studio.nudgeTarget(index: studio.selected, direction: 1) == nil)
          Divider()
          Button("Trim last 15 frames") {
            idle()
            studio.trim(0.5)
          }
          Button(clip.gain == 0 ? "Unmute shot" : "Mute shot") {
            idle()
            studio.toggleMute()
          }
          Button("Remove shot", role: .destructive) {
            idle()
            studio.remove()
          }.disabled(studio.clips.count <= 1)
        }
      } label: {
        Image(systemName: "ellipsis").frame(width: 34, height: 36).contentShape(.rect)
      }
      .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel(
        "More clip tools"
      ).disabled(!studio.hasSelection)
    }
  }
  func zoom(_ scale: Double) {
    studio.playing = false
    skim.zoom(scale)
  }
  func zoomTools(compact: Bool) -> some View {
    HStack(spacing: 0) {
      IconKey("minus", "Zoom out", size: 12, hit: 34) { zoom(1 / 1.6) }.disabled(
        skim.viewport.zoom < 1.001
      ).keyboardShortcut("-")
      if !compact {
        Slider(
          value: Binding(
            get: { log2(skim.viewport.zoom) }, set: { zoom(pow(2, $0) / skim.viewport.zoom) }),
          in: 0...log2(48)
        )
        .tint(d.focus).frame(width: 88).accessibilityLabel("Timeline zoom")
      }
      IconKey("plus", "Zoom in", size: 12, hit: 34) { zoom(1.6) }.disabled(
        skim.viewport.zoom >= 48
      ).keyboardShortcut("=")
      Button {
        zoom(1 / skim.viewport.zoom)
      } label: {
        Text(String(format: "%.1f×", skim.viewport.zoom)).font(
          .system(size: 12, weight: .medium, design: .monospaced)
        )
        .frame(width: 54, height: 29).background(d.ink.opacity(0.07), in: .rect(cornerRadius: 7))
      }.buttonStyle(.plain).help("Fit full timeline").accessibilityLabel("Fit full timeline")
        .keyboardShortcut("0")
    }
  }
  func overview(width: CGFloat, large: Bool) -> some View {
    let total = studio.duration
    let region = width / skim.viewport.zoom
    let x = width * skim.viewport.offset
    return ZStack(alignment: .leading) {
      if large {
        PictureRibbon(
          clips: studio.clips, program: studio.program,
          total: Int((total * Studio.fps).rounded()), width: width, height: 34
        )
        .equatable().clipShape(.rect(cornerRadius: 5)).opacity(0.75)
        Canvas { ctx, size in
          var p = Path()
          p.move(to: .init(x: x, y: 0))
          p.addLine(to: .init(x: x + region, y: 0))
          p.addLine(to: .init(x: size.width, y: size.height))
          p.addLine(to: .init(x: 0, y: size.height))
          p.closeSubpath()
          ctx.fill(p, with: .color(d.focus.opacity(0.16)))
          ctx.stroke(p, with: .color(d.focus.opacity(0.45)), lineWidth: 0.8)
        }.frame(height: 14).offset(y: 24)
      } else {
        HStack(spacing: 0) {
          ForEach(studio.program) { run in
            let length = width * CGFloat(run.end - run.start) / (total * Studio.fps)
            Rectangle().fill(d.ink.opacity(run.index == nil ? 0 : 0.14)).frame(
              width: max(0, length - 1), height: 5
            ).frame(width: length, alignment: .leading)
          }
        }
      }
      RoundedRectangle(cornerRadius: large ? 5 : 4)
        .fill(d.focus.opacity(large ? 0.06 : 0.55))
        .overlay(
          RoundedRectangle(cornerRadius: large ? 5 : 4).strokeBorder(
            d.focus.opacity(large ? 1 : 0.18), lineWidth: large ? 2 : 1)
        )
        .frame(width: region, height: large ? 36 : 7).offset(x: x)
      Capsule().fill(d.head).frame(width: 2, height: large ? 36 : 11).offset(
        x: width * studio.time / total)
    }.frame(width: width, height: large ? 60 : 24).contentShape(.rect)
      .gesture(
        DragGesture(minimumDistance: 0).onChanged { v in
          idle()
          skim.center(v.location.x / width)
        }
      ).accessibilityElement().accessibilityLabel("Timeline overview")
      .accessibilityAdjustableAction { direction in
        idle()
        skim.viewport.pan(direction == .increment ? -0.25 : 0.25)
      }
  }
  var guide: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        HStack {
          Text(d.name).font(.title.bold())
          Spacer()
          IconKey("xmark", "Close") { help = false }
        }
        Text(d.hint).font(.title3)
        Divider()
        if d.isPaired {
          if d == .tandem {
            helpRow(
              "arrow.up.left.and.arrow.down.right", "Maximize a view",
              "Double-tap the playhead or reference picture, or press 1 or 2. Choose Fill window or press ⇧F to hide the timeline. Esc steps back. Tap OUT or IN to jump to the cut."
            )
            helpRow(
              "waveform", "Audio and video rows",
              "Use the arrows beside the tracks to expand or collapse video (L) and audio (W) separately. Hover over a waveform to give it more height. Each audio row follows its video layer."
            )
          } else {
            helpRow(
              "arrow.up.left.and.arrow.down.right", "Enlarge program",
              "Choose Enlarge program from the design menu or press F to focus on the main picture. The timeline stays available. Use the corner button to restore both views."
            )
          }
          helpRow(
            "rectangle.split.3x1", "Compare frames",
            "Tap the OUT / IN button to see the previous shot’s last frame and the next shot’s first frame. Tap either boundary to seek. Pin the current frame for reference while you move elsewhere. Skimming temporarily replaces the reference."
          )
          helpRow(
            "rectangle.3.group", "Picture overview",
            "Drag the highlighted range to pan. Drag its ends to zoom. Double-tap the picture strip to fit the whole edit."
          )
          helpRow(
            "square.3.layers.3d", "Independent layers",
            "Drag a shot’s grip left or right, or drop it on the other row. V2 plays above V1. During an overlap the reference shows V1. Tap a covered clip to edit it. A red outline means the row is occupied. Press L to collapse the layers without changing the edit."
          )
        }
        helpRow(
          "viewfinder", "Preview",
          "Hover or hold a shot for a third of a second. Small movements inspect individual frames. Click or lift inside to set the playhead. Leave the strip to cancel."
        )
        helpRow(
          "selection.pin.in.out", "Select part of a clip",
          "Drag on a picture or waveform in either direction. The gold outline stays inside that clip. Jump to the first or last frame, press Play to preview the range, or tap × to clear it."
        )
        helpRow(
          "hand.draw", "Pan and zoom",
          "Drag the ruler, a gap or the overview to pan. On Mac, scroll or hold Option while dragging. Pinch or hold ⌘ while scrolling to zoom. Tap the zoom value to fit."
        )
        helpRow(
          "arrow.left.and.right", "Move a shot",
          "Double-tap and drag, or hold a shot’s small striped grip. With a mouse, drag the grip directly. The Move tool lets you drag anywhere on a shot."
        )
        helpRow(
          "diamond", "Mark a frame",
          "Add a diamond to keep this frame in the filmstrip when room allows. Narrow shots favor the endpoint closest to the saved playhead."
        )
        Text("← →   Step     Space   Play     M   Move     B   Split     K   Mark").font(
          .system(size: 12, design: .monospaced)
        ).foregroundStyle(.secondary)
      }.padding(24)
    }
    #if os(macOS)
      .frame(width: 540, height: 550)
    #endif
  }
  func helpRow(_ symbol: String, _ title: String, _ note: String) -> some View {
    HStack(alignment: .top, spacing: 13) {
      Image(systemName: symbol).frame(width: 24)
      VStack(alignment: .leading, spacing: 5) {
        Text(title).font(.headline)
        Text(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

private struct RangeTools: View {
  @ObservedObject var selection: RangeSelection
  let escape: Bool
  let jump: (ClipRange, Int) -> Void
  let clear: () -> Void
  var body: some View {
    if let range = selection.value {
      HStack(spacing: 0) {
        IconKey("backward.end.fill", "Go to first selected frame", size: 12, hit: 34) {
          jump(range, range.frames.lowerBound)
        }
        Text("\(range.rowName)  \(range.frames.count)f")
          .font(.system(size: 12, weight: .semibold, design: .monospaced))
          .accessibilityLabel("\(range.rowName), \(range.frames.count) frames selected")
          .help(
            "\(stamp(Double(range.frames.lowerBound) / Studio.fps)) – \(stamp(Double(range.frames.upperBound - 1) / Studio.fps))"
          )
        IconKey("forward.end.fill", "Go to last selected frame", size: 12, hit: 34) {
          jump(range, range.frames.upperBound - 1)
        }
        IconKey("xmark", "Clear selection", size: 13, hit: 34, action: clear)
          .keyboardShortcut(escape ? .cancelAction : nil)
      }.foregroundStyle(Color(hex: 0xffd765))
        .background(Color(hex: 0x332d20), in: .rect(cornerRadius: 9))
    }
  }
}
