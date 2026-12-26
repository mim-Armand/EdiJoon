import SwiftUI

/// A placement can align either edge. Keep the winning boundary with the
/// proposal so the guideline and the eventual edit use exactly the same frame.
struct SnapPlacement: Equatable {
  let position: Int
  let allowed: Bool
  let guide: Int?
}

extension Array {
  fileprivate func firstIndexAtOrAbove(_ value: Int, by frame: (Element) -> Int) -> Int {
    var low = 0
    var high = count
    while low < high {
      let middle = (low + high) / 2
      if frame(self[middle]) < value { low = middle + 1 } else { high = middle }
    }
    return low
  }
}

/// Rebuild only when the cut or lifted interval changes. Pointer motion,
/// transport, zoom and the fish-eye lens leave all coordinates in project frames.
struct SnapIndex {
  struct Key: Equatable {
    let project: UUID
    let revision: UInt64
    let length: Int
    let excluded: Set<Int>
    let lift: ClipRange?
  }
  let key: Key
  private var edges = [0]
  private var slots = [[ClosedRange<Int>]](repeating: [], count: 32)

  init(key: Key, studio: Studio) {
    self.key = key
    var occupied = [[Range<Int>]](repeating: [], count: 32)
    for clip in studio.clips where !key.excluded.contains(clip.id) {
      if let lift = key.lift, clip.id == lift.id {
        // The source still occupies both pieces outside a lifted range.
        if clip.position < lift.frames.lowerBound {
          occupied[clip.layer].append(clip.position..<lift.frames.lowerBound)
        }
        if lift.frames.upperBound < clip.end {
          occupied[clip.layer].append(lift.frames.upperBound..<clip.end)
        }
      } else {
        occupied[clip.layer].append(clip.position..<clip.end)
      }
    }
    // Each slot is the inclusive range of legal START frames for this length.
    for layer in studio.editing.tracks.indices {
      var next = 0
      for span in occupied[layer].sorted(by: { $0.lowerBound < $1.lowerBound }) {
        edges.append(span.lowerBound)
        edges.append(span.upperBound)
        let last = span.lowerBound - key.length
        if next <= last { slots[layer].append(next...last) }
        next = span.upperBound
      }
      let last = studio.rate.frameLimit - key.length
      if next <= last { slots[layer].append(next...last) }
    }
    edges.sort()
  }

  struct Match {
    let frame: Int
    let distance: CGFloat
  }

  /// Binary-search each lane and the source marks at the requested position.
  /// A mark in a different shot cannot beat that shot's nearer edge. Keeping
  /// marks in source time avoids duplicating them for every use of a recording.
  func nearest(
    _ frame: Int, within limits: ClosedRange<Int>, map: TimelineMap, studio: Studio,
    marks: [Int: [Int]], includePlayhead: Bool = true
  ) -> Match? {
    let x = map.x(Double(frame))
    var result: Match?
    func consider(_ target: Int) {
      guard limits.contains(target) else { return }
      let at = map.x(Double(target))
      guard at >= 0, at <= map.width else { return }
      let distance = abs(at - x)
      guard distance <= 8, distance < (result?.distance ?? .infinity) else { return }
      result = Match(frame: target, distance: distance)
    }
    if includePlayhead { consider(studio.playheadFrame) }
    let probe = min(limits.upperBound, max(limits.lowerBound, frame))
    let i = edges.firstIndexAtOrAbove(probe) { $0 }
    if i > 0 { consider(edges[i - 1]) }
    if i < edges.count { consider(edges[i]) }
    if !marks.isEmpty {
      for layer in studio.editing.tracks.indices {
        guard let i = studio.lookup.hit(probe, in: studio.clips, layer: layer) else { continue }
        let clip = studio.clips[i]
        // Trimming leaves source marks anchored in time. Moving a shot
        // carries its marks along, so they cannot attract the moving edge.
        guard key.length == 0 || !key.excluded.contains(clip.id),
          let keys = marks[clip.art]
        else { continue }
        let offset = clip.position - clip.sourceOffset
        let j = keys.firstIndexAtOrAbove(probe - offset) { $0 }
        for index in [j - 1, j] where keys.indices.contains(index) {
          let target = keys[index] + offset
          guard clip.contains(target) else { continue }
          if let lift = key.lift, lift.id == clip.id, lift.frames.contains(target) { continue }
          consider(target)
        }
      }
    }
    return result
  }

