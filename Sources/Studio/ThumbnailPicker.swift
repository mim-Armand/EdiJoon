import SwiftUI

/// Browse the saved cut without loading it into the editor or seeking its transport.
struct ThumbnailPicker: View {
  let title: String
  let session: ProjectFile.ThumbnailSession
  let save: (Int?) -> Void
  let cancel: () -> Void

  @State private var frame: Int
  @State private var displayed: Int?
  @State private var preview: ProjectThumbnail?
  @State private var automatic: Bool
  private let d = TimelineDesign.tandem

  init(
    title: String, session: ProjectFile.ThumbnailSession, save: @escaping (Int?) -> Void,
    cancel: @escaping () -> Void
  ) {
    self.title = title
    self.session = session
    self.save = save
    self.cancel = cancel
    _frame = State(initialValue: session.initialFrame)
    _automatic = State(initialValue: session.customFrame == nil)
  }

  private var audio: Bool { session.kind == .audio }
  private var code: String {
    stamp(Double(frame) / session.rate.fps, rate: session.rate)
  }

  var body: some View {
    GeometryReader { geo in
      let compact = geo.size.width < 540
      ScrollView {
        VStack(spacing: compact ? 18 : 12) {
          HStack {
            VStack(alignment: .leading, spacing: 3) {
              Text("Choose Thumbnail").font(.title2.bold()).accessibilityAddTraits(.isHeader)
              Text(title).lineLimit(1).truncationMode(.middle)
                .font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            Button {
              frame = session.automaticFrame
              automatic.toggle()
            } label: {
              Label(
                "Automatic",
                systemImage: automatic ? "checkmark.circle.fill" : "arrow.counterclockwise"
              )
              .font(.callout.weight(.semibold)).foregroundStyle(d.focus)
              .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .help(
              automatic ? "Pin the displayed frame" : "Use the frame nearest the saved playhead"
            )
            .accessibilityAddTraits(automatic ? .isSelected : [])
          }

          Color.black.aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
              if let preview, preview.hasImage {
                ThumbnailArtwork(cover: preview)
              } else if displayed == frame {
                ContentUnavailableView(
                  "Preview unavailable", systemImage: "photo",
                  description: Text(
                    "Choose another position or open the project to locate its media."))
              } else {
                ProgressView()
              }
            }
            .clipShape(.rect(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.1)) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Thumbnail at \(code)")

          ThumbnailStrip(session: session, frame: frame, count: compact ? 6 : 9, choose: choose)
            .frame(height: compact ? 56 : 60)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(audio ? "Waveform position" : "Thumbnail frame")
            .accessibilityValue(code)
            .accessibilityAdjustableAction { direction in
              choose(session.step(from: frame, by: direction == .increment ? 1 : -1))
            }

          if compact {
            transport
            actions
          } else {
            HStack {
              transport
              Spacer()
              actions
            }
          }
        }
        .frame(maxWidth: 568)
        .padding(.horizontal, compact ? 18 : 28).padding(.vertical, compact ? 30 : 19)
        .frame(maxWidth: .infinity, minHeight: geo.size.height)
      }
      .scrollBounceBehavior(.basedOnSize)
    }
    .background(d.surface.ignoresSafeArea()).foregroundStyle(d.ink).tint(d.focus)
    .preferredColorScheme(.dark)
    .task(id: automatic ? -1 : frame) {
      let target = frame
      let picture = try? await session.preview(at: target, markPosition: !automatic)
      // Keep the previous frame visible during decode. Only commit a frame
      // that has actually finished rendering for the current selection.
      guard !Task.isCancelled, frame == target else { return }
      preview = picture
      displayed = target
    }
  }

  private func choose(_ value: Int) {
    automatic = false
    frame = session.nearestFrame(value)
  }

  private var transport: some View {
    HStack(spacing: 4) {
      step(-1)
      Text(code).font(.system(size: 15, weight: .medium, design: .monospaced))
        .monospacedDigit().foregroundStyle(d.focus).padding(.horizontal, 6)
      step(1)
    }
    .background(.white.opacity(0.055), in: .rect(cornerRadius: 12))
  }

  private func step(_ direction: Int) -> some View {
    let previous = direction < 0
    let next = session.step(from: frame, by: direction)
    return IconKey(
      previous ? "backward.frame.fill" : "forward.frame.fill",
      previous ? "Previous frame" : "Next frame", size: 15, hit: 44
    ) { choose(next) }
    .keyboardShortcut(previous ? .leftArrow : .rightArrow, modifiers: [])
    .disabled(next == frame).opacity(next == frame ? 0.4 : 1)
  }

  private var confirmation: String {
    if automatic { return session.customFrame == nil ? "Done" : "Use Automatic" }
    return audio ? "Use Waveform" : "Use Frame"
  }

  private var actions: some View {
    HStack(spacing: 16) {
      Button("Cancel", action: cancel).buttonStyle(.plain)
        .keyboardShortcut(.cancelAction).frame(minWidth: 68, minHeight: 44)
      Button {
        save(automatic ? nil : frame)
      } label: {
        Text(confirmation)
          .font(.body.weight(.semibold)).foregroundStyle(d.surface)
          .padding(.horizontal, 18).frame(minHeight: 44)
          .background(d.focus, in: .rect(cornerRadius: 12))
      }
      .buttonStyle(.plain).keyboardShortcut(.defaultAction)
      .disabled(!automatic && (displayed != frame || preview?.hasImage != true))
    }
  }
}

private struct ThumbnailStrip: View {
  let session: ProjectFile.ThumbnailSession
  let frame: Int
  let count: Int
  let choose: (Int) -> Void
  @State private var pictures = [Int: ProjectThumbnail]()
  private let d = TimelineDesign.tandem

  var body: some View {
    GeometryReader { geo in
      let width = max(1, geo.size.width)
      let last = max(1, session.frameCount - 1)
      let center = 2 + (width - 4) * CGFloat(frame) / CGFloat(last)
      HStack(spacing: 1) {
        ForEach(0..<count, id: \.self) { i in
          Color.white.opacity(0.06)
            .overlay {
              if let picture = pictures[i], picture.hasImage {
                ThumbnailArtwork(cover: picture)
              }
            }
        }
      }
      .clipShape(.rect(cornerRadius: 9)).padding(.vertical, 6)
      .overlay(alignment: .leading) {
        RoundedRectangle(cornerRadius: 2).fill(d.focus).frame(width: 4)
          .shadow(color: .black.opacity(0.8), radius: 2)
          .overlay(alignment: .top) { Capsule().fill(d.focus).frame(width: 12, height: 5) }
          .offset(x: center - 2)
      }
      .contentShape(.rect)
      .gesture(
        DragGesture(minimumDistance: 0).onChanged { value in
          let fraction = min(1, max(0, (value.location.x - 2) / max(1, width - 4)))
          choose(Int((fraction * CGFloat(last)).rounded()))
        })
    }
    // Bound the strip to a single background request alongside the live preview.
    .task(id: count, priority: .utility) {
      pictures = [:]
      for i in 0..<count {
        let sample = (2 * i + 1) * session.frameCount / (2 * count)
        let picture = try? await session.preview(at: sample, markPosition: false)
        guard !Task.isCancelled else { return }
        pictures[i] = picture
      }
    }
  }
}
