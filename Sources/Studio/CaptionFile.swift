import SwiftUI
import UniformTypeIdentifiers

enum CaptionError: LocalizedError {
  case file, timing, count
  var errorDescription: String? {
    switch self {
    case .file:
      String(localized: "Choose a readable UTF-8 or UTF-16 SRT or WebVTT file under 8 MB.")
    case .timing:
      String(
        localized:
          "Check the subtitle timing and text. Each cue needs a start, a later end, and at least one line."
      )
    case .count: String(localized: "A project can contain up to 10,000 titles and captions.")
    }
  }
}

enum CaptionFile {
  enum Format: String, CaseIterable {
    case srt, vtt
    var type: UTType { UTType(filenameExtension: rawValue) ?? .plainText }
  }

  static func read(_ url: URL, rate: FrameRate) throws -> [TextOverlay] {
    let access = FileAccess(url)
    defer { withExtendedLifetime(access) {} }
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    guard let data = try handle.read(upToCount: 8_000_001), data.count <= 8_000_000 else {
      throw CaptionError.file
    }
    let utf16 = data.starts(with: [0xfe, 0xff]) || data.starts(with: [0xff, 0xfe])
    guard let source = String(data: data, encoding: utf16 ? .utf16 : .utf8) else {
      throw CaptionError.file
    }
    return try decode(source, rate: rate)
  }

  static func decode(_ string: String, rate: FrameRate) throws -> [TextOverlay] {
    guard rate.isValid, string.utf8.count <= 8_000_000 else { throw CaptionError.file }
    let clean = string.trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}"))
      .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    let blocks = clean.components(separatedBy: "\n").split {
      $0.trimmingCharacters(in: .whitespaces).isEmpty
    }
    var result: [TextOverlay] = []
    for group in blocks {
      try Task.checkCancellation()
      let rows = Array(group)
      if let first = rows.first,
        first == "WEBVTT" || first.hasPrefix("WEBVTT ") || first == "STYLE" || first == "REGION"
          || first == "NOTE" || first.hasPrefix("NOTE ")
      {
        continue
      }
      guard let i = rows.firstIndex(where: { $0.contains("-->") }), i <= 1 else {
        throw CaptionError.timing
      }
      let times = rows[i].components(separatedBy: "-->")
      guard times.count == 2 else { throw CaptionError.timing }
      func frame(_ input: String) throws -> Int {
        guard let value = input.split(whereSeparator: \.isWhitespace).first else {
          throw CaptionError.timing
        }
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count), let h = Int(parts.count == 3 ? String(parts[0]) : "0"),
          let m = Int(parts[parts.count - 2]),
          let s = Double(parts.last!.replacingOccurrences(of: ",", with: ".")),
          (0...24).contains(h), (0..<60).contains(m), s >= 0, s < 60
        else { throw CaptionError.timing }
        return Int(((Double(h * 3600 + m * 60) + s) * rate.fps).rounded())
      }
      let start = try frame(times[0])
      let end = try frame(times[1])
      let text = rows.dropFirst(i + 1).joined(separator: "\n")
      let cue = TextOverlay.make(.caption, from: start, to: end, text: text)
      guard cue.isValid, end <= rate.frameLimit else { throw CaptionError.timing }
      guard result.count < 10000 else { throw CaptionError.count }
      result.append(cue)
    }
    guard !result.isEmpty else { throw CaptionError.timing }
    return result.sorted { $0.start < $1.start }
  }

  static func track(_ items: [TextOverlay], language: String) -> [TextOverlay] {
    items.filter { $0.kind == .caption && ($0.language ?? "") == language }
  }

  static func encode(_ items: [TextOverlay], format: Format, rate: FrameRate) -> String {
    func time(_ frame: Int) -> String {
      let n = Int((Double(frame) * 1000 / rate.fps).rounded())
      let base = String(format: "%02d:%02d:%02d", n / 3_600_000, n / 60000 % 60, n / 1000 % 60)
      return base + (format == .srt ? "," : ".") + String(format: "%03d", n % 1000)
    }
    var output = format == .vtt ? "WEBVTT\n\n" : ""
    let cues = items.filter { $0.kind == .caption && $0.isValid }.sorted { $0.start < $1.start }
    for (i, cue) in cues.enumerated() {
      if format == .srt { output += "\(i+1)\n" }
      let text = cue.displayText.split(whereSeparator: \.isNewline).filter {
        !$0.trimmingCharacters(in: .whitespaces).isEmpty
      }.joined(separator: "\n")
      output += "\(time(cue.start)) --> \(time(cue.end))\n\(text)\n\n"
    }
    return output
  }

  static func split(_ cue: TextOverlay, at frame: Int) -> [TextOverlay]? {
    guard cue.kind == .caption, cue.start < frame, frame < cue.end else { return nil }
    var head = cue
    var tail = cue
    head.end = frame
    tail.start = frame
    tail.id = UUID()
    let words = cue.text.split(whereSeparator: \.isWhitespace)
    if words.count > 1 {
      let n = max(
        1,
        min(
          words.count - 1,
          Int((Double(words.count * (frame - cue.start)) / Double(cue.end - cue.start)).rounded())))
      head.text = words.prefix(n).joined(separator: " ")
      tail.text = words.dropFirst(n).joined(separator: " ")
    }
    return [head, tail]
  }

  static func merge(_ first: TextOverlay, _ second: TextOverlay) -> TextOverlay? {
    guard first.kind == .caption, second.kind == .caption, first.language == second.language,
      first.id != second.id
    else { return nil }
    var merged = first
    if first.speaker != second.speaker {
      merged.speaker = nil
      merged.text = first.displayText + "\n" + second.displayText
    } else {
      merged.text += "\n" + second.text
    }
    merged.start = min(first.start, second.start)
    merged.end = max(first.end, second.end)
    return merged.isValid ? merged : nil
  }
}

