import AVFoundation
import Testing

@testable import StudioApp

@MainActor private func exportSession() -> (Studio, Skimmer, ProjectWorkspace) {
  let studio = Studio(motion: true, independent: true)
  let skim = Skimmer()
  let workspace = ProjectWorkspace()
  workspace.configureAutosave(false, studio: studio, skim: skim)
  return (studio, skim, workspace)
}

@Test @MainActor func photosReceivesOneVerifiedMovieAndReleasesTheStagedFile() async throws {
  let (studio, skim, workspace) = exportSession()
  let movie = try await MediaFixtures.movie()
  try studio.importMedia([movie])
  studio.select(0)
  studio.trim(0.25)
  let expected = studio.duration
  let revision = studio.revision
  let (urls, stream) = AsyncStream<URL>.makeStream()
  let destination = PhotoExport(
    authorize: {},
    save: { url in
      stream.yield(url)
      let imported = try await MediaSource.open(url)
      #expect(imported.hasAudio && imported.format == movie.format)
      #expect(abs(imported.duration - expected) < 0.04)
      await MainActor.run {
        #expect(workspace.savingToPhotos && workspace.progress == nil)
        workspace.cancel()
        #expect(!Task.isCancelled)
      }
    })
  workspace.export(studio, skim: skim, filename: "My Edit", photos: destination)
  await workspace.flush(studio, skim: skim)
  stream.finish()
  var saved: [URL] = []
  for await url in urls { saved.append(url) }
  #expect(saved.count == 1)
  let file = try #require(saved.first)
  #expect(file.lastPathComponent == "My Edit.mov")
  #expect(!FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path))
  #expect(workspace.error == nil && !workspace.savingToPhotos && workspace.delivery == nil)
  #expect(studio.notice == "Saved to Photos" && studio.revision == revision)
}

@Test @MainActor func photosDenialCancellationAndAudioOnlyNeverPublish() async throws {
  let (studio, skim, workspace) = exportSession()
  try studio.importMedia([try await MediaFixtures.audio()])
  let denied = PhotoExport(
    authorize: { throw PhotoExport.Failure.denied },
    save: { _ in Issue.record("No movie should be delivered") })
  workspace.export(studio, skim: skim, filename: "Audio", photos: denied)
  #expect(!workspace.busy && workspace.error == nil)
  try studio.importMedia([try await MediaFixtures.movie()])
  workspace.export(studio, skim: skim, filename: "Denied", photos: denied)
  await workspace.flush(studio, skim: skim)
  #expect(workspace.error == PhotoExport.Failure.denied.localizedDescription)
  #expect(workspace.error?.contains("Files") == true)
  workspace.error = nil
  let cancelled = PhotoExport(
    authorize: { withUnsafeCurrentTask { $0?.cancel() } }, save: denied.save)
  workspace.export(studio, skim: skim, filename: "Cancelled", photos: cancelled)
  await workspace.flush(studio, skim: skim)
  #expect(!workspace.busy && workspace.delivery == nil && workspace.error == nil)
  #expect(studio.notice != "Saved to Photos")
}

@Test @MainActor func photosFailureLeavesNoStagedMovieOrSuccessNotice() async throws {
  let (studio, skim, workspace) = exportSession()
  try studio.importMedia([try await MediaFixtures.movie()])
  let (urls, stream) = AsyncStream<URL>.makeStream()
  let failed = PhotoExport(
    authorize: {},
    save: { url in
      stream.yield(url)
      throw PhotoExport.Failure.save("Not enough storage.")
    })
  workspace.export(studio, skim: skim, filename: "Failed", photos: failed)
  await workspace.flush(studio, skim: skim)
  stream.finish()
  var received = urls.makeAsyncIterator()
  let staged = await received.next()
  let url = try #require(staged)
  #expect(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
  #expect(workspace.error?.contains("Not enough storage") == true)
  #expect(!workspace.savingToPhotos && workspace.delivery == nil && !workspace.busy)
  #expect(studio.notice != "Saved to Photos")
}
