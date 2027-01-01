import AVFoundation
import UniformTypeIdentifiers

struct ExportOptions: Codable, Equatable, Sendable {
  enum Container: String, CaseIterable, Codable, Sendable {
    case mov, mp4, m4a, wav
    var movie: Bool { self == .mov || self == .mp4 }
    var type: UTType {
      switch self {
      case .mov: .quickTimeMovie
      case .mp4: .mpeg4Movie
      case .m4a: .mpeg4Audio
      case .wav: .wav
      }
    }
    var fileType: AVFileType {
      switch self {
      case .mov: .mov
      case .mp4: .mp4
      case .m4a: .m4a
      case .wav: .wav
      }
    }
  }

  enum Codec: String, CaseIterable, Codable, Sendable {
    case automatic = "Automatic"
    case h264 = "H.264"
    case hevc = "HEVC"
  }

  enum Size: Int, CaseIterable, Codable, Sendable {
    case original = 0
    case hd = 1280
    case fullHD = 1920
    case ultraHD = 3840
    var title: String { self == .original ? "Project" : "\(rawValue) px long edge" }
  }

  enum Cadence: String, CaseIterable, Codable, Sendable {
    case original = "Project"
    case film = "24"
    case pal = "25"
    case ntsc = "29.97"
    case standard = "30"
    case high = "50"
    case smooth = "60"
    func rate(_ original: FrameRate) -> FrameRate {
      switch self {
      case .original: original
      case .ntsc: FrameRate(numerator: 30_000, denominator: 1_001)
      default: FrameRate(numerator: Int32(rawValue) ?? 30, denominator: 1)
      }
    }
  }

  enum Quality: String, CaseIterable, Codable, Sendable {
    case small = "Compact"
    case balanced = "Balanced"
    case high = "High"
    var audioRate: Int {
      switch self {
      case .small: 128_000
      case .balanced: 192_000
      case .high: 256_000
      }
    }
    var bitsPerPixel: Double {
      switch self {
      case .small: 0.065
      case .balanced: 0.14
      case .high: 0.25
      }
    }
  }

  var container: Container
  var codec: Codec = .automatic
  var size: Size = .original
  var cadence: Cadence = .original
  var quality: Quality = .balanced
  var sampleRate = 48_000

  static func defaults(_ clips: [Clip]) -> Self {
    let picture = clips.contains { $0.hasVideo && !$0.trackHidden }
    let titles = clips.first?.overlays.contains(where: \.burn) ?? false
    return Self(container: picture || titles ? .mov : .m4a)
  }

  /// Audio projects acquire a canvas only when titles are burned into a movie.
  static func projectFormat(_ clips: [Clip], format: VideoFormat?) -> VideoFormat? {
    guard format == nil, defaults(clips).container.movie else { return format }
    let size =
      clips.lazy.compactMap { $0.media?.format?.size }.first ?? CGSize(width: 1920, height: 1080)
    return VideoFormat(rate: clips.first?.rate ?? .standard, size: size)
  }

  func canvas(_ format: VideoFormat?) -> VideoFormat? {
    guard let format, container.movie, size != .original else { return format }
    let scale = CGFloat(size.rawValue) / max(format.size.width, format.size.height)
    func dimension(_ value: CGFloat) -> CGFloat { max(2, (value * scale / 2).rounded() * 2) }
    return VideoFormat(
      rate: format.rate,
      size: CGSize(width: dimension(format.size.width), height: dimension(format.size.height)))
  }

  func videoRate(_ size: CGSize, fps: Double) -> Int {
    let bits = size.width * size.height * fps * quality.bitsPerPixel
    return Int(min(140_000_000, max(512_000, bits)))
  }

  var audioRate: Int { container == .wav ? sampleRate * 32 : quality.audioRate }

  var audioSettings: [String: Any] { audioSettings(master: nil) }
  func audioSettings(master: MasterProfile?) -> [String: Any] {
    if container == .wav || master != nil {
      return [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate,
        AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: master == nil ? 16 : 24,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
      ]
    }
    return [
      AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate,
      AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: quality.audioRate,
    ]
  }
}

struct ExportCheck: Equatable, Sendable {
  let bytes: Int64
  let scratch: Int64
  let issues: [String]
  let warnings: [String]

  // A marked range can include a stale render through a transition even
  // when the scene itself is just outside the selection.
  private static func needsRefresh(
    _ clips: [Clip], frames: Range<Int>, picture: Bool, sound: Bool
  ) -> Bool {
    guard clips.contains(where: \.staleScene) else { return false }
    if clips.contains(where: { $0.staleScene && $0.interval.overlaps(frames) }) { return true }
    let index = TimelineIndex(clips)
    for scene in clips where scene.staleScene {
      let before = scene.end <= frames.lowerBound
      let edge = before ? scene.end : scene.position - 1
      guard let neighbor = index.hit(edge, in: clips, layer: scene.layer) else { continue }
      let left = before ? scene : clips[neighbor]
      let right = before ? clips[neighbor] : scene
      if picture, !left.trackHidden, !right.trackHidden,
        let transition = PictureTransition(left, right), transition.style == .dissolve,
        transition.frames.overlaps(frames)
      {
        return true
      }
      if sound, let overlap = AudioWindow.crossfade(left, into: right), overlap.overlaps(frames) {
        return true
      }
    }
    return false
  }

