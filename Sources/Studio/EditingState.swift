import CutCore
import Foundation

enum TrackContent: String, Codable, CaseIterable, Sendable {
  case linked = "Picture and sound"
  case picture = "Picture"
  case sound = "Sound"
}

struct EditTrack: Identifiable, Codable, Equatable, Sendable {
  var id: Int { layer }
  var layer: Int
  var name: String
  var content: TrackContent = .linked
  var gain = 1.0
  var pan = 0.0
  var mute = false
  var solo = false
  var hidden = false
  var locked = false
  static let initial = [EditTrack(layer: 0, name: "Main"), EditTrack(layer: 1, name: "Second")]
}

struct ClipOptions: Codable, Equatable, Sendable {
  var content: TrackContent = .linked
  var picture = PictureSettings()
  var group: UUID?
  var sync: UUID?
  var audioSettings: CreatorAudioSettings?
  var audio: CreatorAudioSettings {
    get { audioSettings ?? .init() }
    set { audioSettings = newValue == .init() ? nil : newValue }
  }
}

/// Only editing decisions are serialized. Decoders and scoped URLs stay in
/// the existing registry. A library entry can outlive its last timeline use.
struct EditingState: Codable, Equatable, Sendable {
  var tracks = EditTrack.initial
  var items: [Int: ClipOptions] = [:]
  var overlays: [TextOverlay] = []
  var library: [Int] = []
  var selection: Range<Int>?
  var masterGain = 1.0
  var customCanvas = false
  var keepsProject = false
  private(set) var organization: MediaCatalog?
  var catalog: MediaCatalog {
    get { organization ?? .init() }
    set { organization = newValue == .init() ? nil : newValue }
  }
  var notes: [EditNote]?
  var comparisons: [SavedStill]?
  var sequences: [AlternateCut]?
  var sequenceName: String?
  var sequenceID: UUID?
  var specialist: SpecialistState?
  var hasChanges: Bool { self != EditingState() }

  func validate(clips: [Clip], rate: FrameRate) throws {
    let ids = Set(clips.map(\.id))
    try validateMetadata(ids: ids, rate: rate)
    guard hasValidLinks(active: clips.map(\.art)), ids.count == clips.count,
      clips.allSatisfy({ clip in
        accepts(
          id: clip.id, layer: clip.layer, video: clip.media?.hasVideo ?? true,
          audio: clip.media?.hasAudio ?? true,
          requiresAudio: clip.fadeIn != 0 || clip.fadeOut != 0 || clip.crossfade != 0)
      })
    else { throw CocoaError(.fileReadCorruptFile) }
  }

  // The archive can validate these decisions without resolving any media.
  func accepts(id: Int, layer: Int, video: Bool, audio: Bool, requiresAudio: Bool) -> Bool {
    guard tracks.indices.contains(layer) else { return false }
    let part = items[id]?.content ?? .linked
    let picture = video && part != .sound
    let sound = audio && part != .picture
    let track = tracks[layer]
    return (picture || sound) && !(track.content == .picture && sound)
      && !(track.content == .sound && picture) && (sound || !requiresAudio)
  }

  func validateMetadata(ids: Set<Int>, rate: FrameRate) throws {
    guard (2...32).contains(tracks.count), (0...2).contains(masterGain),
      tracks.enumerated().allSatisfy({ i, t in
        i == t.layer && !t.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          && t.name.count <= 80 && (0...2).contains(t.gain) && (-1...1).contains(t.pan)
      }), items.count <= ids.count,
      items.allSatisfy({
        ids.contains($0.key) && $0.value.picture.isValid && $0.value.audio.isValid
      }),
      catalog.isValid, specialist?.valid != false, validCreatorMetadata(rate: rate),
      library.count <= 4096, Set(library).count == library.count,
      library.allSatisfy({ (Studio.reel.count...Int(Int32.max)).contains($0) }),
      overlays.count <= 10000, Set(overlays.map(\.id)).count == overlays.count,
      overlays.allSatisfy({ $0.isValid && $0.start >= 0 && $0.end <= rate.frameLimit }),
      selection.map({ !$0.isEmpty && $0.lowerBound >= 0 && $0.upperBound <= rate.frameLimit })
        ?? true
    else { throw CocoaError(.fileReadCorruptFile) }
  }

