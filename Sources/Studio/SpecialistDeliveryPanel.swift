import SwiftUI

struct SpecialistDeliveryPanel: View {
  @ObservedObject var studio: Studio
  let skim: Skimmer
  @ObservedObject private var queue = CreatorQueue.shared
  @State private var profiles = [MasterProfile]()
  @State private var profile = MasterProfile.png
  @State private var title = "Master"
  @State private var rangeOnly = false
  @State private var graphics = false
  @State private var check: ExportCheck?
  @State private var status = ""
  @State private var submitted = false

  private var interval: Range<Int>? { rangeOnly ? studio.editing.selection : nil }
  private var graphicsOnly: Bool { graphics && profile.transparent }
  private var hasPicture: Bool { ExportOptions.defaults(studio.clips).container.movie }

  var body: some View {
    Form {
      Section {
        NavigationLink {
          DeliveryPanel(studio: studio, skim: skim)
        } label: {
          Label("Render queue", systemImage: "tray.full")
        }
        if studio.imported {
          NavigationLink {
            DeliveryEDLPanel(studio: studio)
          } label: {
            Label("Timeline exchange · EDL", systemImage: "arrow.left.arrow.right")
          }
          if hasPicture {
            NavigationLink {
              DeliveryVersionsPanel(studio: studio, skim: skim)
            } label: {
              Label("Delivery versions", systemImage: "rectangle.3.group")
            }
          }
        }
      } footer: {
        if studio.imported && hasPicture {
          Text(
            "Adjust framing, subject tracking and text for landscape, square and portrait in Delivery versions."
          )
        }
      }
      if studio.imported && !studio.clips.isEmpty {
        if profiles.isEmpty { ProgressView("Checking available encoders") } else { master }
      } else {
        ContentUnavailableView(
          "No media to render", systemImage: "film",
          description: Text("Add a recording or image to your timeline to make a master."))
      }
    }.formStyle(.grouped).navigationTitle("Masters and delivery")
      .task {
        await queue.load()
        let supported = await MasterProfile.supported(
          format: ExportOptions.projectFormat(studio.clips, format: studio.format))
        let audio = studio.clips.contains(where: \.hasAudio)
        let available = supported.filter { $0 == .pcm24 ? audio : hasPicture }
        profile = available.first ?? .pcm24
        profiles = available.isEmpty ? [.pcm24] : available
      }
      .task(id: "\(studio.revision)-\(profile.rawValue)-\(rangeOnly)-\(graphicsOnly)") {
        check = nil
        status = ""
        submitted = false
        var clips = studio.clips
        if graphicsOnly {
          for i in clips.indices { clips[i].trackHidden = true }
        }
        let result = await ExportCheck.inspect(
          clips, format: studio.format, options: profile.options,
          range: interval, folder: queue.root.deletingLastPathComponent(), master: profile,
          graphicsOnly: graphicsOnly)
        if !Task.isCancelled { check = result }
      }
  }

  @ViewBuilder private var master: some View {
    Section {
      TextField("Output name", text: $title)
      Picker("Master", selection: $profile) {
        ForEach(profiles, id: \.self) { item in Text(item.rawValue).tag(item) }
      }
      if studio.editing.selection != nil { Toggle("Marked interval only", isOn: $rangeOnly) }
      if profile.transparent && studio.overlays.contains(where: \.burn) {
        Toggle("Titles and captions only", isOn: $graphics)
      }
      if profile != .pcm24 {
        if let format = ExportOptions.projectFormat(studio.clips, format: studio.format) {
          Text(format.label).font(.subheadline)
        }
        if profile == .png {
          let count = interval?.count ?? studio.lookup.end
          Text("\(count) numbered PNGs · ZIP · No audio")
        } else {
          Text(profile == .hlg ? "Rec. 2020 HLG · 10-bit HEVC" : "QuickTime MOV · SDR")
        }
      }
      if !graphicsOnly && profile != .png && studio.clips.contains(where: \.hasAudio) {
        Text("Stereo PCM · 24 bit · 48 kHz")
      }
      if profile.transparent {
        Text(
          graphicsOnly
            ? "Only burned text layers on a transparent background. Audio is removed."
            : "Empty canvas areas are transparent. Full-frame video stays opaque."
        )
        .font(.footnote).foregroundStyle(.secondary)
      }
      if let check {
        Text(
          "Estimated size · \(ByteCountFormatter.string(fromByteCount:check.bytes,countStyle:.file))"
        )
        .font(.subheadline)
        ForEach(check.issues, id: \.self) { issue in Text(issue).foregroundStyle(.orange) }
        ForEach(check.warnings, id: \.self) { text in
          Text(text).font(.footnote).foregroundStyle(.secondary)
        }
      }
      Button("Queue master", systemImage: "plus.circle") {
        let ticket = RenderTicket(
          title: title, options: profile.options, master: profile,
          graphicsOnly: graphicsOnly, interval: interval)
        let snap = studio.snapshotForSaving(marks: skim.marks(for: studio))
        Task {
          submitted = await queue.enqueueVersions([(ticket, snap)])
          status = submitted ? ticket.filename : queue.issue
        }
      }.disabled(queue.busy || check?.issues.isEmpty != true)
      if !status.isEmpty {
        if submitted {
          Label(status, systemImage: "checkmark.circle")
        } else {
          Text(status).foregroundStyle(.orange)
        }
      }
    } header: {
      Text("Professional master")
    } footer: {
      Text(
        "Formats depend on this device’s encoders. Keep the app open while rendering. Check progress, retry or share completed files in Render queue."
      )
    }
  }
}
