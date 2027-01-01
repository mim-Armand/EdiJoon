import Foundation

/// Coordinate space is the rendered picture, before fitting to a particular monitor.
struct ReviewPoint: Codable, Equatable, Sendable {
  var x, y: Double
  var valid: Bool { (0...1).contains(x) && (0...1).contains(y) }
}
struct FrameComment: Codable, Equatable, Identifiable, Sendable {
  var id = UUID()
  let created: Date
  var author: String
  var body: String
  let version: String
  let frame: Int
  let clock: FrameRate
  let sequence: UUID
  var ink: [[ReviewPoint]]
  var resolved = false
  var movedTo: UUID?
  var movedFrame: Int?
  var movedClock: FrameRate?
  var target: UUID { movedTo ?? sequence }
  func position(at rate: FrameRate) -> Int {
    Int((Double(movedFrame ?? frame) * rate.fps / (movedClock ?? clock).fps).rounded())
  }
  var valid: Bool {
    clock.isValid && (0..<clock.frameLimit).contains(frame) && body.count <= 4096
      && version.count <= 128 && author.count <= 100 && (!body.isEmpty || !ink.isEmpty)
      && ink.count <= 64
      && ink.allSatisfy { (1...512).contains($0.count) && $0.allSatisfy(\.valid) }
      && (movedClock?.isValid != false)
      && (movedFrame.map { (0..<(movedClock ?? clock).frameLimit).contains($0) } ?? true)
      && (movedTo == nil) == (movedFrame == nil) && (movedClock == nil) == (movedFrame == nil)
  }
}

struct ExchangeBase: Codable, Equatable, Sendable {
  let room: UUID
  let version: UUID
}
struct NestedSource: Codable, Equatable, Identifiable, Sendable {
  let id: UUID  // the editable child cut
  var art: Int  // the last rendered recording
  var stale = false
}
struct SpecialistState: Codable, Equatable, Sendable {
  var links = [NestedSource]()
  var feedback = [FrameComment]()
  var origin: ExchangeBase?
  var valid: Bool {
    links.count <= 24 && Set(links.map(\.id)).count == links.count
      && Set(links.map(\.art)).count == links.count
      && links.allSatisfy { (Studio.reel.count...Int(Int32.max)).contains($0.art) }
      && feedback.count <= 2048 && Set(feedback.map(\.id)).count == feedback.count
      && feedback.allSatisfy(\.valid)
  }
}

extension EditingState {
  var workshop: SpecialistState {
    get { specialist ?? .init() }
    set { specialist = newValue == .init() ? nil : newValue }
  }
  var needsSpecialistReader: Bool {
    func advanced(_ options: ClipOptions) -> Bool {
      options.picture.hasSpecialistEdits || options.audio.hasSpecialistEdits
    }
    return specialist != nil || items.values.contains(where: advanced)
      || sequences?.contains(where: { $0.items.values.contains(where: advanced) }) == true
  }
  // If the rendered content changed, its parents must be refreshed from the
  // inside out. Playback can keep using the old immutable recording until then.
  mutating func invalidateScene(
    previous: EditingState, old: [Clip], new: [Clip], canvasChanged: Bool
  ) {
    guard let id = sequenceID, id == previous.sequenceID,
      let value = specialist, let index = value.links.firstIndex(where: { $0.id == id }),
      previous.workshop.links.contains(where: { $0.id == id && $0.art == value.links[index].art }),
      !value.links[index].stale
    else { return }
    guard
      canvasChanged || tracks != previous.tracks || masterGain != previous.masterGain
        || items != previous.items || overlays != previous.overlays
        || old.map(AlternateCut.Part.init) != new.map(AlternateCut.Part.init)
    else { return }
    invalidateSceneSources([value.links[index].art], active: new)
  }

  // A replacement recording may change the pixels or sound without changing
  // a single edit decision. Follow references in inactive cuts as well.
  mutating func invalidateSceneSources(_ changedSources: Set<Int>, active: [Clip]) {
    guard !changedSources.isEmpty, var value = specialist, !value.links.isEmpty else { return }
    var dirty = changedSources
    dirty.formUnion(value.links.lazy.filter(\.stale).map(\.art))
    let cuts = sequences ?? []
    var changed = true
    while changed {
      changed = false
      for i in value.links.indices where !value.links[i].stale {
        let link = value.links[i]
        let affected =
          link.id == sequenceID
          ? active.contains { dirty.contains($0.art) }
          : cuts.first { $0.id == link.id }?.clips.contains { dirty.contains($0.art) } == true
        if dirty.contains(link.art) || affected {
          value.links[i].stale = true
          dirty.insert(value.links[i].art)
          changed = true
        }
      }
    }
    specialist = value
  }
  mutating func remapLinks(_ map: [Int: Int]) throws {
    guard var value = specialist else { return }
    for i in value.links.indices {
      guard let art = map[value.links[i].art] else { throw CocoaError(.fileReadCorruptFile) }
      value.links[i].art = art
    }
    workshop = value
  }
  /// Sequence references must form a DAG even though playback uses immutable renders.
  func hasValidLinks(active: [Int]) -> Bool {
    guard let links = specialist?.links, !links.isEmpty else { return true }
    guard let sequenceID, workshop.valid else { return false }
    let refs = Dictionary(uniqueKeysWithValues: links.map { ($0.art, $0.id) })
    var edges = [sequenceID: Set(active.compactMap { refs[$0] })]
    for cut in sequences ?? [] { edges[cut.id] = Set(cut.clips.compactMap { refs[$0.art] }) }
    guard links.allSatisfy({ edges[$0.id] != nil }) else { return false }
    while !edges.isEmpty {
      let leaves = Set(edges.keys.filter { edges[$0]?.isEmpty == true })
      guard !leaves.isEmpty else { return false }
      for id in leaves { edges[id] = nil }
      for key in edges.keys { edges[key]?.subtract(leaves) }
    }
    return true
  }
}

