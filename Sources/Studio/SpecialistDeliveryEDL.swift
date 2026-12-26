import SwiftUI
import UniformTypeIdentifiers

struct EDLError: LocalizedError {
  let reason: String
  init(_ reason: String) { self.reason = reason }
  var errorDescription: String? { reason }
}

/// CMX 3600 straight cuts. All timecodes are inclusive in, exclusive out,
/// non-drop and relative to the start of the source or timeline.
struct DeliveryEDL: Sendable {
  struct Decision: Sendable {
    let reel: String
    let content: TrackContent
    let offset: Int
    let position: Int
    let length: Int
  }
  struct Export: Sendable {
    let data: Data
    let count: Int
    let report: [String]
  }

  let rate: FrameRate
  let events: [Decision]
  let names: [String: String]
  let report: [String]
  var reels: [String] { Set(events.map(\.reel)).sorted() }

  private static func nominal(_ rate: FrameRate) throws -> Int {
    guard rate.isValid else { throw EDLError("The project has an invalid frame rate.") }
    let fps = Int(rate.fps.rounded())
    guard [24, 25, 30, 48, 50, 60].contains(fps),
      rate.fps == Double(fps) || rate.fps == Double(fps * 1000) / 1001
    else {
      throw EDLError("Use a standard 24, 25, 30, 48, 50 or 60 fps project, including NTSC rates.")
    }
    return fps
  }