struct CaptionDocument: FileDocument {
  static var readableContentTypes: [UTType] {
    CaptionFile.Format.allCases.map(\.type) + [.plainText]
  }
  var content: Data
  init(_ value: String) { content = Data(value.utf8) }
  init(configuration: ReadConfiguration) throws {
    guard let data = configuration.file.regularFileContents else { throw CaptionError.file }
    content = data
  }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: content)
  }
}

/// A balanced interval tree keeps cue lookup logarithmic for long subtitle
/// tracks. Subtrees ending before the playhead need no further inspection.
/// Layout order still follows the original title stack, even for overlaps.
struct CaptionTrack: Sendable {
  private let cues: [TextOverlay]
  private let order: [Int]
  private let ends: [Int]

  init(_ overlays: [TextOverlay]) {
    cues = overlays
    let sorted = overlays.indices.filter { overlays[$0].burn && overlays[$0].isValid }
      .sorted { overlays[$0].start < overlays[$1].start }
    order = sorted
    var maximum = Array(repeating: 0, count: sorted.count)
    func index(_ lo: Int, _ hi: Int) -> Int {
      if lo >= hi { return 0 }
      let mid = (lo + hi) / 2
      let a = index(lo, mid)
      let b = index(mid + 1, hi)
      let end = max(overlays[sorted[mid]].end, a, b)
      maximum[mid] = end
      return end
    }
    _ = index(0, sorted.count)
    ends = maximum
  }

  var isEmpty: Bool { order.isEmpty }

  func visible(at frame: Int) -> [TextOverlay] {
    var result: [Int] = []
    func find(_ lo: Int, _ hi: Int) {
      if lo >= hi { return }
      let mid = (lo + hi) / 2
      guard ends[mid] > frame else { return }
      find(lo, mid)
      let i = order[mid]
      guard cues[i].start <= frame else { return }
      if cues[i].end > frame { result.append(i) }
      find(mid + 1, hi)
    }
    find(0, order.count)
    return result.sorted().map { cues[$0] }
  }
}