  static func inspect(
    _ clips: [Clip], format: VideoFormat?, options: ExportOptions, range: Range<Int>?,
    folder: URL? = nil, master: MasterProfile? = nil, graphicsOnly: Bool = false
  ) async -> Self {
    var issues: [String] = []
    var warnings: [String] = []
    let end = clips.map(\.end).max() ?? 0
    let frames = range ?? 0..<end
    let rate = format?.rate ?? clips.first?.rate ?? .standard
    guard !frames.isEmpty, frames.lowerBound >= 0, frames.upperBound <= end, rate.isValid,
      [44_100, 48_000].contains(options.sampleRate), format?.isValid != false
    else {
      return Self(
        bytes: 0, scratch: 0, issues: ["Check the project clock, audio rate and export interval."],
        warnings: [])
    }

    if let master, options != master.options {
      issues.append("Use the original project size, frame rate and 48 kHz audio for this master.")
    }
    let movie = options.container.movie
    let hasSound = master != .png && !graphicsOnly
    if needsRefresh(clips, frames: frames, picture: movie && !graphicsOnly, sound: hasSound) {
      issues.append(WorkshopError.sceneRefresh.localizedDescription)
    }
    let shots = clips.filter { ($0.position..<$0.end).overlaps(frames) }
    let video = shots.filter { $0.hasVideo && !$0.trackHidden }
    let audio = hasSound ? shots.filter { $0.hasAudio && $0.audioFrames.overlaps(frames) } : []
    if graphicsOnly,
      clips.first?.overlays.contains(where: {
        $0.burn && $0.start < frames.upperBound && $0.end > frames.lowerBound
      }) != true
    {
      issues.append("Include an interval with a burned title or caption.")
    }
    if movie && !ExportOptions.defaults(clips).container.movie {
      issues.append("No visible picture. Choose WAV or M4A, or show a video track.")
    }
    if !movie && audio.isEmpty {
      issues.append("This interval has no audio. Choose a different range.")
    }
    if !audio.isEmpty && audio.allSatisfy({ $0.mixGain <= 0 || $0.trackMuted }) {
      warnings.append("All sound in this interval is muted.")
    } else if audio.isEmpty && movie && hasSound {
      warnings.append("This movie will be silent.")
    }

    var seen: Set<UUID> = []
    var missing: [String] = []
    for clip in clips where movie || clip.hasAudio {
      guard let source = clip.media, seen.insert(source.id).inserted else { continue }
      if source.isOffline || !FileManager.default.isReadableFile(atPath: source.url.path) {
        missing.append(source.name)
      }
      if Task.isCancelled { break }
    }
    if !missing.isEmpty {
      issues.append(
        "Relink missing media before export · " + missing.prefix(3).joined(separator: ", ")
          + (missing.count > 3 ? " and \(missing.count - 3) more" : ""))
    }

    var cursor = frames.lowerBound
    var gaps = 0
    let coverage = movie ? video.map { $0.position..<$0.end } : audio.map(\.audioFrames)
    for span in coverage.sorted(by: { $0.lowerBound < $1.lowerBound }) {
      gaps += max(0, span.lowerBound - cursor)
      cursor = max(cursor, span.upperBound)
    }
    gaps += max(0, frames.upperBound - cursor)
    if gaps > 0 && !graphicsOnly {
      warnings.append(
        movie
          ? "\(gaps) frames have no underlying picture." : "\(gaps) frames have no audio coverage.")
    }

    // Bound the worst possible coherent peak. The meter can check measured
    // levels without requiring a full decode just to show the export sheet.
    var changes: [(Int, Double)] = []
    for clip in audio where !clip.trackMuted && clip.mixGain > 0 {
      changes.append((clip.audioFrames.lowerBound, clip.mixGain))
      changes.append((clip.audioFrames.upperBound, -clip.mixGain))
    }
    var gain = 0.0
    for (_, delta) in changes.sorted(by: { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }) {
      gain += delta
      if gain > 1.00001 {
        warnings.append("Boost or overlapping audio may clip. Check the master meter.")
        break
      }
    }

    let audioRate = master == nil ? options.audioRate : 48_000 * 2 * 24
    var bps = audio.isEmpty ? 0 : audioRate
    if movie, let canvas = options.canvas(ExportOptions.projectFormat(clips, format: format)) {
      let size = canvas.size
      let fps = options.cadence.rate(rate).fps
      let large = max(size.width, size.height)
      let small = min(size.width, size.height)
      if large > 8192 || small > 4320 || fps > 240 || fps < 1
        || (options.codec == .h264 && (large > 4096 || small > 2304))
        || Int(size.width) % 2 != 0 || Int(size.height) % 2 != 0
      {
        issues.append("Choose an even-sized output with a supported codec and frame rate.")
      }
      bps += master?.bitsPerSecond(size, fps: fps) ?? options.videoRate(size, fps: fps)
    }

    let bytes = Int64(ceil(Double(bps) * Double(frames.count) / rate.fps / 8))
    if options.container == .wav && bytes > Int64(UInt32.max) - 4096 {
      issues.append("This WAV exceeds 4 GB. Shorten the interval or choose M4A.")
    }
    // PNG frames, the coordinated archive and the shareable copy can
    // coexist until the final atomic move completes.
    let scratch = (master == .png ? 3 : 2) * bytes + 16 * 1024 * 1024
    if let folder,
      let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        .volumeAvailableCapacity,
      free < scratch
    {
      issues.append(
        "Free space is below the estimated working space. Shorten the interval or reduce quality.")
    }
    return Self(bytes: bytes, scratch: scratch, issues: issues, warnings: warnings)
  }
}
