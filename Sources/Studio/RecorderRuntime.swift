#if os(macOS)
  import Darwin
  import Foundation

  /// macOS attributes an in-place nested app's permission requests to the
  /// playback-only editor. Run the identical signed code from the user's
  /// cache so Recorder retains its own microphone and screen permissions.
  enum RecorderRuntime {
    static func prepare() throws -> (url: URL, hash: Data) {
      let source = RecorderSocket.embedded(in: Bundle.main.bundleURL)
      let hash = try RecorderSocket.validateHelper(source)
      let root = try FileManager.default.url(
        for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
      let url = try materialize(
        source: source, root: root, hash: hash, validate: RecorderSocket.validateHelper)
      return (url, hash)
    }

    /// Use separate paths for distinct signed binaries. An upgrade must not
    /// replace a recorder while an earlier version is finalizing a take.
    static func materialize(source: URL, root: URL, hash: Data, validate: (URL) throws -> Data)
      throws -> URL
    {
      guard !hash.isEmpty else { throw CocoaError(.fileReadNoPermission) }
      let key = hash.map { String(format: "%02x", $0) }.joined()
      let cache = root.appendingPathComponent(RecorderSocket.editorID, isDirectory: true)
      let folder = cache.appendingPathComponent("Recorder-" + key, isDirectory: true)
      for directory in [cache, folder] {
        if mkdir(directory.path, 0o700) != 0 && errno != EEXIST {
          throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
          info.st_uid == geteuid(), info.st_mode & 0o022 == 0
        else { throw CocoaError(.fileWriteNoPermission) }
      }

      let target = folder.appendingPathComponent(source.lastPathComponent, isDirectory: true)
      func matches(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
          && (try? validate(url)) == hash
      }
      if matches(target) { return target }

      let files = FileManager.default
      let staging = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
      try files.createDirectory(
        at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      defer { try? files.removeItem(at: staging) }
      let copy = staging.appendingPathComponent(source.lastPathComponent, isDirectory: true)
      try files.copyItem(at: source, to: copy)
      guard matches(copy) else { throw CocoaError(.fileReadCorruptFile) }

      // A second editor may be preparing the same build. Publish only a
      // fully validated bundle, atomically replacing damaged cache entries.
      if renamex_np(copy.path, target.path, UInt32(RENAME_EXCL)) != 0 {
        guard errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        if matches(target) { return target }
        guard renamex_np(copy.path, target.path, UInt32(RENAME_SWAP)) == 0 else {
          throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
      }
      guard matches(target) else { throw CocoaError(.fileReadCorruptFile) }
      return target
    }
  }
#endif
