import Foundation

struct EditNote: Codable, Equatable, Identifiable, Sendable {
  enum Kind: String, Codable, CaseIterable, Sendable {
    case timeline = "Timeline"
    case clip = "Clip"
    case chapter = "Chapter"
  }
  var id = UUID()
  var kind: Kind
  var title: String
  var detail: String
  var frame: Int
  var clipID: Int?
  var sourceFrame: Int?

  func at(_ clips: [Clip]) -> Int {
    guard let clipID, let sourceFrame, let c = clips.first(where: { $0.id == clipID }) else {
      return frame
    }
    return max(c.position, min(c.end - 1, c.position + sourceFrame - c.sourceOffset))
  }
  func valid(_ clock: FrameRate) -> Bool {
    !title.isEmpty && title.count <= 128 && detail.count <= 8192
      && (0..<clock.frameLimit).contains(frame)
      && (kind != .clip || (clipID != nil && sourceFrame != nil))
      && (sourceFrame.map { (0..<clock.frameLimit).contains($0) } ?? true)
  }
}

struct SavedStill: Codable, Equatable, Identifiable, Sendable {
  var id = UUID()
  var title: String
  var jpeg: Data
}

/// Inactive sequences store edit decisions only and share the document's source table.
/// Keeping a flat record avoids recursive snapshots, file grants or rendered frames.
struct AlternateCut: Codable, Equatable, Identifiable, Sendable {
  struct Part: Codable, Equatable, Sendable {
    var id, art, position, offset, length, layer, fadeIn, fadeOut, crossfade: Int
    var gain, unmute: Double
    var look: Int32
    init(_ c: Clip) {
      id = c.id
      art = c.art
      position = c.position
      offset = c.sourceOffset
      length = c.frames
      layer = c.layer
      fadeIn = c.fadeIn
      fadeOut = c.fadeOut
      crossfade = c.crossfade
      gain = c.gain
      unmute = c.mutedGain ?? (c.gain > 0 ? c.gain : 1)
      look = c.look.rawValue
    }
    func clip(_ sources: [Int: MediaSource], _ rate: FrameRate) -> Clip? {
      guard let m = sources[art], let style = VideoLook(rawValue: look), offset >= 0, length > 0,
        length <= m.frameCount(at: rate), offset <= Int(m.frameCount(at: rate)) - length
      else { return nil }
      return Clip(
        id: id, art: art, title: m.name, duration: Double(length) / rate.fps, gain: gain,
        sourceStart: Double(offset) / rate.fps, position: position, layer: layer, look: style,
        sourceFrames: m.frameCount(at: rate), media: m, rate: rate, fadeIn: fadeIn,
        fadeOut: fadeOut, crossfade: crossfade)
    }
  }
  var id = UUID()
  var name: String
  var clips: [Part]
  var tracks: [EditTrack]
  var items: [Int: ClipOptions]
  var overlays: [TextOverlay]
  var notes: [EditNote]?
  var selection: Range<Int>?
  var gain: Double
  var format: VideoFormat?
  var custom: Bool
  var playhead: Int

  init(studio: Studio, name: String, empty: Bool = false) {
    let s = studio.editing
    self.name = name
    clips = empty ? [] : studio.clips.map(Part.init)
    tracks = s.tracks
    items = empty ? [:] : s.items
    overlays = empty ? [] : s.overlays
    notes = empty ? nil : s.notes
    selection = empty ? nil : s.selection
    gain = s.masterGain
    format = studio.format
    custom = s.customCanvas
    playhead = empty ? 0 : studio.playheadFrame
  }
  func fill(_ state: inout EditingState) {
    state.tracks = tracks
    state.items = items
    state.overlays = overlays
    state.notes = notes
    state.selection = selection
    state.masterGain = gain
    state.customCanvas = custom
    state.sequenceName = name
    state.sequenceID = id
  }

  var isValid: Bool {
    guard !name.isEmpty, name.count <= 100, clips.count <= 4096, format?.isValid != false else {
      return false
    }
    let rate = format?.rate ?? .standard
    var state = EditingState()
    fill(&state)
    let ids = Set(clips.map(\.id))
    guard ids.count == clips.count, (try? state.validateMetadata(ids: ids, rate: rate)) != nil,
      (0..<rate.frameLimit).contains(playhead)
    else { return false }
    var ends = Array(repeating: 0, count: tracks.count)
    for c in clips.sorted(by: { $0.position < $1.position }) {
      guard (1...Int(UInt32.max)).contains(c.id),
        (Studio.reel.count...Int(Int32.max)).contains(c.art),
        tracks.indices.contains(c.layer), c.position >= ends[c.layer], c.offset >= 0,
        (1...rate.frameLimit).contains(c.length), c.position <= rate.frameLimit - c.length,
        c.offset <= rate.frameLimit - c.length, (0...2).contains(c.gain), c.unmute > 0,
        c.unmute <= 2,
        (0...c.length).contains(c.fadeIn), (0...(c.length - c.fadeIn)).contains(c.fadeOut),
        (0...c.length).contains(c.crossfade), VideoLook(rawValue: c.look) != nil
      else { return false }
      ends[c.layer] = c.position + c.length
    }
    return true
  }
}

