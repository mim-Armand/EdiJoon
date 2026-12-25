import SwiftUI

struct Proposal: Codable, Equatable {
  enum Action: String, Codable, CaseIterable { case trim, split, volume, move, remove }
  let revision: UInt64
  let clipID: Int
  let action: Action
  /// Frames to cut from the tail, split offset in frames, linear gain, or direction.
  let value: Double
  func valid(for studio: Studio) -> Bool {
    guard revision == studio.revision, let clip = studio.clips.first(where: { $0.id == clipID }),
      value.isFinite
    else { return false }
    switch action {
    case .trim, .split:
      return value >= 1 && value.rounded() == value && value < (clip.duration * 30).rounded()
    case .volume: return (0...2).contains(value) && value != clip.gain
    case .move:
      let index = studio.clips.firstIndex(of: clip)!
      return abs(value) == 1 && studio.clips.indices.contains(index + Int(value))
    case .remove: return studio.clips.count > 1 && value == 0
    }
  }
  var change: String {
    switch action {
    case .trim: "Trim \(value.formatted()) frames from the end"
    case .split: "Split at frame \(value.formatted())"
    case .volume: "Set gain to \(value.formatted(.percent))"
    case .move: value < 0 ? "Move one shot earlier" : "Move one shot later"
    case .remove: "Remove shot and close the gap"
    }
  }
  func apply(to studio: Studio) {
    guard valid(for: studio), let i = studio.clips.firstIndex(where: { $0.id == clipID }) else {
      studio.announce("This proposal no longer applies")
      return
    }
    studio.playing = false
    studio.select(i)
    switch action {
    case .trim: studio.trim(value / 30)
    case .split:
      studio.seek(studio.start(i) + value / 30)
      studio.split()
    case .volume: studio.volume(value)
    case .move: studio.move(Int(value))
    case .remove: studio.remove()
    }
    if studio.revision != revision { studio.announce("Applied to the timeline • Undo available") }
  }
}
extension Studio {
  func plan(_ action: Proposal.Action) -> Proposal {
    let n: Double
    switch action {
    case .trim: n = min(24, (clip.duration * 30).rounded() - 1)
    case .split: n = floor(clip.duration * 15)
    case .volume: n = clip.gain == 0.65 ? 1 : 0.65
    case .move: n = selected == 0 ? 1 : -1
    case .remove: n = 0
    }
    return Proposal(revision: revision, clipID: clip.id, action: action, value: n)
  }
  var snapshot: String {
    let items: [[String: Any]] = clips.map {
      [
        "id": $0.id, "source": $0.art, "name": $0.title, "in": Int(($0.sourceStart * 30).rounded()),
        "frames": Int(($0.duration * 30).rounded()), "gain": $0.gain,
      ]
    }
    let obj: [String: Any] = [
      "revision": revision, "fps": 30, "clips": items, "selected": clip.id,
      "playhead": Int((time * 30).rounded()), "actions": Proposal.Action.allCases.map(\.rawValue),
    ]
    return String(
      decoding: try! JSONSerialization.data(
        withJSONObject: obj, options: [.sortedKeys, .prettyPrinted]), as: UTF8.self)
  }
}
struct AgentReview: View {
  @ObservedObject var studio: Studio
  @State private var pending: Proposal?
  @State private var error: String?
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    let item = pending ?? studio.plan(.trim)
    let target = studio.clips.first { $0.id == item.clipID } ?? studio.clip
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        HStack {
          Image(systemName: "sparkles").foregroundStyle(Color.ice)
          Text("Joon").font(.title2.bold())
          Spacer()
          Text("Revision \(studio.revision)").foregroundStyle(.secondary)
          IconKey("xmark", "Close") { dismiss() }
        }
        Shot(target.art).frame(height: 144).clipShape(.rect(cornerRadius: 16))
        Text(target.title).font(.title.bold())
        Text(item.change).font(.headline)
        HStack {
          ForEach(Proposal.Action.allCases, id: \.self) { kind in
            Button(kind.rawValue.capitalized) {
              pending = studio.plan(kind)
              error = nil
            }
            .buttonStyle(.plain).font(.system(size: 13, weight: .medium))
            .foregroundStyle(kind == item.action ? Color.ice : .primary).frame(
              maxWidth: .infinity, minHeight: 36)
          }
        }.background(.primary.opacity(0.08), in: .capsule)
        HStack {
          Pill("Apply", "checkmark") {
            item.apply(to: studio)
            dismiss()
          }.disabled(!item.valid(for: studio) || error != nil)
          Pill("Discard", bg: .primary.opacity(0.12), ink: .primary) { dismiss() }
        }
        Divider()
        Text("Agent handoff").font(.headline)
        Text(
          "These quick edits run locally. Share the timeline as JSON with your agent and paste its proposed edit here for review."
        ).font(.callout).foregroundStyle(.secondary)
        HStack {
          ShareLink(item: studio.snapshot) {
            Label("Share timeline", systemImage: "square.and.arrow.up")
          }.buttonStyle(.bordered)
          PasteButton(payloadType: String.self) { strings in
            guard let text = strings.first,
              let value = try? JSONDecoder().decode(Proposal.self, from: Data(text.utf8)),
              value.valid(for: studio)
            else {
              error = "Invalid edit or stale revision. Share the current timeline and try again."
              return
            }
            pending = value
            error = nil
          }
        }
        if let error { Text(error).foregroundStyle(.orange) }
        Text("Example response").font(.caption).foregroundStyle(.secondary)
        Text(String(decoding: try! JSONEncoder().encode(item), as: UTF8.self)).font(
          .system(size: 12, design: .monospaced)
        ).textSelection(.enabled)
      }.padding(24)
    }.background(Color.night).environment(\.colorScheme, .dark)
      #if os(macOS)
        .frame(width: 490, height: 650)
      #endif
  }
}
