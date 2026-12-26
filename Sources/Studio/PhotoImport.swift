import CoreTransferable
import Foundation
import PhotosUI
import SwiftUI
import Synchronization
import UniformTypeIdentifiers

/// The picker owns its URL only for the duration of the transfer. Each item
/// gets its own folder so repeated names can survive in different projects.
final class PhotoImport: Transferable {
  let url: URL
  private let committed = Mutex(false)

  static let library = URL.applicationSupportDirectory
    .appendingPathComponent(Bundle.main.bundleIdentifier ?? "EdiJoon", isDirectory: true)
    .appendingPathComponent("Photo Imports", isDirectory: true)

  /// The data container can move across app updates or device restores.
  /// Only persist the UUID of an immediate child of our own library.
  static func identifier(for url: URL, in root: URL = library) -> UUID? {
    let directory = url.deletingLastPathComponent()
    guard let id = UUID(uuidString: directory.lastPathComponent) else { return nil }
    let parent = directory.deletingLastPathComponent()
    guard
      parent.standardizedFileURL.path == root.standardizedFileURL.path
        || parent.resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().path
    else { return nil }
    return id
  }

  static func file(_ id: UUID, named name: String, in root: URL = library) -> URL? {
    guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains("\0") else {
      return nil
    }
    let directory = root.appendingPathComponent(id.uuidString, isDirectory: true)
    guard (try? directory.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == false
    else { return nil }
    return directory.appendingPathComponent(name, isDirectory: false)
  }

  static var transferRepresentation: some TransferRepresentation {
    FileRepresentation(importedContentType: .movie) { received in
      try PhotoImport(copying: received.file, into: library)
    }
    FileRepresentation(importedContentType: .image) { received in
      try PhotoImport(copying: received.file, into: library, photo: true)
    }
  }

  init(copying source: URL, into library: URL, photo: Bool = false) throws {
    try Task.checkCancellation()
    guard source.isFileURL else { throw ImportError.notLocal }
    let info = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    guard info.isRegularFile == true, info.isSymbolicLink != true else {
      throw ImportError.unsupported
    }
    let name = source.lastPathComponent
    let safe =
      !name.isEmpty && !name.hasPrefix(".") && !name.contains("/")
      && !name.contains(":") && !name.contains("\0") && !source.pathExtension.isEmpty
    let folder = library.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let fallback = photo ? "Picture.png" : "Video.mov"
    let named =
      safe
      && (!photo || UTType(filenameExtension: source.pathExtension)?.conforms(to: .image) == true)
    let target = folder.appendingPathComponent(named ? name : fallback, isDirectory: false)
    let files = FileManager.default
    try files.createDirectory(at: library, withIntermediateDirectories: true)
    try files.createDirectory(at: folder, withIntermediateDirectories: false)
    do {
      try files.copyItem(at: source, to: target)
      try Task.checkCancellation()
      url = target
    } catch {
      try? files.removeItem(at: folder)
      throw error
    }
  }

  /// Keep only media accepted by the timeline. Drafts and linked projects
  /// can still reference these files after the last window closes.
  func commit() { committed.withLock { $0 = true } }

  deinit {
    if !committed.withLock({ $0 }) {
      try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
  }
}

extension MediaImport {
  func loadPhotos(
    _ items: [PhotosPickerItem], into studio: Studio, libraryOnly: Bool = false,
    imported: @escaping () -> Void
  ) {
    let inputs = items.map { item in
      ImportBatch.Input.photo {
        guard let copy = try await item.loadTransferable(type: PhotoImport.self) else {
          throw ImportError.photoUnavailable
        }
        return copy
      }
    }
    load(inputs: inputs, into: studio, libraryOnly: libraryOnly, imported: imported)
  }
}
