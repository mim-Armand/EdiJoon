import SwiftUI

struct RecentProjectsPage: View {
  @ObservedObject var recents: RecentProjects
  let draftFolder: URL
  let openRecent: (RecentProjects.Entry) -> Void
  let openDraft: (URL) -> Void

  @Environment(\.dismiss) private var dismiss
  private var browser = ProjectBrowser()
  @State private var confirmingClear = false
  private let design = TimelineDesign.tandem

  var body: some View {
    let request = browser.request(recents)
    VStack(spacing: 0) {
      HStack {
        Text("Open Project").font(.title2.bold())
        Spacer()
        IconKey("xmark", "Close projects", hit: 44) { dismiss() }.keyboardShortcut(
          browser.filtering ? nil : .cancelAction)
      }
      .padding(.top, 14).padding(.bottom, 10)
      Picker("Projects", selection: browser.tab) {
        Text("Recent").tag(false)
        Text("Drafts").tag(true)
      }
      .pickerStyle(.segmented).labelsHidden().padding(.bottom, 14)

      browser.controls.padding(.bottom, 12)
      ScrollView {
        LazyVStack(spacing: 6) {
          switch browser.results(for: request, recents: recents) {
          case .loading:
            ProgressView().padding(.top, 36)
          case .failure(let error):
            message("Couldn’t load drafts", error, icon: "exclamationmark.triangle")
          case .empty:
            if browser.showDrafts {
              message(
                "No local drafts", "Autosaved drafts on this device will appear here.",
                icon: "clock.arrow.circlepath")
            } else {
              message(
                "No recent projects", "Projects appear here when you save or open them.",
                icon: "clock")
            }
          case .noMatches: browser.noMatches
          case .items(let rows):
            ForEach(rows) { row in
              HStack(spacing: 0) {
                project(
                  row.title, detail: row.detail(browser.displayedOrder, compact: true),
                  item: row.item
                ) {
                  switch row.item {
                  case .draft(let draft): openDraft(draft.url)
                  case .recent(let entry): openRecent(entry)
                  }
                  dismiss()
                }
                if case .recent(let entry) = row.item {
                  IconKey("xmark", "Remove \(entry.title) from Recent", size: 12, hit: 44) {
                    recents.forget(entry)
                  }
                  .foregroundStyle(.secondary)
                  .accessibilityHint("Keeps the project file.")
                }
              }
              .background(design.ink.opacity(0.055), in: .rect(cornerRadius: 12))
            }
            if !browser.showDrafts && !browser.filtering { clearButton }
          }
        }
        .padding(.bottom, 16)
      }
      .scrollBounceBehavior(.basedOnSize)
      .scrollDismissesKeyboard(.interactively)
      .task(id: request) {
        await browser.load(request, recents: recents, draftFolder: draftFolder)
      }
    }
    .padding(.horizontal, 22)
    .tint(design.focus).background(design.surface.ignoresSafeArea())
    .preferredColorScheme(.dark)
    #if os(macOS)
      .frame(width: 480, height: 548)
    #else
      .presentationDetents([.height(520), .large])
      .presentationDragIndicator(.visible)
    #endif
  }

  private var clearButton: some View {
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

  private func project(
    _ title: String, detail: String, item: ProjectItem,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      HStack(spacing: 12) {
        ProjectCover(item: item, recents: recents, small: true).frame(width: 64)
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
struct LocalDraft: Identifiable, Sendable, Equatable {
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
      .isRegularFileKey, .isDirectoryKey, .isHiddenKey, .isSymbolicLinkKey,
      .contentModificationDateKey,
    ]
    let files = try FileManager.default.contentsOfDirectory(
      at: folder,
      includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
    var results = [Self]()
    for url in files where url.isEdiJoonProject {
      try Task.checkCancellation()
      guard let info = try? url.resourceValues(forKeys: keys),
        (url.isPortableProject ? info.isDirectory : info.isRegularFile) == true,
        info.isSymbolicLink == false, info.isHidden != true,
        let date = info.contentModificationDate
      else { continue }
      results.append(Self(url: url, modified: date))
    }
    return results.sorted { $0.modified > $1.modified }
  }
}
