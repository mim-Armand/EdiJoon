import AVFoundation
import SwiftUI

struct SourceTrackPanel: View {
  @ObservedObject var studio: Studio
  let source: MediaSource
  @State private var tracks = SourceTracks()
  @State private var video = -1
  @State private var sound = -1
  @State private var channels = SourceTracks.Routing.original
  @State private var left = SourceTracks.Channel(track: 0, channel: 0)
  @State private var right = SourceTracks.Channel(track: 0, channel: 0)
  @State private var work: Task<Void, Never>?
  @State private var message = ""
  @State private var loading = true
  var body: some View {
    Form {
      if loading { ProgressView("Reading source tracks") }
      Group {
        if !tracks.video.isEmpty {
          Section("Camera angle") {
            Picker("Picture", selection: $video) {
              Text("No picture").tag(-1)
              ForEach(tracks.video.indices, id: \.self) { i in Text(tracks.video[i]).tag(i) }
            }
          }
        }
        if !tracks.sound.isEmpty {
          Section("Audio and language") {
            Picker("Routing", selection: $channels) {
              ForEach(SourceTracks.Routing.allCases, id: \.self) {
                Text(LocalizedStringKey($0.rawValue)).tag($0)
              }
            }
            if channels == .original {
              Picker("Track", selection: $sound) {
                ForEach(tracks.sound.indices, id: \.self) { i in Text(tracks.sound[i].name).tag(i) }
              }
            } else if channels == .mono || channels == .pair {
              channelPicker(channels == .mono ? "Input" : "Left", selection: $left)
              if channels == .pair { channelPicker("Right", selection: $right) }
            }
          }
        }
      }.disabled(work != nil)
      if !loading {
        Section {
          if let work {
            ProgressView("Preparing source")
            Button("Cancel", role: .cancel) { work.cancel() }
          } else {
            Button("Add version to library", systemImage: "plus.rectangle.on.rectangle") {
              render()
            }
            .disabled(video == -1 && (tracks.sound.isEmpty || channels == .silent))
          }
          if !message.isEmpty { Text(message) }
        } footer: {
          Text(
            "Creates a separate local recording with your selected tracks. The original and all existing edits stay available."
          )
        }
      }
    }.formStyle(.grouped).navigationTitle("Tracks and channels")
      .task(id: source.id) {
        do {
          tracks = try await SourceTracks.inspect(source)
          video = tracks.video.isEmpty ? -1 : 0
          sound = tracks.sound.isEmpty ? -1 : 0
          if tracks.sound.isEmpty { channels = .silent }
          if let next = tracks.choices.dropFirst().first { right = next }
        } catch { message = error.localizedDescription }
        loading = false
      }.onDisappear { work?.cancel() }
  }
  private func channelPicker(_ label: LocalizedStringKey, selection: Binding<SourceTracks.Channel>)
    -> some View
  {
    Picker(label, selection: selection) {
      ForEach(tracks.choices, id: \.self) { choice in
        Text("\(tracks.sound[choice.track].name) · Ch \(choice.channel+1)").tag(choice)
      }
    }
  }
  private func render() {
    let identity = studio.projectID
    let label =
      source.url.deletingPathExtension().lastPathComponent + " · "
      + (video < 0 ? "Audio" : "V\(video+1)") + " " + channels.rawValue
    message = ""
    work = Task {
      defer { work = nil }
      do {
        let url = try CreatorFiles.newFile(ext: "mov", stem: label)
        var keep = false
        defer {
          if !keep { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        }
        try await SourceTracks.export(
          source, video: video, audio: sound, routing: channels, left: left, right: right, to: url)
        let version = try await MediaSource.open(url)
        try Task.checkCancellation()
        guard identity == studio.projectID else { return }
        try studio.addMedia([version], toLibraryOnly: true)
        keep = true
        message = String(localized: "Added \(version.name) to Media library.")
      } catch is CancellationError {} catch { message = error.localizedDescription }
    }
  }
}

struct SourceTracks: Sendable {
  struct Audio: Sendable {
    let name: String
    let count: Int
  }
  struct Channel: Hashable, Sendable {
    let track: Int
    let channel: Int
  }
  enum Routing: String, CaseIterable, Sendable {
    case original = "Original channels"
    case mono = "One microphone"
    case pair = "Stereo pair"
    case silent = "No sound"
  }
  var video: [String] = []
  var sound: [Audio] = []
  var choices: [Channel] {
    sound.indices.flatMap { i in (0..<sound[i].count).map { Channel(track: i, channel: $0) } }
  }

