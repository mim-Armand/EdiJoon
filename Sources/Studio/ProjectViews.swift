import SwiftUI

struct PortableCopyPage: View {
  @Environment(\.dismiss) private var dismiss
  @State private var name: String
  private let originals: [URL]
  private let offline: Int
  @State private var amount: String?
  private let submit: (String) -> Void
  private let d = TimelineDesign.tandem

  init(
    studio: Studio, title: String?,
    submit: @escaping (String) -> Void
  ) {
    let sources = studio.library.values
    originals = Array(Set(sources.map(\.url)))
    offline = sources.filter(\.isOffline).count
    _name = State(initialValue: (title ?? "My Edit") + " Portable")
    self.submit = submit
  }

  private var filename: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var valid: Bool {
    !filename.isEmpty && filename.utf8.count < 240 && !filename.contains("/")
      && !filename.contains(":") && !filename.contains("\n") && !filename.hasPrefix(".")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      HStack {
        Label("Copy with media", systemImage: "shippingbox")
          .font(.title2.bold())
        Spacer()
        IconKey("xmark", "Cancel copy") { dismiss() }.keyboardShortcut(
          .cancelAction)
      }
      #if os(iOS)
        ScrollView { details }
          .scrollDismissesKeyboard(.interactively)
      #else
        details
      #endif
      HStack {
        Spacer()
        Pill(
          "Save Copy…", "shippingbox",
          bg: d.focus, ink: d.surface
        ) {
          submit(filename)
          dismiss()
        }.disabled(!valid || offline > 0).keyboardShortcut(.defaultAction)
      }
    }.padding(22).tint(d.focus)
      #if os(macOS)
        .frame(width: 414)
      #else
        .presentationDetents([.height(450), .large])
        .presentationDragIndicator(.visible)
      #endif
      .background(d.surface.ignoresSafeArea()).preferredColorScheme(.dark)
      .task {
        if offline == 0 { amount = await Self.originalSize(originals) }
      }
  }

  private nonisolated static func originalSize(_ urls: [URL]) async -> String? {
    var total: Int64 = 0
    for url in urls {
      guard !Task.isCancelled, let bytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
      else { return nil }
      total += Int64(bytes)
    }
    return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
  }

  private var details: some View {
    VStack(alignment: .leading, spacing: 20) {
      VStack(alignment: .leading, spacing: 8) {
        Text("File name").font(.callout.weight(.medium)).foregroundStyle(.secondary)
        HStack {
          TextField("My Edit", text: $name).textFieldStyle(.plain)
        }.padding(12).background(.white.opacity(0.07), in: .rect(cornerRadius: 9))
        if !valid {
          Text("Enter a short file name without a leading dot, slash or colon.")
            .font(.caption).foregroundStyle(d.head)
        }
      }
      VStack(alignment: .leading, spacing: 12) {
        row("Original files", String(originals.count) + (amount.map { " · " + $0 } ?? ""))
        Divider()
        if offline > 0 {
          Label("\(offline) offline", systemImage: "exclamationmark.triangle").foregroundStyle(
            .orange)
          Text(
            "Open Project care and choose Relink to locate all originals before making a portable copy."
          )
          .fixedSize(horizontal: false, vertical: true)
        } else {
          Text("Includes the full original files on the timeline and in the project library.")
            .fixedSize(horizontal: false, vertical: true)
          Text(
            "Transfer the entire .edijoonbundle to another device and open it in EdiJoon. Your current project stays open."
          )
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
      }.font(.callout).padding(16).background(.white.opacity(0.045), in: .rect(cornerRadius: 12))
    }
  }

  private func row(_ title: String, _ value: String) -> some View {
    HStack {
      Text(title).foregroundStyle(.secondary)
      Spacer()
      Text(value).fontWeight(.medium).monospacedDigit()
    }.font(.callout)
  }
}

