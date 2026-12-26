import SwiftUI

struct RoughSelect: Identifiable {
  var id = UUID()
  var art: Int?
  var frames: Range<Int>
  var title, reason: String

  static func merged(_ list: [Range<Int>]) -> [Range<Int>] {
    var result = [Range<Int>]()
    for span in list.sorted(by: { $0.lowerBound < $1.lowerBound }) where !span.isEmpty {
      if let last = result.last, last.upperBound >= span.lowerBound {
        result[result.count - 1] = last.lowerBound..<max(last.upperBound, span.upperBound)
      } else {
        result.append(span)
      }
    }
    return result
  }
  static func suggest(_ studio: Studio, spoken: Bool, query: String) -> [Self] {
    if spoken {
      let phrase = query.trimmingCharacters(in: .whitespacesAndNewlines)
      return studio.overlays.filter {
        $0.kind == .caption && $0.start < studio.lookup.end
          && (phrase.isEmpty || $0.displayText.localizedCaseInsensitiveContains(phrase))
      }
      .sorted { $0.start < $1.start }.prefix(4096).map {
        Self(
          frames: $0.start..<min($0.end, studio.lookup.end), title: $0.displayText,
          reason: phrase.isEmpty
            ? String(localized: "Captioned speech, skipping gaps")
            : String(localized: "Contains the requested phrase"))
      }
    }
    var result = [Self]()
    let library = studio.library
    for (art, card) in studio.editing.catalog.cards.sorted(by: { $0.key < $1.key }) {
      guard let source = library[art], !source.isOffline, card.rating != .rejected else { continue }
      let frames = 0..<Int(source.frameCount(at: studio.rate))
      var list = merged(
        card.picks.filter { $0.rating == .favorite }.map { $0.frames.clamped(to: frames) })
      let whole = list.isEmpty
      if whole && card.rating == .favorite { list = [0..<source.initialFrames(at: studio.rate)] }
      for rejected in merged(card.picks.filter { $0.rating == .rejected }.map(\.frames)) {
        list = list.flatMap { range -> [Range<Int>] in
          guard rejected.overlaps(range) else { return [range] }
          return [
            range.lowerBound..<max(range.lowerBound, rejected.lowerBound),
            min(rejected.upperBound, range.upperBound)..<range.upperBound,
          ].filter { !$0.isEmpty }
        }
      }
      for range in list where !range.isEmpty {
        result.append(
          Self(
            art: art, frames: range, title: source.name,
            reason: whole
              ? String(localized: "Favorite take, excluding rejected frames")
              : String(localized: "Marked as a favorite range")))
        if result.count == 4096 { return result }
      }
    }
    return result
  }

  static func assemble(_ selected: [Self], studio: Studio) throws -> Studio {
    guard !selected.isEmpty else { throw WorkshopError.empty }
    if selected.first?.art == nil {
      guard let draft = studio.transcriptDraft(keeping: merged(selected.map(\.frames))) else {
        throw WorkshopError.invalid
      }
      return draft
    }
    let draft = Studio(motion: studio.motion, independent: true, empty: true)
    draft.sources = studio.sources
    draft.nextSourceID = studio.nextSourceID
    var shots = [Clip]()
    var position = 0
    for s in selected {
      guard let art = s.art, let source = studio.sources[art],
        position <= studio.rate.frameLimit - s.frames.count
      else { throw WorkshopError.invalid }
      shots.append(
        Clip(
          id: shots.count + 1, art: art, title: source.name,
          duration: Double(s.frames.count) / studio.rate.fps, gain: 1,
          sourceStart: Double(s.frames.lowerBound) / studio.rate.fps, position: position,
          sourceFrames: source.frameCount(at: studio.rate), media: source, rate: studio.rate))
      position += s.frames.count
    }
    guard draft.publish(shots, state: EditingState(), canvas: studio.format, opening: true) else {
      throw WorkshopError.invalid
    }
    return draft
  }
}

struct RoughCutPanel: View {
  @ObservedObject var studio: Studio
  @State private var spoken = false
  @State private var query = ""
  @State private var name = "Selects"
  @State private var rows = [RoughSelect]()
  @State private var ignored = Set<UUID>()
  @State private var stamp: EditStamp?
  @State private var draft: Studio?
  @State private var message = ""
  private func suggest() {
    draft = nil
    ignored = []
    message = ""
    stamp = EditStamp(studio)
    rows = RoughSelect.suggest(studio, spoken: spoken, query: query)
  }
  var body: some View {
    Form {
      Section {
        Picker("Choose material", selection: $spoken) {
          Text("Favorites").tag(false)
          Text("Transcript").tag(true)
        }.pickerStyle(.segmented)
        if spoken { TextField("Optional phrase or speaker", text: $query).onSubmit(suggest) }
        Button("Suggest selects", systemImage: "sparkles") { suggest() }
      } footer: {
        if spoken {
          Text(
            "Keeps the edited timeline during matching captions. Overlapping passages play once.")
        } else {
          Text(
            "Mark favorites in Media library. Uses raw takes in library order, including original sound. Review private content again before sharing."
          )
        }
      }
      if !message.isEmpty { Text(message) }
      if stamp != nil && rows.isEmpty { Text("No matches. Check the source list or caption text.") }
      if !rows.isEmpty {
        Section {
          if let draft, let stamp {
            ReviewPlayer(studio: draft, start: 0).id(ObjectIdentifier(draft))
            TextField("Sequence name", text: $name)
            Button("Save as separate sequence", systemImage: "rectangle.stack.badge.plus") {
              do {
                try studio.addCandidate(draft, name: name, stamp: stamp)
                message = String(localized: "Saved. Open the new version in Sequences.")
              } catch { message = error.localizedDescription }
            }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || name.count > 100)
          } else {
            Button("Preview rough cut", systemImage: "play.rectangle") {
              do {
                guard stamp == EditStamp(studio) else { throw WorkshopError.stale }
                draft = try RoughSelect.assemble(
                  rows.filter { !ignored.contains($0.id) }, studio: studio)
              } catch { message = error.localizedDescription }
            }.disabled(ignored.count == rows.count)
          }
        } header: {
          Text("\(rows.count-ignored.count) of \(rows.count) selected")
        }
        ForEach(rows) { row in
          Toggle(
            isOn: Binding(
              get: { !ignored.contains(row.id) },
              set: { v in
                draft = nil
                if v { ignored.remove(row.id) } else { ignored.insert(row.id) }
              })
          ) {
            VStack(alignment: .leading, spacing: 4) {
              Text(row.title).lineLimit(2)
              Text(row.reason).font(.caption).foregroundStyle(.secondary)
              Text("\(row.frames.lowerBound) – \(row.frames.upperBound-1)").font(
                .caption.monospacedDigit())
            }
          }
        }
      }
    }.formStyle(.grouped).navigationTitle("Suggested rough cut").onAppear { suggest() }
      .onChange(of: spoken) { suggest() }.onChange(of: query) {
        draft = nil
        rows = []
        stamp = nil
      }
      .onChange(of: studio.playbackKey) {
        draft = nil
        rows = []
        stamp = nil
      }
  }
}
