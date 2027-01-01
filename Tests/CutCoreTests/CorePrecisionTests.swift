import CutCore
import Testing

private func placed(
  _ id: UInt64, _ position: Int64, layer: Int32 = 0, start: Int64 = 8, frames: Int64 = 20,
  length: Int64 = 50
) -> EJPlacement {
  EJPlacement(
    segment: EJSegment(
      id: id, source: 0, sourceFrames: length, start: start, frames: frames, gain: 0.7),
    position: position, layer: layer, effect: 2, unmuteGain: 0.7)
}

private func precisionCut(
  _ items: [EJPlacement] = [placed(1, 0), placed(2, 20), placed(3, 40)], limit: Int64 = 150
) throws -> OpaquePointer {
  let cut = try #require(EJCutCreateEmpty(true))
  let restored = items.withUnsafeBufferPointer {
    EJCutRestore(cut, 0, $0.baseAddress!, $0.count, EJFormat(), limit)
  }
  if !restored { EJCutDestroy(cut) }
  try #require(restored)
  return cut
}

private func pieces(_ cut: OpaquePointer) -> [EJSegment] {
  (0..<EJCutCount(cut)).map { index in
    var segment = EJSegment()
    let read = EJCutRead(cut, index, &segment)
    #expect(read)
    return segment
  }
}

private func starts(_ cut: OpaquePointer) -> [Int64] {
  (0..<EJCutCount(cut)).map { EJCutPosition(cut, $0) }
}

@Test func ripplePreservesSourceOffsetsAndUnselectedLayer() throws {
  let cut = try precisionCut([placed(3, 30), placed(1, 0), placed(2, 0, layer: 1)])
  defer { EJCutDestroy(cut) }
  #expect(EJCutRipple(cut, 1, 1, 5, 7, false))
  #expect(starts(cut) == [23, 0, 5, 0])
  #expect(pieces(cut).map(\.id) == [3, 1, 4, 2])
  #expect(pieces(cut).map(\.start) == [8, 8, 20, 8])
  #expect(pieces(cut).map(\.frames) == [20, 5, 8, 20])
  #expect(pieces(cut).allSatisfy { $0.gain == 0.7 })
  #expect(EJCutEffect(cut, 2) == 2)
  #expect(EJCutUndo(cut, 2))
  #expect(starts(cut) == [30, 0, 0])
  #expect(!EJCutCanUndo(cut))
  #expect(EJCutRedo(cut, 3))
  #expect(starts(cut) == [23, 0, 5, 0])
}

@Test func rippleAcrossLayersTrimsSpanningShotsAndErasesCoveredOnes() throws {
  let cut = try precisionCut([
    placed(1, 0, frames: 40), placed(2, 0, layer: 1, frames: 15),
    placed(3, 15, layer: 1, frames: 5), placed(4, 25, layer: 1), placed(5, 40),
  ])
  defer { EJCutDestroy(cut) }
  #expect(EJCutRipple(cut, 1, 1, 10, 20, true))
  #expect(pieces(cut).map(\.id) == [1, 6, 2, 4, 5])
  #expect(starts(cut) == [0, 10, 0, 10, 20])
  #expect(pieces(cut).map(\.frames) == [10, 10, 10, 15, 20])
  #expect(pieces(cut).map(\.start) == [8, 38, 8, 13, 8])
  #expect(EJCutUndo(cut, 2))
  #expect(starts(cut) == [0, 0, 15, 25, 40])
  #expect(!EJCutRipple(cut, 1, 1, 10, 20, true))
  #expect(!EJCutRipple(cut, 3, 1, 10, .max, true))
  #expect(EJCutCanRedo(cut))
}

@Test func failedSecondRippleSplitCannotConsumeIdentityOrHistory() throws {
  let cut = try precisionCut([placed(.max - 1, 0), placed(2, 0, layer: 1)])
  defer { EJCutDestroy(cut) }
  #expect(!EJCutRipple(cut, 1, 2, 2, 3, true))
  #expect(!EJCutRipple(cut, 1, 2, 0, 20, true))
  #expect(EJCutRevision(cut) == 1 && !EJCutCanUndo(cut))
  #expect(EJCutRipple(cut, 1, 2, 2, 3, false))
  #expect(pieces(cut).last?.id == UInt64.max)
}

