import CutCore
import Testing

private func segment(_ id: UInt64, frames: Int64 = 150) -> EJSegment {
  EJSegment(id: id, source: Int32(id), sourceFrames: 180, start: 5, frames: frames, gain: 1)
}

private func sequence(_ clips: [EJSegment] = [segment(1), segment(2), segment(3)]) throws
  -> OpaquePointer
{
  let cut = clips.withUnsafeBufferPointer { EJCutCreate($0.baseAddress!, $0.count) }
  return try #require(cut)
}

private func read(_ cut: OpaquePointer, _ index: Int) -> EJSegment {
  var result = EJSegment()
  let valid = EJCutRead(cut, index, &result)
  #expect(valid)
  return result
}

@Test func trimAndSplitPreserveSourcePositionsAndGain() throws {
  let cut = try sequence()
  defer { EJCutDestroy(cut) }
  #expect(EJCutGain(cut, 0, 2, 0.65))
  #expect(EJCutTrim(cut, 1, 2, 10, 130))
  #expect(EJCutSplit(cut, 2, 2, 40))
  #expect(EJCutCount(cut) == 4)
  #expect(EJCutFrames(cut) == 430)
  let left = read(cut, 1)
  let right = read(cut, 2)
  #expect(left.frames == 40 && left.start == 10)
  #expect(right.frames == 90 && right.start == 50)
  #expect(right.source == left.source && right.id != left.id)
  #expect(left.gain == 0.65 && right.gain == 0.65)
  #expect(EJCutUndo(cut, 3))
  #expect(read(cut, 1).frames == 130)
  #expect(EJCutRedo(cut, 4))
  #expect(read(cut, 2).id == right.id)
}

@Test func staleProposalsStayInvalidAcrossHistory() throws {
  let cut = try sequence()
  defer { EJCutDestroy(cut) }
  #expect(EJCutSplit(cut, 0, 1, 75))
  let removedID = read(cut, 1).id
  #expect(!EJCutUndo(cut, 0))
  #expect(EJCutUndo(cut, 1))
  #expect(!EJCutRemove(cut, 0, 1))
  #expect(!EJCutGain(cut, 1, 1, 0))
  #expect(!EJCutMove(cut, 1, 1, 2))
  #expect(!EJCutTrim(cut, 0, 1, 0, 100))
  #expect(!EJCutSplit(cut, 0, 1, 70))
  #expect(!EJCutRedo(cut, 1))
  #expect(EJCutRevision(cut) == 2)
  #expect(EJCutCanRedo(cut))
  #expect(EJCutSplit(cut, 2, 1, 70))
  #expect(read(cut, 1).id != removedID)
  #expect(!EJCutCanRedo(cut))
}

@Test func moveAndDeleteKeepOneClip() throws {
  let cut = try sequence()
  defer { EJCutDestroy(cut) }
  #expect(EJCutMove(cut, 0, 1, 2))
  #expect(read(cut, 0).id == 2)
  #expect(read(cut, 2).id == 1)
  #expect(EJCutMove(cut, 1, 3, 0))
  #expect(read(cut, 0).id == 3)
  #expect(EJCutRemove(cut, 2, 3))
  #expect(EJCutRemove(cut, 3, 1))
  #expect(!EJCutRemove(cut, 4, 2))
  #expect(EJCutFrames(cut) == 150)
  #expect(EJCutUndo(cut, 4))
  #expect(EJCutCount(cut) == 2)
}

@Test func invalidRangesAndNoOpsAreAtomic() throws {
  let cut = try sequence()
  defer { EJCutDestroy(cut) }
  #expect(!EJCutTrim(cut, 0, 1, -1, 90))
  #expect(!EJCutTrim(cut, 0, 1, Int64.max, 1))
  #expect(!EJCutTrim(cut, 0, 1, 6, 175))
  #expect(!EJCutTrim(cut, 0, 1, 5, 150))
  #expect(!EJCutMove(cut, 0, 1, 3))
  #expect(!EJCutMove(cut, 0, 1, -1))
  #expect(!EJCutSplit(cut, 0, 1, 0))
  #expect(!EJCutSplit(cut, 0, 1, 150))
  #expect(!EJCutGain(cut, 0, 1, .nan))
  #expect(!EJCutGain(cut, 0, 2, 2.1))
  #expect(!EJCutGain(cut, 0, 3, 1))
  #expect(!EJCutGain(cut, 0, 999, 0))
  #expect(EJCutFrames(cut) == 450)
  #expect(!EJCutCanUndo(cut))
  #expect(EJCutRevision(cut) == 0)
}

@Test func rejectsInvalidStartingSequences() {
  for candidates in [
    [segment(1), segment(1)], [segment(2, frames: 0)], [segment(1, frames: Int64.max), segment(2)],
  ] {
    let cut = candidates.withUnsafeBufferPointer { EJCutCreate($0.baseAddress!, $0.count) }
    #expect(cut == nil)
    if let cut { EJCutDestroy(cut) }
  }
}

@Test func displayHeightsAreDeterministicAndBounded() {
  func bins(_ seed: UInt32) -> [Float] {
    var heights = [Float](repeating: 0, count: 256)
    heights.withUnsafeMutableBufferPointer { EJCutDisplayBins(seed, $0.baseAddress!, $0.count) }
    return heights
  }
  let first = bins(101)
  #expect(first == bins(101))
  #expect(first != bins(102))
  #expect(first.allSatisfy { (0...1).contains($0) })
}