#if os(iOS)
  import UIKit

  /// The Files picker receives a URL, so even very large exports stay on disk.
  struct ExportDestination: UIViewControllerRepresentable {
    let file: URL
    let completion: (URL?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(completion) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
      let controller = UIDocumentPickerViewController(forExporting: [file], asCopy: false)
      controller.delegate = context.coordinator
      return controller
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
      let completion: (URL?) -> Void
      init(_ completion: @escaping (URL?) -> Void) { self.completion = completion }
      func documentPicker(
        _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
      ) {
        completion(urls.first)
      }
      func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        completion(nil)
      }
    }
  }
#endif

struct ProjectDialogs: ViewModifier {
  @ObservedObject var workspace: ProjectWorkspace
  let studio: Studio
  let skim: Skimmer
  let importer: MediaImport
  @State private var exportRequest: ExportRequest?
  @State private var copyName: String?
  @State private var selectedProject: ProjectWorkspace.Switch?

  func body(content: Content) -> some View {
    content
      .sheet(
        item: $workspace.page,
        onDismiss: {
          if let selectedProject {
            self.selectedProject = nil
            workspace.request(selectedProject, studio: studio, skim: skim)
          } else if let copyName {
            self.copyName = nil
            workspace.copyWithMedia(studio, skim: skim, filename: copyName)
          } else if let exportRequest {
            self.exportRequest = nil
            workspace.export(
              studio, skim: skim, filename: exportRequest.name, photos: exportRequest.photos,
              options: exportRequest.options, range: exportRequest.range)
          }
        }
      ) { page in
        switch page {
        case .settings: EditorSettings()
        case .recents:
          RecentProjectsPage(
            recents: workspace.recents, draftFolder: workspace.draftFolder,
            openRecent: { selectedProject = .recent($0) },
            openDraft: { selectedProject = .open($0) })
        case .portable:
          PortableCopyPage(studio: studio, title: workspace.name) { name in
            copyName = name
          }
        case .export:
          RenderPage(studio: studio, title: workspace.name, selection: skim.selection.value?.frames)
          {
            exportRequest = $0
          }
        }
      }
      .sheet(item: $workspace.management) { request in
        ProjectActionPanel(request: request, recents: workspace.recents, history: workspace.history)
      }
      #if os(iOS)
        .sheet(item: $workspace.delivery) { item in
          ExportDestination(file: item.file) { destination in
            workspace.finishDelivery(item, to: destination, studio: studio, skim: skim)
          }
          .interactiveDismissDisabled()
        }
      #endif
      .alert("Unsaved changes", isPresented: $workspace.confirmSwitch) {
        Button("Save") {
          DispatchQueue.main.async { workspace.saveAndProceed(studio: studio, skim: skim) }
        }.keyboardShortcut(.defaultAction)
        Button("Cancel", role: .cancel) {
          workspace.cancelSwitch()
          DispatchQueue.main.async { workspace.edited(studio, skim: skim) }
        }
        Button("Discard Unsaved Changes", role: .destructive) {
          DispatchQueue.main.async { workspace.proceed(studio: studio, skim: skim) }
        }
      } message: {
        Text("Save changes to “\(workspace.name ?? "Untitled")” before continuing?")
      }
      .alert(
        "Locate missing media",
        isPresented: Binding(
          get: { workspace.missing != nil },
          set: { if !$0 { workspace.missing = nil } }), presenting: workspace.missing
      ) { missing in
        Button("Cancel", role: .cancel) {}
        Button("Open Offline") {
          DispatchQueue.main.async { workspace.openOffline(studio: studio, skim: skim) }
        }
        Button("Locate…") {
          DispatchQueue.main.async {
            workspace.picker = .replacement(missing.id)
            importer.choosing = true
          }
        }
      } message: { missing in
        Text(missing.localizedDescription)
      }
      .alert(
        "Project issue",
        isPresented: Binding(
          get: { workspace.error != nil },
          set: { if !$0 { workspace.error = nil } })
      ) {
        Button("OK", role: .cancel) {}
      } message: {
        Text(workspace.error ?? "")
      }
  }
}
