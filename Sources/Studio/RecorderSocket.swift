#if os(macOS)
  import Darwin
  import Foundation
  import Security

  /// One short-lived Unix socket per recorder launch. The UUID locates the
  /// socket. Only the kernel's peer identity authorizes either end to use it.
  enum RecorderSocket {
    static let editorID = "com.github.mim-Armand.EdiJoon"
    private static let helperID = editorID + ".Recorder"

    static func embedded(in editor: URL) -> URL {
      editor.appendingPathComponent("Contents/Helpers/EdiJoon Recorder.app", isDirectory: true)
    }

    /// Validate both the bundled source and the exact runtime copy. Read
    /// the sealed plist directly so repairing a cache cannot reuse old metadata.
    static func validateHelper(_ url: URL) throws -> Data {
      let helper = try hardenedBinary(url)
      let identity = try requirement(helperID)
      let flags = SecCSFlags(
        rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
      var info: CFDictionary?
      guard SecStaticCodeCheckValidity(helper.code, flags, identity) == errSecSuccess,
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
        SecCodeCopySigningInformation(helper.code, [], &info) == errSecSuccess,
        let plist = (info as? [String: Any])?[kSecCodeInfoPList as String] as? [String: Any],
        plist["CFBundleVersion"] as? String == version
      else { throw CocoaError(.fileReadNoPermission) }
      return helper.hash
    }

    static func listen(id: UUID) throws -> Int32 {
      let fd = try makeSocket()
      do {
        let result = try withAddress(id) { Darwin.bind(fd, $0, $1) }
        guard result == 0 else { throw CocoaError(.fileWriteUnknown) }
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0, Darwin.listen(fd, 4) == 0 else {
          remove(id: id)
          throw CocoaError(.fileWriteUnknown)
        }
        return fd
      } catch {
        Darwin.close(fd)
        throw error
      }
    }

    static func remove(id: UUID) {
      if let name = try? path(id) { unlink(name) }
    }

    static func accept(_ listener: Int32, from helperHash: Data, pid: pid_t) throws -> Int32 {
      let deadline = DispatchTime.now() + .seconds(6)
      while try readable(listener, until: deadline) {
        let fd = Darwin.accept(listener, nil, nil)
        if fd < 0 {
          if errno == EINTR || errno == EAGAIN || errno == ECONNABORTED { continue }
          break
        }
        do {
          try configure(fd)
          try verify(fd, pid: pid, hash: helperHash, identifier: helperID)
          // Ensure the helper observes the accepted socket's owner even if
          // it connected before NSWorkspace's launch callback ran.
          var ready: UInt8 = 1
          // Wait for the recorder to authenticate this editor as well. If
          // the app has been replaced since launch, fail before sending a command.
          guard Darwin.send(fd, &ready, 1, 0) == 1,
            try readable(fd, until: deadline),
            Darwin.recv(fd, &ready, 1, 0) == 1, ready == 1
          else { throw CocoaError(.fileReadNoPermission) }
          return fd
        } catch {
          Darwin.close(fd)
          throw error
        }
      }
      throw CocoaError(.fileReadUnknown)
    }

    static func connect(id: UUID, to editor: URL, pid: pid_t) throws -> Int32 {
      let fd = try makeSocket()
      do {
        let result = try withAddress(id) { Darwin.connect(fd, $0, $1) }
        var ready: UInt8 = 0
        guard result == 0, try readable(fd, until: .now() + .seconds(10)),
          Darwin.recv(fd, &ready, 1, 0) == 1, ready == 1
        else { throw CocoaError(.fileReadUnknown) }
        let expected = try hardenedBinary(editor)
        try verify(fd, pid: pid, hash: expected.hash, identifier: editorID)
        // Only serve an authenticated editor that embeds this exact recorder.
        // A path or build number alone cannot establish that relationship.
        let hash = try validateHelper(embedded(in: editor))
        let identity = try requirement(helperID, hash: hash)
        var own: SecCode?
        guard SecCodeCopySelf([], &own) == errSecSuccess, let own,
          SecCodeCheckValidity(own, [], identity) == errSecSuccess
        else { throw CocoaError(.fileReadNoPermission) }
        guard Darwin.send(fd, &ready, 1, 0) == 1 else { throw CocoaError(.fileWriteUnknown) }
        return fd
      } catch {
        Darwin.close(fd)
        throw error
      }
    }

    private static func path(_ id: UUID) throws -> String {
      // Unlike TMPDIR, this directory is the same for both applications.
      var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
      let count = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
      guard count > 1, count <= buffer.count else { throw CocoaError(.fileNoSuchFile) }
      let directory = String(cString: buffer)
      return directory + (directory.hasSuffix("/") ? "" : "/") + "EJ-" + id.uuidString
    }

    private static func withAddress(
      _ id: UUID, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32
    ) throws -> Int32 {
      var address = sockaddr_un()
      let name = try path(id).utf8CString
      guard name.count <= MemoryLayout.size(ofValue: address.sun_path) else {
        throw CocoaError(.fileWriteInvalidFileName)
      }
      address.sun_family = sa_family_t(AF_UNIX)
      address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
      withUnsafeMutableBytes(of: &address.sun_path) { destination in
        name.withUnsafeBytes { destination.copyBytes(from: $0) }
      }
      let length = socklen_t(address.sun_len)
      return withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, length) }
      }
    }

    private static func makeSocket() throws -> Int32 {
      let fd = socket(AF_UNIX, SOCK_STREAM, 0)
      guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
      do {
        try configure(fd)
        return fd
      } catch {
        Darwin.close(fd)
        throw error
      }
    }

    private static func configure(_ fd: Int32) throws {
      var enabled: Int32 = 1
      let size = socklen_t(MemoryLayout.size(ofValue: enabled))
      guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, 0) == 0,
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, size) == 0
      else { throw CocoaError(.fileWriteUnknown) }
    }

    private static func readable(_ fd: Int32, until deadline: DispatchTime) throws -> Bool {
      var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
      while true {
        let now = DispatchTime.now().uptimeNanoseconds
        guard now < deadline.uptimeNanoseconds else { return false }
        let ms = Int32((deadline.uptimeNanoseconds - now + 999_999) / 1_000_000)
        let result = poll(&event, 1, ms)
        if result < 0 && errno == EINTR { continue }
        guard result >= 0 else { throw CocoaError(.fileReadUnknown) }
        return event.revents & Int16(POLLIN) != 0
      }
    }

    private static func verify(_ fd: Int32, pid: pid_t, hash: Data, identifier: String) throws {
      var uid: uid_t = 0
      var gid: gid_t = 0
      var peerPID: pid_t = 0
      var token = audit_token_t()
      var pidSize = socklen_t(MemoryLayout.size(ofValue: peerPID))
      var tokenSize = socklen_t(MemoryLayout.size(ofValue: token))
      guard pid > 0, getpeereid(fd, &uid, &gid) == 0, uid == geteuid(),
        getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &peerPID, &pidSize) == 0,
        pidSize == MemoryLayout.size(ofValue: peerPID), peerPID == pid,
        getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &tokenSize) == 0,
        tokenSize == MemoryLayout.size(ofValue: token)
      else { throw CocoaError(.fileReadNoPermission) }

      // Pin the live process to the expected binary, never to a fresh
      // lookup of the mutable cache path after launch.
      let identity = try requirement(identifier, hash: hash)
      var peer: SecCode?
      let audit = withUnsafeBytes(of: token) { Data($0) }
      let attributes = [kSecGuestAttributeAudit as String: audit] as CFDictionary
      guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &peer) == errSecSuccess,
        let peer, SecCodeCheckValidity(peer, [], identity) == errSecSuccess
      else { throw CocoaError(.fileReadNoPermission) }
    }

    private static func hardenedBinary(_ url: URL) throws -> (code: SecStaticCode, hash: Data) {
      var code: SecStaticCode?
      var info: CFDictionary?
      guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
        SecCodeCopySigningInformation(code, [], &info) == errSecSuccess,
        let signing = info as? [String: Any],
        let flags = signing[kSecCodeInfoFlags as String] as? UInt32,
        SecCodeSignatureFlags(rawValue: flags).contains(.runtime),
        let hash = signing[kSecCodeInfoUnique as String] as? Data, !hash.isEmpty
      else { throw CocoaError(.fileReadNoPermission) }
      return (code, hash)
    }

    private static func requirement(_ identifier: String, hash: Data? = nil) throws
      -> SecRequirement
    {
      var own: SecCode?
      var ownStatic: SecStaticCode?
      var ownInfo: CFDictionary?
      let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
      guard SecCodeCopySelf([], &own) == errSecSuccess, let own,
        SecCodeCheckValidity(own, [], nil) == errSecSuccess,
        SecCodeCopyStaticCode(own, [], &ownStatic) == errSecSuccess, let ownStatic,
        SecCodeCopySigningInformation(ownStatic, flags, &ownInfo) == errSecSuccess,
        let team = (ownInfo as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
        !team.isEmpty, team.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) })
      else { throw CocoaError(.fileReadNoPermission) }

      var rule =
        "anchor apple generic and identifier \"\(identifier)\""
        + " and certificate leaf[subject.OU] = \"\(team)\""
      if let hash {
        let hex = hash.map { String(format: "%02x", $0) }.joined()
        rule += " and cdhash H\"\(hex)\""
      }
      var requirement: SecRequirement?
      guard SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
        let requirement
      else { throw CocoaError(.fileReadNoPermission) }
      return requirement
    }
  }
#endif
