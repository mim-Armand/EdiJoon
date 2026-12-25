import Foundation

/// Separate permission from delivery so denial never costs a full render.
/// Tests substitute a private destination without accessing the user's library.
struct PhotoExport: Sendable {
  let authorize: @Sendable () async throws -> Void
  let save: @Sendable (URL) async throws -> Void

  enum Failure: LocalizedError {
    case denied, restricted, save(String)

    var errorDescription: String? {
      switch self {
      case .denied:
        "Allow EdiJoon to add videos in Settings → Apps → EdiJoon → Photos, or export to Files."
      case .restricted:
        "This device restricts saving to Photos. Export to Files instead."
      case .save(let message):
        "Couldn’t save the movie to Photos. \(message) You can also export to Files."
      }
    }
  }
}

#if os(iOS)
  import Photos

  extension PhotoExport {
    static let library = PhotoExport(
      authorize: {
        switch await PHPhotoLibrary.requestAuthorization(for: .addOnly) {
        case .authorized, .limited: return
        case .restricted: throw Failure.restricted
        default: throw Failure.denied
        }
      },
      save: { file in
        do {
          try await PHPhotoLibrary.shared().performChanges {
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = file.lastPathComponent
            options.shouldMoveFile = true
            PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: file, options: options)
          }
        } catch {
          throw Failure.save(error.localizedDescription)
        }
      })
  }
#endif