@Test func gapCloseValidatesTheEntireLaneBeforeCommitting() throws {
  let cut = try precisionCut([placed(3, 57), placed(1, 0), placed(2, 31), placed(4, 19, layer: 1)])
  defer { EJCutDestroy(cut) }
  #expect(!EJCutCloseGap(cut, 1, 0, 19, 12))
  #expect(!EJCutCloseGap(cut, 1, 0, 20, 12))
  #expect(!EJCutCloseGap(cut, 1, 0, 77, 3))
  #expect(!EJCutCloseGap(cut, 1, 0, 20, .max))
  #expect(!EJCutCloseGap(cut, 1, 2, 20, 11))
  #expect(EJCutCloseGap(cut, 1, 0, 20, 11))
  #expect(starts(cut) == [46, 0, 20, 19])
  #expect(EJCutUndo(cut, 2))
  #expect(starts(cut) == [57, 0, 31, 19])
}

@Test func edgeTrimRestoresBothSourceHandlesAndRespectsLimits() throws {
  let cut = try precisionCut([placed(1, 13), placed(2, 40)], limit: 65)
  defer { EJCutDestroy(cut) }
  #expect(!EJCutEdge(cut, 1, 1, true, 4))
  #expect(!EJCutEdge(cut, 1, 1, true, 33))
  #expect(!EJCutEdge(cut, 1, 1, false, 41))
  #expect(!EJCutEdge(cut, 1, 2, false, 66))
  #expect(!EJCutEdge(cut, 1, 2, true, .min))
  #expect(!EJCutEdge(cut, 1, 2, false, .max))
  #expect(EJCutEdge(cut, 1, 1, true, 5))
  #expect(starts(cut) == [5, 40])
  #expect(pieces(cut)[0].start == 0 && pieces(cut)[0].frames == 28)
  #expect(EJCutEdge(cut, 2, 1, false, 40))
  #expect(EJCutEdge(cut, 3, 1, true, 39))
  #expect(pieces(cut)[0].start == 34 && pieces(cut)[0].frames == 1)
  #expect(EJCutUndo(cut, 4))
  #expect(pieces(cut)[0].frames == 35)
}

@Test func rollUsesTouchingNeighborsAndLeavesOuterFramesFixed() throws {
  let cut = try precisionCut([placed(3, 40, layer: 1), placed(2, 20), placed(1, 0, length: 32)])
  defer { EJCutDestroy(cut) }
  #expect(!EJCutRoll(cut, 1, 1, 2, 11))
  #expect(!EJCutRoll(cut, 1, 1, 2, 25))
  #expect(!EJCutRoll(cut, 1, 2, 3, 42))
  #expect(!EJCutRoll(cut, 1, 1, 2, 20))
  #expect(EJCutRoll(cut, 1, 1, 2, 24))
  #expect(starts(cut) == [40, 24, 0])
  #expect(pieces(cut).map(\.frames) == [20, 16, 24])
  #expect(pieces(cut)[1].start == 12)
  #expect(EJCutRoll(cut, 2, 1, 2, 12))
  #expect(pieces(cut)[1].start == 0 && pieces(cut)[1].frames == 28)
  #expect(EJCutUndo(cut, 3))
  #expect(starts(cut) == [40, 24, 0])
}

private func ramps(_ head: Int64 = 0, _ tail: Int64 = 0, cross: Int64 = 0) -> EJAudioFades {
  EJAudioFades(fadeIn: head, fadeOut: tail, crossfade: cross)
}

