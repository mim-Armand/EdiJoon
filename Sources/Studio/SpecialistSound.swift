import AVFoundation

// Trims are anchored to the recording. A split never repeats a head trim
// at each new edit, and a clock change preserves absolute sound timing.
struct SampleTiming: Hashable, Codable, Sendable {
  var rate = 48_000
  var delay = 0
  var lower: Double?
  var upper: Double?
  var seconds: Double { Double(delay) / Double(rate) }
  var valid: Bool {
    (8_000...384_000).contains(rate) && (-86400...86400).contains(seconds)
      && (0...86400).contains(lower ?? 0) && (0...86400).contains(upper ?? 86400)
      && (lower ?? 0) <= (upper ?? 86400)
  }
  var offset: CMTime { CMTime(value: Int64(delay), timescale: Int32(rate)) }
}

enum SoundBus: String, Hashable, Codable, CaseIterable, Sendable {
  case main = "Main"
  case dialogue = "Dialogue"
  case music = "Music"
  case effects = "Effects"
}

struct SoundRoute: Hashable, Codable, Sendable {
  var bus: SoundBus
  var gain = 1.0
  var muted = false
  var valid: Bool { (0...2).contains(gain) }
}

// Privacy and room-tone replacement need the exact same handles as the
// renderer. A neighboring clip can be audible before its picture cut.
struct AudioWindow {
  let frames: Range<Int>
  let outgoing: Int
  let nextLead: Int

  static func crossfade(_ clip: Clip, into next: Clip) -> Range<Int>? {
    guard clip.crossfade > 0, next.position == clip.end, next.layer == clip.layer else {
      return nil
    }
    let count = min(clip.crossfade, clip.crossfadeLimit(into: next))
    guard count > 0 else { return nil }
    let first = clip.end - clip.crossfadeLead(into: next, frames: count)
    return first..<(first + count)
  }

  init(_ lane: [Clip], index: Int, lead: Int) {
    let clip = lane[index]
    if index + 1 < lane.count, let overlap = Self.crossfade(clip, into: lane[index + 1]) {
      outgoing = overlap.count
      nextLead = clip.end - overlap.lowerBound
    } else {
      outgoing = 0
      nextLead = 0
    }
    frames = (clip.position - lead)..<(clip.end + outgoing - nextLead)
  }
}

extension Studio {
  func audibleWindows() -> [Int: Range<Int>] {
    var result = [Int: Range<Int>]()
    for group in Dictionary(grouping: clips.filter(\.hasAudio), by: \.layer).values {
      let lane = group.sorted { $0.position < $1.position }
      var lead = 0
      for i in lane.indices {
        let window = AudioWindow(lane, index: i, lead: lead)
        result[lane[i].id] = window.frames
        lead = window.nextLead
      }
    }
    return result
  }

  // Auditions are ordinary projects backed by the same media grants. Only
  // committing the audition writes one action to the live undo history.
  func auditionCopy() throws -> Studio {
    let draft = Studio(motion: motion, independent: true, empty: true)
    try draft.restore(snapshotForSaving())
    return draft
  }

  var activeRoutes: [SoundBus: SoundRoute] {
    var routes = [SoundBus: SoundRoute]()
    for clip in clips
    where clip.hasAudio && clip.audio.bus != .main && routes[clip.audio.bus] == nil {
      routes[clip.audio.bus] = clip.audio.route
    }
    return routes
  }

  func mixRoute(_ bus: SoundBus) -> SoundRoute {
    clips.first { $0.hasAudio && $0.audio.bus == bus }?.audio.route ?? SoundRoute(bus: bus)
  }

  @discardableResult
  func routeSound(id: Int, to bus: SoundBus) -> Bool {
    guard let clip = clips.first(where: { $0.id == id && $0.hasAudio }) else { return false }
    var mix = clip.audio
    mix.route = bus == .main ? nil : mixRoute(bus)
    return setSound(mix, id: id)
  }

  @discardableResult
  func adjustBus(_ route: SoundRoute) -> Bool {
    guard route.valid, route.bus != .main else { return false }
    var state = editing
    for clip in clips where clip.hasAudio && clip.audio.bus == route.bus {
      guard unlocked(clip.layer) else { return false }
      state.items[clip.id, default: ClipOptions()].audio.route = route
    }
    return setState(state)
  }

  // Preserve the entire edit, including leading silence, fades and trailing
  // black. Suppressing off-bus audio in the tap prevents a mixer buffer
  // spanning a cut from leaking a neighboring bus into this stem.
  func stemVersions() -> [(RenderTicket, ProjectSnapshot)] {
    let snapshot = snapshotForSaving()
    let sounds = clips.filter(\.hasAudio)
    let assigned = Set(sounds.map { $0.audio.bus })
    return SoundBus.allCases.filter(assigned.contains).map { bus in
      var stem = snapshot
      for clip in sounds where clip.audio.bus != bus {
        stem.editing.items[clip.id, default: ClipOptions()].audio.route = SoundRoute(
          bus: clip.audio.bus, muted: true)
      }
      let ticket = RenderTicket(
        title: "\(bus.rawValue) stem", options: .init(container: .wav), master: .pcm24)
      return (ticket, stem)
    }
  }
}
