import SwiftUI

enum ProjectItem: Equatable, Sendable {
  case recent(RecentProjects.Entry)
  case draft(LocalDraft)
}

/// Limit simultaneous file-provider and decoder work across windows. A tile
/// that scrolled out of view skips its turn without resolving a bookmark.
private actor ThumbnailQueue {
  static let shared = ThumbnailQueue()
  private var active = 0
  private var waiting: [(id: UUID, turn: CheckedContinuation<Bool, Never>)] = []

  private func cancel(_ id: UUID) {
    guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
    waiting.remove(at: index).turn.resume(returning: false)
  }

  func load(_ item: ProjectItem, in recents: RecentProjects) async throws -> ProjectThumbnail {
    if active == 2 {
      let id = UUID()
      let acquired = await withTaskCancellationHandler {
        await withCheckedContinuation { waiting.append((id, $0)) }
      } onCancel: {
        Task { await self.cancel(id) }
      }
      guard acquired else { throw CancellationError() }
    } else {
      active += 1
    }
    defer {
      if waiting.isEmpty { active -= 1 } else { waiting.removeFirst().turn.resume(returning: true) }
    }
    try Task.checkCancellation()
    let url = try await item.resolve(in: recents)
    return try await ProjectThumbnail.load(url)
  }
}

/// Match the crop and the saved color effect in the picker and the gallery.
struct ThumbnailArtwork: View {
  let cover: ProjectThumbnail

  var body: some View {
    GeometryReader { geo in
      if let image = cover.image {
        Image(decorative: image, scale: 1).resizable().scaledToFill()
          .frame(width: geo.size.width, height: geo.size.height)
      } else if let art = cover.sampleArt, let frame = cover.sampleFrame {
        MotionFrame(art: art, frame: frame).videoLook(cover.sampleLook)
      }
    }
    .clipped().accessibilityHidden(true)
  }
}

struct ProjectCover: View {
  let item: ProjectItem
  @ObservedObject var recents: RecentProjects
  var small = false
  @State private var cached: (key: PreviewKey, cover: ProjectThumbnail)?
  @State private var unavailable = false

  private struct PreviewKey: Equatable {
    let item: ProjectItem
    let version: Int
  }

  private var previewKey: PreviewKey {
    PreviewKey(item: item, version: recents.coverVersion(item))
  }

  var body: some View {
    // Discard a previous revision synchronously, before the reload task
    // starts. In particular, a privacy edit may have masked the saved frame.
    let key = previewKey
    let cover = cached?.key == key ? cached?.cover : nil
    let shape = RoundedRectangle(cornerRadius: small ? 6 : 12, style: .continuous)
    Color.clear.aspectRatio(16 / 9, contentMode: .fit)
      .background(
        LinearGradient(
          colors: [Color(hex: 0x253442), Color(hex: 0x192128)],
          startPoint: .topLeading, endPoint: .bottomTrailing)
      )
      .overlay {
        if let cover, cover.hasImage {
          ThumbnailArtwork(cover: cover)
        } else if unavailable || cover != nil {
          VStack(spacing: 6) {
            Image(systemName: unavailable ? "doc.questionmark" : "photo")
              .font(small ? .body : .title2)
            if !small { Text(unavailable ? "Preview unavailable" : "No preview").font(.caption) }
          }.foregroundStyle(.secondary)
        } else {
          ProgressView().controlSize(.small)
        }
      }
      .overlay(alignment: .bottomTrailing) {
        if !small, let cover {
          Text(cover.duration).font(.system(size: 11, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 3)
            .background(.black.opacity(0.69), in: .rect(cornerRadius: 5)).padding(8)
        }
      }
      .clipShape(shape).overlay { shape.strokeBorder(.white.opacity(0.09)) }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(
        cover?.duration ?? (unavailable ? "Preview unavailable" : "Loading preview")
      )
      .onDisappear { cached = nil }
      .task(id: key, priority: .utility) {
        cached = nil
        unavailable = false
        do {
          let preview = try await ThumbnailQueue.shared.load(item, in: recents)
          try Task.checkCancellation()
          if key == previewKey { cached = (key, preview) }
        } catch {
          if !Task.isCancelled { unavailable = true }
        }
      }
  }
}