  static func inspect(_ source: MediaSource) async throws -> Self {
    var result = Self()
    let movies = try await source.asset.loadTracks(withMediaType: .video)
    for (i, track) in movies.enumerated() {
      try Task.checkCancellation()
      let format = try? await VideoFormat.load(track)
      result.video.append("V\(i+1) · " + (format?.label ?? source.name))
    }
    for (i, track) in try await source.asset.loadTracks(withMediaType: .audio).enumerated() {
      try Task.checkCancellation()
      let (descriptions, language) = try await track.load(.formatDescriptions, .extendedLanguageTag)
      let count =
        descriptions.first.flatMap {
          CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mChannelsPerFrame
        } ?? 1
      let title = language.flatMap { Locale.current.localizedString(forIdentifier: $0) } ?? language
      let name = ["A\(i+1)", title, "\(count) ch"].compactMap { $0 }.joined(separator: " · ")
      result.sound.append(Audio(name: name, count: min(64, max(1, Int(count)))))
    }
    return result
  }

  static func export(
    _ source: MediaSource, video: Int, audio: Int, routing: Routing, left: Channel, right: Channel,
    to url: URL
  ) async throws {
    let composition = AVMutableComposition()
    let movies = try await source.asset.loadTracks(withMediaType: .video)
    let recordings = try await source.asset.loadTracks(withMediaType: .audio)
    let scratch = url.deletingLastPathComponent().appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    func append(_ original: AVAssetTrack, type: AVMediaType) async throws {
      let range = try await original.load(.timeRange)
      guard range.isValid, !range.isEmpty, range.start >= .zero,
        let target = composition.addMutableTrack(
          withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)
      else { throw ImportError.unsupported }
      try target.insertTimeRange(range, of: original, at: range.start)
      if type == .video { target.preferredTransform = try await original.load(.preferredTransform) }
    }
    if video >= 0 {
      guard movies.indices.contains(video) else { throw ImportError.unsupported }
      try await append(movies[video], type: .video)
    }
    switch routing {
    case .original:
      guard recordings.indices.contains(audio) else { throw ImportError.unsupported }
      try await append(recordings[audio], type: .audio)
    case .silent: guard video >= 0 else { throw ImportError.unsupported }
    case .mono, .pair:
      try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
      let selected = routing == .pair ? [left, right] : [left]
      guard selected.allSatisfy({ recordings.indices.contains($0.track) }) else {
        throw ImportError.unsupported
      }
      let output = scratch.appendingPathComponent("Channels.caf")
      try await ChannelReader.shared.write(
        source: source, tracks: recordings, inputs: selected, to: output)
      let asset = AVURLAsset(url: output)
      guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
        throw ImportError.unsupported
      }
      try await append(track, type: .audio)
    }
    try Task.checkCancellation()
    guard
      let session = AVAssetExportSession(
        asset: composition, presetName: AVAssetExportPresetPassthrough)
    else { throw ImportError.unsupported }
    try await session.export(to: url, as: .mov)
    try Task.checkCancellation()
  }
}