  static func export(_ snapshot: ProjectSnapshot, layer: Int) throws -> Export {
    let rate = snapshot.format?.rate ?? .standard
    let fps = try nominal(rate)
    func tc(_ frame: Int) -> String {
      let s = frame / fps
      return String(format: "%02d:%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60, frame % fps)
    }
    let clips = snapshot.clips.filter { $0.layer == layer }.sorted { $0.position < $1.position }
    guard (1...999).contains(clips.count), snapshot.editing.tracks.indices.contains(layer) else {
      throw EDLError("Select one track with 1–999 cuts.")
    }
    var lines = [
      "TITLE: EdiJoon", "FCM: NON-DROP FRAME",
      "* EDIJOON RATE: \(rate.numerator)/\(rate.denominator)", "",
    ]
    var reels: [Int: String] = [:]
    for (i, clip) in clips.enumerated() {
      guard let source = clip.media else { throw EDLError("Import the original media first.") }
      let reel = reels[clip.art] ?? String(format: "R%07d", reels.count + 1)
      reels[clip.art] = reel
      let channels = clip.hasVideo ? (clip.hasAudio ? "AA/V" : "V   ") : "AA  "
      let time = [clip.sourceOffset, clip.sourceOffset + clip.frames, clip.position, clip.end]
        .map(tc).joined(separator: " ")
      let name = source.name.components(separatedBy: .newlines).joined(separator: " ")
      lines.append(String(format: "%03d", i + 1) + "  \(reel) \(channels) C        " + time)
      lines.append("* FROM CLIP NAME: " + name)
      lines.append("")
    }
    var losses = [String]()
    let other = snapshot.clips.count - clips.count
    if other > 0 { losses.append("\(other) cuts on other tracks are excluded.") }
    let pictures = clips.filter { $0.picture != PictureSettings() || $0.look != .original }.count
    if pictures > 0 {
      losses.append(
        "\(pictures) cuts lose picture effects, transitions or framing. Cut points stay fixed.")
    }
    let audio = clips.filter {
      $0.gain != 1 || $0.fadeIn + $0.fadeOut + $0.crossfade > 0 || $0.audio != .init()
    }.count
    let track = snapshot.editing.tracks[layer]
    if audio > 0 || track.gain != 1 || track.pan != 0 || snapshot.editing.masterGain != 1 {
      losses.append("Mix levels, effects, fades and split audio timing are omitted.")
    }
    if track.hidden || track.mute || track.solo || clips.contains(where: { $0.trackMuted }) {
      losses.append("Hidden and muted media is included. Track switches do not transfer.")
    }
    if !snapshot.editing.overlays.isEmpty { losses.append("Titles and captions are excluded.") }
    if clips.contains(where: { $0.media?.format.map { $0.rate != rate } ?? false }) {
      losses.append(
        "Mixed source rates use the project clock. Check source frame rounding after conform.")
    }
    if clips.contains(where: { $0.media?.isStill == true }) {
      losses.append("Still images need matching durations in the receiving editor.")
    }
    lines += losses.map { "* EDIJOON OMITTED: " + $0 }
    return Export(
      data: Data(lines.joined(separator: "\r\n").utf8), count: clips.count, report: losses)
  }

  static func read(_ url: URL, rate: FrameRate) async throws -> Self {
    let access = FileAccess(url)
    defer { withExtendedLifetime(access) {} }
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    return try parse(file.read(upToCount: 4_000_001) ?? Data(), rate: rate)
  }

  static func parse(_ data: Data, rate: FrameRate) throws -> Self {
    let fps = try nominal(rate)
    guard data.count <= 4_000_000, let text = String(data: data, encoding: .utf8),
      !text.contains("\0")
    else { throw EDLError("Choose a UTF-8 EDL smaller than 4 MB.") }
    var events = [Decision]()
    var names = [String: String]()
    var rateSpecified = false
    var extras = 0
    var explicitMode = false
    let rateTag = "* EDIJOON RATE:"
    let nameTag = "* FROM CLIP NAME:"
    let lossTag = "* EDIJOON OMITTED:"
    var report = [String]()
    func frame(_ tc: Substring) throws -> Int {
      let fields = tc.split(separator: ":", omittingEmptySubsequences: false)
      let n = fields.compactMap { $0.count == 2 && $0.allSatisfy(\.isNumber) ? Int($0) : nil }
      guard fields.count == 4, n.count == 4, n[0] <= 24, n[1] < 60,
        n[2] < 60, n[3] < fps
      else { throw EDLError("Invalid non-drop timecode \(tc) for \(rate.label).") }
      return ((n[0] * 60 + n[1]) * 60 + n[2]) * fps + n[3]
    }
    for raw in text.split(whereSeparator: \.isNewline) {
      guard raw.utf8.count < 4096 else { throw EDLError("The EDL contains an oversized line.") }
      let line = raw.trimmingCharacters(in: .whitespaces)
      if line.isEmpty || line.hasPrefix("TITLE:") { continue }
      if line.hasPrefix("FCM:") {
        guard line.dropFirst(4).trimmingCharacters(in: .whitespaces) == "NON-DROP FRAME" else {
          throw EDLError("Drop-frame EDLs cannot transfer. Export non-drop timecode first.")
        }
        explicitMode = true
      } else if line.hasPrefix(rateTag) {
        guard
          line.dropFirst(rateTag.count).trimmingCharacters(in: .whitespaces)
            == "\(rate.numerator)/\(rate.denominator)"
        else {
          throw EDLError("The EDL clock differs from this project’s \(rate.label).")
        }
        rateSpecified = true
      } else if line.hasPrefix(nameTag), let last = events.last {
        let name = line.dropFirst(nameTag.count).trimmingCharacters(in: .whitespaces)
        guard names[last.reel] == nil || names[last.reel] == name else {
          throw EDLError(
            "Reel \(last.reel) refers to multiple files. Give each source a unique reel.")
        }
        if !name.isEmpty { names[last.reel] = name }
      } else if line.hasPrefix(lossTag), report.count < 20 {
        report.append(String(line.dropFirst(lossTag.count).prefix(200)))
      } else if line.hasPrefix("*") {
        extras += 1
      } else {
        let parts = line.split(whereSeparator: \.isWhitespace)
        guard parts.count == 8, Int(parts[0]) != nil, parts[3] == "C", parts[1].count <= 8,
          !["BL", "BLACK"].contains(parts[1]), events.count < 999
        else {
          throw EDLError(
            "Only 1–999 straight cuts transfer. Check transitions, speed changes or black events near cut \(events.count + 1)."
          )
        }
        let content: TrackContent
        switch parts[2] {
        case "V": content = .picture
        case "AA", "A": content = .sound
        case "B", "AA/V", "A/V": content = .linked
        default: throw EDLError("Unsupported channel map at cut \(events.count + 1).")
        }
        let a = try frame(parts[4])
        let b = try frame(parts[5])
        let c = try frame(parts[6])
        let d = try frame(parts[7])
        let previous = events.last.map { $0.position + $0.length } ?? 0
        guard b > a, b - a == d - c, c >= previous, d <= rate.frameLimit, b <= rate.frameLimit
        else {
          throw EDLError("Cut \(events.count + 1) overlaps, changes speed or exceeds 24 hours.")
        }
        events.append(
          .init(reel: String(parts[1]), content: content, offset: a, position: c, length: b - a))
      }
    }
    guard !events.isEmpty else { throw EDLError("This file contains no cuts.") }
    if !rateSpecified || !explicitMode {
      report.append("Assuming \(rate.label) non-drop. Check the original project clock.")
    }
    if extras > 0 { report.append("\(extras) comments or effect instructions are omitted.") }
    if events.contains(where: { $0.content != .picture }) {
      report.append("Audio uses the mapped source mix. Individual audio channels do not transfer.")
    }
    return Self(rate: rate, events: events, names: names, report: report)
  }

  func matches(_ library: [Int: MediaSource]) -> [String: Int] {
    let byName = Dictionary(grouping: library.keys, by: { library[$0]?.name ?? "" })
    return names.compactMapValues { name in
      guard let values = byName[name], values.count == 1 else { return nil }
      return values.first
    }
  }

  /// Import as one undoable alternate cut. Reel comments never grant file
  /// access or cause paths from an external document to be opened.
  @MainActor func add(to studio: Studio, mapping: [String: Int], title: String) throws {
    guard studio.imported, studio.rate == rate, (studio.editing.sequences?.count ?? 0) < 24 else {
      throw EDLError("Use the same project rate and leave room for a new sequence.")
    }
    let library = studio.library
    var cut = AlternateCut(studio: studio, name: String(title.prefix(100)), empty: true)
    cut.tracks = EditTrack.initial
    cut.gain = 1
    for (i, event) in events.enumerated() {
      guard let key = mapping[event.reel], let source = library[key], !source.isOffline,
        event.content == .sound || source.hasVideo,
        event.content == .picture || source.hasAudio,
        event.offset + event.length <= source.frameCount(at: rate)
      else {
        throw EDLError(
          "Check reel \(event.reel) at cut \(i + 1). Match the source duration and channels.")
      }
      let clip = Clip(
        id: i + 1, art: key, title: source.name, duration: Double(event.length) / rate.fps,
        gain: 1, sourceStart: Double(event.offset) / rate.fps, position: event.position,
        sourceFrames: source.frameCount(at: rate), media: source, rate: rate)
      cut.clips.append(AlternateCut.Part(clip))
      cut.items[clip.id] = ClipOptions(content: event.content)
    }
    var state = studio.editing
    state.sequences = (state.sequences ?? []) + [cut]
    state.library = library.keys.sorted()
    state.sequenceID = state.sequenceID ?? UUID()
    state.sequenceName = state.sequenceName ?? "Main"
    guard cut.isValid, studio.setState(state) else {
      throw EDLError("The sequence could not be added. Check project limits.")
    }
  }
}

private struct EDLDocument: FileDocument {
  static let type = UTType(filenameExtension: "edl", conformingTo: .plainText) ?? .plainText
  static var readableContentTypes: [UTType] { [type] }
  let data: Data
  init(_ data: Data) { self.data = data }
  init(configuration: ReadConfiguration) throws {
    data = configuration.file.regularFileContents ?? Data()
  }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: data)
  }
}