@Test func crossfadesResolveCompetingRampsAndUndoTogether() throws {
  let cut = try precisionCut()
  defer { EJCutDestroy(cut) }
  #expect(EJCutSetFades(cut, 1, 1, ramps(2, 6)))
  #expect(EJCutSetFades(cut, 2, 2, ramps(4, 3)))
  #expect(!EJCutSetFades(cut, 3, 1, ramps(2, cross: 18)))
  #expect(EJCutSetFades(cut, 3, 1, ramps(2, cross: 13)))
  #expect(EJCutFades(cut, 0).fadeOut == 0 && EJCutFades(cut, 1).fadeIn == 0)
  #expect(!EJCutSetFades(cut, 4, 2, ramps(cross: 8)))
  #expect(EJCutSetFades(cut, 4, 2, ramps(cross: 7)))
  #expect(EJCutSetFades(cut, 5, 2, ramps(2, cross: 7)))
  #expect(EJCutFades(cut, 0).crossfade == 0)
  #expect(EJCutUndo(cut, 6))
  #expect(EJCutFades(cut, 0).crossfade == 13)
  #expect(EJCutUndo(cut, 7))
  #expect(EJCutUndo(cut, 8))
  #expect(EJCutFades(cut, 0).fadeOut == 6 && EJCutFades(cut, 1).fadeIn == 4)
}

@Test func crossfadeFollowsAnExistingEdgeButNeverTransfersToAnotherNeighbor() throws {
  let cut = try precisionCut()
  defer { EJCutDestroy(cut) }
  #expect(EJCutSetFades(cut, 1, 1, ramps(6, cross: 7)))
  #expect(EJCutSplit(cut, 2, 1, 16))
  #expect(EJCutFades(cut, 0).fadeIn == 6 && EJCutFades(cut, 0).crossfade == 0)
  #expect(EJCutFades(cut, 1).fadeIn == 0 && EJCutFades(cut, 1).crossfade == 4)
  #expect(EJCutRangeEffect(cut, 3, 2, 9, 5, 1))
  #expect(EJCutFades(cut, 1).crossfade == 4)
  #expect(EJCutUndo(cut, 4))
  #expect(EJCutRipple(cut, 5, 2, 0, 20, false))
  #expect(EJCutFades(cut, 1).crossfade == 0)
  #expect(EJCutUndo(cut, 6))
  #expect(EJCutFades(cut, 1).crossfade == 4)
}

@Test func rippleCannotBorrowDeletedIncomingAudioAndLeavesOtherTracksAlone() throws {
  let cut = try precisionCut([
    placed(1, 0), placed(2, 20), placed(3, 0, layer: 1), placed(4, 20, layer: 1),
  ])
  defer { EJCutDestroy(cut) }
  #expect(EJCutSetFades(cut, 1, 1, ramps(cross: 6)))
  #expect(EJCutSetFades(cut, 2, 3, ramps(cross: 6)))
  #expect(EJCutRipple(cut, 3, 2, 0, 5, false))
  #expect(EJCutFades(cut, 0).crossfade == 0)
  #expect(EJCutFades(cut, 2).crossfade == 6)
  #expect(EJCutUndo(cut, 4))
  #expect(EJCutFades(cut, 0).crossfade == 6)
  #expect(EJCutRipple(cut, 5, 2, 0, 5, true))
  #expect(EJCutFades(cut, 0).crossfade == 0)
  #expect(EJCutFades(cut, 2).crossfade == 0)
}

@Test func restorationValidatesTransitionHandlesAndPreservesTheCurrentProjectOnFailure() throws {
  let cut = try precisionCut()
  defer { EJCutDestroy(cut) }
  let records = [placed(5, 20, start: 1), placed(4, 0, length: 30)]
  func restore(_ values: [EJAudioFades]) -> Bool {
    records.withUnsafeBufferPointer { items in
      values.withUnsafeBufferPointer {
        EJCutRestoreWithFades(
          cut, 1, items.baseAddress!, items.count, EJFormat(), 100, $0.baseAddress!)
      }
    }
  }
  #expect(!restore([ramps(), ramps(cross: 4)]))
  #expect(!restore([ramps(1), ramps(cross: 2)]))
  #expect(!restore([ramps(cross: 1), ramps()]))
  #expect(!restore([ramps(), ramps(.max, .max)]))
  #expect(EJCutCount(cut) == 3 && EJCutRevision(cut) == 1)
  #expect(restore([ramps(), ramps(cross: 3)]))
  #expect(EJCutFades(cut, 1).crossfade == 3)
  #expect(EJCutPlace(cut, 2, 5, 1, 20))
  #expect(EJCutFades(cut, 1).crossfade == 0)
}

