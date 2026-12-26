import SwiftUI

struct FeedbackPanel: View {
  @ObservedObject var studio: Studio
  @AppStorage("studio.author") private var author = ""
  @State private var version = ""
  @State private var message = ""
  @State private var ink = [[ReviewPoint]]()
  @State private var stroke = [ReviewPoint]()
  @State private var showing: UUID?
  @State private var failed = false
  @State private var all = false
  @State private var draw = false
  private var notes: [FrameComment] { studio.editing.workshop.feedback }
  private var current: FrameComment? {
    notes.first {
      $0.id == showing && $0.target == studio.editing.sequenceID
        && $0.position(at: studio.rate) == studio.playheadFrame
    }
  }
  private func reset() {
    ink = []
    stroke = []
    showing = nil
    draw = false
  }
  private func open(_ note: FrameComment) {
    guard studio.editing.sequenceID == note.target || studio.activateSequence(note.target) else {
      failed = true
      return
    }
    guard note.position(at: studio.rate) < studio.lookup.end else {
      failed = true
      return
    }
    reset()
    studio.jump(note.position(at: studio.rate))
    showing = note.id
    failed = false
  }
  private var image: some View {
    Color.black.aspectRatio(studio.pictureCanvas, contentMode: .fit)
      .overlay { CompositePreview(studio: studio, frame: studio.playheadFrame) }
      .overlay {
        Canvas { context, size in
          for line in (current?.ink ?? []) + ink + [stroke] where !line.isEmpty {
            var p = Path()
            for (i, pt) in line.enumerated() {
              let point = CGPoint(x: size.width * pt.x, y: size.height * pt.y)
              if i == 0 {
                p.move(to: point)
                p.addLine(to: point)
              } else {
                p.addLine(to: point)
              }
            }
            context.stroke(
              p, with: .color(.black.opacity(0.65)),
              style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
            context.stroke(
              p, with: .color(.yellow),
              style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
          }
        }.allowsHitTesting(false)
      }
      .overlay {
        if draw {
          GeometryReader { geo in
            Color.clear.contentShape(Rectangle()).gesture(
              DragGesture(minimumDistance: 0).onChanged { p in
                guard stroke.count < 512, ink.count < 64 else { return }
                stroke.append(
                  ReviewPoint(
                    x: min(1, max(0, p.location.x / max(1, geo.size.width))),
                    y: min(1, max(0, p.location.y / max(1, geo.size.height)))))
              }.onEnded { _ in
                if !stroke.isEmpty {
                  ink.append(stroke)
                  stroke = []
                }
              })
          }
        }
      }
      .clipped().environment(\.layoutDirection, .leftToRight).frame(maxHeight: 280)
  }
  var body: some View {
    Form {
      Section {
        image
        if let current { Text(current.body).font(.callout) }
        HStack {
          Text(CreatorClock.display(studio.playheadFrame, rate: studio.rate)).monospacedDigit()
            .font(.callout)
          Spacer()
          Button(draw ? "Finish drawing" : "Draw", systemImage: "pencil") {
            showing = nil
            draw.toggle()
          }
          if !ink.isEmpty {
            Button("Undo stroke", systemImage: "arrow.uturn.backward") { _ = ink.popLast() }
              .labelStyle(.iconOnly)
          }
        }.buttonStyle(.borderless)
        Slider(
          value: Binding(
            get: { Double(studio.playheadFrame) },
            set: {
              reset()
              studio.jump(Int($0.rounded()))
            }), in: 0...Double(max(1, studio.lookup.end - 1)), step: 1
        )
        .accessibilityLabel("Comment frame").disabled(studio.lookup.end < 2 || !ink.isEmpty)
        TextField("Your name", text: $author)
        TextField("Version label", text: $version)
        TextField("Add a comment", text: $message, axis: .vertical).lineLimit(2...6)
        Button("Pin to frame", systemImage: "pin") {
          failed = !studio.comment(
            message, by: author, version: version, ink: ink, at: studio.playheadFrame)
          if !failed {
            message = ""
            reset()
            showing = notes.last?.id
          }
        }.disabled(
          (message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && ink.isEmpty)
            || version.isEmpty || version.count > 128 || author.count > 100 || message.count > 4096)
        if failed {
          Text("Check this version and frame are available, or reopen the note here.")
            .foregroundStyle(.orange)
        }
      } header: {
        Text(studio.editing.sequenceName ?? "Main")
      }
      Section {
        Toggle("Show resolved", isOn: $all)
        ForEach(notes.reversed().filter { all || !$0.resolved }) { note in
          VStack(alignment: .leading, spacing: 8) {
            Button {
              open(note)
            } label: {
              Label(
                note.version + " · " + CreatorClock.display(note.frame, rate: note.clock),
                systemImage: note.resolved ? "checkmark.circle.fill" : "pin.circle")
            }.disabled(!ink.isEmpty)
            if !note.author.isEmpty { Text(note.author).font(.caption).foregroundStyle(.secondary) }
            if !note.body.isEmpty { Text(note.body) }
            if !note.ink.isEmpty { Label("Drawing", systemImage: "scribble").font(.caption) }
            if note.movedTo != nil {
              Text(
                "Reopened at "
                  + CreatorClock.display(note.movedFrame ?? 0, rate: note.movedClock ?? note.clock)
              ).font(.caption)
            }
            HStack {
              Button(note.resolved ? "Reopen" : "Resolve") {
                failed = !studio.resolveFeedback(note.id, resolved: !note.resolved)
              }
              Spacer()
              Button("Reopen here") {
                failed = !studio.resolveFeedback(note.id, resolved: false, move: true)
                if !failed { showing = note.id }
              }
            }
          }.buttonStyle(.borderless)
        }
      } header: {
        Text("\(notes.filter{!$0.resolved}.count) open notes")
      } footer: {
        Text(
          "Reopen here links a note to this cut and playhead, keeping the original label and timecode. Drawings stay out of exported video."
        )
      }
    }.formStyle(.grouped).navigationTitle("Frame feedback").onAppear {
      version = studio.editing.sequenceName ?? "Main"
    }
    .onChange(of: studio.editing.sequenceID) { version = studio.editing.sequenceName ?? "Main" }
  }
}
