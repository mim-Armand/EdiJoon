import Foundation
import Testing

@testable import StudioApp

@Test @MainActor func proposalCommitsAgainstOriginalShotOnce() throws {
  let studio = Studio()
  let sample = studio.plan(.trim)
  let request = try JSONDecoder().decode(Proposal.self, from: JSONEncoder().encode(sample))
  studio.select(3)
  #expect(request.valid(for: studio))
  request.apply(to: studio)
  #expect(studio.clip.id == sample.clipID)
  #expect(studio.clip.duration == 4.2)
  #expect(!request.valid(for: studio))
  request.apply(to: studio)
  #expect(studio.revision == 1)
  studio.undo()
  #expect(studio.duration == 30 && !request.valid(for: studio))
}

@Test @MainActor func rejectsInvalidAgentData() {
  let studio = Studio()
  for (action, value) in [
    (Proposal.Action.move, 2.0), (.move, -1.5), (.trim, 0), (.split, 150),
    (.volume, .infinity), (.volume, -1), (.remove, 3),
  ] {
    let request = Proposal(
      projectID: studio.projectID, revision: 0, clipID: 2, action: action, value: value)
    #expect(!request.valid(for: studio))
  }
  let missing = Proposal(
    projectID: studio.projectID, revision: 0, clipID: 99, action: .remove, value: 0)
  #expect(!missing.valid(for: studio))
  #expect(studio.revision == 0)
}

@Test @MainActor func snapshotAndActionParity() throws {
  for action in Proposal.Action.allCases {
    let studio = Studio()
    let info = try #require(
      JSONSerialization.jsonObject(with: Data(studio.snapshot.utf8)) as? [String: Any])
    #expect(info["projectID"] as? String == studio.projectID.uuidString)
    #expect(info["selected"] as? Int == studio.clip.id)
    #expect((info["clips"] as? [[String: Any]])?.count == 6)
    let request = studio.plan(action)
    #expect(request.valid(for: studio))
    request.apply(to: studio)
    #expect(studio.revision == 1)
    studio.undo()
    #expect(studio.clips == Studio().clips)
  }
}

@Test @MainActor func divergentProjectsRejectEachOthersEdits() {
  let a = Studio()
  let b = Studio()
  a.split()
  b.select(4)
  b.split()
  #expect(a.revision == b.revision && a.clip.id == b.clip.id && a.clip.art != b.clip.art)
  let request = a.plan(.remove)
  #expect(!request.valid(for: b))
  let original = b.clips
  request.apply(to: b)
  #expect(b.clips == original && b.revision == 1)
}

@Test @MainActor func lastFrameSplitAndSnapshotAgree() throws {
  let studio = Studio()
  studio.seek(4.99)
  let info = try #require(
    JSONSerialization.jsonObject(with: Data(studio.snapshot.utf8)) as? [String: Any])
  #expect(info["playhead"] as? Int == 149)
  #expect(info["selected"] as? Int == 1)
  #expect(studio.frameTime == 149.0 / 30)
  studio.split()
  #expect(studio.clips[0].frames == 149 && studio.clip.frames == 1)
  studio.select(1)
  #expect(studio.playheadFrame == 149)
  studio.split()
  #expect(studio.revision == 1)
  studio.seek(5)
  #expect(studio.playheadFrame == 150 && studio.clip.id == 2)
  studio.seek(studio.duration)
  #expect(studio.playheadFrame == 899)
  studio.split()
  #expect(studio.revision == 1)
}

@Test @MainActor func muteRestoresPerClipEvenAfterSplit() {
  let studio = Studio()
  studio.volume(0.65)
  studio.toggleMute()
  studio.select(2)
  studio.volume(1.5)
  studio.toggleMute()
  studio.select(1)
  studio.split()
  studio.toggleMute()
  #expect(studio.clip.gain == 0.65)
  studio.select(1)
  studio.toggleMute()
  #expect(studio.clip.gain == 0.65)
  studio.select(3)
  studio.toggleMute()
  #expect(studio.clip.gain == 1.5)
}