@Test func regridRescalesAudioFadesWithTheFirstVideoInOneUndo() throws {
  let cut = try precisionCut()
  defer { EJCutDestroy(cut) }
  #expect(EJCutSetFades(cut, 1, 1, ramps(6, cross: 7)))
  var imported = EJImport(source: 1, frames: 30, layer: 1)
  let lengths: [Int64] = [100, 100, 100]
  let format = EJFormat(numerator: 60, denominator: 1, width: 100, height: 100)
  let changed = lengths.withUnsafeBufferPointer {
    EJCutImport(cut, 2, &imported, 1, false, 300, format, $0.baseAddress!, $0.count)
  }
  #expect(changed)
  #expect(EJCutFades(cut, 0).fadeIn == 12 && EJCutFades(cut, 0).crossfade == 14)
  #expect(EJCutUndo(cut, 3))
  #expect(EJCutFades(cut, 0).fadeIn == 6 && EJCutFades(cut, 0).crossfade == 7)
}

@Test func gainAndLookEditsCannotTruncateExistingEdgeRamps() throws {
  let cut = try precisionCut()
  defer { EJCutDestroy(cut) }
  #expect(EJCutSetFades(cut, 1, 1, ramps(6, 7)))
  #expect(EJCutGain(cut, 2, 1, 1))
  #expect(EJCutUndo(cut, 3))
  #expect(!EJCutRangeEffect(cut, 4, 1, 3, 5, 1))
  #expect(!EJCutRangeEffect(cut, 4, 1, 11, 5, 1))
  #expect(!EJCutRangeGain(cut, 4, 1, 0, 4, 1))
  #expect(!EJCutRangeGain(cut, 4, 1, 14, 6, 1))
  #expect(EJCutRevision(cut) == 4 && EJCutCanRedo(cut))
  #expect(EJCutCount(cut) == 3 && EJCutFades(cut, 0).fadeIn == 6)
  #expect(EJCutFades(cut, 0).fadeOut == 7)
  // The exact boundaries remain usable, and no IDs were consumed by failures.
  #expect(EJCutRangeEffect(cut, 4, 1, 6, 7, 1))
  #expect(pieces(cut).map(\.id) == [4, 1, 5, 2, 3])
  #expect(EJCutFades(cut, 0).fadeIn == 6 && EJCutFades(cut, 2).fadeOut == 7)
  #expect(EJCutRangeGain(cut, 5, 4, 0, 6, 1))
  #expect(EJCutFades(cut, 0).fadeIn == 6)
}

@Test func gainAndLookEditsProtectBothSidesOfAnExistingCrossfade() throws {
  let cut = try precisionCut([placed(2, 20), placed(1, 0)])
  defer { EJCutDestroy(cut) }
  #expect(EJCutSetFades(cut, 1, 1, ramps(cross: 8)))
  #expect(!EJCutRangeGain(cut, 2, 1, 0, 13, 1))
  #expect(!EJCutRangeEffect(cut, 2, 1, 16, 4, 1))
  #expect(!EJCutRangeGain(cut, 2, 2, 4, 1, 1))
  #expect(!EJCutRangeEffect(cut, 2, 2, 0, 7, 1))
  #expect(EJCutRevision(cut) == 2 && EJCutFades(cut, 1).crossfade == 8)
  #expect(EJCutRangeEffect(cut, 2, 2, 8, 12, 1))
  #expect(EJCutRangeGain(cut, 3, 1, 0, 12, 1))
  #expect(EJCutFades(cut, 3).crossfade == 8)
  #expect(starts(cut) == [20, 28, 0, 12])
}

