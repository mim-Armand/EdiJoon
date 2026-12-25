import SwiftUI

struct Proposal: Codable, Equatable {
  enum Action: String, Codable, CaseIterable { case trim, split, volume, move, remove }
  let projectID: UUID
  let revision: UInt64
  let clipID: Int
  let action: Action
  /// Frames to trim, split offset, linear gain or move direction. A move with
  /// a layer instead uses the absolute project frame at the clip's left edge.
  let value: Double
  var layer: Int? = nil
  func valid(for studio: Studio) -> Bool {
    guard projectID == studio.projectID, revision == studio.revision,
      let index = studio.clips.firstIndex(where: { $0.id == clipID }),
      value.isFinite, layer == nil || action == .move
    else { return false }
    let clip = studio.clips[index]
    switch action {
    case .trim, .split:
      return value >= 1 && value.rounded() == value && value < Double(clip.frames)
    case .volume: return (0...2).contains(value) && value != clip.gain
    case .move:
      if let layer {
        guard let position = Int(exactly: value) else { return false }
        return studio.canPlace(id: clipID, layer: layer, at: position)
      }
      guard abs(value) == 1 else { return false }
      if studio.independent {
        return studio.nudgeTarget(index: index, direction: Int(value)) != nil
      }
      return studio.clips.indices.contains(index + Int(value))
    case .remove: return studio.clips.count > 1 && value == 0
    }
  }
  var change: String { description(independent: false) }
  func description(independent: Bool) -> String {
    switch action {
    case .trim: "Trim \(value.formatted()) frames from the end"
    case .split: "Split \(value.formatted()) frames into the shot"
    case .volume: "Set gain to \(value.formatted(.percent))"
    case .move:
      if let layer {
        "Move to \(layer == 0 ? "V1" : "V2") at project frame \(value.formatted())"
      } else if independent {
        value < 0 ? "Nudge one frame earlier" : "Nudge one frame later"
      } else {
        value < 0 ? "Move one shot earlier" : "Move one shot later"
      }
    case .remove:
      independent ? "Remove shot and keep other shots in place" : "Remove shot and close the gap"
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
    case .trim: studio.trim(value / Studio.fps)
    case .split:
      studio.seek(studio.start(i) + value / Studio.fps, preferring: i)
      studio.split()
    case .volume: studio.volume(value)
    case .move:
      if let layer {
        _ = studio.place(id: clipID, layer: layer, at: Int(value))
      } else {
        studio.move(Int(value))
      }
    case .remove: studio.remove()
    }
    if studio.revision != revision {
      studio.announce("Applied to the timeline • Undo available")
    } else {
      studio.announce("The requested edit could not be applied")
    }
  }
}
extension Studio {
  func plan(_ action: Proposal.Action) -> Proposal {
    // Clip IDs start at 1. A gap has no implicit target for a local suggestion.
    guard hasSelection else {
      return Proposal(projectID: projectID, revision: revision, clipID: 0, action: action, value: 0)
    }
    let n: Double
    var destination: Int?
    switch action {
    case .trim: n = Double(min(24, clip.frames - 1))
    case .split: n = Double(clip.frames / 2)
    case .volume: n = clip.gain == 0.65 ? 1 : 0.65
    case .move:
      if independent && canPlace(id: clip.id, layer: 1 - clip.layer, at: clip.position) {
        destination = 1 - clip.layer
        n = Double(clip.position)
      } else if independent {
        n = nudgeTarget(index: selected, direction: -1) == nil ? 1 : -1
      } else {
        n = selected == 0 ? 1 : -1
      }
    case .remove: n = 0
    }
    return Proposal(
      projectID: projectID, revision: revision, clipID: clip.id, action: action, value: n,
      layer: destination)
  }
  var snapshot: String {
    let items: [[String: Any]] = clips.map {
      var item: [String: Any] = [
        "id": $0.id, "source": $0.art, "name": $0.title,
        "in": Int(($0.sourceStart * Self.fps).rounded()), "frames": $0.frames, "gain": $0.gain,
      ]
      if independent {
        item["position"] = $0.position
        item["layer"] = $0.layer
      }
      return item
    }
    var obj: [String: Any] = [
      "projectID": projectID.uuidString, "revision": revision, "fps": Self.fps, "clips": items,
      "playhead": playheadFrame,
      "actions": Proposal.Action.allCases.map(\.rawValue),
    ]
    if hasSelection { obj["selected"] = clip.id } else { obj["selected"] = NSNull() }
    if independent {
      obj["move"] = """
        Include layer (0 = V1, 1 = V2) and set value to the absolute start frame. \
        V2 covers V1. Clips on the same layer cannot overlap. \
        Omit layer and use -1 or 1 to nudge one frame.
        """
    }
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
    let targetIndex = studio.clips.firstIndex { $0.id == item.clipID }
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        HStack {
          Image(systemName: "sparkles").foregroundStyle(Color.ice)
          Text("Joon").font(.title2.bold())
          Spacer()
          Text("Revision \(studio.revision)").foregroundStyle(.secondary)
          IconKey("xmark", "Close") { dismiss() }
        }
        if let index = targetIndex {
          let target = studio.clips[index]
          Group {
            if studio.motion {
              MotionFrame(
                art: target.art,
                frame: Int((target.sourceStart * Studio.fps).rounded()) + target.frames / 2)
            } else {
              Shot(target.art)
            }
          }.frame(height: 144).clipShape(.rect(cornerRadius: 16))
          VStack(alignment: .leading, spacing: 4) {
            Text(target.title).font(.title.bold())
            let label = studio.independent ? "V\(target.layer + 1)" : "Shot \(index + 1)"
            let start = studio.start(index)
            Text("\(label)  ·  \(stamp(start)) – \(stamp(start + target.duration))")
              .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
          }
          Text(item.description(independent: studio.independent)).font(.headline)
          if studio.hasSelection {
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
          }
          HStack {
            Pill("Apply", "checkmark") {
              item.apply(to: studio)
              dismiss()
            }.disabled(!item.valid(for: studio) || error != nil)
            Pill("Discard", bg: .primary.opacity(0.12), ink: .primary) { dismiss() }
          }
        } else {
          if studio.hasSelection {
            Text("The proposed shot is no longer on the timeline.")
          } else {
            Text(
              "The playhead is in a gap. Select a shot for quick edits or paste a proposal below.")
          }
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
              error =
                "Invalid edit, different project or stale revision. Share the current timeline and try again."
              return
            }
            pending = value
            error = nil
          }
        }
        if let error {
          Text(error).foregroundStyle(.orange)
          Button("Return to local suggestion") {
            pending = nil
            self.error = nil
          }
        }
        if targetIndex != nil {
          Text("Example response").font(.caption).foregroundStyle(.secondary)
          Text(String(decoding: try! JSONEncoder().encode(item), as: UTF8.self)).font(
            .system(size: 12, design: .monospaced)
          ).textSelection(.enabled)
        }
      }.padding(24)
    }.background(Color.night).environment(\.colorScheme, .dark)
      #if os(macOS)
        .frame(width: 490, height: 650)
      #endif
  }
}
