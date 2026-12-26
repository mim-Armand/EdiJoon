import SwiftUI

struct PicturePanel: View {
  @ObservedObject var studio: Studio
  @State private var p = PictureSettings()
  @State private var selection: Int?
  @State private var choices: [Int] = []
  @State private var guides = true
  @State private var join = false
  @State private var progress = 0.5
  @State private var position: CGPoint?
  @State private var message: String?
  @Environment(\.dismiss) private var dismiss

  private var current: Int? {
    if let selection, studio.clips.indices.contains(selection), studio.clips[selection].hasVideo {
      return selection
    }
    return nil
  }
  private var limit: Int {
    guard let i = current else { return 0 }
    let c = studio.clips[i]
    let next = studio.pictureNeighbor(c, after: true).map { studio.clips[$0] }
    return PictureTransition.limit(c, next, style: p.transition)
  }

  private func previewWindow(_ clip: Clip) -> Range<Int>? {
    var proposed = clip
    proposed.picture = p
    let next = studio.pictureNeighbor(clip, after: true).map { studio.clips[$0] }
    return PictureTransition(proposed, next)?.frames
  }

  private func previewFrame(_ clip: Clip) -> Int {
    if join, let window = previewWindow(clip) {
      return window.lowerBound + Int((Double(window.count - 1) * progress).rounded())
    }
    return min(clip.end - 1, max(clip.position, studio.playheadFrame))
  }

  var body: some View {
    VStack(spacing: 0) {
      if let i = current {
        let c = studio.clips[i]
        let time = previewFrame(c)
        GeometryReader { g in
          let size = studio.pictureCanvas
          let factor = min(g.size.width / size.width, g.size.height / size.height)
          CompositePreview(
            studio: studio, frame: time, editingIndex: i, proposal: p, guides: guides
          )
          .frame(width: g.size.width, height: g.size.height)
          .contentShape(.rect)
          .gesture(
            DragGesture().onChanged { event in
              if position == nil { position = CGPoint(x: p.x, y: p.y) }
              guard let position, factor > 0 else { return }
              let x = position.x + event.translation.width / (size.width * factor)
              let y = position.y + event.translation.height / (size.height * factor)
              p.x = abs(x) < 0.012 ? 0 : max(-1, min(1, x))
              p.y = abs(y) < 0.012 ? 0 : max(-1, min(1, y))
            }.onEnded { _ in position = nil })
        }.frame(minHeight: 76, idealHeight: 184, maxHeight: 220).background(.black)
        Form {
          Section {
            NavigationLink {
              PictureChoices(studio: studio, choices: choices, selection: i, choose: load)
            } label: {
              Label("V\(c.layer + 1) · \(c.title)", systemImage: "photo.on.rectangle")
                .lineLimit(1).truncationMode(.middle)
            }
            if !studio.unlocked(c.layer) {
              Label("Unlock the track to apply changes.", systemImage: "lock")
            }
            if c.trackHidden {
              Label("Show this track to see its picture.", systemImage: "eye.slash")
            }
            HStack {
              Button("Inset", systemImage: "pip") {
                p.scale = 0.32
                p.x = 0.29
                p.y = -0.29
                p.fill = false
                join = false
              }
              Spacer()
              Button("Center") {
                p.x = 0
                p.y = 0
              }
              Spacer()
              Button("Reset") {
                p = PictureSettings(
                  correction: p.correction, keyframes: p.keyframes, stability: p.stability)
                join = false
              }
            }.buttonStyle(.bordered)
            Toggle("Alignment guides", isOn: $guides)
          }
          Section("Frame") {
            Picker("Framing", selection: $p.fill) {
              Text("Fit").tag(false)
              Text("Fill").tag(true)
            }.pickerStyle(.segmented)
            PictureSlider("Scale", value: $p.scale, range: 0.05...8)
            PictureSlider("Opacity", value: $p.opacity)
            PictureSlider("Horizontal", value: $p.x, range: -1...1)
            PictureSlider("Vertical", value: $p.y, range: -1...1)
            PictureSlider("Rotation", value: $p.rotation, range: -180...180, angle: true)
            Toggle("Flip horizontally", isOn: $p.flipX)
            Toggle("Flip vertically", isOn: $p.flipY)
          }
          Section("Crop") {
            PictureSlider("Left", value: $p.left, range: 0...min(0.9, 0.95 - p.right))
            PictureSlider("Right", value: $p.right, range: 0...min(0.9, 0.95 - p.left))
            PictureSlider("Top", value: $p.top, range: 0...min(0.9, 0.95 - p.bottom))
            PictureSlider("Bottom", value: $p.bottom, range: 0...min(0.9, 0.95 - p.top))
          }
          Section("Transition at end") {
            Picker(
              "Style",
              selection: Binding(
                get: { p.transition },
                set: { style in
                  p.transition = style
                  join = style != .cut
                  progress = 0.5
                  if style != .fade { p.color = .black }
                  p.transitionFrames = min(limit, max(1, Int(studio.rate.fps / 2)))
                })
            ) {
              ForEach(PictureSettings.Transition.allCases, id: \.self) { style in
                Text(style.rawValue).tag(style)
              }
            }
            if p.transition != .cut {
              if p.transition == .fade {
                PictureColorPicker(title: "Fade color", selection: $p.color)
              }
              if limit > 0 {
                Stepper(
                  "\(p.transitionFrames) frames\(p.transition == .fade ? " per side" : "")",
                  value: $p.transitionFrames, in: 1...max(limit, p.transitionFrames))
                if limit > 1 {
                  Slider(
                    value: Binding(
                      get: { Double(min(limit, p.transitionFrames)) },
                      set: { p.transitionFrames = Int($0.rounded()) }), in: 1...Double(limit),
                    step: 1
                  )
                  .accessibilityLabel("Transition duration")
                }
                Text("Available up to \(limit) frames.").font(.footnote)
                Toggle("Preview transition", isOn: $join)
                if join, let window = previewWindow(c), window.count > 1 {
                  Slider(value: $progress, in: 0...1, step: 1 / Double(window.count - 1))
                    .accessibilityLabel("Transition preview")
                    .accessibilityValue("\(time - window.lowerBound + 1) of \(window.count)")
                  Text(stamp(Double(time) / studio.rate.fps, rate: studio.rate))
                    .font(.footnote.monospacedDigit())
                }
              }
              if limit == 0 {
                Label(
                  "A dissolve needs touching clips and spare source frames. Trim one side and close the gap.",
                  systemImage: "exclamationmark.triangle"
                ).foregroundStyle(.orange)
              } else if limit < p.transitionFrames {
                Button("Shorten to \(limit) frames") { p.transitionFrames = limit }
              }
            }
          }
        }.formStyle(.grouped)
        if let message { Text(message).font(.footnote).padding(6) }
        Button("Apply picture changes") {
          if studio.setPicture(p, index: i) {
            dismiss()
          } else {
            message = "This edit cannot be applied. Check track locks and available footage."
          }
        }.buttonStyle(.borderedProminent).controlSize(.large)
          .keyboardShortcut(.defaultAction)
          .disabled(
            !studio.unlocked(c.layer) || !p.isValid || p == c.picture
              || (p.transition != .cut && !(p.transitionFrames > 0 && p.transitionFrames <= limit))
          )
          .padding(.vertical, 8)
      } else {
        ContentUnavailableView(
          "No picture", systemImage: "photo",
          description: Text("Place a photo or a video on the timeline first."))
      }
    }
    .navigationTitle("Picture")
    .onChange(of: studio.playbackKey, initial: true) {
      choices = studio.clips.indices.filter { studio.clips[$0].hasVideo }
      guard current == nil else { return }
      if let i = choices.contains(studio.selected) ? studio.selected : choices.first { load(i) }
    }
  }

