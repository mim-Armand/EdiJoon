import SwiftUI

struct RecentProjectsPage: View {
  @ObservedObject var recents: RecentProjects
  let draftFolder: URL
  let openRecent: (RecentProjects.Entry) -> Void
  let openDraft: (URL) -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var showDrafts = false
  @State private var drafts: [LocalDraft]?
  @State private var draftError: String?
  @State private var confirmingClear = false
  private let design = TimelineDesign.tandem

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Open Project").font(.title2.bold())
        Spacer()
        IconKey("xmark", "Close projects", hit: 44) { dismiss() }.keyboardShortcut(.cancelAction)
      }
      .padding(.top, 14).padding(.bottom, 10)
      Picker("Projects", selection: $showDrafts) {
        Text("Recent").tag(false)
        Text("Drafts").tag(true)
      }
      .pickerStyle(.segmented).labelsHidden().padding(.bottom, 14)

      ScrollView {
        LazyVStack(spacing: 6) {
          if showDrafts {
            draftList
          } else {
            recentList
          }
        }
        .padding(.bottom, 16)
      }
      .scrollBounceBehavior(.basedOnSize)
      .task(id: showDrafts) {
        guard showDrafts else { return }
        draftError = nil
        do {
          let files = try await LocalDraft.list(in: draftFolder)
          try Task.checkCancellation()
          drafts = files
        } catch {
          if !Task.isCancelled { draftError = error.localizedDescription }
        }
      }
    }
    .padding(.horizontal, 22)
    .tint(design.focus).background(design.surface.ignoresSafeArea())
    .preferredColorScheme(.dark)
    #if os(macOS)
      .frame(width: 480, height: 496)
    #else
      .presentationDetents([.height(520), .large])
      .presentationDragIndicator(.visible)
    #endif
  }

  @ViewBuilder private var recentList: some View {
    if recents.entries.isEmpty {
      message(
        "No recent projects", "Projects appear here when you save or open them.",
        icon: "clock")
    } else {
      ForEach(recents.entries) { entry in
        let kind = entry.isDraft ? "Draft · " : entry.isPortable ? "With media · " : ""
        let icon =
          entry.isDraft ? "clock.arrow.circlepath" : entry.isPortable ? "shippingbox" : "doc"
        HStack(spacing: 0) {
          project(entry.title, detail: kind + entry.detail, icon: icon) {
            openRecent(entry)
            dismiss()
          }
          IconKey("xmark", "Remove \(entry.title) from Recent", size: 12, hit: 44) {
            recents.forget(entry)
          }
          .foregroundStyle(.secondary)
          .accessibilityHint("Keeps the project file.")
        }
        .background(design.ink.opacity(0.055), in: .rect(cornerRadius: 12))
      }
      Button("Clear Recent List") { confirmingClear = true }
        .buttonStyle(.plain).foregroundStyle(design.focus).frame(minHeight: 44)
        .confirmationDialog(
          "Clear recent projects?", isPresented: $confirmingClear,
          titleVisibility: .visible
        ) {
          Button("Clear List", role: .destructive) { recents.clear() }
          Button("Cancel", role: .cancel) {}
        } message: {
          Text("Your project files, media and drafts will stay where they are.")
        }
    }
  }

  @ViewBuilder private var draftList: some View {
    if let draftError {
      message("Couldn’t load drafts", draftError, icon: "exclamationmark.triangle")
    } else if let drafts {
      if drafts.isEmpty {
        message(
          "No local drafts", "Autosaved drafts on this device will appear here.",
          icon: "clock.arrow.circlepath")
      } else {
        ForEach(drafts) { draft in
          project(
            draft.url.deletingPathExtension().lastPathComponent,
            detail: draft.modified.formatted(date: .abbreviated, time: .shortened),
            icon: "clock.arrow.circlepath"
          ) {
            openDraft(draft.url)
            dismiss()
          }
          .background(design.ink.opacity(0.055), in: .rect(cornerRadius: 12))
        }
      }
    } else {
      ProgressView("Finding drafts…").padding(.top, 36)
    }
  }

  private func project(
    _ title: String, detail: String, icon: String,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      HStack(spacing: 12) {
        Image(systemName: icon).font(.title3).foregroundStyle(design.focus)
          .frame(width: 32, height: 36)
          .background(design.focus.opacity(0.1), in: .rect(cornerRadius: 8))
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 3) {
          Text(title).font(.body.weight(.semibold))
          Text(detail).font(.callout).foregroundStyle(.secondary)
        }
        .lineLimit(1).truncationMode(.middle)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(12).contentShape(.rect)
    }
    .buttonStyle(.plain)
    .help("Open \(title)")
  }

  private func message(_ title: String, _ detail: String, icon: String) -> some View {
    VStack(spacing: 10) {
      Image(systemName: icon).font(.largeTitle).foregroundStyle(design.focus)
        .accessibilityHidden(true)
      Text(title).font(.headline)
      Text(detail).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
    }
    .padding(.horizontal, 24).padding(.vertical, 36)
  }
}

/// The draft folder outlives the bounded Recent list. Enumerate it only when
/// requested and use file metadata without opening projects or their media.
private struct LocalDraft: Identifiable, Sendable {
  let url: URL
  let modified: Date
  var id: URL { url }

  static func list(in folder: URL) async throws -> [Self] {
    let root: URLResourceValues
    do {
      root = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    } catch let error as CocoaError
      where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile
    {
      return []
    }
    guard root.isDirectory == true, root.isSymbolicLink == false else { return [] }
    let keys: Set<URLResourceKey> = [
      .isRegularFileKey, .isHiddenKey, .isSymbolicLinkKey, .contentModificationDateKey,
    ]
    let files = try FileManager.default.contentsOfDirectory(
      at: folder,
      includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
    var results = [Self]()
    for url in files where url.pathExtension.lowercased() == "edijoon" {
      try Task.checkCancellation()
      guard let info = try? url.resourceValues(forKeys: keys),
        info.isRegularFile == true, info.isSymbolicLink == false, info.isHidden != true,
        let date = info.contentModificationDate
      else { continue }
      results.append(Self(url: url, modified: date))
    }
    return results.sorted { $0.modified > $1.modified }
  }
}
