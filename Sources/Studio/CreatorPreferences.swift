import AVFoundation
import SwiftUI

struct EditorKeys {
  static let defaults = "bmkt"
  static let choices = Array("abcdeghjkmnqrtuvxyz")
  static let names = [
    "Split at playhead", "Move clips", "Toggle priority frame", "Trim, roll and fade",
  ]
  let letters: [Character]
  init(_ encoded: String) {
    let chars = Array(encoded)
    letters =
      chars.count == Self.names.count && Set(chars).count == chars.count
        && chars.allSatisfy(Self.choices.contains) ? chars : Array(Self.defaults)
  }
  subscript(i: Int) -> KeyEquivalent { KeyEquivalent(letters[i]) }
  func assigning(_ key: Character, to index: Int) -> String {
    var next = letters
    if let other = next.firstIndex(of: key) {
      next.swapAt(index, other)
    } else if Self.choices.contains(key) {
      next[index] = key
    }
    return String(next)
  }
}

struct SavedLayout: Codable, Identifiable {
  var id = UUID()
  let title: String
  let scale: Double
  let share: Double
  let large: Bool
  static func read(_ data: Data) -> [Self] {
    guard let result = try? JSONDecoder().decode([Self].self, from: data), result.count <= 20,
      Set(result.map(\.id)).count == result.count
    else { return [] }
    return result.filter { (0.8...1.3).contains($0.scale) && (0.25...0.49).contains($0.share) }
  }
}

struct ControlsPanel: View {
  @AppStorage("editor.keys") private var shortcuts = EditorKeys.defaults
  @AppStorage("editor.largeControls") private var large = false
  @AppStorage("editor.railScale") private var scale = 1.0
  @AppStorage("editor.referenceShare") private var share = 0.37
  @AppStorage("editor.layouts") private var storage = Data()
  @State private var name = ""
  private var layouts: [SavedLayout] { SavedLayout.read(storage) }
  private var title: String {
    String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
  }
  private var keys: EditorKeys { EditorKeys(shortcuts) }
  var body: some View {
    Form {
      Section {
        GeometryReader { geo in
          VStack(spacing: 5) {
            HStack(spacing: 5) {
              panel("play.rectangle", TimelineDesign.tandem.focus)
              panel("rectangle.split.2x1", .white).frame(width: geo.size.width * share)
            }
            panel("film", .white).frame(height: 45 * scale)
          }
        }.frame(height: 135).accessibilityHidden(true)
        LabeledContent(
          "Reference panel", value: share.formatted(.percent.precision(.fractionLength(0))))
        Slider(value: $share, in: 0.25...0.49, step: 0.01).accessibilityLabel("Reference panel")
        LabeledContent(
          "Timeline height", value: scale.formatted(.percent.precision(.fractionLength(0))))
        Slider(value: $scale, in: 0.8...1.3, step: 0.05).accessibilityLabel("Timeline height")
        Toggle("Larger editing controls", isOn: $large)
        Button("Reset layout") {
          scale = 1
          share = 0.37
          large = false
        }
      } header: {
        Text("Panel sizes")
      } footer: {
        Text(
          "Panel sizes adapt to the space on your screen. Drag with a finger or Pencil and use the stepper for single frames."
        )
      }
      Section("Saved layouts") {
        HStack {
          TextField("Layout name", text: $name)
          Button("Save") {
            let item = SavedLayout(title: title, scale: scale, share: share, large: large)
            save(layouts + [item])
            name = ""
          }.disabled(title.isEmpty || layouts.count >= 20 || layouts.contains { $0.title == title })
        }
        ForEach(layouts) { item in
          HStack {
            Button(item.title) {
              scale = item.scale
              share = item.share
              large = item.large
            }
            Spacer()
            Button("Delete layout", systemImage: "trash", role: .destructive) {
              save(layouts.filter { $0.id != item.id })
            }.labelStyle(.iconOnly)
          }.buttonStyle(.borderless)
        }
      }
      Section {
        ForEach(EditorKeys.names.indices, id: \.self) { i in
          Picker(
            LocalizedStringKey(EditorKeys.names[i]),
            selection: Binding(
              get: { keys.letters[i] }, set: { shortcuts = keys.assigning($0, to: i) })
          ) {
            ForEach(EditorKeys.choices, id: \.self) { key in Text(String(key).uppercased()).tag(key)
            }
          }.pickerStyle(.menu)
        }
        Button("Reset shortcuts") { shortcuts = EditorKeys.defaults }
      } header: {
        Text("Keyboard shortcuts")
      } footer: {
        Text(
          "Choosing a key in use swaps the two shortcuts. Space plays or pauses. Arrow keys step one frame."
        )
      }
    }.formStyle(.grouped).navigationTitle("Controls & layouts")
  }
  private func save(_ items: [SavedLayout]) {
    if let data = try? JSONEncoder().encode(items) { storage = data }
  }
  private func panel(_ symbol: String, _ color: Color) -> some View {
    RoundedRectangle(cornerRadius: 7).fill(color.opacity(0.1)).overlay {
      Image(systemName: symbol).foregroundStyle(color)
    }
  }
}

