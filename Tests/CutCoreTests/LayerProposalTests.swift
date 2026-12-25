import Foundation
import Testing

@testable import StudioApp

@Test @MainActor func agentMoveChangesLayersAtAnExactProjectFrame() throws {
  let studio = Studio(motion: true, independent: true)
  let original = studio.clips
  studio.select(0)
  let first = original[0]
  let request = try JSONDecoder().decode(
    Proposal.self, from: JSONEncoder().encode(studio.plan(.move)))
  #expect(request.layer == 0)
  #expect(request.value == 0)
  #expect(request.valid(for: studio))
  studio.select(4)
  request.apply(to: studio)
  let snapshot = try #require(
    JSONSerialization.jsonObject(with: Data(studio.snapshot.utf8)) as? [String: Any])
  let clips = try #require(snapshot["clips"] as? [[String: Any]])
  let item = try #require(clips.first { $0["id"] as? Int == first.id })
  #expect(item["layer"] as? Int == 0)
  #expect(item["position"] as? Int == 0)
  #expect(studio.revision == 1)
  #expect(!request.valid(for: studio))
  studio.undo()
  #expect(studio.clips == original)
}

@Test @MainActor func agentPlacementRejectsInvalidAndOccupiedRanges() {
  let studio = Studio(motion: true, independent: true)
  let first = studio.clips[0]
  func request(_ position: Double, layer: Int, action: Proposal.Action = .move) -> Proposal {
    Proposal(
      projectID: studio.projectID, revision: studio.revision, clipID: first.id,
      action: action, value: position, layer: layer)
  }
  for bad in [
    request(0, layer: -1), request(0, layer: 2), request(0, layer: first.layer),
    request(-1, layer: 0), request(0.5, layer: 0), request(.infinity, layer: 0),
    request(Double.greatestFiniteMagnitude, layer: 0), request(1e13, layer: 0),
    request(86_400 * Studio.fps - Double(first.frames) + 1, layer: 0),
    request(1, layer: 0),  // One frame of collision with the second clip on V1.
    request(1, layer: 0, action: .split),
  ] {
    #expect(!bad.valid(for: studio))
    bad.apply(to: studio)
  }
  #expect(studio.revision == 0)
  let legacy = Studio()
  let incompatible = Proposal(
    projectID: legacy.projectID, revision: 0, clipID: legacy.clip.id,
    action: .move, value: 1, layer: 1)
  #expect(!incompatible.valid(for: legacy))
}

@Test @MainActor func agentSnapshotDistinguishesAGapFromASelectedClip() throws {
  let studio = Studio(motion: true, independent: true)
  let first = studio.clips[0]
  #expect(studio.place(id: first.id, layer: first.layer, at: 10))
  studio.seek(0)
  #expect(!studio.hasSelection)
  let snapshot = try #require(
    JSONSerialization.jsonObject(with: Data(studio.snapshot.utf8)) as? [String: Any])
  #expect(snapshot["selected"] is NSNull)
  for kind in Proposal.Action.allCases {
    #expect(!studio.plan(kind).valid(for: studio))
  }
  // An agent can still propose an explicit edit to put the first clip back.
  let move = Proposal(
    projectID: studio.projectID, revision: studio.revision, clipID: first.id,
    action: .move, value: 0, layer: first.layer)
  #expect(move.valid(for: studio))
  move.apply(to: studio)
  #expect(studio.clip == first)
}

@Test @MainActor func agentSplitTargetsCoveredShotByID() throws {
  let studio = Studio(motion: true, independent: true)
  let top = studio.clips[0]
  let base = studio.clips[1]
  // Completely cover the first 105 frames of the lower shot.
  let move = Proposal(
    projectID: studio.projectID, revision: studio.revision, clipID: top.id,
    action: .move, value: Double(base.position), layer: top.layer)
  #expect(move.valid(for: studio))
  move.apply(to: studio)
  let split = Proposal(
    projectID: studio.projectID, revision: studio.revision, clipID: base.id,
    action: .split, value: 45)
  split.apply(to: studio)
  let lower = try #require(studio.clips.first { $0.id == base.id })
  let upper = try #require(studio.clips.first { $0.id == top.id })
  #expect(lower.frames == 45)
  #expect(upper.frames == top.frames)
  #expect(upper.position == base.position)
  #expect(studio.revision == 2)
}

@Test @MainActor func relativeAgentMoveNudgesOneFrameOnTheSameLayer() {
  let studio = Studio(motion: true, independent: true)
  let first = studio.clips[0]
  for direction in [-1.0, 1.0] {
    let nudge = Proposal(
      projectID: studio.projectID, revision: 0, clipID: first.id,
      action: .move, value: direction)
    #expect(nudge.valid(for: studio) == (direction == 1))
    if direction == 1 { nudge.apply(to: studio) }
  }
  #expect(studio.clips.first { $0.id == first.id }?.position == 1)
  #expect(studio.clips.first { $0.id == first.id }?.layer == first.layer)
}