extension EditingState {
  var usesCreatorFeatures: Bool {
    organization != nil || notes != nil || comparisons != nil || sequences != nil
      || sequenceName != nil
      || items.values.contains { $0.audioSettings != nil || $0.picture.hasCreatorEdits }
      || overlays.contains { $0.speaker != nil || $0.language != nil || $0.rtl != nil }
  }
  func validCreatorMetadata(rate: FrameRate) -> Bool {
    let list = notes ?? []
    let stills = comparisons ?? []
    let cuts = sequences ?? []
    return list.count <= 10000 && Set(list.map(\.id)).count == list.count
      && list.allSatisfy { $0.valid(rate) }
      && stills.count <= 16 && Set(stills.map(\.id)).count == stills.count
      && stills.allSatisfy {
        $0.jpeg.count <= 1_500_000 && $0.title.count <= 128 && !$0.jpeg.isEmpty
      }
      && cuts.count <= 24 && Set(cuts.map(\.id)).count == cuts.count && cuts.allSatisfy(\.isValid)
      && (sequenceName?.count ?? 0) <= 100 && !cuts.contains { $0.id == sequenceID }
  }
  mutating func rescaleNotes(from: FrameRate, to: FrameRate) {
    func scale(_ n: Int) -> Int {
      min(to.frameLimit - 1, Int((Double(n) * to.fps / from.fps).rounded()))
    }
    guard var values = notes else { return }
    for i in values.indices {
      values[i].frame = scale(values[i].frame)
      values[i].sourceFrame = values[i].sourceFrame.map(scale)
    }
    notes = values
  }
  mutating func remapCreatorMedia(_ ids: [Int: Int]) throws {
    catalog.remap(ids)
    try remapLinks(ids)
    if var values = sequences {
      for i in values.indices {
        for j in values[i].clips.indices {
          guard let key = ids[values[i].clips[j].art] else {
            throw CocoaError(.fileReadCorruptFile)
          }
          values[i].clips[j].art = key
        }
      }
      sequences = values
    }
  }

  mutating func followNotes(previous: [Clip], updated: [Clip]) {
    guard var values = notes, values.contains(where: { $0.kind == .clip }) else { return }
    let byID = Dictionary(uniqueKeysWithValues: updated.map { ($0.id, $0) })
    let old = Dictionary(uniqueKeysWithValues: previous.map { ($0.id, $0) })
    let fragments = Dictionary(grouping: updated.filter { old[$0.id] == nil }, by: \.art)
    for i in values.indices {
      guard let id = values[i].clipID, let f = values[i].sourceFrame, let before = old[id] else {
        continue
      }
      func contains(_ clip: Clip) -> Bool {
        clip.art == before.art && clip.sourceOffset <= f && f < clip.sourceOffset + clip.frames
      }
      var target = byID[id]
      if target.map(contains) != true {
        target =
          fragments[before.art]?.first(where: { $0.layer == before.layer && contains($0) })
          ?? target
      }
      if let target {
        values[i].clipID = target.id
        values[i].frame = max(
          target.position, min(target.end - 1, target.position + f - target.sourceOffset))
      } else {
        values[i].kind = .timeline
        values[i].clipID = nil
        values[i].sourceFrame = nil
      }
    }
    notes = values
  }
}

extension Studio {
  var orderedNotes: [EditNote] { (editing.notes ?? []).sorted { $0.frame < $1.frame } }

  @discardableResult func duplicateSequence(name: String, empty: Bool = false) -> Bool {
    let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard imported, !label.isEmpty else { return false }
    var state = editing
    state.sequences =
      (state.sequences ?? []) + [AlternateCut(studio: self, name: label, empty: empty)]
    state.sequenceName = state.sequenceName ?? "Main"
    state.sequenceID = state.sequenceID ?? UUID()
    state.library = library.keys.sorted()
    return setState(state)
  }

  @discardableResult func activateSequence(_ id: UUID) -> Bool {
    guard var cuts = editing.sequences, let i = cuts.firstIndex(where: { $0.id == id }) else {
      return false
    }
    let next = cuts[i]
    let clock = next.format?.rate ?? .standard
    let media = library
    let records = next.clips.compactMap { $0.clip(media, clock) }
    guard records.count == next.clips.count else { return false }
    var state = editing
    cuts[i] = AlternateCut(studio: self, name: state.sequenceName ?? "Main")
    if let current = state.sequenceID { cuts[i].id = current }
    state.catalog.rescale(from: rate, to: clock)
    next.fill(&state)
    state.library = media.keys.sorted()
    state.sequences = cuts
    guard publish(records, state: state, canvas: next.format, gains: next.clips.map(\.unmute))
    else { return false }
    seek(Double(next.playhead) / rate.fps)
    return true
  }
}
