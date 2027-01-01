#if os(macOS)
  import Darwin
  import Foundation

  enum RecorderMessage: Codable, Equatable, Sendable {
    case inputs, access
    case prepare(String)
    case camera(String, String?)
    case screenPreview(UInt32)
    case screen(String, UInt32, String?)
    case voice(String, Bool, Double)
    case stop(Bool)
    case ack
    case devices(Int, [String: String])
    case allowed(Bool)
    case prepared(String?)
    case started(String?)
    case frame(Int, Int, Data)
    case image(Data?)
    case meter(Double, Float)
    case finished(String, String?)
    case previewLost
  }

  /// Takes ownership of an authenticated, blocking Unix stream socket.
  /// The reader and writer must be independent even when both peers send large frames.
  final class RecorderChannel: @unchecked Sendable {
    private let lock = NSLock()
    private var socket: Socket?
    private var started = false
    private let writer = DispatchQueue(label: "EdiJoon.recorder.send", qos: .userInitiated)

    init(fd: Int32) {
      let socket = Socket(fd)
      var enabled: Int32 = 1
      let length = socklen_t(MemoryLayout<Int32>.size)
      if setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, length) == 0 {
        self.socket = socket
      }
    }

    deinit { close() }

    func start(
      receive: @escaping @MainActor (RecorderMessage) -> Void,
      disconnected: @escaping @MainActor () -> Void
    ) {
      lock.withLock {
        guard !started else { return }
        started = true
        guard let socket else {
          DispatchQueue.main.async { disconnected() }
          return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
          while let message = autoreleasepool(invoking: socket.readMessage) {
            DispatchQueue.main.async { receive(message) }
          }
          self?.close()
          // Only the reader delivers this, after all complete messages.
          DispatchQueue.main.async { disconnected() }
        }
      }
    }

    func send(_ message: RecorderMessage) {
      writer.async { [weak self] in
        guard let socket = self?.activeSocket else { return }
        if !socket.writeMessage(message) { self?.close() }
      }
    }

    private var activeSocket: Socket? { lock.withLock { socket } }

    func close() {
      let active = lock.withLock {
        defer { socket = nil }
        return socket
      }
      // Wake both workers. Their references keep the fd from being reused
      // while either is still inside read or write.
      active?.shutdown()
    }

    private final class Socket: Sendable {
      private static let maxBytes = 4 * 1024 * 1024
      private let fd: Int32

      init(_ fd: Int32) { self.fd = fd }
      deinit { _ = Darwin.close(fd) }
      func shutdown() { _ = Darwin.shutdown(fd, SHUT_RDWR) }

      func readMessage() -> RecorderMessage? {
        var length: UInt32 = 0
        guard withUnsafeMutableBytes(of: &length, read) else { return nil }
        let count = Int(UInt32(bigEndian: length))
        guard (1...Self.maxBytes).contains(count) else { return nil }
        var data = Data(count: count)
        guard data.withUnsafeMutableBytes(read), data.starts(with: "bplist00".utf8) else {
          return nil
        }
        return try? PropertyListDecoder().decode(RecorderMessage.self, from: data)
      }

      func writeMessage(_ message: RecorderMessage) -> Bool {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(message), data.count <= Self.maxBytes else {
          return false
        }
        var length = UInt32(data.count).bigEndian
        return withUnsafeBytes(of: &length, write) && data.withUnsafeBytes(write)
      }

      private func read(_ bytes: UnsafeMutableRawBufferPointer) -> Bool {
        guard let base = bytes.baseAddress else { return false }
        return transfer(bytes.count) { Darwin.read(fd, base.advanced(by: $0), $1) }
      }

      private func write(_ bytes: UnsafeRawBufferPointer) -> Bool {
        guard let base = bytes.baseAddress else { return false }
        return transfer(bytes.count) { Darwin.write(fd, base.advanced(by: $0), $1) }
      }

      private func transfer(_ count: Int, operation: (Int, Int) -> Int) -> Bool {
        var offset = 0
        while offset < count {
          let bytes = operation(offset, count - offset)
          if bytes < 0 && errno == EINTR { continue }
          guard bytes > 0 else { return false }
          offset += bytes
        }
        return true
      }
    }
  }
#endif
