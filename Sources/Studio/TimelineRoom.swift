import SwiftUI

struct TimelineRoom: View {
  @StateObject var studio = Studio(motion: true)
  @StateObject var skim = Skimmer()
  @State var design: TimelineDesign = .glide
  var desktop = false
  var capture = false
  var reviewing = false
  @State private var help = false
  @State private var archive = false
  @Environment(\.accessibilityReduceMotion) private var reduced
  var d: TimelineDesign { design }
  var body: some View {
    GeometryReader { geo in
      let compact = geo.size.width < 700
      let short = geo.size.height < 535
      let inset: CGFloat = compact ? 14 : (d == .theatre ? 22 : 32)
      let w = max(1, geo.size.width - 2 * inset)
      let bottom: CGFloat = compact ? 10 : 16
      let head: CGFloat = short ? 40 : compact ? 54 : 60
      let bar: CGFloat = compact ? 96 : 58
      let nav: CGFloat = d == .navigator ? 64 : 26
      let desired: CGFloat = [203, 171, 143, 278, 184, 169, 112, 231, 158][d.id]
      let trackH = short ? max(96, min(150, desired * 0.68)) : min(desired, geo.size.height * 0.345)
      let layout = RailLayout(design: d, width: w, height: trackH)
      let map = skim.map(studio, d, width: w)
      let parked = ReelFrame(studio.playheadFrame, in: studio.clips)
      let view = skim.pointer.map { ReelFrame(map.frame(at: $0), in: studio.clips) }
      let shortBar: CGFloat = compact ? 47 : 50
      let controls = short ? shortBar : bar
      let mH = max(56, geo.size.height - head - bottom - controls - nav - trackH - 8)
      ZStack(alignment: .top) {
        d.surface.ignoresSafeArea()
        if d == .theatre {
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
          header(compact, w).frame(height: head)
          Group {
            if d == .theatre {
              Color.clear.contentShape(.rect).onTapGesture { toggle() }
            } else {
              TimelineMonitor(
                studio: studio, design: d, preview: view, picture: parked, phone: compact)
            }
          }.frame(width: w, height: mH).id(d)
            .transition(reduced ? .identity : .opacity.combined(with: .scale(scale: 0.99)))
          Color.clear.frame(height: 8)
          if d == .navigator { overview(width: w, large: true).frame(height: nav) }
          FrameRail(studio: studio, skim: skim, d: d, layout: layout, map: map, preview: view)
            .frame(width: w, height: trackH)
            .overlay(alignment: .topLeading) {
              if let view, let x = skim.pointer {
                ReviewBubble(
                  d: d, f: view, x: x, width: w, clips: studio.clips,
                  clearance: d == .navigator ? nav : 0
                )
                .frame(height: 0, alignment: .bottom)
                .transition(
                  reduced
                    ? .identity : .opacity.combined(with: .scale(scale: 0.91, anchor: .bottom)))
              }
            }
            .animation(reduced ? nil : .smooth(duration: 0.13), value: view != nil)
            .zIndex(5)
          if d != .navigator { overview(width: w, large: false).frame(height: nav) }
          toolRow(compact: compact, short: short, width: w).frame(width: w, height: controls)
          Spacer(minLength: 0)
        }.foregroundStyle(d.ink)
      }
      .frame(width: geo.size.width, height: geo.size.height)
      .onAppear {
        skim.reduced = reduced
        skim.setUp(studio, design: d, width: w, reviewing: reviewing)
      }
      .onChange(of: geo.size) { skim.stop() }
      .onChange(of: reduced) { skim.reduced = reduced }
      .onChange(of: d) {
        skim.setUp(studio, design: d, width: w, reviewing: reviewing, selectSample: false)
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
      .onChange(of: studio.revision) { skim.stop() }
      .onChange(of: studio.playheadFrame) {
        let fraction = studio.frameTime / studio.duration
        if skim.pointer == nil
          && (fraction < skim.viewport.offset
            || fraction > skim.viewport.offset + 1 / skim.viewport.zoom)
        {
          skim.center(fraction)
        }
      }
      .task(id: studio.playing) {
        guard studio.playing else { return }
        if studio.time >= studio.duration { studio.seek(0) }
        let clock = ContinuousClock()
        var last = clock.now
        while studio.playing {
          do { try await Task.sleep(for: .milliseconds(32)) } catch { return }
          let now = clock.now
          let dt = (now - last).components
          studio.seek(studio.time + Double(dt.seconds) + Double(dt.attoseconds) / 1e18)
          last = now
          if studio.time >= studio.duration { studio.playing = false }
        }
      }
  }
  func idle() {
    studio.playing = false
    skim.stop()
  }
  func toggle() {
    skim.stop()
    studio.playing.toggle()
  }
  func choose(_ next: TimelineDesign) {
    guard d != next else { return }
    idle()
    withAnimation(.smooth(duration: 0.22)) { design = next }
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
        ForEach(TimelineDesign.allCases) { item in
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
        Button("Earlier studies") {
          idle()
          archive = true
        }
      } label: {
        HStack(spacing: 7) {
          Image(systemName: "rectangle.split.3x1").foregroundStyle(d.focus)
          Text(d.number).font(.system(size: 12, weight: .medium, design: .monospaced)).opacity(0.65)
          Text(d.name).font(.system(size: 14, weight: .semibold))
          Image(systemName: "chevron.down").font(.system(size: 10, weight: .medium))
        }.padding(.horizontal, 10).frame(height: 32).background(
          d.ink.opacity(0.075), in: .rect(cornerRadius: 9))
      }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Timeline design, " + d.name)
      if !compact {
        IconKey("chevron.left", "Previous timeline", size: 12, hit: 25) {
          choose(TimelineDesign.allCases[(d.id + 8) % 9])
        }.keyboardShortcut("[", modifiers: [.command, .shift])
        IconKey("chevron.right", "Next timeline", size: 12, hit: 25) {
          choose(TimelineDesign.allCases[(d.id + 1) % 9])
        }.keyboardShortcut("]", modifiers: [.command, .shift])
      }
      Spacer()
      IconKey("arrow.uturn.backward", "Undo", hit: 34) {
        idle()
        studio.undo()
      }.disabled(!studio.canUndo).keyboardShortcut("z")
      if !compact || w > 350 {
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
        if w > 800 {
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
        if compact { timer }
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
        studio.playing ? "pause.fill" : "play.fill", studio.playing ? "Pause" : "Play", size: 18,
        hit: 40
      ) { toggle() }.keyboardShortcut(.space, modifiers: [])
      IconKey("forward.frame.fill", "Next frame", size: 14, hit: 35) { step(1) }.keyboardShortcut(
        .rightArrow, modifiers: [])
    }
  }
  func step(_ by: Int) {
    idle()
    studio.seek(
      Double(max(0, min(Int((studio.duration * 30).rounded()) - 1, studio.playheadFrame + by))) / 30
    )
  }
  var editControls: some View {
    let f = ReelFrame(studio.playheadFrame, in: studio.clips)
    let marked = skim.keys[f.art]?.contains(f.frame) ?? false
    return HStack(spacing: 1) {
      IconKey("arrow.left.and.right", "Move clip tool", size: 16, hit: 36) {
        idle()
        skim.moveTool.toggle()
        if skim.moveTool { studio.announce("Drag any shot to move it") }
      }.foregroundStyle(skim.moveTool ? d.surface : d.ink)
        .background(skim.moveTool ? d.focus : .clear, in: .rect(cornerRadius: 8))
        .accessibilityValue(skim.moveTool ? "On" : "Off").keyboardShortcut("m", modifiers: [])
      IconKey("scissors", "Split at playhead", hit: 36) {
        idle()
        studio.split()
      }.keyboardShortcut("b", modifiers: [])
      IconKey(marked ? "diamond.fill" : "diamond", "Toggle priority frame", hit: 36) {
        idle()
        skim.mark(studio.clip, at: f.frame)
        studio.announce(marked ? "Frame unmarked" : "Priority frame marked")
      }.foregroundStyle(marked ? d.focus : d.ink).keyboardShortcut("k", modifiers: [])
      Menu {
        Button("Move earlier") {
          idle()
          studio.move(-1)
        }.disabled(studio.selected == 0)
        Button("Move later") {
          idle()
          studio.move(1)
        }.disabled(studio.selected == studio.clips.count - 1)
        Button("Trim last 15 frames") {
          idle()
          studio.trim(0.5)
        }
        Button(studio.clip.gain == 0 ? "Unmute shot" : "Mute shot") {
          idle()
          studio.toggleMute()
        }
        Button("Remove shot", role: .destructive) {
          idle()
          studio.remove()
        }.disabled(studio.clips.count <= 1)
      } label: {
        Image(systemName: "ellipsis").frame(width: 34, height: 36).contentShape(.rect)
      }
      .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel(
        "More clip tools")
    }
  }
  func zoomTools(compact: Bool) -> some View {
    HStack(spacing: 0) {
      IconKey("minus", "Zoom out", size: 12, hit: 34) { skim.zoom(1 / 1.6) }.disabled(
        skim.viewport.zoom < 1.001
      ).keyboardShortcut("-")
      if !compact {
        Slider(
          value: Binding(
            get: { log2(skim.viewport.zoom) }, set: { skim.zoom(pow(2, $0) / skim.viewport.zoom) }),
          in: 0...log2(48)
        )
        .tint(d.focus).frame(width: 88).accessibilityLabel("Timeline zoom")
      }
      IconKey("plus", "Zoom in", size: 12, hit: 34) { skim.zoom(1.6) }.disabled(
        skim.viewport.zoom >= 48
      ).keyboardShortcut("=")
      Button {
        skim.zoom(1 / skim.viewport.zoom)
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
        HStack(spacing: 0) {
          ForEach(studio.clips) { c in
            MotionFrame(art: c.art, frame: Int((c.sourceStart * 30).rounded()) + c.frames / 2)
              .frame(width: width * c.duration / total, height: 34)
          }
        }.clipShape(.rect(cornerRadius: 5)).opacity(0.75)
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
          ForEach(studio.clips) { c in
            Rectangle().fill(d.ink.opacity(0.14)).frame(
              width: max(0, width * c.duration / total - 1), height: 5
            )
            .frame(width: width * c.duration / total, alignment: .leading)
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
          skim.stop()
          skim.center(v.location.x / width)
        }
      ).accessibilityElement().accessibilityLabel("Timeline overview")
      .accessibilityAdjustableAction { direction in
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
        helpRow(
          "viewfinder", "Preview",
          "Hover or hold a shot for a third of a second. Small movements inspect individual frames. Click or lift inside to set the playhead. Leave the strip to cancel."
        )
        helpRow(
          "hand.draw", "Pan and zoom",
          "Drag immediately or scroll to pan. Pinch or hold ⌘ while scrolling to zoom. Click the zoom value to fit. Drag the overview to jump."
        )
        helpRow(
          "arrow.left.and.right", "Reorder",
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
