import SwiftUI
import UniformTypeIdentifiers

extension ProjectItem {
  var isDraft: Bool {
    switch self {
    case .draft: true
    case .recent(let entry): entry.isDraft
    }
  }

  func resolve(in recents: RecentProjects) async throws -> URL {
    switch self {
    case .recent(let entry): try await recents.resolve(entry)
    case .draft(let draft): draft.url
    }
  }
}

struct ProjectOperation: Identifiable {
  enum Command: Equatable {
    case rename, duplicate, thumbnail, delete

    var title: String {
      switch self {
      case .rename: "Rename Project"
      case .duplicate: "Duplicate Project"
      case .thumbnail: "Choose Thumbnail"
      case .delete: "Delete Project"
      }
    }
  }

  let id = UUID()
  let item: ProjectItem
  let command: Command

  init(_ item: ProjectItem, _ command: Command) {
    self.item = item
    self.command = command
  }

  /// Complete the filesystem operation before changing any cards. Keep folder
  /// permissions alive until the new file's bookmark has been captured.
  @MainActor func apply(
    to file: ProjectFiles, in recents: RecentProjects, name: String = "",
    session: ProjectFile.ThumbnailSession? = nil, frame: Int? = nil, history: ProjectHistory? = nil
  ) async throws {
    defer { withExtendedLifetime(file) {} }
    let result: URL?
    switch command {
    case .rename:
      let renamed = try await file.rename(to: name)
      await history?.renamed(from: file.url, to: renamed)
      result = renamed
    case .duplicate: result = try await file.duplicate(named: name)
    case .delete:
      try await file.trash()
      result = nil
    case .thumbnail:
      guard let session else { throw ProjectFiles.Failure.invalid }
      let data = try await session.data(selecting: frame)
      guard data != file.manifest else { return }
      try await file.saveThumbnail(data)
      result = file.url
    }
    await recents.update(item, after: command, at: result)
  }
}

struct ProjectActionPanel: View {
  let request: ProjectOperation
  let recents: RecentProjects
  let history: ProjectHistory

  @Environment(\.dismiss) private var dismiss
  @State private var file: ProjectFiles?
  @State private var session: ProjectFile.ThumbnailSession?
  @State private var name = ""
  @State private var working = false
  @State private var loadFailure: String?
  @State private var problem: String?
  @State private var needsFolder = false
  @State private var chooseFolder = false
  @FocusState private var editing: Bool
  private let d = TimelineDesign.tandem
  private var deleting: Bool { request.command == .delete }
  private var picking: Bool { request.command == .thumbnail }