@Test func decodedAudioCanOnlyShortenRampsWithinTheCurrentUndoStep() throws {
  let cut = try precisionCut()
  defer { EJCutDestroy(cut) }
  #expect(EJCutSetFades(cut, 1, 1, ramps(5, cross: 8)))
  #expect(EJCutEdge(cut, 2, 1, true, 1))
  #expect(!EJCutConstrainFades(cut, 2, 0, ramps(3, cross: 2)))
  #expect(!EJCutConstrainFades(cut, 3, -1, ramps()))
  #expect(!EJCutConstrainFades(cut, 3, 3, ramps()))
  #expect(!EJCutConstrainFades(cut, 3, 0, ramps(6)))
  #expect(!EJCutConstrainFades(cut, 3, 0, ramps(0, 1)))
  #expect(!EJCutConstrainFades(cut, 3, 0, ramps(-1)))
  #expect(!EJCutConstrainFades(cut, 3, 0, ramps(3, cross: 9)))
  #expect(EJCutConstrainFades(cut, 3, 0, ramps(3, cross: 2)))
  #expect(EJCutRevision(cut) == 3)
  #expect(EJCutUndo(cut, 3))
  #expect(EJCutFades(cut, 0).fadeIn == 5 && EJCutFades(cut, 0).crossfade == 8)
  #expect(EJCutRedo(cut, 4))
  #expect(EJCutFades(cut, 0).fadeIn == 3 && EJCutFades(cut, 0).crossfade == 2)
  #expect(EJCutConstrainFades(cut, 5, 0, ramps()))
  #expect(EJCutFades(cut, 0).crossfade == 0)
}

@Test func openingExhaustedProjectIDsMakesRoomAndRebindsTransitions() throws {
  let highest = UInt64(UInt32.max)
  let records = [placed(highest, 20), placed(1, 0), placed(highest - 1, 0, layer: 1)]
  let settings = [ramps(), ramps(cross: 5), ramps()]
  let cut = try #require(EJCutCreateEmpty(true))
  defer { EJCutDestroy(cut) }
  let restored = records.withUnsafeBufferPointer { items in
    settings.withUnsafeBufferPointer {
      EJCutRestoreWithFades(
        cut, 0, items.baseAddress!, items.count, EJFormat(), 100, $0.baseAddress!)
    }
  }
  try #require(restored)
  #expect(pieces(cut).map(\.id) == [2, 1, 3])
  #expect(EJCutRipple(cut, 1, 1, 3, 4, true))
  #expect(pieces(cut).map(\.id) == [2, 1, 4, 3, 5])
  #expect(EJCutFades(cut, 2).crossfade == 5)
  #expect(EJCutUndo(cut, 2))
  #expect(EJCutFades(cut, 1).crossfade == 5)
}

@Test func everyAllocatingEditHonorsTheFileIDLimitWithoutPartialCommits() throws {
  let highest = UInt64(UInt32.max)
  let clips = [placed(highest - 1, 0).segment, placed(2, 0).segment]
  let timeline = clips.withUnsafeBufferPointer { EJCutCreateLayered($0.baseAddress!, $0.count) }
  let cut = try #require(timeline)
  defer { EJCutDestroy(cut) }
  #expect(EJCutPlace(cut, 0, 2, 0, 0))
  let batch = [EJImport(source: 1, frames: 5, layer: 0), EJImport(source: 2, frames: 5, layer: 1)]
  let imported = batch.withUnsafeBufferPointer {
    EJCutImport(cut, 1, $0.baseAddress!, $0.count, false, 100, EJFormat(), nil, 0)
  }
  #expect(!imported)
  #expect(!EJCutRangeGain(cut, 1, 2, 2, 5, 1))
  #expect(!EJCutRipple(cut, 1, 2, 2, 5, true))
  #expect(EJCutSplit(cut, 1, 2, 5))
  #expect(pieces(cut).last?.id == highest)
  #expect(EJCutUndo(cut, 2))
  #expect(!EJCutSplit(cut, 3, 2, 5))
  #expect(!EJCutRipple(cut, 3, 2, 2, 5, false))
  #expect(!EJCutDeleteRange(cut, 3, 2, 2, 5))
  var copy = clips[1]
  let pasted = EJCutInsert(cut, 3, &copy, 0, 1, 20, 1)
  #expect(!pasted)
  #expect(EJCutRevision(cut) == 3 && EJCutCanRedo(cut))
  #expect(EJCutCount(cut) == 2)
  // A whole-clip edit needs no new identity.
  #expect(EJCutRangeEffect(cut, 3, 2, 0, 20, 1))
}
