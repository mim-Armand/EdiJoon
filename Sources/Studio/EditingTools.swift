import SwiftUI

enum StudioTool: String, CaseIterable, Identifiable {
  case home = "Editing tools"
  case media = "Media library"
  case scene = "Scene & range"
  case tracks = "Tracks & sync"
  case canvas = "Canvas"
  case picture = "Picture"
  case titles = "Titles & captions"
  case mixer = "Mixer"
  case project = "Project care"
  var id: Self { self }
  var icon: String {
    switch self {
    case .home: "square.grid.2x2"
    case .media: "rectangle.stack.badge.plus"
    case .scene: "selection.pin.in.out"
    case .tracks: "square.3.layers.3d"
    case .canvas: "aspectratio"
    case .picture: "crop.rotate"
    case .titles: "captions.bubble"
    case .mixer: "slider.vertical.3"
    case .project: "clock.arrow.circlepath"
    }
  }
  var detail: String {
    switch self {
    case .home: "Choose a tool"
    case .media: "Browse, set In and Out, or reuse a source"
    case .scene: "Select across cuts, group clips and mark an export"
    case .tracks: "Add layers, lock tracks or detach sound"
    case .canvas: "Size, aspect ratio and frame rate"
    case .picture: "Crop, reposition, layer and transition"
    case .titles: "Titles, credits, SRT and WebVTT"
    case .mixer: "Gain, pan, solo and peak levels"
    case .project: "Recover versions, relink files and review storage"
    }
  }
}

struct EditingTools: View {
  @ObservedObject var studio: Studio
  let projects: ProjectWorkspace
  let skim: Skimmer
  let start: StudioTool
  let close: () -> Void
  let add: (Bool) -> Void
  let play: () -> Void
  @Binding var focusLayer: Int
  @State private var path: [StudioTool] = []
  @AppStorage("editor.largeControls") private var large = false
  @State private var appeared = false
  private let accent = TimelineDesign.tandem.focus

  var body: some View {
    NavigationStack(path: $path) {
      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          if let clip = studio.selectedClip {
            HStack(spacing: 14) {
              MediaPicture(
                frame: ReelFrame(
                  edge: clip, index: studio.selected,
                  time: max(clip.position, min(clip.end - 1, studio.playheadFrame))),
                quality: .thumbnail
              )
              .frame(width: 94, height: 58).clipShape(.rect(cornerRadius: 8))
              VStack(alignment: .leading, spacing: 4) {
                Text(clip.title).font(.headline).lineLimit(1).truncationMode(.middle)
                Text("\(studio.editing.tracks[clip.layer].name) · \(clip.frames) frames")
                  .font(.subheadline).foregroundStyle(.secondary)
              }
              Spacer()
              if studio.canUndo {
                Button("Undo", systemImage: "arrow.uturn.backward") { studio.undo() }.labelStyle(
                  .iconOnly
                ).frame(minWidth: 44, minHeight: 44)
              }
            }
            Divider()
          }
          LazyVGrid(
            columns: [
              GridItem(.adaptive(minimum: 260, maximum: 560), spacing: 10, alignment: .top)
            ], spacing: 10
          ) {
            ForEach(StudioTool.allCases.dropFirst()) { item in
              NavigationLink(value: item) {
                HStack(spacing: 12) {
                  Image(systemName: item.icon).font(.title3).frame(width: 36, height: 40)
                    .foregroundStyle(accent)
                  VStack(alignment: .leading, spacing: 4) {
                    Text(item.rawValue).font(.headline)
                    Text(item.detail).font(.subheadline).foregroundStyle(.secondary).fixedSize(
                      horizontal: false, vertical: true)
                  }
                  Spacer(minLength: 0)
                  Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }.padding(.horizontal, 12).padding(.vertical, 8).frame(
                  maxWidth: .infinity, minHeight: large ? 96 : 68, alignment: .leading
                )
                .background(.white.opacity(0.065), in: .rect(cornerRadius: 13)).contentShape(.rect)
              }.buttonStyle(.plain).accessibilityElement(children: .combine)
                .disabled(
                  studio.clips.isEmpty && [.titles, .scene, .mixer, .picture].contains(item))
            }
          }
          Toggle("Larger editing controls", isOn: $large).toggleStyle(.switch)
            .padding(.horizontal, 6).padding(.vertical, 8)
        }.padding(18)
      }.navigationTitle("Editing tools")
        #if os(iOS)
          .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationDestination(for: StudioTool.self) { item in destination(item) }
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      HStack {
        if path.isEmpty {
          Text("EdiJoon").foregroundStyle(.secondary)
        } else {
          Button("All tools", systemImage: "square.grid.2x2") {
            studio.playing = false
            path = []
          }.buttonStyle(.plain)
        }
        Spacer()
        Button("Done", action: close).font(.headline).buttonStyle(.borderedProminent)
          .keyboardShortcut(.cancelAction).foregroundStyle(Color.night)
      }.padding(.horizontal, 20).frame(minHeight: 54).background(.regularMaterial)
    }
    .tint(accent).preferredColorScheme(.dark)
    .controlSize(large ? .large : .regular)
    .onAppear {
      if !appeared {
        appeared = true
        if start != .home { path = [start] }
      }
    }
    .onDisappear { studio.playing = false }
    #if os(macOS)
      .frame(minWidth: 610, idealWidth: 730, minHeight: 500, idealHeight: 680)
    #endif
  }

  @ViewBuilder func destination(_ item: StudioTool) -> some View {
    switch item {
    case .home: EmptyView()
    case .media: LibraryPanel(studio: studio, add: add, close: close)
    case .tracks: TracksPanel(studio: studio, focusLayer: $focusLayer, close: close)
    case .scene: ScenePanel(studio: studio, close: close)
    case .canvas: CanvasPanel(studio: studio)
    case .picture: PicturePanel(studio: studio)
    case .titles: TitlesPanel(studio: studio)
    case .mixer: MixerPanel(studio: studio, togglePlayback: play)
    case .project: ProjectCarePanel(workspace: projects, studio: studio, skim: skim, close: close)
    }
  }
}