  mutating func rescale(from old: FrameRate, to new: FrameRate) {
    guard old != new else { return }
    catalog.rescale(from: old, to: new)
    rescaleNotes(from: old, to: new)
    for id in items.keys { items[id]?.picture.rescale(from: old, to: new) }
    for i in overlays.indices { overlays[i].rescale(from: old, to: new) }
    if let range = selection {
      let a = Int((Double(range.lowerBound) * new.fps / old.fps).rounded())
      let b = Int((Double(range.upperBound) * new.fps / old.fps).rounded())
      selection = a < b ? a..<b : nil
    }
  }
}

extension Studio {
  var overlays: [TextOverlay] { editing.overlays }
  var library: [Int: MediaSource] {
    let keys = Set(editing.library).union(clips.map(\.art))
    return sources.filter { keys.contains($0.key) }
  }

  func unlocked(_ layer: Int) -> Bool {
    editing.tracks.indices.contains(layer) && !editing.tracks[layer].locked
  }

  func accepts(_ layer: Int, video: Bool, audio: Bool) -> Bool {
    guard unlocked(layer) else { return false }
    switch editing.tracks[layer].content {
    case .linked: return true
    case .picture: return video && !audio
    case .sound: return audio && !video
    }
  }

  func projectClips(_ raw: inout [Clip]) {
    let stale = Set(editing.workshop.links.filter(\.stale).map(\.art))
    let solo = editing.tracks.contains(where: \.solo)
    var hasFades = false
    for i in raw.indices {
      let id = raw[i].id
      let track = editing.tracks[raw[i].layer]
      let item = editing.items[id] ?? ClipOptions()
      raw[i].content = item.content
      raw[i].picture = item.picture
      raw[i].audio = item.audio
      raw[i].staleScene = stale.contains(raw[i].art)
      raw[i].trackHidden = track.hidden
      raw[i].trackMuted = track.mute || (solo && !track.solo)
      raw[i].mixScale = track.gain * editing.masterGain * item.audio.busGain
      raw[i].pan = track.pan
      if raw[i].fadeIn > 0 || raw[i].fadeOut > 0 || raw[i].crossfade > 0 { hasFades = true }
    }
    // Apply timing from this snapshot before checking handles. A sync
    // adjustment can change available audio without a picture edit.
    if hasFades { raw.constrainFades(in: timeline) }
    syncOffsets.removeAll(keepingCapacity: true)
    var pairs = [UUID: Int]()
    for i in raw.indices {
      guard let sync = editing.items[raw[i].id]?.sync else { continue }
      guard let other = pairs[sync] else {
        pairs[sync] = i
        continue
      }
      let video = raw[i].hasVideo ? raw[i] : raw[other]
      let audio = raw[i].hasVideo ? raw[other] : raw[i]
      let delta = audio.position - audio.sourceOffset - video.position + video.sourceOffset
      if delta != 0 {
        syncOffsets[video.id] = delta
        syncOffsets[audio.id] = delta
      }
    }
    if !raw.isEmpty { raw[0].overlays = editing.overlays }
  }

