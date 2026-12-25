import Combine
import CoreGraphics
import Testing

@testable import StudioApp

@MainActor private final class RangeRoom {
  let studio = Studio(motion: true, independent: true)
  let skim = Skimmer()
  let size: CGSize
  var video = true
  var audio = true

  var layout: RailLayout {
    RailLayout(
      design: .tandem, width: size.width, height: size.height, layerOverride: video,
      independent: true, audioExpanded: audio, audioFocus: skim.audioFocus)
  }
  var map: TimelineMap { skim.map(studio, .tandem, width: size.width) }
  init(width: CGFloat = 1100, height: CGFloat = 226) {
    size = CGSize(width: width, height: height)
    skim.reduced = true
  }
  func location(_ frame: Int, _ kind: TrackKind, _ layer: Int = 0) -> CGPoint {
    CGPoint(x: map.x(Double(frame) + 0.5), y: layout.rect(kind, layer).midY)
  }
  func send(_ event: TimelineEvent) {
    skim.handle(event, studio: studio, design: .tandem, size: size, layout: layout)
  }
}

@Test @MainActor func videoAndAudioFoldsKeepSelectedMediaDistinct() throws {
  for width: CGFloat in [342, 1090] {
    let room = RangeRoom(width: width)
    for video in [false, true] {
      for audio in [false, true] {
        room.video = video
        room.audio = audio
        #expect(room.layout.layered == video)
        #expect(room.layout.splitAudio == audio)
        for kind in [TrackKind.audio, .video] {
          // The audio drag resizes both groups before the next hit test.
          let layout = room.layout
          let rect = layout.rect(kind, 0)
          let other = layout.rect(kind, 1)
          let split = kind == .video ? video : audio
          #expect(split ? rect.minY > other.maxY : rect == other)
          #expect(rect.height > 0 && other.height > 0)
          let point = room.location(150, kind)
          let row = try #require(layout.row(at: point.y))
          #expect(row.layer == (split ? 0 : nil))
          #expect(row.kind == kind)
          room.send(.rangeStart(point))
          room.send(.rangeEnd(room.location(183, kind)))
          let range = try #require(room.skim.selection.value)
          #expect(range.kind == kind)
          #expect(range.frames == 150..<184)
          #expect(range.rowName == (kind == .video ? "V1" : "A1"))
        }
      }
    }
    #expect(room.studio.revision == 0)
  }
}

@Test @MainActor func hoverGivesOnlyTheTargetWaveformExtraHeightAndRestoresOnExit() {
  for h: CGFloat in [115, 180, 226] {
    let room = RangeRoom(height: h)
    for expanded in [false, true] {
      room.audio = expanded
      for layer in (expanded ? [0, 1] : [0]) {
        let original = room.layout
        let point = room.location(layer == 0 ? 143 : 270, .audio, layer)
        room.send(.hover(point))
        let focused = room.layout
        #expect(room.skim.audioFocus == layer)
        #expect(focused.imageH < original.imageH)
        #expect(focused.height == original.height)
        #expect(focused.audioRect(layer).contains(point))
        #expect(focused.audioRect(layer).height > original.audioRect(layer).height)
        #expect(focused.rect(.video, 0).maxY < focused.audioStart)
        if expanded {
          #expect(
            abs(focused.audioRect(1 - layer).height - original.audioRect(1 - layer).height) < 0.001)
        }
        room.send(.hover(room.location(150, .video)))
        #expect(room.layout == original)
        room.send(.hover(point))
        room.send(.leave)
        #expect(room.layout == original)
        #expect(room.skim.pointer == nil)
      }
    }
  }
}

@Test @MainActor func rangesKeepThePressedLayerAndDoNotSeekOrTrim() throws {
  let room = RangeRoom()
  try #require(room.studio.place(id: 3, layer: 1, at: 135))
  room.studio.seek(6)
  let before = room.studio.clips
  for kind in [TrackKind.audio, .video] {
    room.send(.rangeStart(room.location(192, kind)))
    room.send(.rangeDrag(room.location(170, kind, 1)))
    room.send(.rangeEnd(room.location(120, .video, 1)))
    let selection = try #require(room.skim.selection.value)
    #expect(selection.id == 2 && selection.frames == 120..<193)
    #expect(room.studio.selected == 1)
    #expect(room.studio.playheadFrame == 180)
    #expect(room.studio.clips == before && room.studio.revision == 1)
    room.send(.rangeStart(room.location(165, kind, 1)))
    room.send(.rangeEnd(room.location(420, kind)))
    #expect(room.skim.selection.value?.frames == 165..<225)
    #expect(room.studio.selected == 2)
  }
}