struct CanvasPanel: View {
  @ObservedObject var studio: Studio
  @State private var aspect = 0
  @State private var longEdge = 1920
  @State private var clock = FrameRate.standard
  @State private var message = ""
  private let aspects = ["16:9", "9:16", "1:1", "4:3", "3:4", "4:5", "2.39:1"]
  private var dimensions: CGSize {
    let value = [16.0 / 9, 9.0 / 16, 1, 4.0 / 3, 3.0 / 4, 0.8, 2.39][aspect]
    let long = Double(longEdge)
    func even(_ v: Double) -> CGFloat { (v / 2).rounded() * 2 }
    return CGSize(width: even(long * min(1, value)), height: even(long / max(1, value)))
  }
  private func apply() {
    if clock != studio.rate,
      studio.library.values.contains(where: ProjectFile.needsOriginalDuration)
    {
      message = "Relink older offline media before changing the frame rate."
      return
    }
    let output = VideoFormat(rate: clock, size: dimensions)
    message =
      studio.setCanvas(output)
      ? "Applied \(output.label)."
      : (studio.format == output
        ? "The canvas already matches."
        : "This rate would collapse a short edit. Choose a higher rate.")
  }
  private var rates: [FrameRate] {
    var values = [24, 25, 30, 48, 50, 60].map { FrameRate(numerator: Int32($0), denominator: 1) }
    values += [24000, 30000, 60000].map { FrameRate(numerator: Int32($0), denominator: 1001) }
    if !values.contains(studio.rate) { values.append(studio.rate) }
    return values.sorted { $0.fps < $1.fps }
  }
  var body: some View {
    Form {
      Section("Current canvas") {
        Text(studio.format?.label ?? "Match the first picture")
        if !message.isEmpty { Text(message).font(.callout) }
        Button("Match source automatically") {
          message =
            studio.setCanvas(nil)
            ? "Automatic canvas restored."
            : "Already automatic or the footage cannot fit that rate."
        }.disabled(!studio.editing.customCanvas)
      }
      Section("Custom canvas") {
        ZStack {
          RoundedRectangle(cornerRadius: 8).fill(.black)
          Rectangle().fill(TimelineDesign.tandem.focus.opacity(0.14))
            .aspectRatio(dimensions, contentMode: .fit).overlay(
              Rectangle().stroke(TimelineDesign.tandem.focus, lineWidth: 1.5)
            )
            .padding(10)
          Text("\(Int(dimensions.width)) × \(Int(dimensions.height))").font(
            .callout.monospacedDigit())
        }.frame(height: 124).accessibilityElement(children: .combine)
        Picker("Aspect ratio", selection: $aspect) {
          ForEach(aspects.indices, id: \.self) { Text(aspects[$0]).tag($0) }
        }
        Picker("Long edge", selection: $longEdge) {
          ForEach([720, 1080, 1280, 1920, 2048, 2560, 3840, 4096], id: \.self) {
            Text("\($0) px").tag($0)
          }
        }
        Picker("Frame rate", selection: $clock) {
          ForEach(rates, id: \.self) { Text($0.label).tag($0) }
        }
        Text(
          "Changing the frame rate rounds edit boundaries to the new clock. Undo restores the previous timing."
        )
        .foregroundStyle(.secondary)
        #if os(macOS)
          Button("Apply canvas", action: apply)
        #endif

      }
    }.formStyle(.grouped).navigationTitle("Canvas")
      #if os(iOS)
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("Apply", action: apply).accessibilityLabel("Apply canvas")
          }
        }
      #endif
      .onAppear {
        clock = studio.rate
        if let size = studio.format?.size {
          let ratio = size.width / size.height
          let ratios = [16.0 / 9, 9.0 / 16, 1, 4.0 / 3, 3.0 / 4, 0.8, 2.39]
          aspect = ratios.indices.min { abs(ratios[$0] - ratio) < abs(ratios[$1] - ratio) } ?? 0
          let edge = Int(max(size.width, size.height))
          if [720, 1080, 1280, 1920, 2048, 2560, 3840, 4096].contains(edge) { longEdge = edge }
        }
      }
  }
}