struct DeliveryEDLPanel: View {
  @ObservedObject var studio: Studio
  @State private var layer = 0
  @State private var draft: DeliveryEDL.Export?
  @State private var doc: EDLDocument?
  @State private var incoming: DeliveryEDL?
  @State private var mapping = [String: Int]()
  @State private var title = "Imported cut"
  @State private var importing = false
  @State private var exporting = false
  @State private var issue = ""
  @State private var exportIssue = ""
  @State private var added = false

  var body: some View {
    Form {
      Section {
        Picker("Track", selection: $layer) {
          ForEach(studio.editing.tracks) { track in Text(track.name).tag(track.layer) }
        }
        if let draft {
          Text("\(draft.count) cuts · \(studio.rate.label) · Non-drop")
          ForEach(draft.report, id: \.self) { loss in
            Text(loss).font(.footnote).foregroundStyle(.secondary)
          }
          Button("Save cut list", systemImage: "square.and.arrow.up") {
            doc = EDLDocument(draft.data)
            exporting = true
          }
        } else if !exportIssue.isEmpty {
          Text(exportIssue).foregroundStyle(.secondary)
        }
      } header: {
        Text("CMX 3600 EDL")
      } footer: {
        Text(
          "Exports one track of straight cuts and file names. Timecodes start at zero for each source. Markers, grouping and nested timelines stay in the project. Rendered speed changes reference their rendered files."
        )
      }
      Section {
        Button("Open EDL", systemImage: "doc.badge.plus") { importing = true }
        if !issue.isEmpty { Text(issue).foregroundStyle(.orange) }
        if added { Label("Added to Sequences", systemImage: "checkmark.circle") }
      } header: {
        Text("Import as another sequence")
      } footer: {
        Text("Match each reel to an imported source. The current edit stays open.")
      }
      if let incoming {
        let sources = studio.library
        let reels = incoming.reels
        Section {
          TextField("Sequence name", text: $title)
          Text("\(incoming.events.count) cuts · \(reels.count) reels")
          ForEach(incoming.report.indices, id: \.self) { i in
            Text(incoming.report[i]).font(.footnote).foregroundStyle(.secondary)
          }
          ForEach(reels, id: \.self) { reel in
            NavigationLink {
              ReelChooser(library: sources, choice: $mapping[reel])
            } label: {
              VStack(alignment: .leading) {
                Text([reel, incoming.names[reel]].compactMap { $0 }.joined(separator: " · "))
                  .lineLimit(2)
                Text(mapping[reel].flatMap { sources[$0]?.name } ?? "Choose source")
                  .font(.caption).foregroundStyle(.secondary).lineLimit(1)
              }
            }
          }
          Button("Add sequence", systemImage: "plus.circle") {
            do {
              try incoming.add(
                to: studio, mapping: mapping,
                title: title.trimmingCharacters(in: .whitespacesAndNewlines))
              self.incoming = nil
              issue = ""
              added = true
            } catch { issue = error.localizedDescription }
          }.disabled(
            reels.contains(where: { mapping[$0] == nil })
              || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } header: {
          Text("Confirm source files")
        }
      }
    }.formStyle(.grouped).navigationTitle("Timeline exchange")
      .task(id: "\(studio.revision)-\(layer)") {
        draft = nil
        exportIssue = ""
        let snapshot = studio.snapshotForSaving()
        let index = layer
        do {
          let result = try await Task.detached(priority: .userInitiated) {
            try DeliveryEDL.export(snapshot, layer: index)
          }.value
          if !Task.isCancelled { draft = result }
        } catch {
          if !Task.isCancelled { exportIssue = error.localizedDescription }
        }
      }
      .fileExporter(
        isPresented: $exporting, document: doc, contentType: EDLDocument.type,
        defaultFilename: "Timeline.edl"
      ) { result in
        if case .failure(let error) = result { issue = error.localizedDescription }
      }
      .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
        Task {
          incoming = nil
          issue = ""
          added = false
          do {
            let edl = try await DeliveryEDL.read(result.get(), rate: studio.rate)
            mapping = edl.matches(studio.library)
            incoming = edl
          } catch { issue = error.localizedDescription }
        }
      }
  }
}

private struct ReelChooser: View {
  let library: [Int: MediaSource]
  @Binding var choice: Int?
  @State private var search = ""
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    List {
      ForEach(library.keys.sorted(), id: \.self) { key in
        if let source = library[key],
          search.isEmpty || source.name.localizedStandardContains(search)
        {
          Button {
            choice = key
            dismiss()
          } label: {
            HStack {
              VStack(alignment: .leading) {
                Text(source.name)
                Text(source.url.deletingLastPathComponent().lastPathComponent)
                  .font(.caption).foregroundStyle(.secondary)
              }
              Spacer()
              if choice == key { Image(systemName: "checkmark") }
            }
          }.disabled(source.isOffline)
        }
      }
    }.searchable(text: $search).navigationTitle("Choose source")
  }
}
