import Foundation
import SwiftUI

#if os(iOS)
  import UIKit
#endif

struct Chapter: Identifiable, Equatable {
  let title: String
  let range: Range<Int>
  var id: Int { range.lowerBound }
  static func list(_ notes: [EditNote], end: Int) -> [Chapter] {
    let chapters = notes.filter { $0.kind == .chapter && $0.frame >= 0 && $0.frame < end }.sorted {
      $0.frame < $1.frame
    }
    guard let first = chapters.first else { return [] }
    var points = [(Int, String)]()
    if first.frame > 0 { points.append((0, "Opening")) }
    for item in chapters where points.last?.0 != item.frame {
      points.append((item.frame, item.title))
    }
    return points.indices.map { i in
      Chapter(
        title: points[i].1, range: points[i].0..<(i + 1 < points.count ? points[i + 1].0 : end))
    }
  }
  static func text(_ list: [Chapter], rate: FrameRate) -> String {
    list.map { part in
      let t = Int((1000 * Double(part.id) / rate.fps).rounded())
      let time = String(
        format: "%02d:%02d:%02d.%03d", t / 3_600_000, t / 60000 % 60, t / 1000 % 60, t % 1000)
      return time + " " + part.title.components(separatedBy: .newlines).joined(separator: " ")
    }.joined(separator: "\n") + "\n"
  }
}

struct RenderTicket: Identifiable, Codable, Sendable {
  enum Status: String, Codable, Sendable {
    case waiting = "Waiting"
    case running = "Rendering"
    case failed = "Needs attention"
    case ready = "Ready"
    case interrupted = "Interrupted"
  }
  var id = UUID()
  var created = Date()
  var title: String
  var options: ExportOptions
  var master: MasterProfile?
  var graphicsOnly: Bool?
  var interval: Range<Int>?
  var compactMargin: Int?
  var status = Status.waiting
  var issue: String?
  var filename: String {
    let clean = title.components(
      separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " _-")).inverted
    ).joined(separator: "-")
    return String((clean.isEmpty ? "Export" : clean).prefix(46)) + "."
      + fileExtension
  }
  var fileExtension: String {
    if compactMargin != nil { return "edijoonbundle" }
    return master == .png ? "zip" : options.container.rawValue
  }
  func directory(_ root: URL) -> URL {
    root.appendingPathComponent(id.uuidString, isDirectory: true)
  }
  func output(_ root: URL) -> URL { directory(root).appendingPathComponent(filename) }
}

