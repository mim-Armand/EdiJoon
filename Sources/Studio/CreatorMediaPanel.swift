import SwiftUI

struct CreatorMediaPanel: View {
  @ObservedObject var studio: Studio
  @AppStorage(MediaPreviewCache.preference) private var megabytes = 512
  @AppStorage(MediaPreviewCache.playbackPreference) private var policy = MediaPreviewCache.Policy
    .automatic
  @State private var size = MediaPreviewCache.Summary()
  @State private var confirm = false
  @State private var message = ""
  @State private var job: Task<Void, Never>?
  @State private var progress = 0
  @State private var total = 0
  var body: some View {
    Form {
      Section {
        NavigationLink {
          MediaCapturePanel(studio: studio)
        } label: {
          Label("Record to library", systemImage: "video.badge.plus")
        }
      } footer: {
        Text("Preview a camera or record the screen. Microphone capture is optional.")
      }
      Section {
        Picker("Playback", selection: $policy) {
          ForEach(MediaPreviewCache.Policy.allCases, id: \.self) {
            Text(LocalizedStringKey($0.rawValue)).tag($0)
          }
        }.onChange(of: policy) { studio.refreshPlaybackSources() }
        if job == nil {
          Button("Build proxies for large videos", systemImage: "film.stack") { build() }
            .disabled(megabytes == 0 || !studio.imported)
        } else {
          ProgressView(
            "Preparing \(min(total,progress+1)) of \(total)", value: Double(progress),
            total: Double(max(1, total)))
          Button("Cancel", role: .cancel) { job?.cancel() }
        }
        if !message.isEmpty { Text(message).font(.callout) }
      } header: {
        Text("Playback quality")
      } footer: {
        Text(
          "Proxies are smaller video copies for playback. Automatic uses available proxies for large footage and reduces resolution under load. Export and frame inspection always use originals."
        )
      }
      Section {
        Picker("Storage limit", selection: $megabytes) {
          ForEach([0, 128, 256, 512, 1024, 2048, 4096], id: \.self) { amount in
            Text(
              amount == 0 ? String(localized: "Off") : format(amount * MediaPreviewCache.megabyte)
            ).tag(amount)
          }
        }.disabled(job != nil).onChange(of: megabytes) {
          Task {
            await MediaPreviewCache.shared.resize(to: megabytes * MediaPreviewCache.megabyte)
            studio.refreshPlaybackSources()
            await refresh()
          }
        }
        LabeledContent("Generated files", value: format(size.bytes))
        LabeledContent("Video proxies", value: "\(size.proxies)")
        LabeledContent("Waveforms", value: "\(size.waveforms)")
        LabeledContent("Still previews", value: "\(size.images)")
        Button("Clear generated files", role: .destructive) { confirm = true }.disabled(job != nil)
      } header: {
        Text("Reusable cache")
      } footer: {
        Text(
          "This limit is shared across projects on this device. Open players release their proxies when playback is rebuilt. Recordings and originals are kept separately."
        )
      }
    }.formStyle(.grouped).navigationTitle("Recording & playback")
      .task { await refresh() }
      .onDisappear { job?.cancel() }
      .confirmationDialog("Clear generated files for all projects?", isPresented: $confirm) {
        Button("Clear generated files", role: .destructive) {
          Task {
            _ = await MediaPreviewCache.shared.clear()
            await StillFrames.shared.clearCachedImages()
            studio.refreshPlaybackSources()
            await refresh()
            message =
              size.playing > 0
              ? String(localized: "Open proxies will be cleared when released.")
              : String(localized: "Generated files cleared.")
          }
        }
      }
  }
  private func refresh() async { size = await MediaPreviewCache.shared.summary() }
  private func format(_ bytes: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
  }
  private func build() {
    let movies = studio.library.values.filter(\.proxyCandidate)
    guard !movies.isEmpty else {
      message = String(localized: "No videos above 720p need proxies.")
      return
    }
    total = movies.count
    progress = 0
    message = ""
    let id = studio.projectID
    job = Task {
      var failures = 0
      defer { job = nil }
      for item in movies {
        guard !Task.isCancelled, id == studio.projectID else { break }
        do { try await MediaPreviewCache.shared.createProxy(item) } catch is CancellationError {
          break
        } catch { failures += 1 }
        progress += 1
      }
      if id == studio.projectID {
        studio.refreshPlaybackSources()
        await refresh()
        if Task.isCancelled {
          message = String(localized: "Stopped. Finished proxies are available.")
        } else if failures == 0 {
          message = String(localized: "Proxies ready within the storage limit.")
        } else {
          message = String(
            localized:
              "\(failures) videos need originals. Check the storage limit and source format.")
        }
      }
    }
  }
}