/// A pair of soft, synthetic swishes, created locally only when the lesson opens.
enum PracticeMedia {
  static func create(at url: URL) async throws -> MediaSource {
    try write(at: url)
    try Task.checkCancellation()
    return try await MediaSource.open(url)
  }
  private static func write(at url: URL) throws {
    let count = 4 * 24000
    // A little-endian mono PCM file. Neither an input device nor an audio
    // session is needed to prepare this lesson.
    var wav = Data()
    func write<T: FixedWidthInteger>(_ n: T) {
      withUnsafeBytes(of: n.littleEndian) { wav.append(contentsOf: $0) }
    }
    wav.reserveCapacity(44 + count * 2)
    wav.append(contentsOf: "RIFF".utf8)
    write(UInt32(36 + count * 2))
    wav.append(contentsOf: "WAVEfmt ".utf8)
    write(UInt32(16))
    write(UInt16(1))
    write(UInt16(1))
    write(UInt32(24000))
    write(UInt32(48000))
    write(UInt16(2))
    write(UInt16(16))
    wav.append(contentsOf: "data".utf8)
    write(UInt32(count * 2))
    var seed: UInt32 = 13
    var value: Float = 0
    for i in 0..<count {
      seed = seed &* 1_664_525 &+ 1_013_904_223
      let noise = Float(seed) / Float(UInt32.max) - 0.5
      let phase = Float(i % 48000) / 48000
      value += (noise - value) * (i < 48000 ? 0.08 : 0.35)
      write(Int16(value * (1 - abs(phase * 2 - 1)) * 21000))
    }
    try wav.write(to: url, options: .atomic)
  }
}

private final class PracticeFile: ObservableObject {
  let url = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
  deinit { try? FileManager.default.removeItem(at: url) }
}

extension StudioTool {
  func matchesTask(_ query: String) -> Bool {
    let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
    if words.isEmpty { return true }
    let commands: [String]
    switch self {
    case .scene:
      commands = ["Group clips", "Ungroup", "Insert", "Overwrite", "Replace", "Export range"]
    case .tracks:
      commands = ["Detach sound", "Relink sound", "Resync sound", "Move to track", "Lock"]
    case .picture: commands = ["Dissolve", "Flip", "Scale", "Blend"]
    case .mixer: commands = ["Mute", "Mix", "Volume", "Track levels"]
    case .project: commands = ["Backups", "Project history", "Restore", "Missing media", "Offline"]
    case .layout: commands = ["Keyboard shortcuts", "Larger editing controls", "Timeline height"]
    case .sequences: commands = ["Rename", "New sequence", "Alternate cut"]
    case .timing: commands = ["Slip", "Slide", "Source timing"]
    case .angles: commands = ["Timecode", "Waveform", "Camera angles", "Sync recordings"]
    case .nests: commands = ["Refresh all uses", "Nested sequences"]
    case .compare: commands = ["Side by side", "Changes", "Match frame"]
    case .imaging:
      commands = [
        "Green screen", "Chroma key", "Blur", "HDR", "HLG", "Waveform", "Vectorscope",
        "RGB parade", "Color management", "Frame blending", "Cube", "Lookup table",
      ]
    case .buses:
      commands = [
        "Dialogue", "Music", "Effects", "Sample timing", "Precision audio", "Queue WAV stems",
        "Audio stems",
      ]
    case .transcript: commands = ["Speech", "Captions", "Room tone"]
    case .selects: commands = ["Selects", "Favorite takes", "Transcript"]
    case .privacy: commands = ["Redaction", "Blur faces", "Mute speech", "Sensitive information"]
    case .feedback: commands = ["Annotations", "Frame notes", "Drawing", "Comments"]
    case .syncFolder:
      commands = ["Shared folder", "Offline", "Collaborate", "Lock", "iCloud", "Proxies"]
    case .masters:
      commands = [
        "Export", "HDR", "HLG", "PNG", "Alpha", "Transparent", "PCM", "CMX 3600",
        "Timeline exchange", "Delivery versions", "Portrait", "Square", "Landscape",
        "Subject tracking",
      ]
    case .external: commands = ["Clean feed", "Monitor", "Extended display"]
    case .batch: commands = ["Batch processing", "Presets"]
    case .audio:
      commands = [
        "Record voiceover", "Master loudness", "Ducking", "Noise reduction", "Hum", "Compression",
        "EQ", "Limiter", "Volume automation",
      ]
    case .color:
      commands = [
        "Exposure", "Contrast", "White balance", "Saturation", "Keyframes", "Rotation", "Opacity",
        "Stabilization", "Horizon", "Speed", "Reverse", "Freeze frame", "Pitch",
      ]
    case .titles:
      commands = ["Transcribe speech", "Speaker", "Language", "Subtitles", "Right to left"]
    case .capture:
      commands = [
        "Camera", "Microphone", "Record screen", "Proxy", "Clear generated files", "Waveforms",
      ]
    case .media:
      commands = [
        "Bins", "Tags", "Favorite", "Rejected", "Match frame", "Find uses", "Source tracks",
        "Channels",
      ]
    case .reference: commands = ["Reference", "Export PNG", "Previous marker", "Next marker"]
    case .delivery: commands = ["Chapters", "Portable", "Retry", "Render", "Export"]
    case .markers: commands = ["Previous edit", "Next edit", "Go to timecode"]
    case .canvas, .home, .guide: commands = []
    }
    let labels = [rawValue, detail] + commands
    return words.allSatisfy { word in
      labels.contains {
        $0.localizedStandardContains(word)
          || NSLocalizedString($0, comment: "").localizedStandardContains(word)
      }
    }
  }
}
struct PracticePanel: View {
  let hasClips: Bool
  @State private var search = ""
  @State private var playingLesson = false
  private var matches: [StudioTool] {
    StudioTool.allCases.filter { item in
      guard item != .guide && item != .home else { return false }
      return item.matchesTask(search)
    }
  }
  var body: some View {
    Form {
      Section {
        if playingLesson {
          PracticeEdit()
        } else {
          Button("Try a first edit", systemImage: "play.circle") { playingLesson = true }
        }
      } header: {
        Text("Practice with sound")
      } footer: {
        Text("Practice uses a separate four-second recording. Your project stays untouched.")
      }
      Section("Find a command") {
        TextField("Search by task", text: $search)
        if matches.isEmpty { Text("No matching tools").foregroundStyle(.secondary) }
        ForEach(matches) { item in
          NavigationLink(value: item) {
            Label {
              VStack(alignment: .leading) {
                Text(LocalizedStringKey(item.rawValue))
                Text(LocalizedStringKey(item.detail)).font(.caption).foregroundStyle(.secondary)
              }
            } icon: {
              Image(systemName: item.icon)
            }
          }.disabled(item.needsClips && !hasClips)
        }
      }
    }.formStyle(.grouped).navigationTitle("Practice & help")
  }
}

