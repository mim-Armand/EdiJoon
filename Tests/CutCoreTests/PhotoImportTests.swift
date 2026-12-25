import Foundation
import Testing

@testable import StudioApp

private func photoImportFolder() throws -> URL {
  let root =
    ProcessInfo.processInfo.environment["EDIJOON_SCRATCH"]
    .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
  let folder = root.appendingPathComponent("Photos-\(UUID())", isDirectory: true)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  return folder
}

@Test func photosBatchPreservesOrderAndReopensAfterPickerFilesDisappear() async throws {
  let files = FileManager.default
  let folder = try photoImportFolder()
  defer { try? files.removeItem(at: folder) }
  let library = folder.appendingPathComponent("Imported", isDirectory: true)
  let picker = folder.appendingPathComponent("Picker", isDirectory: true)
  try files.createDirectory(at: picker, withIntermediateDirectories: false)
  let first = picker.appendingPathComponent("IMG_0214.MOV")
  let last = picker.appendingPathComponent("Vacation.mov")
  let movie = try await MediaFixtures.movie()
  let sound = try await MediaFixtures.audio()
  for url in [first, last] { try files.copyItem(at: movie.url, to: url) }
  let studio = Studio(motion: true, independent: true)
  do {
    let batch = try await ImportBatch.read(inputs: [
      .photo { try PhotoImport(copying: first, into: library) },
      .photo { throw ImportError.photoUnavailable },
      .photo { try PhotoImport(copying: last, into: library) },
      .photo { try PhotoImport(copying: sound.url, into: library) },
      .photo { try PhotoImport(copying: first, into: library) },
    ]) { _ in }
    #expect(batch.failures.count == 2)
    #expect(batch.sources.map(\.name) == ["IMG_0214.MOV", "Vacation.mov", "IMG_0214.MOV"])
    #expect(Set(batch.sources.map(\.url)).count == 3)
    try batch.publish(into: studio)
  }
  try files.removeItem(at: picker)
  #expect(try files.contentsOfDirectory(atPath: library.path).count == 3)
  #expect(studio.revision == 1)
  let project = folder.appendingPathComponent("Edit.edijoon")
  try await ProjectFile.encode(studio.snapshotForSaving()).write(to: project)
  let saved = try await ProjectFile.read(project)
  #expect(saved.format == movie.format)
  #expect(saved.clips.count == 3)
  for clip in saved.clips {
    let url = try #require(clip.media?.url)
    #expect(clip.hasAudio && clip.hasVideo)
    #expect(files.contentsEqual(atPath: movie.url.path, andPath: url.path))
  }
}

@Test func photosReferencesFollowTheLibraryWithoutAcceptingPathsFromAProject() async throws {
  let files = FileManager.default
  let folder = try photoImportFolder()
  defer { try? files.removeItem(at: folder) }
  let original = folder.appendingPathComponent("Original", isDirectory: true)
  let restored = folder.appendingPathComponent("Restored", isDirectory: true)
  let movie = try await MediaFixtures.movie()
  let local = try PhotoImport(copying: movie.url, into: original)
  local.commit()
  let id = try #require(PhotoImport.identifier(for: local.url, in: original))
  #expect(PhotoImport.identifier(for: local.url, in: restored) == nil)
  let aliasRoot = folder.appendingPathComponent("Alias", isDirectory: true)
  try files.createSymbolicLink(at: aliasRoot, withDestinationURL: original)
  #expect(PhotoImport.identifier(for: local.url, in: aliasRoot) == id)
  try files.moveItem(at: original, to: restored)
  let name = local.url.lastPathComponent
  let relocated = try #require(PhotoImport.file(id, named: name, in: restored))
  #expect(files.contentsEqual(atPath: relocated.path, andPath: movie.url.path))
  #expect(PhotoImport.file(id, named: "../other.mov", in: restored) == nil)
  let alias = UUID()
  try files.createSymbolicLink(
    at: restored.appendingPathComponent(alias.uuidString),
    withDestinationURL: relocated.deletingLastPathComponent())
  #expect(PhotoImport.file(alias, named: name, in: restored) == nil)
}

@Test func cancelledPhotosImportDropsCopiesAndLeavesOriginalIntact() async throws {
  let library = try photoImportFolder()
  let files = FileManager.default
  defer { try? files.removeItem(at: library) }
  let movie = try await MediaFixtures.movie()
  let job = Task {
    try await ImportBatch.read(inputs: [
      .photo { try PhotoImport(copying: movie.url, into: library) }
    ]) { _ in
      withUnsafeCurrentTask { $0?.cancel() }
    }
  }
  await #expect(throws: CancellationError.self) { try await job.value }
  #expect(try files.contentsOfDirectory(atPath: library.path).isEmpty)
  #expect(files.fileExists(atPath: movie.url.path))
}

@Test @MainActor func photosImportAfterTimelineEditDiscardsUnpublishedMovies() async throws {
  let library = try photoImportFolder()
  defer { try? FileManager.default.removeItem(at: library) }
  let movie = try await MediaFixtures.movie()
  let studio = Studio(motion: true, independent: true)
  let importer = MediaImport()
  importer.load(
    inputs: [.photo { try PhotoImport(copying: movie.url, into: library) }], into: studio
  ) {
    Issue.record("Changing the edit during import should discard the batch.")
  }
  try studio.importMedia([movie])
  let deadline = ContinuousClock.now + .seconds(10)
  while importer.busy && ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(5))
  }
  #expect(!importer.busy && importer.problem != nil)
  #expect(studio.clips.count == 1 && studio.clips.first?.media === movie)
  #expect(try FileManager.default.contentsOfDirectory(atPath: library.path).isEmpty)
}
