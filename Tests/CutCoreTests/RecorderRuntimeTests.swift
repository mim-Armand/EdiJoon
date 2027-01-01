#if os(macOS)
  import Foundation
  import Testing

  @testable import StudioApp

  struct RecorderRuntimeTests {
    private let original = Data(repeating: 0x12, count: 20)
    private let updated = Data(repeating: 0x34, count: 20)

    // The payload stands in for the signed executable. Missing files fail
    // validation, while a different payload represents a different build.
    private func payload(_ app: URL) -> URL {
      app.appendingPathComponent("payload", isDirectory: false)
    }

    private func validate(_ app: URL) throws -> Data {
      try Data(contentsOf: payload(app))
    }

    private func withRuntime(_ body: (_ source: URL, _ root: URL) throws -> Void) throws {
      let scratch =
        ProcessInfo.processInfo.environment["EDIJOON_SCRATCH"].map {
          URL(fileURLWithPath: $0, isDirectory: true)
        } ?? FileManager.default.temporaryDirectory
      let directory = scratch.appendingPathComponent("Runtime-\(UUID())", isDirectory: true)
      let source = directory.appendingPathComponent("EdiJoon Recorder.app", isDirectory: true)
      let root = directory.appendingPathComponent("Runtime", isDirectory: true)
      let files = FileManager.default
      defer { try? files.removeItem(at: directory) }
      try files.createDirectory(at: source, withIntermediateDirectories: true)
      try files.createDirectory(at: root, withIntermediateDirectories: false)
      try original.write(to: payload(source))
      try body(source, root)
    }

    private func install(_ source: URL, in root: URL) throws -> URL {
      try RecorderRuntime.materialize(
        source: source, root: root, hash: validate(source), validate: validate)
    }

    @Test func reusesTheVerifiedCopy() throws {
      try withRuntime { source, root in
        let installed = try install(source, in: root)
        let runtimePath = root.resolvingSymlinksInPath().path + "/"
        #expect(installed.resolvingSymlinksInPath().path.hasPrefix(runtimePath))
        #expect(try validate(installed) == original)
        let files = FileManager.default
        let before = try files.attributesOfItem(atPath: installed.path)
        let reused = try install(source, in: root)
        #expect(reused == installed)
        let after = try files.attributesOfItem(atPath: reused.path)
        let inode = try #require(before[.systemFileNumber] as? NSNumber)
        #expect((after[.systemFileNumber] as? NSNumber) == inode)
      }
    }

    @Test func changedFingerprintLeavesThePreviousRecorderIntact() throws {
      try withRuntime { source, root in
        let first = try install(source, in: root)
        try updated.write(to: payload(source), options: .atomic)
        let second = try install(source, in: root)
        #expect(second != first)
        #expect(try validate(first) == original)
        #expect(try validate(second) == updated)
      }
    }

    @Test func rejectsRedirectedCacheDirectories() throws {
      try withRuntime { source, root in
        let redirect = root.appendingPathComponent(RecorderSocket.editorID)
        try FileManager.default.createSymbolicLink(at: redirect, withDestinationURL: source)
        #expect(throws: (any Error).self) { try install(source, in: root) }
        let untouched = try FileManager.default.contentsOfDirectory(atPath: source.path)
        #expect(untouched == ["payload"])
      }
    }

    @Test func simultaneousPublicationReusesTheOtherEditorsCopy() throws {
      try withRuntime { source, root in
        var winner: URL?
        let installed = try RecorderRuntime.materialize(
          source: source, root: root, hash: original
        ) { staged in
          // Complete another installation between staging and publication.
          if winner == nil { winner = try install(source, in: root) }
          return try validate(staged)
        }
        #expect(installed == winner)
        #expect(try validate(installed) == original)
        let remaining = try FileManager.default.subpathsOfDirectory(atPath: root.path)
        #expect(remaining.filter { $0.hasSuffix(".app") }.count == 1)
      }
    }

    enum Damage: CaseIterable { case removed, incomplete, wrongFingerprint }

    @Test(arguments: Damage.allCases)
    func repairsMissingOrInvalidCopy(_ damage: Damage) throws {
      try withRuntime { source, root in
        let installed = try install(source, in: root)
        switch damage {
        case .removed: try FileManager.default.removeItem(at: installed)
        case .incomplete: try FileManager.default.removeItem(at: payload(installed))
        case .wrongFingerprint: try updated.write(to: payload(installed), options: .atomic)
        }
        let repaired = try install(source, in: root)
        #expect(try validate(repaired) == original)
        #expect(try validate(source) == original)
      }
    }

    @Test(arguments: [true, false])
    func invalidStagingIsNeverPublished(throwsError: Bool) throws {
      try withRuntime { source, root in
        var checkedCopy = false
        #expect(throws: (any Error).self) {
          try RecorderRuntime.materialize(source: source, root: root, hash: original) { app in
            let data = try validate(app)
            if app == source { return data }
            checkedCopy = true
            if throwsError { throw CocoaError(.fileReadCorruptFile) }
            return updated
          }
        }
        #expect(checkedCopy)
        let remaining = try FileManager.default.subpathsOfDirectory(atPath: root.path)
        #expect(!remaining.contains { $0.hasSuffix(".app") || $0.hasSuffix("/payload") })
        let recovered = try install(source, in: root)
        #expect(try validate(recovered) == original)
      }
    }
  }
#endif