private struct PracticeEdit: View {
  @StateObject private var lesson = Studio(motion: true, independent: true, empty: true)
  @StateObject private var file = PracticeFile()
  @State private var step = 0
  @State private var player: AVPlayer?
  @State private var listening = false
  @State private var problem = ""
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if !problem.isEmpty {
        Text(problem)
      } else if lesson.clips.isEmpty {
        ProgressView()
      } else {
        HStack(spacing: 3) {
          ForEach(lesson.clips.indices, id: \.self) { i in
            let clip = lesson.clips[i]
            Canvas { context, size in
              var path = Path()
              let bars = max(1, Int(size.width / 4))
              for i in 0..<bars {
                let t = clip.sourceStart + Double(i) / Double(bars) * clip.duration
                let f = t.truncatingRemainder(dividingBy: 2)
                let half = 1 + (1 - abs(f - 1)) * size.height * (t < 2 ? 0.30 : 0.42)
                let x = (CGFloat(i) + 0.5) * size.width / CGFloat(bars)
                path.move(to: CGPoint(x: x, y: size.height / 2 - half))
                path.addLine(to: CGPoint(x: x, y: size.height / 2 + half))
              }
              context.stroke(path, with: .color(.mint), lineWidth: 2)
            }.padding(.horizontal, 6).background(.mint.opacity(0.1)).opacity(
              clip.gain > 0 ? 1 : 0.28)
          }
        }.frame(height: 66).clipShape(.rect(cornerRadius: 8)).environment(
          \.layoutDirection, .leftToRight)
        Button("Listen from start", systemImage: "speaker.wave.2") {
          if let player {
            player.seek(to: .zero)
            player.play()
          } else {
            listening = true
          }
        }.disabled(listening && player == nil)
        switch step {
        case 0:
          Text("1. Listen for two sounds, then split between them.")
          Button("Split at two seconds") {
            lesson.jump(Int(lesson.rate.fps * 2))
            lesson.split()
            if lesson.clips.count == 2 { step = 1 }
          }
        case 1:
          Text("2. Mute the second clip and listen again.")
          Button("Mute second clip") {
            lesson.select(1)
            lesson.toggleMute()
            step = 2
          }
        case 2:
          Text("3. Undo the mute to bring the sound back.")
          Button("Undo mute") {
            lesson.undo()
            step = 3
          }
        default:
          Label("First edit complete", systemImage: "checkmark.circle")
          Button("Practice again") {
            lesson.undo()
            step = 0
          }
        }
      }
    }.buttonStyle(.bordered).padding(.vertical, 8)
      .task {
        guard lesson.clips.isEmpty else { return }
        do {
          let sample = try await PracticeMedia.create(at: file.url)
          try Task.checkCancellation()
          try lesson.importMedia([sample])
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
      }
      .onChange(of: lesson.revision) {
        listening = false
        player?.pause()
        player = nil
      }
      .task(id: listening) {
        guard listening, !lesson.clips.isEmpty else { return }
        do {
          let item = try await CreatorRender.item(for: lesson.clips, format: nil)
          try Task.checkCancellation()
          #if os(iOS)
            try AVAudioSession.sharedInstance().prepareEditorPlayback()
          #endif
          player = try PreviewOutput.player(for: item)
          player?.play()
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
      }
      .onDisappear {
        listening = false
        player?.pause()
        player = nil
      }
  }
}
