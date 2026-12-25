import SwiftUI

/// Stable snapshot of the format, mix and duration before a destination is chosen.
struct ExportPage: View {
  @Environment(\.dismiss) private var dismiss
  @State private var name: String
  private let portable: Bool
  private let originals: [URL]
  @State private var amount: String?
  private let movie: Bool
  private let audio: Bool
  private let format: VideoFormat?
  private let duration: String
  private let submit: (String, PhotoExport?) -> Void
  @State private var toPhotos = false
  private let d = TimelineDesign.tandem

  init(
    studio: Studio, title: String?, portable: Bool = false,
    submit: @escaping (String, PhotoExport?) -> Void
  ) {
    self.portable = portable
    originals = portable ? Array(Set(studio.clips.compactMap { $0.media?.url })) : []
    _name = State(initialValue: (title ?? "My Edit") + (portable ? " Portable" : ""))
    movie = studio.clips.contains(where: \.hasVideo)
    audio = studio.clips.contains(where: \.hasAudio)
    format = studio.format
    duration = stamp(studio.duration, rate: studio.rate)
    self.submit = submit
  }

  private var photoExport: PhotoExport? {
    #if os(iOS)
      if movie && !portable && toPhotos { return .library }
    #endif
    return nil
  }

  private var submitTitle: String {
    if portable { return "Save Copy…" }
    #if os(iOS)
      return photoExport == nil ? "Save to Files…" : "Save to Photos"
    #else
      return "Export…"
    #endif
  }

  private var filename: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var valid: Bool {
    !filename.isEmpty && filename.utf8.count < 240 && !filename.contains("/")
      && !filename.contains(":") && !filename.contains("\n") && !filename.hasPrefix(".")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      HStack {
        Label(
          portable ? "Copy with media" : movie ? "Export movie" : "Export audio",
          systemImage: portable ? "shippingbox" : movie ? "film" : "waveform"
        )
        .font(.title2.bold())
        Spacer()
        IconKey("xmark", portable ? "Cancel copy" : "Cancel export") { dismiss() }.keyboardShortcut(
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
          submitTitle, portable ? "shippingbox" : toPhotos ? "photo.on.rectangle" : "square.and.arrow.up",
          bg: d.focus, ink: d.surface
        ) {
          submit(filename, photoExport)
          dismiss()
        }.disabled(!valid).keyboardShortcut(.defaultAction)
      }
    }.padding(22).tint(d.focus)
      #if os(macOS)
        .frame(width: 414)
      #else
        .presentationDetents([.height(movie && !portable ? 508 : 450), .large])
        .presentationDragIndicator(.visible)
      #endif
      .background(d.surface.ignoresSafeArea()).preferredColorScheme(.dark)
      .task {
        if portable { amount = await Self.originalSize(originals) }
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
      #if os(iOS)
        if movie && !portable {
          Picker("Save to", selection: $toPhotos) {
            Text("Files").tag(false)
            Text("Photos").tag(true)
          }.pickerStyle(.segmented)
        }
      #endif
      VStack(alignment: .leading, spacing: 8) {
        Text("File name").font(.callout.weight(.medium)).foregroundStyle(.secondary)
        HStack {
          TextField("My Edit", text: $name).textFieldStyle(.plain)
          if !portable { Text(movie ? ".mov" : ".m4a").foregroundStyle(.secondary) }
        }.padding(12).background(.white.opacity(0.07), in: .rect(cornerRadius: 9))
        if !valid {
          Text("Enter a short file name without a leading dot, slash or colon.")
            .font(.caption).foregroundStyle(d.head)
        }
      }
      if portable {
        VStack(alignment: .leading, spacing: 12) {
          row("Original files", String(originals.count) + (amount.map { " · " + $0 } ?? ""))
          Divider()
          Text("Includes each full recording used in the timeline, even parts you trimmed out.")
            .fixedSize(horizontal: false, vertical: true)
          Text(
            "Transfer the entire .edijoonbundle to another device and open it in EdiJoon. Your current project stays open."
          )
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.font(.callout).padding(16).background(.white.opacity(0.045), in: .rect(cornerRadius: 12))
      } else {
        VStack(spacing: 13) {
          if movie, let format {
            row("Resolution", "\(Int(format.size.width)) × \(Int(format.size.height))")
            row("Frame rate", format.rate.label)
          }
          row("Audio", audio ? "Stereo AAC · 48 kHz" : "Silent")
          Divider()
          row("Full timeline", duration)
        }.padding(16).background(.white.opacity(0.045), in: .rect(cornerRadius: 12))
      }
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
  @State private var exportRequest: (name: String, photos: PhotoExport?)?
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
              studio, skim: skim, filename: exportRequest.name, photos: exportRequest.photos)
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
          ExportPage(studio: studio, title: workspace.name, portable: true) { name, _ in
            copyName = name
          }
        case .export:
          ExportPage(studio: studio, title: workspace.name) { exportRequest = ($0, $1) }
        }
      }
      .sheet(item: $workspace.management) { request in
        ProjectActionPanel(request: request, recents: workspace.recents)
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
