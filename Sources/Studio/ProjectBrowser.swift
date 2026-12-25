import SwiftUI

enum ProjectOrder: String, CaseIterable, Sendable {
  case recent, nameAZ, nameZA, newest, oldest, longest, shortest

  var title: String {
    switch self {
    case .recent: "Recently opened"
    case .nameAZ: "Name (A–Z)"
    case .nameZA: "Name (Z–A)"
    case .newest: "Date modified (newest first)"
    case .oldest: "Date modified (oldest first)"
    case .longest: "Duration (longest first)"
    case .shortest: "Duration (shortest first)"
    }
  }

  var label: String {
    switch self {
    case .recent: "Sort by"
    case .nameAZ, .nameZA: "Name"
    case .newest, .oldest: "Modified"
    case .longest, .shortest: "Duration"
    }
  }

  var icon: String {
    switch self {
    case .recent: "arrow.up.arrow.down"
    case .nameAZ, .oldest, .shortest: "arrow.up"
    case .nameZA, .newest, .longest: "arrow.down"
    }
  }

  var byDuration: Bool { self == .longest || self == .shortest }
  var byDate: Bool { self == .newest || self == .oldest }
}

struct ProjectRow: Identifiable, Sendable {
  enum ID: Hashable, Sendable {
    case recent(UUID)
    case draft(URL)
  }

  let item: ProjectItem
  let id: ID
  let title: String
  var modified: Date?
  var duration: Double?

  init(_ item: ProjectItem) {
    self.item = item
    switch item {
    case .recent(let entry):
      id = .recent(entry.id)
      title = entry.title
    case .draft(let draft):
      id = .draft(draft.url)
      title = draft.url.deletingPathExtension().lastPathComponent
      modified = draft.modified
    }
  }

  func detail(_ order: ProjectOrder, compact: Bool = false) -> String {
    let location: String
    switch item {
    case .draft: location = "On this device"
    case .recent(let entry):
      let kind = entry.isDraft ? "Draft · " : entry.isPortable ? "With media · " : ""
      location = kind + entry.detail
    }
    if order.byDuration && (compact || duration == nil) {
      return (duration.map(ProjectThumbnail.durationLabel) ?? "Unknown duration") + " · " + location
    }
    if case .draft = item {
      return modified?.formatted(date: .abbreviated, time: .shortened) ?? "Unknown date"
    }
    if order.byDate {
      let date = modified?.formatted(date: .abbreviated, time: .shortened) ?? "Unknown date"
      return date + " · " + location
    }
    return location
  }

  static func filtered(_ rows: [Self], query: String) -> [Self] {
    let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
    guard !words.isEmpty else { return rows }
    return rows.filter { row in words.allSatisfy { row.title.localizedStandardContains($0) } }
  }

  static func sorted(_ rows: [Self], by order: ProjectOrder) -> [Self] {
    // Preserve the source order for ties. Unavailable projects stay reachable at the end.
    func before<T: Comparable>(_ a: T?, _ b: T?, ascending: Bool) -> Bool {
      guard let a else { return false }
      guard let b else { return true }
      return ascending ? a < b : a > b
    }
    switch order {
    case .recent: return rows
    case .nameAZ, .nameZA:
      let direction: ComparisonResult = order == .nameAZ ? .orderedAscending : .orderedDescending
      return rows.sorted { $0.title.localizedStandardCompare($1.title) == direction }
    case .newest, .oldest:
      return rows.sorted { before($0.modified, $1.modified, ascending: order == .oldest) }
    case .longest, .shortest:
      return rows.sorted { before($0.duration, $1.duration, ascending: order == .shortest) }
    }
  }
}

/// Keep the original collection order alongside any metadata fetched on demand.
/// Changing direction or typing in the search field never reopens a document.
struct ProjectIndex: Sendable {
  var rows: [ProjectRow]
  private var hasDates: Bool
  private var hasDurations = false

  init(_ items: [ProjectItem], drafts: Bool) {
    rows = items.map(ProjectRow.init)
    hasDates = drafts
  }

  mutating func prepare(for order: ProjectOrder, in recents: RecentProjects) async throws {
    guard (order.byDuration && !hasDurations) || (order.byDate && !hasDates) else { return }
    try await withThrowingTaskGroup(of: (Int, ProjectMetadata?).self) { group in
      // Bound file-provider work even for an unbounded local drafts folder.
      for index in rows.indices {
        try Task.checkCancellation()
        let item = rows[index].item
        group.addTask {
          try Task.checkCancellation()
          let url = try? await item.resolve(in: recents)
          guard let url else { return (index, nil) }
          let metadata = try? await ProjectFile.metadata(url, includeDuration: order.byDuration)
          return (index, metadata)
        }
        if index >= 1, let (i, metadata) = try await group.next() { update(i, metadata) }
      }
      for try await (i, metadata) in group { update(i, metadata) }
    }
    try Task.checkCancellation()
    hasDates = true
    if order.byDuration { hasDurations = true }
  }

  private mutating func update(_ i: Int, _ metadata: ProjectMetadata?) {
    rows[i].modified = rows[i].modified ?? metadata?.modified
    rows[i].duration = metadata?.duration
  }

  func ordered(by order: ProjectOrder) async -> [ProjectRow] {
    ProjectRow.sorted(rows, by: order)
  }
}

@MainActor struct ProjectBrowser: DynamicProperty {
  @State private var query = ""
  @AppStorage("EdiJoon.recentOrder") private var recentOrder = ProjectOrder.recent
  @AppStorage("EdiJoon.draftOrder") private var draftOrder = ProjectOrder.newest
  @State var showDrafts = false
  @State private var loaded: Request?
  @State private var index: ProjectIndex?
  @State private var rows: [ProjectRow] = []
  @State private var error: String?

