import CutCore
import Testing

private func rangeSource(_ id: UInt64) -> EJSegment {
  EJSegment(id: id, source: 2, sourceFrames: 150, start: 5, frames: 30, gain: 0.75)
}

private func rangeCut(
  _ clips: [EJSegment] = [rangeSource(40), rangeSource(41)], layered: Bool = true
)
  throws -> OpaquePointer
{
  let cut = clips.withUnsafeBufferPointer {
    layered ? EJCutCreateLayered($0.baseAddress!, $0.count) : EJCutCreate($0.baseAddress!, $0.count)
  }
  return try #require(cut)
}

private func part(_ cut: OpaquePointer, _ index: Int) -> EJSegment {
  var segment = EJSegment()
  let valid = EJCutRead(cut, index, &segment)
  #expect(valid)
  return segment
}

private func insert(
  _ cut: OpaquePointer, _ revision: UInt64, _ segment: EJSegment,
  effect: Int32 = 0, layer: Int32 = 1, at position: Int64
) -> Bool {
  var copy = segment
  return EJCutInsert(cut, revision, &copy, effect, layer, position, 1)
}

@Test func deletingMiddleLeavesGapWithoutRippleAndTakesOneUndo() throws {
  let cut = try rangeCut()
  defer { EJCutDestroy(cut) }
  #expect(EJCutDeleteRange(cut, 0, 40, 7, 10))
  #expect(EJCutRevision(cut) == 1 && EJCutCount(cut) == 3)
  let head = part(cut, 0)
  let tail = part(cut, 1)
  #expect(head.id == 40 && head.start == 5 && head.frames == 7)
  #expect(tail.id == 42 && tail.start == 22 && tail.frames == 13)
  #expect(EJCutPosition(cut, 1) == 17 && EJCutLayer(cut, 1) == 1)
  #expect(part(cut, 2).id == 41 && EJCutPosition(cut, 2) == 30)
  #expect(EJCutUndo(cut, 1))
  #expect(EJCutCount(cut) == 2 && part(cut, 0).frames == 30)
  #expect(!EJCutCanUndo(cut))
  #expect(EJCutRedo(cut, 2))
  #expect(part(cut, 1).id == tail.id && EJCutPosition(cut, 1) == 17)
}

@Test func deletingEndpointsKeepsRemainingIdentityAndAtLeastOneClip() throws {
  let cut = try rangeCut()
  defer { EJCutDestroy(cut) }
  #expect(EJCutDeleteRange(cut, 0, 40, 0, 29))
  #expect(part(cut, 0).id == 40 && part(cut, 0).start == 34)
  #expect(EJCutPosition(cut, 0) == 29 && part(cut, 0).frames == 1)
  #expect(EJCutDeleteRange(cut, 1, 41, 1, 29))
  #expect(EJCutFrames(cut) == 31)
  #expect(EJCutDeleteRange(cut, 2, 40, 0, 1))
  #expect(!EJCutDeleteRange(cut, 3, 41, 0, 1))
  #expect(EJCutRevision(cut) == 3 && EJCutCount(cut) == 1)
}

@Test func rangeMoveChecksBothLeftoversAndKeepsSourceAndEffects() throws {
  let cut = try rangeCut()
  defer { EJCutDestroy(cut) }
  #expect(EJCutRangeEffect(cut, 0, 40, 0, 30, 2))
  #expect(!EJCutMoveRange(cut, 1, 40, 7, 10, 1, 6))  // overlaps head
  #expect(!EJCutMoveRange(cut, 1, 40, 7, 10, 1, 8))  // overlaps tail
  #expect(!EJCutMoveRange(cut, 1, 40, 7, 10, 1, 7))  // unchanged
  #expect(!EJCutMoveRange(cut, 1, 40, 7, 10, 0, 21))  // hits another clip
  #expect(EJCutCount(cut) == 2 && EJCutRevision(cut) == 1)
  #expect(EJCutMoveRange(cut, 1, 40, 7, 10, 0, 20))
  #expect(EJCutCount(cut) == 4)
  #expect((0..<4).map { part(cut, $0).id } == [42, 40, 43, 41])
  #expect((0..<4).map { EJCutPosition(cut, $0) } == [0, 20, 17, 30])
  #expect((0..<4).map { EJCutLayer(cut, $0) } == [1, 0, 1, 0])
  #expect((0..<4).map { EJCutEffect(cut, $0) } == [2, 2, 2, 0])
  let moved = part(cut, 1)
  #expect(moved.start == 12 && moved.frames == 10 && moved.gain == 0.75)
  #expect(EJCutUndo(cut, 2))
  #expect(EJCutCount(cut) == 2 && EJCutEffect(cut, 0) == 2)
  #expect(EJCutRedo(cut, 3))
  #expect(EJCutPosition(cut, 1) == 20 && part(cut, 1).id == 40)
}