@Test @MainActor func collapsedVideoStopsAtCutAndMixedAudioKeepsTheActualClip() throws {
  let r = RangeRoom()
  try #require(r.studio.place(id: 3, layer: 1, at: 135))
  r.video = false
  r.audio = false
  r.send(.rangeStart(r.location(110, .video)))
  r.send(.rangeEnd(r.location(240, .video)))
  #expect(r.skim.selection.value?.frames == 110..<135)
  r.send(.rangeStart(r.location(110, .audio)))
  r.send(.rangeEnd(r.location(240, .audio)))
  #expect(r.skim.selection.value?.frames == 110..<241)
  r.send(.rangeStart(r.location(145, .audio)))
  r.send(.rangeEnd(r.location(390, .audio)))
  #expect(r.skim.selection.value?.frames == 145..<225)
}

@Test @MainActor func coveredVideoRangeStaysContinuousWhenFolded() throws {
  let r = RangeRoom()
  try #require(r.studio.place(id: 3, layer: 1, at: 135))
  for interval in [155..<171, 120..<243] {
    r.video = true
    r.send(.rangeStart(r.location(interval.lowerBound, .video)))
    r.send(.rangeEnd(r.location(interval.upperBound - 1, .video)))
    let range = try #require(r.skim.selection.value)
    #expect(range.id == 2)
    r.video = false
    let box = r.layout.selectionBox(range, map: r.map)
    #expect(box.minY == r.layout.ruler)
    #expect(box.height == r.layout.imageH)
    #expect(box.minX == r.map.x(Double(interval.lowerBound)))
    #expect(abs(box.maxX - r.map.x(Double(interval.upperBound))) < 0.001)
  }
}

@Test @MainActor func mixedAudioTargetsTheAudibleClipButExplicitRowsCanSelectMutedClips() throws {
  let r = RangeRoom()
  try #require(r.studio.place(id: 3, layer: 1, at: 135))
  r.studio.volume(0)
  r.audio = false
  let point = r.location(145, .audio)
  r.send(.hover(point))
  #expect(r.skim.skimLayer == 0)
  r.send(.stage(point))
  r.send(.commit(point))
  #expect(r.studio.clip.id == 2)
  r.send(.rangeStart(point))
  r.send(.rangeEnd(r.location(172, .audio)))
  #expect(r.skim.selection.value?.rowName == "A1")
  r.send(.leave)
  r.audio = true
  r.send(.rangeStart(r.location(145, .audio, 1)))
  r.send(.rangeEnd(r.location(172, .audio, 1)))
  #expect(r.skim.selection.value?.rowName == "A2")
  #expect(r.studio.clip.gain == 0)
}

@Test @MainActor func startingAnAudioRangeDisarmsMoveForTheNextVideoDrag() {
  let r = RangeRoom()
  r.skim.moveTool = true
  let driver = TimelineGestureDriver()
  driver.size = r.size
  for kind in [TrackKind.audio, .video] {
    driver.input = TimelineInput(
      moveTool: r.skim.moveTool, isHandle: { _ in false }, canSelect: { _ in true },
      canMove: { _ in kind == .video }, event: r.send)
    driver.down(r.location(144, kind), time: 0, mouse: true, double: false)
    driver.up(r.location(185, kind), time: 0.1)
    #expect(r.skim.selection.value?.kind == kind)
    #expect(!r.skim.moveTool)
  }
  #expect(r.studio.revision == 0)
}

@Test @MainActor func pressHoldsTheOriginalFrameWhileWaitingForTheDragThreshold() async throws {
  let r = RangeRoom()
  r.skim.reduced = false
  let driver = TimelineGestureDriver()
  driver.size = r.size
  driver.input = TimelineInput(
    moveTool: false, isHandle: { _ in false }, canSelect: { _ in true }, event: r.send)
  driver.hover(CGPoint(x: 130, y: r.layout.rect(.video, 0).midY))
  let pressed = r.location(106, .video)
  let before = r.map
  driver.down(pressed, time: 0, mouse: true, double: false)
  try await Task.sleep(for: .milliseconds(200))
  #expect(r.map == before)
  driver.up(r.location(135, .video), time: 0.21)
  #expect(r.skim.selection.value?.frames == 106..<136)
}