enum WorkshopError: LocalizedError {
  case sceneRefresh, stale, invalid, handles, locked, source, interval, duration, empty, recursion
  var errorDescription: String? {
    switch self {
    case .sceneRefresh:
      String(
        localized:
          "Open the changed scene in Nested scenes and refresh all uses before exporting or sharing."
      )
    case .stale: String(localized: "The edit changed. Preview again before applying.")
    case .invalid:
      String(localized: "This edit cannot be applied. Check the track layout and project limits.")
    case .handles:
      String(localized: "Choose complete shots and keep both sides of transitions together.")
    case .locked: String(localized: "Unlock the affected tracks first.")
    case .source: String(localized: "Import or relink the original recordings first.")
    case .interval:
      String(localized: "Mark an interval in Scene & range, or choose the whole timeline.")
    case .duration:
      String(
        localized:
          "Keep the original duration and canvas to refresh existing copies. You can also insert this version as a new clip."
      )
    case .empty: String(localized: "No usable material was found for this edit.")
    case .recursion: String(localized: "A scene cannot contain itself, even through another scene.")
    }
  }
}
struct EditStamp: Equatable {
  let project: UUID
  let key: Studio.PlaybackKey
  init(_ studio: Studio) {
    project = studio.projectID
    key = studio.playbackKey
  }
}

extension Studio {
  func draftCut(_ sequence: UUID? = nil) throws -> Studio {
    let draft = Studio(motion: motion, independent: true, empty: true)
    draft.sources = sources
    draft.nextSourceID = nextSourceID
    guard
      draft.publish(
        clips, state: editing, canvas: format, opening: true,
        gains: clips.indices.map { unmuteGain(at: $0) })
    else { throw WorkshopError.invalid }
    if let sequence, sequence != editing.sequenceID {
      guard draft.activateSequence(sequence) else { throw WorkshopError.invalid }
    } else {
      draft.jump(playheadFrame)
    }
    return draft
  }
  func addCandidate(_ candidate: Studio, name: String, stamp: EditStamp) throws {
    guard EditStamp(self) == stamp else { throw WorkshopError.stale }
    guard !candidate.clips.isEmpty,
      candidate.clips.allSatisfy({ sources[$0.art] === $0.media && $0.media != nil })
    else { throw WorkshopError.empty }
    var state = editing
    state.sequenceID = state.sequenceID ?? UUID()
    state.sequenceName = state.sequenceName ?? "Main"
    state.sequences = (state.sequences ?? []) + [AlternateCut(studio: candidate, name: name)]
    state.library = library.keys.sorted()
    guard setState(state) else { throw WorkshopError.invalid }
  }
  func comment(
    _ text: String, by author: String, version: String, ink: [[ReviewPoint]], at frame: Int
  ) -> Bool {
    var state = editing
    let id = state.sequenceID ?? UUID()
    guard (0..<lookup.end).contains(frame) else { return false }
    state.sequenceID = id
    state.workshop.feedback.append(
      FrameComment(
        created: .now, author: author, body: text.trimmingCharacters(in: .whitespacesAndNewlines),
        version: version, frame: frame, clock: rate, sequence: id, ink: ink))
    return setState(state)
  }
  @discardableResult func resolveFeedback(_ id: UUID, resolved: Bool, move: Bool = false) -> Bool {
    var state = editing
    guard let i = state.workshop.feedback.firstIndex(where: { $0.id == id }) else { return false }
    var info = state.workshop
    info.feedback[i].resolved = resolved
    if move {
      let current = state.sequenceID ?? UUID()
      state.sequenceID = current
      info.feedback[i].movedTo = current
      info.feedback[i].movedFrame = playheadFrame
      info.feedback[i].movedClock = rate
    }
    state.workshop = info
    return setState(state)
  }
}