@Test func rangeEffectsAreIndependentAndSurviveSplitsAndPastes() throws {
  let cut = try rangeCut()
  defer { EJCutDestroy(cut) }
  #expect(EJCutRangeGain(cut, 0, 40, 10, 4, 0))
  #expect((0..<3).map { part(cut, $0).gain } == [0.75, 0, 0.75])
  #expect(EJCutRangeEffect(cut, 1, 40, 0, 4, 4))
  #expect(EJCutCount(cut) == 4)
  #expect((0..<3).map { EJCutEffect(cut, $0) } == [0, 4, 0])
  let segment = part(cut, 1)
  #expect(segment.start == 15 && segment.gain == 0)
  #expect(EJCutSplit(cut, 2, 40, 1))
  #expect(EJCutEffect(cut, 2) == 4)
  #expect(EJCutRangeEffect(cut, 3, 40, 0, 1, 0))
  #expect(EJCutEffect(cut, 1) == 0 && EJCutEffect(cut, 2) == 4)
  #expect(!insert(cut, 4, segment, effect: 4, at: 29))
  #expect(insert(cut, 4, segment, effect: 4, at: 30))
  let copy = part(cut, 5)
  #expect(copy.id != segment.id && copy.source == segment.source)
  #expect(copy.start == 15 && copy.frames == 4 && copy.gain == 0)
  #expect(EJCutEffect(cut, 5) == 4 && EJCutPosition(cut, 5) == 30)
  #expect(EJCutUndo(cut, 5))
  #expect(EJCutCount(cut) == 5)
  #expect(!insert(cut, 4, segment, at: 30))
  #expect(EJCutCanRedo(cut))
  #expect(insert(cut, 6, segment, at: 30))
  #expect(part(cut, 5).id > copy.id)
  #expect(!EJCutCanRedo(cut))
}

@Test func rejectedRangeEditsPreserveHistoryAndValidateInputs() throws {
  let cut = try rangeCut()
  defer { EJCutDestroy(cut) }
  #expect(EJCutRangeEffect(cut, 0, 40, 1, 1, 1))
  #expect(EJCutUndo(cut, 1))
  #expect(!EJCutDeleteRange(cut, 0, 40, 0, 1))
  #expect(!EJCutDeleteRange(cut, 2, 999, 0, 1))
  #expect(!EJCutDeleteRange(cut, 2, 40, -1, 1))
  #expect(!EJCutDeleteRange(cut, 2, 40, 1, 0))
  #expect(!EJCutDeleteRange(cut, 2, 40, 29, 2))
  #expect(!EJCutDeleteRange(cut, 2, 40, Int64.max, 1))
  #expect(!EJCutDeleteRange(cut, 2, 40, 1, Int64.max))
  #expect(!EJCutMoveRange(cut, 2, 40, 1, 2, -1, 5))
  #expect(!EJCutMoveRange(cut, 2, 40, 1, 2, 2, 5))
  #expect(!EJCutMoveRange(cut, 2, 40, 1, 2, 0, -1))
  #expect(!EJCutMoveRange(cut, 2, 40, 1, 2, 0, Int64.max - 1))
  #expect(!EJCutRangeGain(cut, 2, 40, 1, 1, 0.75))
  #expect(!EJCutRangeGain(cut, 2, 40, 1, 1, .nan))
  #expect(!EJCutRangeGain(cut, 2, 40, 1, 1, 2.1))
  #expect(!EJCutRangeEffect(cut, 2, 40, 1, 1, 0))
  #expect(!EJCutRangeEffect(cut, 2, 40, 1, 1, -1))
  #expect(!EJCutRangeEffect(cut, 2, 40, 1, 1, 5))
  #expect(EJCutEffect(cut, -1) == -1 && EJCutEffect(cut, 2) == -1)
  var bad = rangeSource(40)
  #expect(!insert(cut, 2, bad, layer: 2, at: 90))
  #expect(!insert(cut, 2, bad, effect: 5, at: 90))
  #expect(!insert(cut, 2, bad, at: Int64.max))
  bad.start = 121
  #expect(!insert(cut, 2, bad, at: 90))
  bad.start = 0
  bad.gain = .infinity
  #expect(!insert(cut, 2, bad, at: 90))
  #expect(EJCutRevision(cut) == 2 && EJCutCount(cut) == 2)
  #expect(EJCutRedo(cut, 2))
  #expect(EJCutEffect(cut, 1) == 1 && part(cut, 1).frames == 1)
}

@Test func rangeEditsHandleExhaustedIDsAndCapacityWithoutPartialSplits() throws {
  let almost = UInt64.max - 1
  let cut = try rangeCut([rangeSource(almost)])
  defer { EJCutDestroy(cut) }
  #expect(!EJCutRangeEffect(cut, 0, almost, 1, 1, 3))
  #expect(EJCutRangeEffect(cut, 0, almost, 0, 1, 3))
  #expect(part(cut, 1).id == UInt64.max)
  #expect(!EJCutDeleteRange(cut, 1, UInt64.max, 1, 1))
  #expect(!insert(cut, 1, rangeSource(1), at: 30))
  #expect(EJCutRangeGain(cut, 1, almost, 0, 1, 1.2))
  let full = try rangeCut((1...4096).map { rangeSource(UInt64($0)) })
  defer { EJCutDestroy(full) }
  #expect(!EJCutDeleteRange(full, 0, 1, 1, 1))
  #expect(!EJCutMoveRange(full, 0, 1, 0, 1, 0, 0))
  #expect(!insert(full, 0, rangeSource(1), at: 123_000))
  #expect(EJCutDeleteRange(full, 0, 1, 0, 1))
  #expect(EJCutCount(full) == 4096)
}

@Test func rangeEditsOnlyApplyToLayeredProjects() throws {
  let cut = try rangeCut(layered: false)
  defer { EJCutDestroy(cut) }
  #expect(!EJCutDeleteRange(cut, 0, 40, 1, 3))
  #expect(!EJCutRangeEffect(cut, 0, 40, 1, 3, 2))
  #expect(!EJCutRangeGain(cut, 0, 40, 1, 3, 0))
  #expect(!EJCutMoveRange(cut, 0, 40, 1, 3, 0, 120))
  #expect(!insert(cut, 0, rangeSource(10), at: 120))
  #expect(!EJCutCanUndo(cut))
}