  private func load(_ i: Int) {
    guard studio.clips.indices.contains(i) else { return }
    selection = i
    p = studio.clips[i].picture
    join = false
    progress = 0.5
    message = nil
  }
}

struct PictureChoices: View {
  let studio: Studio
  let choices: [Int]
  let selection: Int
  let choose: (Int) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var query = ""
  var body: some View {
    let shown = choices.filter {
      query.isEmpty || studio.clips[$0].title.localizedCaseInsensitiveContains(query)
    }
    List(shown, id: \.self) { index in
      let clip = studio.clips[index]
      Button {
        if index != selection { choose(index) }
        dismiss()
      } label: {
        HStack {
          VStack(alignment: .leading, spacing: 4) {
            Text(clip.title).lineLimit(1).truncationMode(.middle)
            Text(
              "V\(clip.layer + 1) · \(stamp(Double(clip.position) / clip.rate.fps, rate: clip.rate))"
            )
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
          }
          Spacer()
          if index == selection { Image(systemName: "checkmark") }
        }.contentShape(.rect)
      }.buttonStyle(.plain)
    }
    .navigationTitle("Choose a picture")
    .searchable(text: $query, prompt: "Find a clip")
  }
}

struct PictureColorPicker: View {
  let title: String
  @Binding var selection: PictureColor
  var body: some View {
    Picker(selection: $selection) {
      ForEach(PictureColor.allCases, id: \.self) { color in
        Text(color.rawValue.capitalized).tag(color)
      }
    } label: {
      HStack {
        Circle().fill(Color(hex: selection.hex)).overlay(Circle().stroke(.secondary, lineWidth: 1))
          .frame(width: 14, height: 14)
        Text(title)
      }
    }
  }
}

struct PictureSlider: View {
  let title: String
  @Binding var value: Double
  var range: ClosedRange<Double>
  var angle: Bool
  init(
    _ title: String, value: Binding<Double>, range: ClosedRange<Double> = 0...1, angle: Bool = false
  ) {
    self.title = title
    _value = value
    self.range = range
    self.angle = angle
  }
  private var amount: String {
    angle ? "\(Int(value.rounded()))°" : value.formatted(.percent.precision(.fractionLength(0...1)))
  }
  var body: some View {
    VStack(spacing: 4) {
      HStack {
        Text(title)
        Spacer()
        Text(amount).monospacedDigit().foregroundStyle(.secondary)
      }
      Slider(value: $value, in: range, step: angle ? 1 : 0.005)
        .accessibilityLabel(title).accessibilityValue(amount)
    }
  }
}
