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
  fileprivate let saveVersion: Int
  fileprivate var checkedDate = false
  fileprivate var checkedDuration = false

  init(_ item: ProjectItem, saveVersion: Int = 0) {
    self.item = item
    self.saveVersion = saveVersion
    switch item {
    case .recent(let entry):
      id = .recent(entry.id)
      title = entry.title
    case .draft(let draft):
      id = .draft(draft.url)
      title = draft.url.deletingPathExtension().lastPathComponent
      modified = draft.modified
      checkedDate = true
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

  // While another window saves or a user removes a card, keep unchanged
  // previews mounted. A rename can reuse the ID, so compare the whole entry.
  static func retained(_ rows: [Self], in entries: [RecentProjects.Entry]) -> [Self] {
    rows.filter { row in
      guard case .recent(let entry) = row.item else { return false }
      return entries.contains(entry)
    }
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
  private(set) var rows: [ProjectRow]

  init(
    _ items: [ProjectItem], reusing previous: Self? = nil,
    saveVersion: (RecentProjects.Entry) -> Int = { _ in 0 }
  ) {
    let cached = Dictionary(uniqueKeysWithValues: (previous?.rows ?? []).map { ($0.id, $0) })
    rows = items.map { item in
      let version: Int
      if case .recent(let entry) = item { version = saveVersion(entry) } else { version = 0 }
      let row = ProjectRow(item, saveVersion: version)
      guard let old = cached[row.id], old.item == item, old.saveVersion == version else {
        return row
      }
      // A disconnected volume may have returned since the last visit.
      if old.checkedDate && old.modified == nil || old.checkedDuration && old.duration == nil {
        return row
      }
      return old
    }
  }

  mutating func prepare(for order: ProjectOrder, in recents: RecentProjects) async throws {
    guard order.byDate || order.byDuration else { return }
    try await withThrowingTaskGroup(of: (Int, ProjectMetadata?).self) { group in
      // At most two file-provider requests, even for an unbounded drafts folder.
      var active = 0
      for index in rows.indices {
        if order.byDuration ? rows[index].checkedDuration : rows[index].checkedDate { continue }
        try Task.checkCancellation()
        let item = rows[index].item
        group.addTask {
          try Task.checkCancellation()
          let url = try? await item.resolve(in: recents)
          guard let url else { return (index, nil) }
          let metadata = try? await ProjectFile.metadata(url, includeDuration: order.byDuration)
          return (index, metadata)
        }
        active += 1
        if active == 2, let (i, metadata) = try await group.next() {
          update(i, metadata, order)
          active -= 1
        }
      }
      for try await (i, metadata) in group { update(i, metadata, order) }
    }
    try Task.checkCancellation()
  }

  private mutating func update(_ i: Int, _ metadata: ProjectMetadata?, _ order: ProjectOrder) {
    rows[i].checkedDate = true
    rows[i].checkedDuration = order.byDuration
    rows[i].modified = metadata?.modified ?? rows[i].modified
    rows[i].duration = metadata?.duration
  }

  // Sort large draft collections off the main actor.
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
  @State private var recentIndex: ProjectIndex?
  @State private var draftIndex: ProjectIndex?
  @State private var rows: [ProjectRow] = []
  @State private var error: String?

  enum Source: Equatable {
    case recent(Int)
    case drafts(Int)
  }

  struct Request: Equatable {
    let collection: Source
    let order: ProjectOrder
  }

  enum Results {
    case loading
    case failure(String)
    case empty, noMatches
    case items([ProjectRow])
  }

  var tab: Binding<Bool> { $showDrafts }
  var filtering: Bool { !query.isEmpty }
  var order: ProjectOrder { showDrafts ? draftOrder : recentOrder }

  func request(_ recents: RecentProjects) -> Request {
    Request(
      collection: showDrafts ? .drafts(recents.draftRevision) : .recent(recents.revision),
      order: order)
  }

  func load(_ request: Request, recents: RecentProjects, draftFolder: URL) async {
    do {
      var next: ProjectIndex
      switch request.collection {
      case .drafts:
        if request.collection == loaded?.collection, let draftIndex {
          next = draftIndex
        } else {
          let drafts = try await LocalDraft.list(in: draftFolder)
          next = ProjectIndex(drafts.map(ProjectItem.draft), reusing: draftIndex)
        }
      case .recent:
        if request.collection == loaded?.collection, let recentIndex {
          next = recentIndex
        } else {
          next = ProjectIndex(
            recents.entries.map(ProjectItem.recent), reusing: recentIndex,
            saveVersion: recents.saveVersion)
        }
      }
      try await next.prepare(for: request.order, in: recents)
      let sorted = await next.ordered(by: request.order)
      try Task.checkCancellation()
      switch request.collection {
      case .drafts: draftIndex = next
      case .recent: recentIndex = next
      }
      rows = sorted
      error = nil
    } catch {
      guard !Task.isCancelled else { return }
      draftIndex = nil
      rows = []
      self.error = error.localizedDescription
    }
    loaded = request
  }

  func results(for request: Request, recents: RecentProjects) -> Results {
    let visible: [ProjectRow]
    if case .recent = request.collection, request.order == .recent {
      guard !recents.entries.isEmpty else { return .empty }
      visible = recents.entries.map { ProjectRow(.recent($0)) }
    } else if loaded?.collection == request.collection {
      if let error { return .failure(error) }
      guard !rows.isEmpty else { return .empty }
      visible = rows
    } else if case .recent = request.collection, case .recent = loaded?.collection {
      guard !recents.entries.isEmpty else { return .empty }
      visible = ProjectRow.retained(rows, in: recents.entries)
      guard !visible.isEmpty else { return .loading }
    } else {
      return .loading
    }
    let matches = ProjectRow.filtered(visible, query: query)
    return matches.isEmpty ? .noMatches : .items(matches)
  }

  // Keep the current cards and their labels visible until the new order is ready.
  var displayedOrder: ProjectOrder {
    if order == .recent { return .recent }
    switch loaded?.collection {
    case .drafts where showDrafts, .recent where !showDrafts: return loaded?.order ?? order
    default: return order
    }
  }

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
    let layout =
      textSize >= .xxLarge
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
      : AnyLayout(HStackLayout(spacing: 10))
    layout {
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
          .padding(.trailing, query.isEmpty ? 10 : 0)
        if !query.isEmpty {
          Button {
            query = ""
          } label: {
            Image(systemName: "xmark.circle.fill").frame(width: 38, height: 44).contentShape(.rect)
          }
          .foregroundStyle(.secondary).accessibilityLabel("Clear search")
          .keyboardShortcut(.cancelAction)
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
          Text(order.label)
          Image(systemName: "chevron.down").font(.caption2)
        }
        .font(.callout.weight(.medium)).dynamicTypeSize(...DynamicTypeSize.xxxLarge).padding(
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
