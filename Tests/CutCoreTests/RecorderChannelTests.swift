#if os(macOS)
  import Darwin
  import Foundation
  import Testing
  @testable import StudioApp

  private func recorderSockets() throws -> (Int32, Int32) {
    var pair: [Int32] = [-1, -1]
    let status = socketpair(AF_UNIX, SOCK_STREAM, 0, &pair)
    try #require(status == 0)
    return (pair[0], pair[1])
  }

  @MainActor private func messages(from channel: RecorderChannel) -> AsyncStream<RecorderMessage> {
    let (stream, events) = AsyncStream<RecorderMessage>.makeStream()
    channel.start(receive: { events.yield($0) }, disconnected: { events.finish() })
    return stream
  }

  @Suite(.timeLimit(.minutes(1))) @MainActor struct RecorderChannelTests {
    @Test func wrongProcessCannotCompleteTheRecorderHandshake() async throws {
      let id = UUID()
      let fd = try RecorderSocket.listen(id: id)
      defer {
        Darwin.close(fd)
        RecorderSocket.remove(id: id)
      }
      let url = Bundle.main.bundleURL
      let client = Task.detached {
        try RecorderSocket.connect(id: id, to: url, pid: getpid())
      }
      #expect(throws: (any Error).self) {
        try RecorderSocket.accept(fd, from: Data([1]), pid: getpid() + 1)
      }
      if case .success(let peer) = await client.result {
        Darwin.close(peer)
        Issue.record("Unexpected connection to a mismatched process")
      }
    }

    @Test func unrelatedBundleCannotServeAsRecorder() {
      #expect(throws: (any Error).self) {
        try RecorderSocket.validateHelper(Bundle.main.bundleURL)
      }
    }

    @Test func simultaneousLargeMessagesPreserveOrderInBothDirections() async throws {
      let (a, b) = try recorderSockets()
      let editor = RecorderChannel(fd: a)
      let recorder = RecorderChannel(fd: b)
      defer {
        editor.close()
        recorder.close()
      }
      let incoming = messages(from: editor)
      let outgoing = messages(from: recorder)
      // Larger than the socket buffer. Neither direction can wait for
      // its own pending send to finish before beginning to read.
      let frame = RecorderMessage.frame(768, 432, Data(repeating: 37, count: 768 * 432 * 4))
      let commands: [RecorderMessage] = [
        frame, .inputs, .access, .prepare("USB"), .camera("silent.mov", nil),
        .camera("default.mov", ""), .screenPreview(.max), .screen("test.mp4", 12, "mic"),
        .voice("take.caf", true, 2.5), .stop(false), .ack, .stop(true),
      ]
      let events: [RecorderMessage] = [
        frame, .devices(3, ["mic": "میکروفن"]), .allowed(true), .prepared(nil), .started("error"),
        .image(Data([0, 255])), .image(nil), .meter(0.5, 0.75), .finished("take.caf", nil),
        .previewLost,
      ]
      commands.forEach(editor.send)
      events.forEach(recorder.send)
      var received: [RecorderMessage] = []
      for await message in incoming.prefix(events.count) { received.append(message) }
      #expect(received == events)
      received.removeAll()
      for await message in outgoing.prefix(commands.count) { received.append(message) }
      #expect(received == commands)
    }

    @Test(arguments: [
      [UInt8](arrayLiteral: 0, 0, 0, 0),  // Empty payload.
      [0, 64, 0, 1],  // One byte above 4 MiB.
      [0, 0, 0, 3, 1, 2, 3],  // Not a property list.
      [0, 0, 0, 8] + Array("bplist00".utf8),  // Missing object table.
    ])
    func invalidFrameDisconnectsWithoutWaitingForPeer(bytes: [UInt8]) async throws {
      let (a, b) = try recorderSockets()
      let channel = RecorderChannel(fd: a)
      defer {
        channel.close()
        Darwin.close(b)
      }
      let sent = bytes.withUnsafeBytes { Darwin.write(b, $0.baseAddress, $0.count) }
      try #require(sent == bytes.count)
      for await _ in messages(from: channel) { Issue.record("Accepted an invalid frame") }
    }

    @Test func completeMessagesArriveBeforeTruncatedFrameDisconnect() async throws {
      let (a, b) = try recorderSockets()
      let channel = RecorderChannel(fd: a)
      defer {
        channel.close()
        Darwin.close(b)
      }
      let encoder = PropertyListEncoder()
      encoder.outputFormat = .binary
      let data = try encoder.encode(RecorderMessage.ack)
      var size = UInt32(data.count).bigEndian
      let header = withUnsafeBytes(of: &size) { Data($0) }
      let bytes = header + data + header + data.prefix(2)
      let sent = bytes.withUnsafeBytes { Darwin.write(b, $0.baseAddress, $0.count) }
      try #require(sent == bytes.count)
      Darwin.shutdown(b, SHUT_WR)
      var received: [RecorderMessage] = []
      for await message in messages(from: channel) { received.append(message) }
      #expect(received == [.ack])
    }

    @Test func oversizedOutgoingFrameClosesBothEnds() async throws {
      let (a, b) = try recorderSockets()
      let sender = RecorderChannel(fd: a)
      let peer = RecorderChannel(fd: b)
      defer {
        sender.close()
        peer.close()
      }
      let outgoing = messages(from: sender)
      let incoming = messages(from: peer)
      sender.send(.image(Data(count: 4 * 1024 * 1024)))
      for await _ in outgoing { Issue.record("Unexpected reply") }
      for await _ in incoming { Issue.record("Accepted an oversized frame") }
    }

    @Test func closeInterruptsBothWorkersAndDisconnectsOnce() async throws {
      let (a, b) = try recorderSockets()
      let channel = RecorderChannel(fd: a)
      defer {
        channel.close()
        Darwin.close(b)
      }
      let (stream, events) = AsyncStream<Void>.makeStream()
      var count = 0
      channel.start(
        receive: { _ in Issue.record("Unexpected message") },
        disconnected: {
          count += 1
          events.finish()
        })
      channel.send(.image(Data(count: 3 * 1024 * 1024)))
      // Read only the header, leaving the writer blocked on the payload.
      let length = await Task.detached {
        var size: UInt32 = 0
        let read = Darwin.recv(b, &size, 4, MSG_WAITALL)
        return read == 4 ? UInt32(bigEndian: size) : 0
      }.value
      #expect(length > 3 * 1024 * 1024)
      channel.close()
      channel.close()
      channel.send(.ack)
      for await _ in stream {}
      #expect(count == 1)
    }

    @Test func releasingChannelUnblocksReaderAndDisconnectsPeer() async throws {
      let (a, b) = try recorderSockets()
      var channel: RecorderChannel? = RecorderChannel(fd: a)
      let peer = RecorderChannel(fd: b)
      defer { peer.close() }
      let incoming = messages(from: peer)
      weak var owner: RecorderChannel?
      owner = channel
      channel?.start(receive: { _ in Issue.record("Unexpected reply") }, disconnected: {})
      channel = nil
      for await _ in incoming { Issue.record("Unexpected message") }
      #expect(owner == nil)
    }
  }
#endif