  func placement(
    at desired: Int, layer: Int, map: TimelineMap, studio: Studio, marks: [Int: [Int]],
    enabled: Bool, cursor: Int?
  ) -> SnapPlacement {
    guard studio.unlocked(layer) else {
      return SnapPlacement(position: desired, allowed: false, guide: nil)
    }
    let lane = slots[layer]
    let i = lane.firstIndexAtOrAbove(desired) { $0.upperBound }
    let allowed = i < lane.count && lane[i].contains(desired)
    let original = SnapPlacement(position: desired, allowed: allowed, guide: nil)
    guard enabled else { return original }
    if allowed {
      let length = key.length
      let starts = lane[i]
      let ends = (starts.lowerBound + length)...(starts.upperBound + length)
      let leading = nearest(desired, within: starts, map: map, studio: studio, marks: marks)
      let trailing = nearest(desired + length, within: ends, map: map, studio: studio, marks: marks)
      if let leading, leading.distance <= (trailing?.distance ?? .infinity) {
        return SnapPlacement(position: leading.frame, allowed: true, guide: leading.frame)
      }
      if let trailing {
        return SnapPlacement(
          position: trailing.frame - length, allowed: true, guide: trailing.frame)
      }
      return original
    }

    // A colliding interval can only fit in a neighboring gap. Keep the
    // existing whole-clip affordance while the pointer still covers that
    // shot. A tap to paste or move a range must land close to the edge.
    var best: SnapPlacement?
    for j in [i - 1, i] where lane.indices.contains(j) {
      let before = j < i
      let start = before ? lane[j].upperBound : lane[j].lowerBound
      let edge = before ? key.length : 0
      let distance = abs(map.x(Double(start + edge)) - map.x(Double(desired + edge)))
      let over = cursor.map { (start..<(start + key.length)).contains($0) } ?? false
      guard distance <= 8 || over else { continue }
      if let best, abs(best.position - desired) <= abs(start - desired) { continue }
      best = SnapPlacement(position: start, allowed: true, guide: start + edge)
    }
    return best ?? original
  }
}

extension Skimmer {
  var snapEnabled: Bool {
    #if os(macOS)
      snapping && NSApp?.currentEvent?.modifierFlags.contains(.shift) != true
    #else
      snapping
    #endif
  }

  private func snapTargets(
    _ studio: Studio, length: Int, excluding ids: Set<Int>, lifting range: ClipRange? = nil
  ) -> SnapIndex {
    let key = SnapIndex.Key(
      project: studio.projectID, revision: studio.revision, length: length, excluded: ids,
      lift: range)
    if let snapIndex, snapIndex.key == key { return snapIndex }
    let result = SnapIndex(key: key, studio: studio)
    snapIndex = result
    return result
  }

  func snappedBoundary(
    _ frame: Int, within limits: ClosedRange<Int>, excluding ids: Set<Int>, map: TimelineMap,
    studio: Studio, from origin: Int? = nil
  ) -> Int? {
    guard snapEnabled else { return nil }
    var eligible = limits
    var includePlayhead = true
    if let origin {
      // A clamped gesture must reach the source limit. A nearby marker
      // must never turn an extension into a trim or vice versa.
      guard frame != origin, frame > limits.lowerBound, frame < limits.upperBound else {
        return nil
      }
      eligible =
        frame > origin ? (origin + 1)...limits.upperBound : limits.lowerBound...(origin - 1)
      // Entering trim mode parks on IN or OUT (the last included frame).
      // That automatic preview is not an independent alignment target.
      includePlayhead = studio.playheadFrame != origin && studio.playheadFrame != origin - 1
    }
    return snapTargets(studio, length: 0, excluding: ids)
      .nearest(
        frame, within: eligible, map: map, studio: studio, marks: snapMarks,
        includePlayhead: includePlayhead)?.frame
  }

  func snappedPlacement(
    at desired: Int, length: Int, layer: Int, map: TimelineMap, studio: Studio,
    excluding ids: Set<Int> = [], lifting range: ClipRange? = nil, cursor: Int? = nil
  ) -> SnapPlacement {
    let enabled = snapEnabled
    return snapTargets(studio, length: length, excluding: ids, lifting: range)
      .placement(
        at: desired, layer: layer, map: map, studio: studio, marks: enabled ? snapMarks : [:],
        enabled: enabled, cursor: cursor)
  }
}

struct SnapGuide: View {
  let frame: Int
  let map: TimelineMap
  let height: CGFloat

  var body: some View {
    Rectangle().frame(width: 1.5, height: height)
      .overlay(alignment: .top) {
        Image(systemName: "diamond.fill").font(.system(size: 9))
      }
      .foregroundStyle(Color(hex: 0xffd765))
      .shadow(color: .black.opacity(0.7), radius: 1)
      .position(x: map.x(Double(frame)), y: height / 2)
      .allowsHitTesting(false).accessibilityHidden(true)
  }
}