/// One reader for each distinct input track. Advance on absolute sample times
/// so a microphone that starts late stays aligned without decoding into RAM.
private actor ChannelReader {
  static let shared = ChannelReader()
  private nonisolated let queue = DispatchSerialQueue(label: "EdiJoon.channels", qos: .utility)
  nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
  private static let hz: Int32 = 48000
  private final class Input {
    private let next: () throws -> CMSampleBuffer?
    private var sample: CMSampleBuffer?
    init(asset: AVURLAsset, track: AVAssetTrack, duration: Double, singleTrack: URL?) async throws {
      #if os(macOS)
        if PreviewOutput.requiresOfflineAudio {
          let file = try await OfflineAudio.file(for: track)
          let range = CMTimeRange(
            start: .zero, duration: CMTime(seconds: duration, preferredTimescale: ChannelReader.hz))
          let offline = try await OfflineAudio(
            asset: asset, track: track, range: range, channels: Int(file.channels),
            fileURL: singleTrack)
          next = offline.next
          return
        }
      #endif
      let reader = try AVAssetReader(asset: asset)
      let output = AVAssetReaderTrackOutput(
        track: track,
        outputSettings: [
          AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Double(ChannelReader.hz),
          AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
          AVLinearPCMIsNonInterleaved: false,
          AVLinearPCMIsBigEndianKey: false,
        ])
      guard reader.canAdd(output) else { throw ImportError.unsupported }
      reader.add(output)
      guard reader.startReading() else { throw reader.error ?? ImportError.unsupported }
      next = {
        if let sample = output.copyNextSampleBuffer() { return sample }
        guard reader.status == .completed else { throw reader.error ?? ImportError.unsupported }
        return nil
      }
    }

    func read(start: Int, length: Int, map: [(Int, Int)], buffer: AVAudioPCMBuffer) throws {
      while true {
        try Task.checkCancellation()
        if sample == nil { sample = try next() }
        guard let sample else { break }
        let time = sample.presentationTimeStamp
        guard time.isNumeric, abs(time.seconds) < 172800, sample.numSamples > 0,
          let format = sample.formatDescription,
          let stream = CMAudioFormatDescriptionGetStreamBasicDescription(format),
          stream.pointee.mSampleRate == Double(ChannelReader.hz)
        else { throw ImportError.unsupported }
        let offset = Int(time.convertScale(ChannelReader.hz, method: .roundHalfAwayFromZero).value)
        if offset >= start + length { break }
        if offset + sample.numSamples > start {
          let lo = max(start, offset)
          let hi = min(start + length, offset + sample.numSamples)
          try sample.withAudioBufferList(flags: .audioBufferListAssure16ByteAlignment) {
            buffers, _ in
            guard buffers.count == 1, let raw = buffers[0].mData,
              let destination = buffer.floatChannelData
            else { throw ImportError.unsupported }
            let channels = Int(buffers[0].mNumberChannels)
            guard channels > 0, sample.numSamples <= Int(buffers[0].mDataByteSize) / 4 / channels
            else { throw ImportError.unsupported }
            let floats = raw.assumingMemoryBound(to: Float.self)
            for (src, dst) in map {
              guard (0..<channels).contains(src) else { throw ImportError.unsupported }
              for frame in lo..<hi {
                destination[dst][frame - start] = floats[(frame - offset) * channels + src]
              }
            }
          }
        }
        if offset + sample.numSamples > start + length { break }
        self.sample = nil
      }
    }
  }

  func write(
    source: MediaSource, tracks: [AVAssetTrack], inputs: [SourceTracks.Channel], to url: URL
  ) async throws {
    let settings = AVAudioFormat(
      standardFormatWithSampleRate: Double(Self.hz), channels: AVAudioChannelCount(inputs.count))
    guard let settings, let buffer = AVAudioPCMBuffer(pcmFormat: settings, frameCapacity: 8192),
      let data = buffer.floatChannelData
    else { throw ImportError.unsupported }
    var fileSettings = settings.settings
    fileSettings[AVLinearPCMIsNonInterleaved] = false
    let output = try AVAudioFile(forWriting: url, settings: fileSettings)
    defer { output.close() }
    var feeds: [(Input, [(Int, Int)])] = []
    var temporary: [URL] = []
    defer { for file in temporary { try? FileManager.default.removeItem(at: file) } }
    for (key, positions) in Dictionary(grouping: inputs.indices, by: { inputs[$0].track }) {
      try Task.checkCancellation()
      let track = tracks[key]
      var singleTrack: URL?
      #if os(macOS)
        if tracks.count > 1, PreviewOutput.requiresOfflineAudio {
          // AVAudioFile has no track selector. Keep the original packets and
          // timestamps, including any silence before a late microphone start.
          let file = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".mov")
          temporary.append(file)
          let asset = AVMutableComposition()
          guard let audio = asset.addMutableTrack(
            withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
          else { throw ImportError.unsupported }
          let time = try await track.load(.timeRange)
          try audio.insertTimeRange(time, of: track, at: time.start)
          guard let session = AVAssetExportSession(
            asset: asset, presetName: AVAssetExportPresetPassthrough)
          else { throw ImportError.unsupported }
          try await session.export(to: file, as: .mov)
          singleTrack = file
        }
      #endif
      let input = try await Input(
        asset: source.asset, track: track, duration: source.duration, singleTrack: singleTrack)
      feeds.append((input, positions.map { (inputs[$0].channel, $0) }))
    }
    let frames = Int((source.duration * Double(Self.hz)).rounded())
    for start in stride(from: 0, to: frames, by: Int(buffer.frameCapacity)) {
      try Task.checkCancellation()
      try autoreleasepool {
        let n = min(Int(buffer.frameCapacity), frames - start)
        buffer.frameLength = AVAudioFrameCount(n)
        for c in inputs.indices { data[c].update(repeating: 0, count: n) }
        for (feed, map) in feeds {
          try feed.read(start: start, length: n, map: map, buffer: buffer)
        }
        try output.write(from: buffer)
      }
    }
  }
}
