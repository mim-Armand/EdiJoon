import Foundation

/// Source choices use the same media identifiers as the project library.
/// A range refers to source frames, even if its timeline use moves or is deleted.
struct MediaCatalog: Codable, Equatable, Sendable {
  enum Rating: String, Codable, CaseIterable, Sendable {
    case neutral = "Unrated"
    case favorite = "Favorite"
    case rejected = "Rejected"
    var icon: String {
      switch self {
      case .neutral: "circle"
      case .favorite: "star.fill"
      case .rejected: "xmark.circle"
      }
    }
  }

  struct Pick: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var frames: Range<Int>
    var rating: Rating
    // Conform each switch from the first frame grid to avoid accumulating rounding errors.
    var seconds: Range<Double>?

    func visible(in count: Int) -> Range<Int> {
      let a = min(count - 1, frames.lowerBound)
      return a..<min(count, frames.upperBound)
    }
  }

  struct Card: Codable, Equatable, Sendable {
    var bin = ""
    var tags: [String] = []
    var rating: Rating = .neutral
    var picks: [Pick] = []

    static func parseTags(_ text: String) -> [String] {
      var seen = Set<String>()
      return text.components(separatedBy: CharacterSet(charactersIn: ",،")).compactMap {
        let name = $0.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && seen.insert(name.lowercased()).inserted ? name : nil
      }
    }
    var isValid: Bool {
      bin.count <= 80 && tags.count <= 64 && tags.allSatisfy { !$0.isEmpty && $0.count <= 80 }
        && picks.count <= 512 && Set(picks.map(\.id)).count == picks.count
        && picks.allSatisfy {
          !$0.frames.isEmpty && $0.frames.lowerBound >= 0
            && $0.frames.upperBound <= 86_400_000 && $0.rating != .neutral
            && ($0.seconds.map { !$0.isEmpty && $0.lowerBound >= 0 && $0.upperBound <= 86401 }
              ?? true)
        }
    }
  }

  enum Filter: String, Codable, CaseIterable, Sendable {
    case all = "All sources"
    case favorites = "Favorites"
    case rejected = "Rejected"
    case used = "In use"
    case unused = "Unused"
    case offline = "Offline"
  }

  struct Search: Codable, Hashable, Sendable {
    var text = ""
    var bin = ""
    var filter: Filter = .all
    var title: String {
      [bin, filter == .all ? "" : NSLocalizedString(filter.rawValue, comment: ""), text].filter {
        !$0.isEmpty
      }.joined(
        separator: " · ")
    }

    func matches(_ media: MediaSource, card: Card, uses: Int) -> Bool {
      guard bin.isEmpty || bin == card.bin else { return false }
      switch filter {
      case .favorites:
        guard card.rating == .favorite || card.picks.contains(where: { $0.rating == .favorite })
        else { return false }
      case .rejected:
        guard card.rating == .rejected || card.picks.contains(where: { $0.rating == .rejected })
        else { return false }
      case .used: guard uses > 0 else { return false }
      case .unused: guard uses == 0 else { return false }
      case .offline: guard media.isOffline else { return false }
      case .all: break
      }
      let words = text.split(whereSeparator: \.isWhitespace)
      guard !words.isEmpty else { return true }
      let fields = [media.name, card.bin] + card.tags
      return words.allSatisfy { word in
        fields.contains { $0.localizedCaseInsensitiveContains(String(word)) }
      }
    }
  }

  var cards: [Int: Card] = [:]
  var searches: [Search] = []
  var bins: [String] {
    Set(cards.values.map(\.bin).filter { !$0.isEmpty }).sorted {
      $0.localizedStandardCompare($1) == .orderedAscending
    }
  }
  var isEmpty: Bool { cards.isEmpty && searches.isEmpty }
  var isValid: Bool {
    cards.count <= 4096
      && cards.allSatisfy {
        (Studio.reel.count...Int(Int32.max)).contains($0.key) && $0.value.isValid
      }
      && searches.count <= 100 && Set(searches).count == searches.count
      && searches.allSatisfy { !$0.title.isEmpty && $0.text.count <= 200 && $0.bin.count <= 80 }
  }

  mutating func remap(_ ids: [Int: Int]) {
    var updated = [Int: Card]()
    for (old, card) in cards {
      if let mapped = ids[old] { updated[mapped] = card }
    }
    cards = updated
  }

  mutating func rescale(from: FrameRate, to: FrameRate) {
    guard from != to else { return }
    for (key, var card) in cards where !card.picks.isEmpty {
      for i in card.picks.indices {
        let span = card.picks[i].frames
        let lower = Double(span.lowerBound) / from.fps
        let upper = Double(span.upperBound) / from.fps
        let seconds = card.picks[i].seconds ?? (lower..<upper)
        card.picks[i].seconds = seconds
        let a = min(to.frameLimit - 1, Int((seconds.lowerBound * to.fps).rounded()))
        let b = min(to.frameLimit, max(a + 1, Int((seconds.upperBound * to.fps).rounded())))
        card.picks[i].frames = a..<b
      }
      cards[key] = card
    }
  }
}

extension EditingState {
  func sourceUseCounts(in active: [Clip]) -> [Int: Int] {
    var counts = active.reduce(into: [Int: Int]()) { $0[$1.art, default: 0] += 1 }
    for cut in sequences ?? [] {
      for part in cut.clips { counts[part.art, default: 0] += 1 }
    }
    return counts
  }
}

extension Studio {
  struct MatchedSource: Hashable {
    var art: Int
    var offset: Int?
  }
  var matchAtPlayhead: MatchedSource? {
    let frame = playheadFrame
    let i =
      clips.indices.contains(selected) && clips[selected].contains(frame)
      ? selected : lookup.shot(frame, in: clips)
    guard let i, let media = clips[i].media, !media.isOffline else { return nil }
    let c = clips[i]
    return MatchedSource(art: c.art, offset: c.sourceOffset + frame - c.position)
  }

  func sourceUseCounts() -> [Int: Int] {
    editing.sourceUseCounts(in: clips)
  }

  func sourceUses(_ art: Int) -> [Int] {
    clips.indices.filter { clips[$0].art == art }.sorted {
      (clips[$0].position, clips[$0].layer) < (clips[$1].position, clips[$1].layer)
    }
  }

  @discardableResult
  func organize(_ art: Int, card: MediaCatalog.Card) -> Bool {
    guard let source = library[art], card.isValid,
      card.picks.allSatisfy({
        $0.seconds != nil || $0.frames.upperBound <= source.frameCount(at: rate)
      })
    else { return false }
    var state = editing
    state.catalog.cards[art] = card == .init() ? nil : card
    return state == editing || setState(state)
  }
}
