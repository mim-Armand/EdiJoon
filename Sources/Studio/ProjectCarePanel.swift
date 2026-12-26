import SwiftUI
import UniformTypeIdentifiers

struct ProjectCarePanel: View {
  @ObservedObject var workspace: ProjectWorkspace
  @ObservedObject var studio: Studio
  let skim: Skimmer
  var close: (() -> Void)?
  @Environment(\.dismiss) private var dismiss
  @State private var section: Tab = .versions
  @State private var versions: [ProjectHistory.Entry] = []
  @State private var report: ProjectStorageReport?
  @State private var cachedBytes: Int64 = 0
  @State private var waveformBytes: Int64 = 0
  @State private var operation: Task<Void, Never>?
  @State private var message: String?
  @State private var error: String?
  @State private var scan: RelinkScan?
  @State private var chosen: [Int: MediaSource] = [:]
  @State private var picking = false
  @State private var replacing: Int?
  @State private var quarantine: ProjectStorageReport.LocalCopy?
  @State private var started = false
  private enum Tab: String, CaseIterable {
    case versions = "Versions"
    case relink = "Relink"
    case storage = "Storage"
  }

  var body: some View {
    VStack(spacing: 0) {
      Picker("Project tools", selection: $section) {
        ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }
      .pickerStyle(.segmented).padding().disabled(operation != nil)
      if operation != nil {
        HStack {
          ProgressView().controlSize(.small)
          Text("Checking local files…").foregroundStyle(.secondary)
          Spacer()
          Button("Cancel") { operation?.cancel() }
        }.padding(.horizontal).padding(.bottom, 8)
      } else if let message {
        Label(message, systemImage: "checkmark.circle").font(.callout).padding(.horizontal)
      }
      Form {
        switch section {
        case .versions: versionList
        case .relink: relinkList
        case .storage: storage
        }
      }
      .formStyle(.grouped)
      .disabled(operation != nil)
    }
    .navigationTitle("Project care")
    .onAppear {
      guard !started else { return }
      started = true
      if studio.library.values.contains(where: \.isOffline) { section = .relink } else { refresh() }
    }
    .onDisappear { operation?.cancel() }
    .onChange(of: section) { refresh() }
    .onChange(of: workspace.autosaving) {
      if !workspace.autosaving && section == .versions { refresh() }
    }
    .onChange(of: studio.projectID) {
      scan = nil
      chosen.removeAll()
      refresh()
    }
    .fileImporter(
      isPresented: $picking,
      allowedContentTypes: replacing == nil ? [.folder] : [.movie, .audio, .image]
    ) { result in
      switch result {
      case .failure(let failure): error = failure.localizedDescription
      case .success(let url):
        if let replacing { choose(url, id: replacing) } else { search(url) }
      }
    }
    .alert(
      "Project care",
      isPresented: Binding(
        get: { error != nil },
        set: { if !$0 { error = nil } })
    ) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(error ?? "")
    }
    .confirmationDialog(
      "Move this copy to recovery?",
      isPresented: Binding(get: { quarantine != nil }, set: { if !$0 { quarantine = nil } }),
      presenting: quarantine
    ) { copy in
      Button("Move to recovery") { move(copy) }
      Button("Cancel", role: .cancel) {}
    } message: { copy in
      Text(
        "Only the local copy of “\(copy.url.lastPathComponent)” moves. Projects outside the scan may need it. Restore it here at any time. This does not free disk space."
      )
    }
  }

  @MainActor private func perform(_ work: @escaping @MainActor () async throws -> Void) {
    guard operation == nil else { return }
    message = nil
    operation = Task {
      defer { operation = nil }
      do { try await work() } catch is CancellationError {} catch {
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }

  private func refresh() {
    guard operation == nil else { return }
    message = nil
    switch section {
    case .versions:
      guard let url = workspace.url else {
        versions = []
        return
      }
      perform { versions = try await workspace.history.versions(for: url) }
    case .storage: perform { try await inspect() }
    case .relink: break
    }
  }

  @ViewBuilder private var versionList: some View {
    if let project = workspace.url {
      Section {
        Button {
          keep(project)
        } label: {
          Label("Keep this version", systemImage: "bookmark")
        }
        .disabled(workspace.dirty(studio, skim) || workspace.autosaving || workspace.busy)
        if workspace.dirty(studio, skim) {
          Text("Save your current changes first.").font(.callout).foregroundStyle(.secondary)
        }
      } footer: {
        Text(
          "Recovery points keep edit decisions on this device. Original media is still required. The previous edit is kept before a format upgrade and up to once every five minutes during autosave."
        )
      }
      Section("Previous edits") {
        if versions.isEmpty { Text("No saved versions yet").foregroundStyle(.secondary) }
        ForEach(versions) { item in
          HStack {
            VersionArt(history: workspace.history, version: item, project: project)
              .frame(width: 82, height: 52).clipShape(.rect(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 4) {
              Text(item.kind.label).font(.headline)
              Text(item.date.formatted(date: .abbreviated, time: .standard))
                .font(.caption).foregroundStyle(.secondary)
              Button("Restore as a copy") { restore(item, project: project) }
                .buttonStyle(.borderless).accessibilityHint(
                  "Opens a separate draft and keeps the current file.")
            }
          }.padding(.vertical, 4)
        }
      }
    } else {
      Section {
        Label("Save this project to start version history.", systemImage: "clock.arrow.circlepath")
        Text("Autosave creates a draft on this device after an edit.").foregroundStyle(.secondary)
      }
    }
    Section("Compatibility") {
      Text(
        "Projects that use new tools require this version of EdiJoon or later. A backup appears here before an in-place upgrade."
      )
    }
  }

  private func keep(_ project: URL) {
    perform {
      try await workspace.keepVersion()
      versions = try await workspace.history.versions(for: project)
      message = "Version saved on this device"
    }
  }

  private func restore(_ item: ProjectHistory.Entry, project: URL) {
    perform {
      let url = try await workspace.history.copy(
        item, project: project, into: workspace.draftFolder)
      try Task.checkCancellation()
      guard project == workspace.url else { throw WorkspaceError.changed }
      await workspace.recents.record(url, draft: true)
      if let close { close() } else { dismiss() }
      DispatchQueue.main.async {
        workspace.request(.open(url), studio: studio, skim: skim)
      }
    }
  }

  @ViewBuilder private var relinkList: some View {
    let missing = studio.library.filter { $0.value.isOffline }
    if missing.isEmpty {
      Section {
        Label("All project files are linked", systemImage: "checkmark.circle")
      }
    } else {
      let firstUse = studio.clips.reduce(into: [Int: Int]()) { positions, clip in
        positions[clip.art] = min(positions[clip.art] ?? clip.position, clip.position)
      }
      Section {
        Button {
          replacing = nil
          picking = true
        } label: {
          Label("Search a folder…", systemImage: "folder")
        }
        Button("Relink \(chosen.count) of \(missing.count) files") { apply() }
          .disabled(chosen.isEmpty)
      } footer: {
        Text(
          "Choose a folder once. Files with matching names, tracks, formats, lengths and sizes are selected. Review uncertain matches below. Individual replacements must match the original length and track types."
        )
      }
      Section("Offline media") {
        ForEach(missing.keys.sorted(), id: \.self) { id in
          if let source = missing[id] {
            offlineItem(id, source, first: firstUse[id])
          }
        }
      }
    }
  }

  private func offlineItem(_ id: Int, _ media: MediaSource, first: Int?) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      Label(
        media.name, systemImage: chosen[id] == nil ? "exclamationmark.triangle" : "checkmark.circle"
      )
      .font(.headline).lineLimit(2).truncationMode(.middle)
      Text(
        "Source \(id)"
          + (first.map { " · First use " + stamp(Double($0) / studio.rate.fps, rate: studio.rate) }
            ?? " · Library")
      )
      .font(.caption).foregroundStyle(.secondary)
      if let choice = chosen[id] {
        Text(choice.url.path).font(.caption).lineLimit(3).truncationMode(.middle)
        Button("Deselect") { chosen[id] = nil }.buttonStyle(.borderless)
      } else if let scan {
        if let paths = scan.choices[id] {
          Text("Confirm the correct original").font(.callout)
          Menu("Choose match (\(paths.count))") {
            ForEach(paths, id: \.self) { file in
              Button(String(file.path.dropFirst(scan.access.url.path.count + 1))) {
                choose(file, id: id, folder: scan.access)
              }
            }
          }.buttonStyle(.borderless)
        } else {
          Text("No confirmed match in this folder").font(.callout).foregroundStyle(.secondary)
        }
      }
      Button("Choose a file…") {
        replacing = id
        picking = true
      }.buttonStyle(.borderless)
    }.padding(.vertical, 4)
  }

  private func search(_ url: URL) {
    let project = studio.projectID
    let revision = studio.revision
    perform {
      let result = try await RelinkScan.scan(studio.library, in: url, rate: studio.rate)
      guard studio.projectID == project, studio.revision == revision else {
        throw WorkspaceError.changed
      }
      scan = result
      chosen.merge(result.compatible) { old, _ in old }
    }
  }

  private func choose(_ file: URL, id: Int, folder: FileAccess? = nil) {
    let project = studio.projectID
    guard let source = studio.library[id], source.isOffline else { return }
    perform {
      let replacement = try await ProjectFile.replacement(
        for: source, at: file, rate: studio.rate, folder: folder)
      try Task.checkCancellation()
      guard studio.projectID == project, studio.library[id] === source else {
        throw WorkspaceError.changed
      }
      chosen[id] = replacement
    }
  }

  private func apply() {
    do {
      let count = chosen.count
      try studio.relink(chosen)
      workspace.edited(studio, skim: skim)
      scan = nil
      chosen.removeAll()
      message = "Relinked \(count) files"
    } catch { self.error = error.localizedDescription }
  }

  private func inspect() async throws {
    var documents = Set<URL>()
    var unavailable = 0
    for card in workspace.recents.entries {
      try Task.checkCancellation()
      if let url = try? await workspace.recents.resolve(card) {
        documents.insert(url)
      } else {
        unavailable += 1
      }
    }
    let list = try await LocalDraft.list(in: workspace.draftFolder)
    documents.formUnion(list.map(\.url))
    documents.formUnion(try await CreatorQueue.shared.documents())
    if let url = workspace.url { documents.insert(url) }
    let result = try await ProjectStorageReport.inspect(
      studio.snapshotForSaving(),
      retained: studio.retainedMediaURLs, documents: documents, unavailable: unavailable,
      history: workspace.history)
    try Task.checkCancellation()
    cachedBytes = Int64(await StillFrames.shared.cachedBytes)
    waveformBytes = Set(studio.sources.values).reduce(0) {
      $0 + Int64($1.waveform.envelope?.cachedBytes ?? 0)
    }
    report = result
  }

  private func move(_ copy: ProjectStorageReport.LocalCopy) {
    perform {
      // Re-check all known uses before moving a file out of the library.
      try await inspect()
      guard let fresh = report?.copies.first(where: { $0.url == copy.url }),
        fresh.stamp == copy.stamp
      else { throw ProjectFiles.Failure.changed }
      try await ProjectStorageReport.move(fresh, retained: studio.retainedMediaURLs)
      try await inspect()
      message = copy.archived ? "Copy restored" : "Moved to recovery"
    }
  }

  private func size(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
  }

  @ViewBuilder private var storage: some View {
    if let report {
      Section("This project") {
        LabeledContent("Source media", value: size(report.media.compactMap(\.bytes).reduce(0, +)))
        ForEach(report.media) { item in
          VStack(alignment: .leading, spacing: 3) {
            Text(item.name).lineLimit(1).truncationMode(.middle)
            Text(
              (item.bytes.map(size) ?? "Offline") + " · "
                + (item.count == 0 ? "Library only" : "Used \(item.count)×")
            )
            .font(.caption).foregroundStyle(.secondary)
          }
        }
      }
      Section("Device storage") {
        LabeledContent("All recovery points", value: size(report.versionBytes))
        LabeledContent(
          "Photos copies",
          value: size(report.copies.filter { !$0.archived }.map(\.bytes).reduce(0, +)))
        LabeledContent(
          "In recovery", value: size(report.copies.filter(\.archived).map(\.bytes).reduce(0, +)))
        LabeledContent("Preview cache", value: size(cachedBytes))
        LabeledContent("Audio waveforms", value: size(waveformBytes))
        Text("These sizes show memory use. Manage files on disk in Capture & proxies.")
          .font(.callout).foregroundStyle(.secondary)
        Button("Clear previews from memory") {
          perform {
            await StillFrames.shared.clearCachedImages()
            cachedBytes = Int64(await StillFrames.shared.cachedBytes)
            message = "Preview cache cleared"
          }
        }
        Button("Refresh storage report") { refresh() }
      }
      Section {
        Text(
          "The scan includes this edit, undo history, recent projects, drafts and versions on this device. Other documents may use these files."
        )
        .font(.callout).foregroundStyle(.secondary)
        if report.unknown > 0 {
          Label(
            "\(report.unknown) items couldn’t be checked.", systemImage: "exclamationmark.triangle")
        }
        ForEach(report.copies, id: \.url) { copy in
          VStack(alignment: .leading, spacing: 5) {
            Text(copy.url.lastPathComponent).font(.headline).lineLimit(2)
            Text(
              size(copy.bytes) + " · "
                + (copy.uses.isEmpty ? "No known uses" : copy.uses.joined(separator: ", "))
            )
            .font(.caption).foregroundStyle(.secondary)
            if copy.archived {
              Button("Restore copy") { move(copy) }.buttonStyle(.borderless)
            } else if copy.uses.isEmpty {
              Button("Move to recovery…") { quarantine = copy }.buttonStyle(.borderless)
            }
          }
        }
      } header: {
        Text("Photos imports")
      }
    } else if operation == nil {
      Button("Scan storage") { refresh() }
    }
  }
}

private struct VersionArt: View {
  let history: ProjectHistory
  let version: ProjectHistory.Entry
  let project: URL
  @State private var thumbnail: ProjectThumbnail?

  var body: some View {
    ZStack {
      Color.secondary.opacity(0.12)
      if let thumbnail, thumbnail.hasImage {
        ThumbnailArtwork(cover: thumbnail)
      } else {
        Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
      }
    }.task(id: version.id) { thumbnail = try? await history.preview(version, project: project) }
      .accessibilityHidden(true)
  }
}
