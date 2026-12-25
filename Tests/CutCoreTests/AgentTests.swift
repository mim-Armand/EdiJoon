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
    let request = Proposal(revision: 0, clipID: 2, action: action, value: value)
    #expect(!request.valid(for: studio))
  }
  #expect(!Proposal(revision: 0, clipID: 99, action: .remove, value: 0).valid(for: studio))
  #expect(studio.revision == 0)
}

@Test @MainActor func snapshotAndActionParity() throws {
  for action in Proposal.Action.allCases {
    let studio = Studio()
    let info = try #require(
      JSONSerialization.jsonObject(with: Data(studio.snapshot.utf8)) as? [String: Any])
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