  // Metadata and CutCore use the same snapshot token. Dropping redo or
  // evicting a snapshot also drops its metadata and unused file grants.
  func reload(_ proposal: EditingState? = nil, opening: Bool = false) {
    let token = EJCutSnapshotToken(timeline)
    if opening {
      currentLinks = [:]
      linkHistory = [:]
    } else if let savedLinks = linkHistory[token] {
      currentLinks = savedLinks
      for (art, source) in savedLinks { sources[art] = source }
    } else if !currentLinks.isEmpty {
      linkHistory[token] = currentLinks
    }
    var result = Self.read(timeline, motion: motion, sources: sources)
    if opening {
      states = [:]
      sceneClipboard = nil
    }
    if var saved = states[token], !opening {
      // Shared publication changes the document ancestry, even when undoing
      // back to an editing snapshot from before the first publication.
      if let origin = editing.workshop.origin {
        saved.workshop.origin = origin
        if saved.sequenceID == nil { saved.sequenceID = editing.sequenceID }
      }
      editing = saved
    } else {
      var next = proposal ?? editing
      if proposal == nil {
        next.rescale(from: rate, to: VideoFormat.read(timeline)?.rate ?? .standard)
        if !next.items.isEmpty {
          let prior = next.items
          let previousIDs = Set(clips.map(\.id))
          var sliced = Set<Int>()
          for i in result.indices where !previousIDs.contains(result[i].id) {
            let parent = Int(EJCutParent(timeline, i))
            if var inherited = prior[parent] {
              inherited.sync = nil
              next.items[result[i].id] = inherited
              sliced.insert(parent)
            }
          }
          // A transform covers every fragment. A transition belongs only
          // to the fragment that keeps the outgoing source boundary.
          if !sliced.isEmpty {
            var ends = [Int: Int]()
            for c in clips where sliced.contains(c.id) { ends[c.id] = c.sourceOffset + c.frames }
            for (i, c) in result.enumerated() {
              let parent = previousIDs.contains(c.id) ? c.id : Int(EJCutParent(timeline, i))
              if let end = ends[parent], c.sourceOffset + c.frames != end {
                next.items[c.id]?.picture.removeTransition()
              }
            }
          }
        }
      }
      if !opening, next.notes == editing.notes, next.sequences == editing.sequences {
        next.followNotes(previous: clips, updated: result)
      }
      if !opening && result.first?.media != nil || (!opening && result.isEmpty) {
        let present = Set(result.map(\.art))
        let removed = Set(clips.compactMap { $0.media == nil ? nil : $0.art }).subtracting(present)
        if !removed.isEmpty { next.library = Array(Set(next.library).union(removed)).sorted() }
      }
      if !next.items.isEmpty {
        let ids = Set(result.map(\.id))
        next.items = next.items.filter { ids.contains($0.key) && $0.value != ClipOptions() }
      }
      if let range = next.selection {
        let last = result.map(\.end).max() ?? 0
        next.selection =
          range.lowerBound < last ? range.lowerBound..<min(last, range.upperBound) : nil
      }
      if next.comparisons?.isEmpty == true { next.comparisons = nil }
      if next.notes?.isEmpty == true { next.notes = nil }
      if next.sequences?.isEmpty != false {
        next.sequences = nil
        if next.specialist == nil { next.sequenceID = nil }
        if next.sequenceName == "Main" { next.sequenceName = nil }
      }
      if !opening && next.specialist?.links.isEmpty == false {
        next.invalidateScene(
          previous: editing, old: clips, new: result,
          canvasChanged: format != VideoFormat.read(timeline))
      }
      editing = next
      states[token] = next
    }
    if states.count > 129 || hasAbandonedRedo {
      states = states.filter { EJCutHasSnapshot(timeline, $0.key) }
      linkHistory = linkHistory.filter { states[$0.key] != nil }
    }
    hasAbandonedRedo = canRedo
    projectClips(&result)
    clips = result
  }