extension MediaSource {
  var proxyCandidate: Bool {
    guard let size = format?.size, !isOffline, !isStill else { return false }
    return max(size.width, size.height) > 1280 || min(size.width, size.height) > 720
  }
}

struct SourceProxyButton: View {
  let studio: Studio
  let source: MediaSource
  @State private var ready = false
  @State private var message = ""
  @State private var work: Task<Void, Never>?
  var body: some View {
    if source.proxyCandidate {
      VStack(alignment: .leading) {
        if ready {
          Label("Playback proxy ready", systemImage: "checkmark.circle")
        } else if let work {
          HStack {
            ProgressView().controlSize(.small)
            Button("Cancel proxy") { work.cancel() }
          }
        } else {
          Button("Build playback proxy", systemImage: "film.stack") {
            work = Task {
              defer { work = nil }
              message = ""
              do {
                try await MediaPreviewCache.shared.createProxy(source)
                ready = true
                studio.refreshPlaybackSources()
              } catch is CancellationError {} catch { message = error.localizedDescription }
            }
          }
        }
        if !message.isEmpty { Text(message).font(.caption) }
      }.task(id: source.id) { ready = await MediaPreviewCache.shared.hasProxy(source) }
        .onDisappear { work?.cancel() }
    }
  }
}

/// A proxy lease is held for the complete lifetime of a prepared player item.
/// Thermal pressure and a playback stall may reduce the project preview size,
/// without changing the render format or the timeline clock.
struct PreviewPlan: Sendable {
  var leases: [UUID: PreviewLease] = [:]
  let format: VideoFormat?
  var urls: [UUID: URL] { leases.mapValues(\.file) }
  static func canvas(_ original: VideoFormat?, underLoad: Bool) -> VideoFormat? {
    guard underLoad, let original else { return original }
    let size = original.size
    let factor = min(1, 960 / max(size.width, size.height), 540 / min(size.width, size.height))
    func scaled(_ n: CGFloat) -> CGFloat { max(2, (n * factor / 2).rounded() * 2) }
    return VideoFormat(
      rate: original.rate, size: CGSize(width: scaled(size.width), height: scaled(size.height)))
  }
  // Resolve all uses before acquiring leases. A later split can require
  // the original profile and highlight data for a shared source.
  static func originalIDs(_ clips: [Clip]) -> Set<UUID> {
    var ids = Set<UUID>()
    for clip in clips where clip.hasVideo && clip.picture.specialist?.needsWideInput == true {
      if let id = clip.media?.id { ids.insert(id) }
    }
    return ids
  }

  static func make(
    clips: [Clip], format: VideoFormat?, stalled: Bool, cache: MediaPreviewCache = .shared
  ) async throws -> PreviewPlan {
    let policy =
      MediaPreviewCache.Policy(
        rawValue: UserDefaults.standard.string(forKey: MediaPreviewCache.playbackPreference) ?? "")
      ?? .automatic
    guard policy != .originals else { return PreviewPlan(format: format) }
    let heat = ProcessInfo.processInfo.thermalState
    let underLoad = stalled || heat == .serious || heat == .critical
    var plan = PreviewPlan(format: canvas(format, underLoad: underLoad))
    var visited = originalIDs(clips)
    for clip in clips where clip.hasVideo {
      guard let media = clip.media, visited.insert(media.id).inserted,
        let key = media.previewID, media.proxyCandidate || underLoad || policy == .proxies
      else { continue }
      try Task.checkCancellation()
      if let lease = await cache.proxy(key) { plan.leases[media.id] = lease }
    }
    return plan
  }
}
