import CutCore
import Testing

private func makeTimeline(layered: Bool = true) throws -> OpaquePointer {
  let clips = (1...3).map {
    EJSegment(id: UInt64($0), source: Int32($0), sourceFrames: 180, start: 5, frames: 30, gain: 1)
  }
  let cut = clips.withUnsafeBufferPointer {
    layered ? EJCutCreateLayered($0.baseAddress!, $0.count) : EJCutCreate($0.baseAddress!, $0.count)
  }
  return try #require(cut)
}

private func positions(_ cut: OpaquePointer) -> [Int64] {
  (0..<EJCutCount(cut)).map { EJCutPosition(cut, $0) }
}

private func layers(_ cut: OpaquePointer) -> [Int32] {
  (0..<EJCutCount(cut)).map { EJCutLayer(cut, $0) }
}

@Test func movingBetweenLayersAllowsOverlapAndRestoresBothCoordinates() throws {
  let cut = try makeTimeline()
  defer { EJCutDestroy(cut) }
  #expect(positions(cut) == [0, 30, 60])
  #expect(layers(cut) == [1, 0, 1])
  #expect(EJCutPlace(cut, 0, 2, 1, 30))  // touches both neighbors
  #expect(EJCutPlace(cut, 1, 3, 0, 15))  // underneath both neighbors
  #expect(positions(cut) == [0, 30, 15])
  #expect(layers(cut) == [1, 1, 0])
  #expect(EJCutFrames(cut) == 60)
  var moved = EJSegment()
  let didRead = EJCutRead(cut, 2, &moved)
  #expect(didRead)
  #expect(moved.id == 3 && moved.start == 5 && moved.frames == 30)
  #expect(EJCutUndo(cut, 2))
  #expect(positions(cut) == [0, 30, 60])
  #expect(layers(cut) == [1, 1, 1])
  #expect(EJCutFrames(cut) == 90)
  #expect(EJCutRedo(cut, 3))
  #expect(positions(cut) == [0, 30, 15])
  #expect(layers(cut) == [1, 1, 0])
}

@Test func editingAnOverlapPreservesGapsAndSplitPlacement() throws {
  let cut = try makeTimeline()
  defer { EJCutDestroy(cut) }
  #expect(EJCutPlace(cut, 0, 2, 0, 11))
  #expect(EJCutSplit(cut, 1, 2, 7))
  #expect(layers(cut) == [1, 0, 0, 1])
  #expect(positions(cut) == [0, 11, 18, 60])
  var tail = EJSegment()
  let didRead = EJCutRead(cut, 2, &tail)
  #expect(didRead)
  #expect(tail.start == 12 && tail.frames == 23)
  #expect(!EJCutTrim(cut, 2, 2, 5, 8))  // would overlap the tail
  #expect(EJCutTrim(cut, 2, 2, 7, 3))
  #expect(EJCutRemove(cut, 3, 1))
  #expect(positions(cut) == [11, 18, 60])
  #expect(EJCutFrames(cut) == 90)
  #expect(EJCutRemove(cut, 4, 3))
  #expect(EJCutFrames(cut) == 41)
}

@Test func rejectedPlacementLeavesRevisionAndRedoIntact() throws {
  let cut = try makeTimeline()
  defer { EJCutDestroy(cut) }
  #expect(EJCutPlace(cut, 0, 2, 0, Int64.max - 30))
  #expect(EJCutFrames(cut) == Int64.max)
  #expect(!EJCutTrim(cut, 1, 2, 5, 31))
  #expect(EJCutUndo(cut, 1))
  #expect(!EJCutPlace(cut, 0, 2, 0, 1))
  #expect(!EJCutPlace(cut, 2, 2, 0, 30))
  #expect(!EJCutPlace(cut, 2, 2, 1, 29))
  #expect(!EJCutPlace(cut, 2, 2, 1, 31))
  #expect(!EJCutPlace(cut, 2, 42, 0, 20))
  #expect(!EJCutPlace(cut, 2, 2, -1, 0))
  #expect(!EJCutPlace(cut, 2, 2, 2, 0))
  #expect(!EJCutPlace(cut, 2, 2, 0, -1))
  #expect(!EJCutPlace(cut, 2, 2, 0, Int64.max - 29))
  #expect(!EJCutMove(cut, 2, 1, 2))
  #expect(EJCutPosition(cut, -1) == -1 && EJCutLayer(cut, 3) == -1)
  #expect(EJCutRevision(cut) == 2)
  #expect(EJCutCanRedo(cut))
  #expect(positions(cut) == [0, 30, 60])
  #expect(layers(cut) == [1, 0, 1])
}

@Test func sequentialCutsStillRippleAndRejectLayerPlacement() throws {
  let cut = try makeTimeline(layered: false)
  defer { EJCutDestroy(cut) }
  #expect(!EJCutPlace(cut, 0, 2, 1, 2))
  #expect(EJCutTrim(cut, 0, 1, 5, 15))
  #expect(positions(cut) == [0, 15, 45])
  #expect(EJCutMove(cut, 1, 1, 1))
  #expect(positions(cut) == [0, 30, 45])
  #expect(layers(cut) == [0, 0, 0])
  #expect(EJCutFrames(cut) == 75)
}

@Test func layeredCutsCannotLoseTheirLastShot() throws {
  let cut = try makeTimeline()
  defer { EJCutDestroy(cut) }
  #expect(EJCutRemove(cut, 0, 1))
  #expect(EJCutRemove(cut, 1, 2))
  #expect(!EJCutRemove(cut, 2, 3))
  #expect(EJCutCount(cut) == 1)
  #expect(EJCutPosition(cut, 0) == 60)
  #expect(EJCutRevision(cut) == 2)
}