  enum Collection: Equatable {
    case recent(Int)
    case drafts(Int)
  }

  struct Request: Equatable {
    let collection: Collection
    let order: ProjectOrder
  }

  enum Results {
    case loading
    case failure(String)
    case empty, noMatches
    case items([ProjectRow])
  }

  var tab: Binding<Bool> { $showDrafts }
  var filtering: Bool { query.contains { !$0.isWhitespace } }
  var order: ProjectOrder { showDrafts ? draftOrder : recentOrder }

  func request(_ recents: RecentProjects) -> Request {
    Request(
      collection: showDrafts ? .drafts(recents.draftRevision) : .recent(recents.revision),
      order: order)
  }

  func load(_ request: Request, recents: RecentProjects, draftFolder: URL) async {
    do {
      var next: ProjectIndex
      if request.collection == loaded?.collection, let index {
        next = index
      } else {
        switch request.collection {
        case .drafts:
          let drafts = try await LocalDraft.list(in: draftFolder)
          next = ProjectIndex(drafts.map(ProjectItem.draft), drafts: true)
        case .recent:
          next = ProjectIndex(recents.entries.map(ProjectItem.recent), drafts: false)
        }
      }
      try await next.prepare(for: request.order, in: recents)
      let sorted = await next.ordered(by: request.order)
      try Task.checkCancellation()
      index = next
      rows = sorted
      error = nil
    } catch {
      guard !Task.isCancelled else { return }
      index = nil
      rows = []
      self.error = error.localizedDescription
    }
    loaded = request
  }

  func results(for request: Request) -> Results {
    guard loaded?.collection == request.collection else { return .loading }
    if let error { return .failure(error) }
    guard !rows.isEmpty else { return .empty }
    let matches = ProjectRow.filtered(rows, query: query)
    return matches.isEmpty ? .noMatches : .items(matches)
  }

  // Keep the current cards and their labels visible until the new order is ready.
  var displayedOrder: ProjectOrder { loaded?.order ?? order }

  var controls: some View {
    ProjectSearchControls(
      query: $query, order: showDrafts ? $draftOrder : $recentOrder, drafts: showDrafts,
      sorting: displayedOrder != order)
  }

  var noMatches: some View {
    VStack(spacing: 10) {
      Image(systemName: "magnifyingglass").font(.title).foregroundStyle(.secondary)
        .accessibilityHidden(true)
      Text(showDrafts ? "No matching drafts" : "No matching projects").font(.headline)
      Button("Clear Search") { query = "" }
        .buttonStyle(.plain).foregroundStyle(TimelineDesign.tandem.focus).frame(minHeight: 44)
    }
    .frame(maxWidth: .infinity).padding(.vertical, 32)
  }
}

private struct ProjectSearchControls: View {
  @Binding var query: String
  @Binding var order: ProjectOrder
  let drafts: Bool
  let sorting: Bool
  @Environment(\.dynamicTypeSize) private var textSize
  @FocusState private var focused: Bool
  private let d = TimelineDesign.tandem
  private let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

  var body: some View {
    HStack(spacing: 10) {
      HStack(spacing: 0) {
        Button {
          focused = true
        } label: {
          Image(systemName: "magnifyingglass").frame(width: 38, height: 44).contentShape(.rect)
        }
        .accessibilityLabel("Focus search").keyboardShortcut("f", modifiers: .command)
        .foregroundStyle(focused ? d.focus : d.ink.opacity(0.55))
        TextField(drafts ? "Search drafts" : "Search projects", text: $query)
          .textFieldStyle(.plain).focused($focused).autocorrectionDisabled()
          .submitLabel(.search).onSubmit { focused = false }
          .onKeyPress(.escape) {
            guard !query.isEmpty else { return .ignored }
            query = ""
            return .handled
          }
          .padding(.trailing, query.isEmpty ? 10 : 0)
        if !query.isEmpty {
          Button {
            query = ""
          } label: {
            Image(systemName: "xmark.circle.fill").frame(width: 38, height: 44).contentShape(.rect)
          }
          .foregroundStyle(.secondary).accessibilityLabel("Clear search")
        }
      }
      .frame(maxWidth: .infinity)
      .background(d.ink.opacity(0.06), in: shape)
      .overlay { shape.strokeBorder(focused ? d.focus.opacity(0.65) : d.ink.opacity(0.08)) }

      Menu {
        Picker("Sort by", selection: $order) {
          ForEach(ProjectOrder.allCases.filter { !drafts || $0 != .recent }, id: \.self) {
            Text($0.title).tag($0)
          }
        }
        .pickerStyle(.inline)
      } label: {
        HStack(spacing: 6) {
          if sorting {
            ProgressView().controlSize(.small)
          } else {
            Image(systemName: order.icon)
          }
          if textSize < .xxLarge { Text(order.label) }
          Image(systemName: "chevron.down").font(.caption2)
        }
        .font(.callout.weight(.medium)).dynamicTypeSize(...DynamicTypeSize.xxLarge).padding(
          .horizontal, 12
        ).frame(minHeight: 44)
        .background(d.ink.opacity(0.06), in: shape).contentShape(shape)
      }
      .menuStyle(.button).menuIndicator(.hidden).fixedSize()
      .accessibilityLabel("Sort projects").accessibilityValue(order.title).help(order.title)
    }
    .buttonStyle(.plain)
  }
}