@Test @MainActor func rangeCancelRestoresPreviousSelectionAndAStaleGestureCannotCommit() {
  let r = RangeRoom()
  r.send(.rangeStart(r.location(120, .video)))
  r.send(.rangeEnd(r.location(139, .video)))
  let initial = r.skim.selection.value
  r.send(.rangeStart(r.location(270, .audio, 1)))
  r.send(.rangeEnd(nil))
  #expect(r.skim.selection.value == initial)
  r.send(.rangeStart(r.location(270, .video, 1)))
  r.studio.volume(0.7)
  r.send(.rangeEnd(r.location(290, .video, 1)))
  #expect(!r.skim.hasRange && r.skim.selection.value == nil)
  r.send(.rangeStart(r.location(270, .video, 0)))
  #expect(!r.skim.hasRange)
  r.send(.rangeStart(r.location(200, .audio)))
  r.send(.rangeEnd(r.location(150, .audio)))
  r.send(.stage(r.location(178, .video)))
  r.send(.commit(r.location(178, .video)))
  #expect(!r.skim.hasRange && r.studio.playheadFrame == 178)
}

@Test @MainActor func playbackStartsAndStopsOnTheSelectedFramesEvenAfterALateTick() throws {
  let r = RangeRoom()
  try #require(r.studio.place(id: 3, layer: 1, at: 135))
  for kind in [TrackKind.video, .audio] {
    r.send(.rangeStart(r.location(185, kind)))
    r.send(.rangeEnd(r.location(163, kind)))
    r.skim.togglePlayback(r.studio)
    #expect(r.studio.playing && r.studio.playheadFrame == 163)
    r.skim.advancePlayback(r.studio, to: 5.7)
    #expect(r.studio.playing && r.studio.playheadFrame == 171)
    r.skim.advancePlayback(r.studio, to: 6.5)
    #expect(!r.studio.playing && r.studio.playheadFrame == 185)
    #expect(r.studio.clip.id == 2)
  }
  r.skim.clearRange()
  r.skim.togglePlayback(r.studio)
  r.skim.advancePlayback(r.studio, to: 6.5)
  #expect(r.studio.playing && r.studio.playheadFrame == 195)
  #expect(r.studio.clip.id == 3)
}

@Test @MainActor func cachedProjectEndFollowsLayerMovesAndHistory() throws {
  let r = RangeRoom()
  let original = r.studio.duration
  try #require(r.studio.place(id: 3, layer: 1, at: 900))
  let extended = Double(990) / Studio.fps
  #expect(r.studio.duration == extended)
  r.studio.undo()
  #expect(r.studio.duration == original)
  r.studio.seek(extended)
  #expect(r.studio.playheadFrame == 689)
  r.studio.redo()
  #expect(r.studio.duration == extended)
  r.studio.seek(extended)
  #expect(r.studio.playheadFrame == 989)
}

@Test @MainActor func precisionDragKeepsItsMapAndOnlyInvalidatesTheRangeOnDistinctFrames() {
  let r = RangeRoom()
  let anchor = r.location(166, .video)
  r.send(.hover(anchor))
  let frozen = r.map
  r.send(.rangeStart(anchor))
  var parentChanges = 0
  var rangeChanges = 0
  let parent = r.skim.objectWillChange.sink { parentChanges += 1 }
  let child = r.skim.selection.objectWillChange.sink { rangeChanges += 1 }
  for i in 0..<400 {
    let frame = 166 + i / 10
    r.send(.rangeDrag(CGPoint(x: frozen.x(Double(frame) + 0.05 + Double(i % 10) * 0.1), y: 30)))
  }
  #expect(parentChanges == 0)
  #expect(rangeChanges == 39)
  #expect(r.skim.selection.value?.frames == 166..<206)
  #expect(r.map == frozen)
  parent.cancel()
  child.cancel()
  r.send(.rangeEnd(r.location(205, .video)))
  #expect(r.skim.strength == 0 && r.skim.hasRange)
}
