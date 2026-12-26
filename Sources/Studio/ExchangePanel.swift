import SwiftUI
import UniformTypeIdentifiers

struct ExchangePanel: View {
  @ObservedObject var studio: Studio
  let projects: ProjectWorkspace
  let skim: Skimmer
  let close: () -> Void
  @AppStorage("studio.deviceID") private var device = ""
  @State private var workspace: ProjectExchange?
  @State private var info: RoomStatus?
  @State private var choosing = false
  @State private var newEditor = ""
  @State private var label = ""
  @State private var status = ""
  @State private var task: Task<Void, Never>?
  @State private var progress = 0.0
  @State private var confirm = false
  @State private var proxies = false
  @State private var pending = UUID()
  @State private var selectedFolder = ""
  private var sequence: UUID {
    studio.editing.sequenceID
      ?? ((info?.versions.isEmpty == true ? info?.team.sequence : nil) ?? pending)
  }
  private var name: String { studio.editing.sequenceName ?? "Main" }
  private var origin: ExchangeBase? { studio.editing.workshop.origin }
  private var me: UUID { UUID(uuidString: device) ?? pending }
  private func run(_ work: @escaping @MainActor (ProjectExchange) async throws -> Void) {
    guard let workspace, task == nil else { return }
    status = ""
    progress = 0
    task = Task { @MainActor in
      defer { task = nil }
      do { try await work(workspace) } catch {
        if !Task.isCancelled { status = error.localizedDescription }
      }
    }
  }
  private func refresh() { run { room in info = try await room.read() } }
  private func update(_ change: ProjectExchange.Change, _ current: RoomStatus) {
    run { room in info = try await room.update(change, from: current) }
  }
  private func publish(_ current: RoomStatus, resolve: Bool) {
    let stamp = EditStamp(studio)
    var snap = studio.snapshotForSaving(marks: skim.marks(for: studio))
    snap.editing.sequenceID = sequence
    let title = label.isEmpty ? name : label
    run { room in
      let revision = try await room.publish(
        snap, label: title, expected: current, resolve: resolve, proxies: proxies
      ) { p in await MainActor.run { progress = p } }
      if studio.projectID == stamp.project
        && studio.editing.workshop.origin == snap.editing.workshop.origin
      {
        var current = studio.editing
        current.sequenceID = current.sequenceID ?? revision.sequence
        current.workshop.origin = revision.base
        let unchanged = EditStamp(studio) == stamp
        if studio.setState(current) {
          projects.edited(studio, skim: skim)
          status =
            unchanged
            ? String(
              localized:
                "Published with \(revision.proxies.count) previews. Save the project to remember this version."
            )
            : String(localized: "Published the earlier snapshot. Newer local edits are preserved.")
        }
      }
      label = ""
      info = try await room.read()
    }
  }
  private func checkout(_ revision: SharedVersion) {
    run { room in
      let url = try await room.checkout(
        revision, under: CreatorFiles.root.appendingPathComponent("Offline", isDirectory: true),
        proxies: proxies
      ) { p in await MainActor.run { progress = p } }
      try Task.checkCancellation()
      close()
      projects.request(.open(url), studio: studio, skim: skim)
    }
  }
  private func permissions(_ current: RoomStatus) -> some View {
    let team = current.team
    return Section {
      LabeledContent(
        "Your role",
        value: team.owner == me
          ? String(localized: "Owner")
          : team.canEdit(me) ? String(localized: "Editor") : String(localized: "Viewer"))
      LabeledContent("Locked sequence", value: team.name)
      LabeledContent(
        "Held by",
        value: team.holder == me
          ? String(localized: "This device") : String(team.holder.uuidString.prefix(8)))
      if team.holder == me && team.sequence != sequence {
        Button("Move lock to \(name)") { update(.lock(sequence, name), current) }
      }
      if team.owner == me {
        TextField("Editor device code", text: $newEditor)
        Button("Grant publishing access") {
          if let id = UUID(uuidString: newEditor.trimmingCharacters(in: .whitespacesAndNewlines)) {
            update(.grant(id), current)
            newEditor = ""
          }
        }.disabled(
          UUID(uuidString: newEditor.trimmingCharacters(in: .whitespacesAndNewlines)) == nil)
      }
      if team.owner == me || team.holder == me {
        ForEach(([team.owner] + team.editors.sorted { $0.uuidString < $1.uuidString }), id: \.self)
        { id in
          HStack {
            Text(id == me ? String(localized: "This device") : String(id.uuidString.prefix(8)))
              .font(.callout.monospaced())
            Spacer()
            if team.holder != id {
              Button(id == me ? "Reclaim" : "Hand off") { update(.handoff(id), current) }
            }
            if team.owner == me && id != me {
              Button("Revoke", role: .destructive) { update(.revoke(id), current) }
            }
          }.buttonStyle(.borderless)
        }
      }
    } header: {
      Text("Publishing permissions")
    } footer: {
      Text(
        "One editor holds the lock on the active sequence and publishes the whole project. Publish before handoff. Everyone can edit personal copies offline."
      )
    }
  }
  @ViewBuilder private func versions(_ current: RoomStatus) -> some View {
    let conflict = current.conflict(origin)
    let unrelated =
      !current.versions.isEmpty
      && (origin?.room != current.team.room
        || !current.versions.contains { $0.id == origin?.version })
    if current.team.holder == me && !unrelated {
      Section {
        TextField("Version label", text: $label)
        if conflict {
          Text(
            "Shared edits differ. Open a shared copy below, or keep this edit as a new version. Earlier versions stay available."
          ).foregroundStyle(.orange)
        }
        Button(conflict ? "Keep local as new version…" : "Publish current project…") {
          confirm = true
        }
        .disabled(current.team.sequence != sequence || !studio.imported || label.count > 100)
        .confirmationDialog(
          "Share project and all original media?", isPresented: $confirm, titleVisibility: .visible
        ) {
          Button(conflict ? "Keep local over shared changes" : "Publish") {
            publish(current, resolve: conflict)
          }
          Button("Cancel", role: .cancel) {}
        } message: {
          Text(
            "This includes your library, captions, comments and unredacted recordings. Anyone with access to the folder can read them."
          )
        }
      } footer: {
        Text(
          "Each publication copies all original recordings. Wait for the folder provider to finish syncing before switching devices."
        )
      }
    }
    if unrelated { Text("Open a shared version to start working from it.") }
    if !current.versions.isEmpty {
      Section {
        let heads = current.heads
        ForEach(current.versions) { v in
          Button {
            checkout(v)
          } label: {
            VStack(alignment: .leading, spacing: 5) {
              Label(
                v.label,
                systemImage: origin == v.base
                  ? "checkmark.circle.fill"
                  : heads.contains(v.id) ? "arrow.down.circle.fill" : "clock")
              Text(v.date.formatted() + " · " + v.author.uuidString.prefix(8)).font(.caption)
                .foregroundStyle(.secondary)
              if heads.contains(v.id) { Text("Latest").font(.caption) }
            }
          }
        }
      } header: {
        Text("Open an offline copy")
      } footer: {
        Text(
          "Each checkout creates a separate local project. Your existing edit stays available through the usual save and recovery controls."
        )
      }
    }
  }
  var body: some View {
    Form {
      Section {
        Button(
          selectedFolder.isEmpty ? "Choose shared folder" : selectedFolder, systemImage: "folder"
        ) { choosing = true }
        if workspace != nil {
          Button("Refresh versions", systemImage: "arrow.clockwise") { refresh() }
        }
        Toggle("Transfer available proxies", isOn: $proxies)
        LabeledContent("Device code") {
          Text(device).font(.caption.monospaced()).textSelection(.enabled)
        }
        ShareLink(item: device) { Label("Share device code", systemImage: "square.and.arrow.up") }
      } header: {
        Text("One shared folder per project")
      } footer: {
        Text(
          "Choose an iCloud Drive or shared storage folder with trusted collaborators. Device roles coordinate edits in EdiJoon. Folder permissions control access outside the app."
        )
      }
      .disabled(task != nil)
      if task != nil {
        ProgressView(value: progress)
        Button("Cancel", role: .cancel) { task?.cancel() }
      }
      if !status.isEmpty { Text(status) }
      if let info {
        Group {
          permissions(info)
          versions(info)
        }.disabled(task != nil)
      } else if workspace != nil && task == nil && status.isEmpty {
        Button("Set up shared project") {
          run { room in info = try await room.create(sequence: sequence, name: name) }
        }.disabled(!studio.imported)
      }
    }.formStyle(.grouped).navigationTitle("Sync & handoff")
      .onAppear { if UUID(uuidString: device) == nil { device = UUID().uuidString } }
      .onDisappear { task?.cancel() }
      .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { pick in
        do {
          let folder = try pick.get()
          info = nil
          selectedFolder = folder.lastPathComponent
          workspace = ProjectExchange(folder, device: me)
          refresh()
        } catch { status = error.localizedDescription }
      }
  }
}
