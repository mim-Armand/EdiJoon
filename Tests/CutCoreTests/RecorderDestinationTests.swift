#if os(macOS)
  import Foundation
  import Testing

  @testable import StudioApp

  struct RecorderDestinationTests {
    private func withTake(_ body: (_ root: URL, _ media: URL, _ folder: URL) throws -> Void) throws
    {
      let scratch =
        ProcessInfo.processInfo.environment["EDIJOON_SCRATCH"].map {
          URL(fileURLWithPath: $0, isDirectory: true)
        } ?? FileManager.default.temporaryDirectory
      let root = scratch.appendingPathComponent("Recorder-\(UUID())", isDirectory: true)
      let media = root.appendingPathComponent("Creator/Media", isDirectory: true)
      let folder = media.appendingPathComponent(UUID().uuidString, isDirectory: true)
      defer { try? FileManager.default.removeItem(at: root) }
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try body(root, media, folder)
    }

    @Test func acceptsOnlyTheRequestedFormatInAnEmptyTakeFolder() throws {
      try withTake { _, media, folder in
        for name in ["Camera Dec 25, 10-00.mov", "Screen Dec 25, 10-00.mp4", "Voiceover.caf"] {
          let file = folder.appendingPathComponent(name)
          let result = try MacRecording.validateDestination(
            file.path, media: media, ext: file.pathExtension)
          #expect(result == file)
        }
        let file = folder.appendingPathComponent("Voiceover.caf")
        #expect(throws: (any Error).self) {
          try MacRecording.validateDestination(file.path, media: media, ext: "mp4")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
      }
    }

    @Test func rejectsOtherRootsNestedFoldersAndPathAliases() throws {
      try withTake { root, media, folder in
        let files = FileManager.default
        let id = folder.lastPathComponent
        for directory in [
          root.appendingPathComponent("Other/Media/\(id)"),
          media.appendingPathComponent("extra/\(id)"),
          media.appendingPathComponent("invalid"),
        ] {
          try files.createDirectory(at: directory, withIntermediateDirectories: true)
          #expect(throws: (any Error).self) {
            try MacRecording.validateDestination(
              directory.appendingPathComponent("Camera.mov").path, media: media, ext: "mov")
          }
        }
        for path in [
          "\(media.path)/extra/../\(id)/Camera.mov", "\(media.path)/./\(id)/Camera.mov",
          "\(media.path)//\(id)/Camera.mov", "\(folder.path)/Camera.mov/",
          "\(folder.path)/Camera.mov\0suffix.mov",
        ] {
          #expect(throws: (any Error).self) {
            try MacRecording.validateDestination(path, media: media, ext: "mov")
          }
        }
      }
    }

    @Test func rejectsExistingFilesAndNonemptyDirectories() throws {
      try withTake { _, media, folder in
        let existing = folder.appendingPathComponent("Camera.mov")
        try Data([42]).write(to: existing)
        for file in [existing, folder.appendingPathComponent("Other.mov")] {
          #expect(throws: (any Error).self) {
            try MacRecording.validateDestination(file.path, media: media, ext: "mov")
          }
        }
        #expect(try Data(contentsOf: existing) == Data([42]))
        let regular = media.appendingPathComponent(UUID().uuidString)
        try Data().write(to: regular)
        #expect(throws: (any Error).self) {
          try MacRecording.validateDestination(
            regular.appendingPathComponent("Camera.mov").path, media: media, ext: "mov")
        }
      }
    }

    @Test(arguments: [0, 1, 2])
    func rejectsSymlinkedCreatorMediaOrTakeDirectories(index: Int) throws {
      try withTake { root, media, folder in
        let files = FileManager.default
        let link = [media.deletingLastPathComponent(), media, folder][index]
        let target = root.appendingPathComponent("Elsewhere", isDirectory: true)
        try files.moveItem(at: link, to: target)
        try files.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(try files.contentsOfDirectory(atPath: folder.path).isEmpty)
        #expect(throws: (any Error).self) {
          try MacRecording.validateDestination(
            folder.appendingPathComponent("Screen.mp4").path, media: media, ext: "mp4")
        }
      }
    }
  }
#endif
