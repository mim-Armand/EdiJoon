import SwiftUI
import UniformTypeIdentifiers

struct DeliveryPanel: View {
  @ObservedObject var studio: Studio
  let skim: Skimmer
  @ObservedObject private var queue = CreatorQueue.shared
  @State private var title = "My Edit"
  @State private var container = ExportOptions.Container.mov
  @State private var quality = ExportOptions.Quality.balanced
  @State private var rangeOnly = false
  @State private var margin = 1
  @State private var removing: RenderTicket?
  @State private var showChapters = false
  @State private var plan: CompactPlan?
  @State private var doc: FrameDocument?
  @State private var chapters = [Chapter]()
  var body: some View {
    Form {
      if studio.imported, !studio.clips.isEmpty {
        Section {
          TextField("Output name", text: $title)
          Picker("Format", selection: $container) {
            ForEach(ExportOptions.Container.allCases, id: \.self) {
              Text($0.rawValue.uppercased()).tag($0)
            }
          }
          if container != .wav {
            Picker("Quality", selection: $quality) {
              ForEach(ExportOptions.Quality.allCases, id: \.self) {
                Text(LocalizedStringKey($0.rawValue)).tag($0)
              }
            }
          }
          if studio.editing.selection != nil { Toggle("Marked interval only", isOn: $rangeOnly) }
          Button("Add to render queue", systemImage: "plus.circle") {
            enqueue([
              RenderTicket(
                title: title, options: options, interval: rangeOnly ? studio.editing.selection : nil
              )
            ])
          }
        } header: {
          Text("Current edit")
        } footer: {
          Text(
            "Each job saves a separate version of the edit. Keep originals available and leave the app open during rendering. Interrupted jobs can be retried."
          )
        }.disabled(queue.busy)
        if !chapters.isEmpty {
          Section("Chapters") {
            Button("Export chapter times", systemImage: "list.number") {
              doc = FrameDocument(Data(Chapter.text(chapters, rate: studio.rate).utf8))
              showChapters = true
            }
            Button("Queue \(chapters.count) separate clips") {
              enqueue(
                chapters.enumerated().map { index, chapter in
                  RenderTicket(
                    title: String(format: "%02d ", index + 1) + chapter.title, options: options,
                    interval: chapter.range)
                })
            }.disabled(queue.busy)
          }
        }
        Section {
          Stepper("Trim margin · \(margin) seconds", value: $margin, in: 0...30)
          if let plan {
            Text("\(plan.segments.count) source intervals · \(plan.stills) whole images")
            Text("\(plan.extraFrames) extra frames for trimming and transitions").foregroundStyle(
              .secondary)
            Button("Queue compact copy", systemImage: "shippingbox") {
              enqueue([
                RenderTicket(
                  title: title, options: options,
                  compactMargin: margin * Int(studio.rate.fps.rounded()))
              ])
            }.disabled(queue.busy)
          }
        } header: {
          Text("Compact portable copy")
        } footer: {
          Text("Whole source files keep their metadata, which can include locations.")
          #if os(macOS)
            Text(
              "This copy includes the current sequence and its source intervals, even hidden picture and muted sound. Copied ProRes frames can retain embedded metadata. Unused media, alternate cuts and saved stills stay here."
            )
          #else
          Text(
            "Only this sequence travels. Used recordings include their picture and sound, including muted or hidden material. Trimmed recordings are re-encoded. Unused library entries, alternate cuts and saved stills stay here."
          )
          #endif
        }
      }
      if !queue.issue.isEmpty { Text(queue.issue).foregroundStyle(.orange) }
      Section("Render queue") {
        if queue.jobs.isEmpty {
          Text("No jobs yet. Import media to start a render.").foregroundStyle(.secondary)
        }
        ForEach(queue.jobs) { job in jobRow(job) }
      }
    }.formStyle(.grouped).navigationTitle("Render queue")
      .task {
        container = ExportOptions.defaults(studio.clips).container
        await queue.load()
      }
      .task(id: studio.revision) {
        let notes = studio.editing.notes ?? []
        let end = studio.lookup.end
        let result = await Task.detached(priority: .utility) { Chapter.list(notes, end: end) }.value
        if !Task.isCancelled { chapters = result }
      }
      .task(id: "\(studio.revision)-\(margin)") {
        let clips = studio.clips
        let n = margin * Int(studio.rate.fps.rounded())
        plan = nil
        let result = await Task.detached(priority: .utility) { CompactPlan(clips, margin: n) }.value
        if !Task.isCancelled { plan = result }
      }
      .fileExporter(
        isPresented: $showChapters, document: doc, contentType: .plainText,
        defaultFilename: "Chapters.txt"
      ) { result in
        if case .failure(let error) = result { queue.issue = error.localizedDescription }
      }
      .confirmationDialog(
        "Remove this job and its output from the queue?",
        isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
        presenting: removing
      ) { item in
        Button("Remove job", role: .destructive) { Task { await queue.remove(item) } }
      }
  }
  var options: ExportOptions { ExportOptions(container: container, quality: quality) }
  private func enqueue(_ tickets: [RenderTicket]) {
    let snap = studio.snapshotForSaving(marks: skim.marks(for: studio))
    Task { await queue.enqueue(tickets, snapshot: snap) }
  }
  private func jobRow(_ job: RenderTicket) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        VStack(alignment: .leading) {
          Text(job.filename).font(.headline).lineLimit(2)
          if let master = job.master { Text(master.rawValue).font(.caption) }
          Text(job.created, format: .dateTime.month().day().hour().minute()).font(.caption)
            .foregroundStyle(.secondary)
        }
        Spacer()
        Text(LocalizedStringKey(job.status.rawValue)).font(.caption.bold())
      }
      if let issue = job.issue { Text(issue).font(.footnote) }
      if job.status == .running {
        ProgressView(value: queue.progress)
        if let eta = queue.estimate { Text("About \(eta) seconds remaining").font(.footnote) }
        Button("Stop render", role: .destructive) { queue.cancel() }
      } else {
        HStack {
          if job.status == .ready {
            let url = job.output(queue.root)
            ShareLink(item: url) { Label("Share output", systemImage: "square.and.arrow.up") }
            #if os(macOS)
              Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            #endif
          } else if job.status != .waiting {
            Button("Retry", systemImage: "arrow.clockwise") { queue.retry(job) }
          }
          Spacer()
          Button("Remove job", systemImage: "trash", role: .destructive) { removing = job }
            .labelStyle(.iconOnly)
        }.buttonStyle(.borderless)
      }
    }.padding(.vertical, 6)
  }
}