  var body: some View {
    Group {
      if let file, let session {
        ThumbnailPicker(title: file.title, session: session, save: submit, cancel: { dismiss() })
      } else if let file {
        details(file)
      } else if let loadFailure {
        VStack(spacing: 16) {
          Image(systemName: "exclamationmark.triangle").font(.title).foregroundStyle(.orange)
          Text(loadFailure).multilineTextAlignment(.center)
          Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).frame(minHeight: 44)
        }
        .padding(28).frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        VStack(spacing: 16) {
          ProgressView("Reading project…")
          Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).frame(minHeight: 44)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .disabled(working)
    .overlay {
      if working {
        ZStack {
          Color.black.opacity(0.42)
          ProgressView(request.command == .duplicate ? "Copying project…" : "Updating project…")
            .padding(24).background(.regularMaterial, in: .rect(cornerRadius: 18))
        }
      }
    }
    .interactiveDismissDisabled(working)
    .foregroundStyle(d.ink).tint(d.focus)
    .background(d.surface.ignoresSafeArea()).preferredColorScheme(.dark)
    #if os(macOS)
      .frame(width: picking ? 680 : 452, height: picking ? 555 : 272)
    #else
      .presentationDetents(picking ? [.large] : [.height(320), .large])
      .presentationDragIndicator(.visible)
    #endif
    .task {
      do {
        let url = try await request.item.resolve(in: recents)
        let project = try await ProjectFiles.inspect(url, matching: request.item)
        if picking {
          session = try await ProjectFile.thumbnailSession(url, manifest: project.manifest)
        } else if request.command == .duplicate {
          name = (try? await project.suggestedCopyName()) ?? project.title + " copy"
        } else {
          name = project.title
        }
        try Task.checkCancellation()
        file = project
      } catch {
        if !Task.isCancelled { loadFailure = error.localizedDescription }
      }
    }
    .alert(
      needsFolder ? "Folder access needed" : "Couldn’t update project",
      isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })
    ) {
      if needsFolder {
        Button("Choose Folder…") { chooseFolder = true }
        Button("Cancel", role: .cancel) {}
      } else {
        Button("OK", role: .cancel) {}
      }
    } message: {
      Text(problem ?? "")
    }
    .fileImporter(isPresented: $chooseFolder, allowedContentTypes: [.folder]) { selection in
      guard let file else { return }
      working = true
      Task {
        defer { working = false }
        do {
          self.file = try await file.authorized(in: selection.get())
        } catch {
          if (error as? CocoaError)?.code != .userCancelled { report(error) }
        }
      }
    }
  }

  private func details(_ file: ProjectFiles) -> some View {
    let copying = request.command == .duplicate
    let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let unchanged = clean.isEmpty || (!copying && clean == file.title)
    return VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 12) {
        Image(systemName: deleting ? "trash" : copying ? "plus.square.on.square" : "pencil")
          .foregroundStyle(deleting ? Color.red : d.focus)
        Text(request.command.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
      }
      .padding(.bottom, 16)
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          if deleting {
            Text("Move “\(file.title)” to the Trash?").font(.headline)
              .lineLimit(3).truncationMode(.middle)
          } else {
            TextField("Project name", text: $name)
              .font(.body).textFieldStyle(.plain).padding(12)
              .background(.white.opacity(0.055), in: .rect(cornerRadius: 10))
              .overlay {
                RoundedRectangle(cornerRadius: 10)
                  .strokeBorder(editing ? d.focus : d.ink.opacity(0.15))
              }
              .focused($editing).onAppear { editing = true }
              .onSubmit { if !unchanged { submit() } }
          }
          Text(explanation(for: file)).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
          Label(
            request.item.isDraft
              ? "Drafts on this device"
              : file.url.deletingLastPathComponent().path(percentEncoded: false),
            systemImage: "folder"
          ).lineLimit(1).truncationMode(.middle)
            .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(1)
      }
      .scrollBounceBehavior(.basedOnSize)
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.buttonStyle(.plain)
          .keyboardShortcut(.cancelAction).frame(minWidth: 78, minHeight: 44)
        if deleting {
          Button("Move to Trash", role: .destructive) { submit() }
            .buttonStyle(.borderedProminent).controlSize(.large).tint(.red)
        } else {
          Button(copying ? "Duplicate" : "Rename") { submit() }
            .buttonStyle(.borderedProminent).controlSize(.large).foregroundStyle(
              unchanged ? d.ink : d.surface
            )
            .keyboardShortcut(.defaultAction)
            .disabled(unchanged)
        }
      }
      .padding(.top, 8)
    }
    .padding(.horizontal, 24).padding(.top, 26).padding(.bottom, 18)
  }

  private func explanation(for file: ProjectFiles) -> String {
    if deleting {
      return file.url.isPortableProject
        ? "The project and all media stored inside it will move to the Trash. Files outside the project will stay in place."
        : "This removes the project file. Your original video and audio files will stay in place."
    }
    if request.command == .duplicate {
      return file.url.isPortableProject
        ? "The copy includes all media stored in “\(file.title)”."
        : "The copy has its own edits and links to the same original media."
    }
    return "The project file will be renamed in its current folder."
  }

  private func submit(_ frame: Int? = nil) {
    guard let file, !working else { return }
    working = true
    Task {
      defer { working = false }
      do {
        try await request.apply(
          to: file, in: recents, name: name, session: session, frame: frame,
          history: history)
        dismiss()
      } catch { report(error) }
    }
  }

  private func report(_ error: Error) {
    let cocoa = (error as? CocoaError)?.code
    let posix = (error as? POSIXError)?.code
    needsFolder =
      cocoa == .fileWriteNoPermission || cocoa == .fileReadNoPermission || posix == .EACCES
      || posix == .EPERM
    if needsFolder, let folder = file?.url.deletingLastPathComponent() {
      problem =
        "Choose “\(folder.lastPathComponent)” to allow changes in this folder. Then try again."
    } else {
      problem = error.localizedDescription
    }
  }
}