/// Each job owns a frozen linked document. Never substitute the editor's
/// current revision or resume an interrupted writer with a partial output.
actor RenderStore {
  let root: URL
  init(root: URL) { self.root = root }
  func prepare(_ list: [RenderTicket], snapshot: ProjectSnapshot) async throws {
    let stale = Set(snapshot.editing.workshop.links.filter(\.stale).map(\.art))
    guard !snapshot.clips.contains(where: { $0.staleScene || stale.contains($0.art) }) else {
      throw WorkshopError.sceneRefresh
    }
    var snap = snapshot
    // The active sequence is the only input to a render. Do not require
    // absent media belonging solely to another cut.
    snap.library = [:]
    snap.editing.library = []
    snap.editing.sequences = nil
    snap.editing.specialist = nil
    snap.editing.sequenceID = nil
    snap.editing.catalog = MediaCatalog()
    snap.editing.comparisons = nil
    let data = try await ProjectFile.encode(snap)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    var staged = [URL]()
    do {
      for item in list {
        try Task.checkCancellation()
        let dir = item.directory(root)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        staged.append(dir)
        try data.write(to: dir.appendingPathComponent("Edit.edijoon"), options: .atomic)
        try persist(item)
      }
    } catch {
      for url in staged { try? FileManager.default.removeItem(at: url) }
      throw error
    }
  }
  func prepareVersions(_ versions: [(RenderTicket, ProjectSnapshot)]) async throws {
    var staged = [RenderTicket]()
    do {
      for (item, snapshot) in versions {
        try await prepare([item], snapshot: snapshot)
        staged.append(item)
      }
    } catch {
      for item in staged { try? remove(item) }
      throw error
    }
  }
  func persist(_ item: RenderTicket) throws {
    let file = item.directory(root).appendingPathComponent("Job.json")
    try JSONEncoder().encode(item).write(to: file, options: .atomic)
  }
  func documents() throws -> [URL] {
    guard FileManager.default.fileExists(atPath: root.path) else { return [] }
    return try FileManager.default.contentsOfDirectory(
      at: root, includingPropertiesForKeys: [.isSymbolicLinkKey]
    ).compactMap { dir in
      guard UUID(uuidString: dir.lastPathComponent) != nil,
        try dir.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false
      else { return nil }
      return dir.appendingPathComponent("Edit.edijoon")
    }
  }
  func recover() -> [RenderTicket] {
    let urls =
      (try? FileManager.default.contentsOfDirectory(
        at: root, includingPropertiesForKeys: [.isSymbolicLinkKey])) ?? []
    return urls.compactMap { dir -> RenderTicket? in
      guard UUID(uuidString: dir.lastPathComponent) != nil,
        (try? dir.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
        let data = try? Data(contentsOf: dir.appendingPathComponent("Job.json")),
        data.count < 200000,
        var item = try? JSONDecoder().decode(RenderTicket.self, from: data),
        item.id.uuidString == dir.lastPathComponent
      else { return nil }
      // MediaExport stages a randomly named sibling before publishing atomically.
      // On a cold start there can be no active writer in this private directory.
      let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
      if item.compactMargin == nil,
        let files = try? FileManager.default.contentsOfDirectory(
          at: dir, includingPropertiesForKeys: Array(keys))
      {
        for file in files
        where file.pathExtension == item.fileExtension
          && file.lastPathComponent != item.filename
          && UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil
        {
          guard let props = try? file.resourceValues(forKeys: keys), props.isRegularFile == true,
            props.isSymbolicLink == false
          else { continue }
          try? FileManager.default.removeItem(at: file)
        }
      }
      if FileManager.default.fileExists(atPath: item.output(root).path) {
        item.status = .ready
        item.issue = nil
      } else if item.status != .failed {
        item.status = .interrupted
        item.issue = "Choose Retry to render from the saved edit."
      }
      return item
    }.sorted { $0.created < $1.created }
  }
  func remove(_ item: RenderTicket) throws {
    try FileManager.default.removeItem(at: item.directory(root))
  }
  func render(_ item: RenderTicket, progress: @escaping @Sendable (Double) async -> Void)
    async throws
  {
    try persist(item)
    let snapshot = try await ProjectFile.read(
      item.directory(root).appendingPathComponent("Edit.edijoon"))
    try Task.checkCancellation()
    // ProjectFile keeps channel/track settings separate until restoration.
    let frozen = Studio(motion: true, independent: true, empty: true)
    try frozen.restore(snapshot)
    if let margin = item.compactMargin {
      try await CompactPlan.write(
        frozen.snapshotForSaving(marks: snapshot.marks), to: item.output(root), margin: margin,
        progress: progress)
    } else {
      try await MediaExport.write(
        frozen.clips, format: frozen.format, to: item.output(root), options: item.options,
        range: item.interval, master: item.master, graphicsOnly: item.graphicsOnly == true,
        progress: progress)
    }
  }
}

@MainActor final class CreatorQueue: ObservableObject {
  static let shared = CreatorQueue()
  let root: URL
  private let store: RenderStore
  @Published private(set) var jobs = [RenderTicket]()
  @Published private(set) var busy = false
  @Published private(set) var progress = 0.0
  @Published private(set) var estimate: Int?
  @Published var issue = ""
  private var active: Task<Void, Never>?
  private var loaded = false
  init(root: URL = CreatorFiles.root.appendingPathComponent("Renders", isDirectory: true)) {
    self.root = root
    store = RenderStore(root: root)
  }
  func documents() async throws -> [URL] { try await store.documents() }
  func load() async {
    guard !loaded else { return }
    loaded = true
    busy = true
    jobs = await store.recover()
    busy = false
  }
  func enqueue(_ list: [RenderTicket], snapshot: ProjectSnapshot) async {
    await schedule(list) { try await self.store.prepare(list, snapshot: snapshot) }
  }
  @discardableResult
  func enqueueVersions(_ versions: [(RenderTicket, ProjectSnapshot)]) async -> Bool {
    await schedule(versions.map { $0.0 }) { try await self.store.prepareVersions(versions) }
  }
  @discardableResult
  private func schedule(_ list: [RenderTicket], prepare: () async throws -> Void) async -> Bool {
    await load()
    guard !busy, !list.isEmpty else {
      issue = busy ? "The queue is saving another edit. Try again shortly." : "Choose an export."
      return false
    }
    guard list.count <= 100, list.count + jobs.count <= 200 else {
      issue = "Queue up to 100 outputs at once and keep up to 200 jobs."
      return false
    }
    busy = true
    issue = ""
    defer { busy = false }
    do {
      try await prepare()
      jobs.append(contentsOf: list)
      advance()
      return true
    } catch {
      issue = error.localizedDescription
      return false
    }
  }
  func retry(_ item: RenderTicket) {
    guard let i = jobs.firstIndex(where: { $0.id == item.id }),
      [.interrupted, .failed].contains(jobs[i].status)
    else { return }
    jobs[i].issue = nil
    jobs[i].status = .waiting
    advance()
  }
  func cancel() { active?.cancel() }
  func remove(_ item: RenderTicket) async {
    guard let i = jobs.firstIndex(where: { $0.id == item.id }), jobs[i].status != .running else {
      return
    }
    jobs.remove(at: i)
    do { try await store.remove(item) } catch {
      jobs.append(item)
      issue = error.localizedDescription
    }
  }
  private func advance() {
    guard active == nil, let i = jobs.firstIndex(where: { $0.status == .waiting }) else { return }
    jobs[i].status = .running
    progress = 0
    estimate = nil
    let item = jobs[i]
    active = Task { [self] in
      #if os(iOS)
        let idle = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = idle }
      #else
        let token = ProcessInfo.processInfo.beginActivity(
          options: [.userInitiated, .idleSystemSleepDisabled], reason: "Rendering EdiJoon project")
        defer { ProcessInfo.processInfo.endActivity(token) }
      #endif
      let start = ContinuousClock.now
      var updated = item
      do {
        try await store.render(item) { [weak self] value in await self?.update(value, since: start)
        }
        updated.status = .ready
      } catch {
        updated.status = Task.isCancelled ? .interrupted : .failed
        updated.issue = Task.isCancelled ? "Stopped. Retry when ready." : error.localizedDescription
      }
      do { try await store.persist(updated) } catch { issue = error.localizedDescription }
      if let i = jobs.firstIndex(where: { $0.id == item.id }) { jobs[i] = updated }
      active = nil
      advance()
    }
  }
  private func update(_ value: Double, since start: ContinuousClock.Instant) {
    guard value.isFinite else { return }
    progress = min(1, max(0, value))
    let elapsed = start.duration(to: .now).components.seconds
    if progress > 0.01, elapsed >= 1 { estimate = Int(Double(elapsed) * (1 - progress) / progress) }
  }
}