  @discardableResult
  func publish(
    _ proposed: [Clip], state: EditingState, canvas: VideoFormat?, opening: Bool = false,
    gains: [Double]? = nil
  ) -> Bool {
    guard independent, proposed.count <= 4096, canvas?.isValid != false,
      gains == nil || gains?.count == proposed.count
    else { return false }
    let clock = canvas?.rate ?? .standard
    var state = state
    let ids = Set(proposed.map(\.id))
    state.items = state.items.filter { ids.contains($0.key) && $0.value != ClipOptions() }
    if !opening && proposed.isEmpty { state.keepsProject = true }
    guard (try? state.validate(clips: proposed, rate: clock)) != nil else { return false }
    var unmute = [Int: Double]()
    if !opening {
      for i in clips.indices { unmute[clips[i].id] = unmuteGain(at: i) }
    }
    var records = [EJPlacement]()
    var ramps = [EJAudioFades]()
    for (i, c) in proposed.enumerated() {
      guard c.id > 0, c.id <= Int(UInt32.max), (0...Int(Int32.max)).contains(c.art),
        c.rate == clock, c.duration.isFinite, c.duration > 0, c.duration <= 86400 + 1 / clock.fps,
        c.sourceStart.isFinite, (0...86400).contains(c.sourceStart),
        c.position >= 0, c.position <= clock.frameLimit - c.frames
      else { return false }
      let segment = EJSegment(
        id: UInt64(c.id), source: Int32(c.art), sourceFrames: c.sourceFrames,
        start: Int64(c.sourceOffset), frames: Int64(c.frames), gain: c.gain)
      records.append(
        EJPlacement(
          segment: segment, position: Int64(c.position), layer: Int32(c.layer),
          effect: c.look.rawValue,
          unmuteGain: gains?[i] ?? c.mutedGain ?? (c.gain > 0 ? c.gain : unmute[c.id] ?? 1)))
      ramps.append(c.audioFades)
    }
    let success = records.withUnsafeBufferPointer { p in
      ramps.withUnsafeBufferPointer { f in
        EJCutPublish(
          timeline, revision, p.baseAddress, p.count, canvas?.core ?? EJFormat(),
          Int64(clock.frameLimit), f.baseAddress, Int32(state.tracks.count), opening)
      }
    }
    guard success else { return false }
    playing = false
    if opening {
      var remapped = [Int: Int]()
      for i in proposed.indices where proposed[i].id > Int(UInt32.max) - 4096 {
        var segment = EJSegment()
        if EJCutRead(timeline, i, &segment), Int(segment.id) != proposed[i].id {
          remapped[proposed[i].id] = Int(segment.id)
          state.items[Int(segment.id)] = state.items.removeValue(forKey: proposed[i].id)
        }
      }
      if !remapped.isEmpty, var notes = state.notes {
        for i in notes.indices {
          if let id = notes[i].clipID, let newID = remapped[id] { notes[i].clipID = newID }
        }
        state.notes = notes
      }
    }
    let parked = time
    let target = selectedClip?.id
    reload(state, opening: opening)
    seek(parked, preferring: clips.firstIndex { $0.id == target })
    return true
  }

  @discardableResult func setState(_ state: EditingState) -> Bool {
    state != editing && publish(clips, state: state, canvas: format)
  }
  @discardableResult func setOverlays(_ values: [TextOverlay]) -> Bool {
    var state = editing
    state.overlays = values
    return setState(state)
  }
  @discardableResult func setPicture(_ value: PictureSettings, index: Int) -> Bool {
    guard clips.indices.contains(index), clips[index].hasVideo, unlocked(clips[index].layer) else {
      return false
    }
    var state = editing
    state.items[clips[index].id, default: ClipOptions()].picture = value
    return setState(state)
  }
  @discardableResult func updateTrack(_ track: EditTrack) -> Bool {
    guard editing.tracks.indices.contains(track.layer) else { return false }
    var state = editing
    state.tracks[track.layer] = track
    return setState(state)
  }
  @discardableResult func setMasterGain(_ gain: Double) -> Bool {
    var state = editing
    state.masterGain = gain
    return setState(state)
  }
  func relink(_ replacements: [Int: MediaSource]) throws {
    var changed = sources
    for (art, source) in replacements {
      guard let old = sources[art], old.isOffline, !source.isOffline,
        old.hasVideo == source.hasVideo,
        old.hasAudio == source.hasAudio, old.isStill == source.isStill,
        old.frameCount(at: rate) == source.frameCount(at: rate)
      else { throw CocoaError(.fileReadCorruptFile) }
      changed[art] = source
    }
    guard !replacements.isEmpty else { return }
    for cut in editing.sequences ?? [] {
      let clock = cut.format?.rate ?? .standard
      for part in cut.clips {
        if let source = replacements[part.art], let old = sources[part.art],
          part.offset + part.length > source.frameCount(at: clock)
        {
          throw MissingMedia(id: part.art, name: old.name, rejected: source.name)
        }
      }
    }
    var state = editing
    state.invalidateSceneSources(Set(replacements.keys), active: clips)
    let old = sources
    let previous = currentLinks
    currentLinks.merge(replacements) { _, new in new }
    sources = changed
    guard publish(clips, state: state, canvas: format) else {
      sources = old
      currentLinks = previous
      throw CocoaError(.fileReadCorruptFile)
    }
    let originals = old.filter { replacements[$0.key] != nil && previous[$0.key] == nil }
    if !originals.isEmpty {
      for token in states.keys where token != EJCutSnapshotToken(timeline) {
        if linkHistory[token] == nil {
          linkHistory[token] = originals
        } else {
          linkHistory[token]?.merge(originals) { existing, _ in existing }
        }
      }
    }
  }
}
