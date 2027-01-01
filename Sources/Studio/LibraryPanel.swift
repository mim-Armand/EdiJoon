import AVKit
import SwiftUI

struct LibraryPanel: View {
  @ObservedObject var studio: Studio
  let add: (Bool) -> Void
  let close: () -> Void
  @State private var search = MediaCatalog.Search()
  @State private var sourceID: Studio.MatchedSource?
  @State private var message = ""
  var body: some View {
    let library = studio.library
    let catalog = studio.editing.catalog
    let uses = studio.sourceUseCounts()
    let items = library.keys.filter { key in
      guard let media = library[key] else { return false }
      return search.matches(media, card: catalog.cards[key] ?? .init(), uses: uses[key] ?? 0)
    }.sorted()
    List {
      Section {
        Menu("Add to library", systemImage: "plus") {
          Button("Photos") { add(true) }
          Button("Files") { add(false) }
        }
        NavigationLink {
          CreatorMediaPanel(studio: studio)
        } label: {
          Label("Record & preview settings", systemImage: "video.badge.plus")
        }
        if let match = studio.matchAtPlayhead {
          Button("Match frame at playhead", systemImage: "scope") { sourceID = match }
            .keyboardShortcut("f", modifiers: [.shift])
        }
        if studio.clips.first?.media == nil && !studio.clips.isEmpty {
          Text("Adding your media replaces the sample reel. Undo returns to the sample.")
            .foregroundStyle(.secondary)
        }
      }
      if !library.isEmpty {
        Section {
          Picker("Show", selection: $search.filter) {
            ForEach(MediaCatalog.Filter.allCases, id: \.self) {
              Text(LocalizedStringKey($0.rawValue)).tag($0)
            }
          }
          if !catalog.bins.isEmpty || !search.bin.isEmpty {
            Picker("Bin", selection: $search.bin) {
              Text("All bins").tag("")
              ForEach(Set(catalog.bins + [search.bin]).filter { !$0.isEmpty }.sorted(), id: \.self)
              { Text($0).tag($0) }
            }
          }
          HStack {
            Menu("Saved searches", systemImage: "bookmark") {
              ForEach(catalog.searches, id: \.self) { query in
                Button(query.title) { search = query }
              }
              Divider()
              if catalog.searches.contains(search) {
                Button("Forget this search", role: .destructive) { saveSearch(remove: true) }
              } else {
                Button("Save this search") { saveSearch(remove: false) }.disabled(
                  search.title.isEmpty)
              }
            }
            Spacer()
            Button("Reset") {
              search = .init()
              message = ""
            }.disabled(search == .init())
          }.buttonStyle(.borderless)
          if !message.isEmpty { Text(message).font(.footnote) }
        } footer: {
          Text("Open a source to assign a bin, add tags or mark a favorite range.")
        }
      }
      if items.isEmpty {
        Section {
          ContentUnavailableView(
            library.isEmpty
              ? String(localized: "No media yet") : String(localized: "No matching media"),
            systemImage: "film.stack",
            description: Text("Imported files stay here when their last clip is removed."))
        }
      }
      Section("\(items.count) sources") {
        ForEach(items, id: \.self) { key in
          if let media = library[key] {
            Button {
              sourceID = Studio.MatchedSource(art: key)
            } label: {
              HStack(spacing: 14) {
                Group {
                  if media.isOffline {
                    Image(systemName: "externaldrive.badge.exclamationmark").foregroundStyle(
                      .orange)
                  } else if media.hasVideo {
                    MediaStill(
                      source: media, frame: 0, quality: .thumbnail, fill: true, rate: studio.rate)
                  } else {
                    Image(systemName: "waveform").font(.title).foregroundStyle(
                      TimelineDesign.tandem.focus)
                  }
                }.frame(width: 88, height: 54).background(Color.black).clipShape(
                  .rect(cornerRadius: 7))
                VStack(alignment: .leading, spacing: 5) {
                  let card = catalog.cards[key] ?? .init()
                  HStack {
                    if card.rating != .neutral {
                      Image(systemName: card.rating.icon).accessibilityLabel(
                        LocalizedStringKey(card.rating.rawValue))
                    }
                    Text(media.name).font(.headline).lineLimit(2).truncationMode(.middle)
                  }
                  if !card.bin.isEmpty || !card.tags.isEmpty {
                    Text(([card.bin] + card.tags).filter { !$0.isEmpty }.joined(separator: " · "))
                      .font(.caption).lineLimit(1)
                  }
                  Text(
                    media.isOffline
                      ? String(localized: "Offline · relink in Project care")
                      : media.isStill
                        ? String(localized: "Still image")
                        : stamp(media.duration, rate: studio.rate)
                  )
                  .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                  if let count = uses[key] {
                    Label("In use ×\(count)", systemImage: "timeline.selection").font(.caption)
                      .foregroundStyle(.secondary)
                  }
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption)
              }.padding(.vertical, 4).contentShape(.rect)
            }.buttonStyle(.plain).disabled(media.isOffline)
          }
        }
      }
    }.searchable(text: $search.text, prompt: "Search names, tags and bins")
      .navigationTitle("Media library")
      .navigationDestination(item: $sourceID) { match in
        if let source = studio.library[match.art] {
          SourcePanel(
            studio: studio, source: source, art: match.art, match: match.offset, close: close)
        }
      }
  }
  private func saveSearch(remove: Bool) {
    var state = studio.editing
    if remove {
      state.catalog.searches.removeAll { $0 == search }
    } else {
      state.catalog.searches.append(search)
    }
    guard studio.setState(state) else {
      message = String(localized: "Use a shorter search or remove an older one.")
      return
    }
    message = remove ? String(localized: "Search removed.") : String(localized: "Search saved.")
  }
}

private struct SourcePanel: View {
  @ObservedObject var studio: Studio
  let source: MediaSource
  let art: Int
  let match: Int?
  let close: () -> Void
  @State private var first = 0
  @State private var last = 0
  @State private var cursor = 0
  @State private var player: AVPlayer?
  @State private var layer = 0
  @State private var mode = PlacementMode.append
  @State private var part = TrackContent.linked
  @State private var problem = ""
  @State private var initialized = false
  @State private var ratingProblem = ""
  @State private var playbackProblem: String?
  private var end: Int { max(0, Int(source.frameCount(at: studio.rate)) - 1) }
  private var frame: ReelFrame {
    let c = Clip(
      id: 0, art: art, title: source.name, duration: source.duration, gain: 1,
      sourceFrames: Int64(end + 1), media: source, rate: studio.rate)
    return ReelFrame(edge: c, index: 0, time: cursor)
  }

  private var viewer: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        if let c = studio.selectedClip {
          ZStack(alignment: .topLeading) {
            MediaPicture(
              frame: ReelFrame(
                edge: c, index: studio.selected,
                time: min(c.end - 1, max(studio.playheadFrame, c.position))))
            badge("PLAYHEAD")
          }
        }
        ZStack(alignment: .topLeading) {
          if let player {
            VideoPlayer(player: player)
          } else {
            MediaPicture(frame: frame, trackingEdge: true)
          }
          badge("SOURCE")
        }
      }.frame(height: 162).background(.black).clipShape(.rect(cornerRadius: 10))
      if !source.isStill {
        HStack {
          Button(action: audition) {
            Image(systemName: player == nil ? "play.fill" : "stop.fill").frame(
              width: 34, height: 40)
          }
          .accessibilityLabel(
            player == nil ? String(localized: "Play excerpt") : String(localized: "Stop excerpt"))
          Slider(
            value: Binding(
              get: { Double(cursor) },
              set: {
                stop()
                cursor = Int($0.rounded())
              }),
            in: 0...Double(max(1, end)), step: 1
          )
          .disabled(end == 0).accessibilityLabel("Source playhead")
          Text(stamp(Double(cursor) / studio.rate.fps, rate: studio.rate)).font(
            .callout.monospacedDigit())
        }.buttonStyle(.borderless)
        HStack {
          Button("Mark In") {
            first = min(cursor, last)
            stop()
          }.keyboardShortcut("i", modifiers: [])
          Spacer()
          Button("Mark Out") {
            last = max(cursor, first)
            stop()
          }.keyboardShortcut("o", modifiers: [])
        }.buttonStyle(.borderless)
        FrameEntry(
          title: String(localized: "In"),
          value: Binding(
            get: { first },
            set: {
              stop()
              first = $0
              cursor = $0
            }), limits: 0...last)
        FrameEntry(
          title: String(localized: "Out"),
          value: Binding(
            get: { last },
            set: {
              stop()
              last = $0
              cursor = $0
            }), limits: first...end)
      }
    }
  }
  private func badge(_ text: LocalizedStringKey) -> some View {
    Text(text).font(.caption2.bold()).padding(6).background(.black.opacity(0.75), in: .capsule)
      .padding(6)
  }
  var body: some View {
    Form {
      Section {
        viewer
        if let playbackProblem { Text(playbackProblem) }
      }
      Section {
        NavigationLink {
          SourceOrganization(studio: studio, art: art)
        } label: {
          Label("Bin, tags and rating", systemImage: "tag")
        }
        if !source.isStill {
          HStack {
            Button("Favorite range", systemImage: "star") { rate(.favorite) }
            Spacer()
            Button("Reject range", systemImage: "xmark.circle") { rate(.rejected) }
          }.buttonStyle(.borderless)
          if !ratingProblem.isEmpty { Text(ratingProblem) }
          ForEach(studio.editing.catalog.cards[art]?.picks ?? []) { pick in
            let visible = pick.visible(in: end + 1)
            HStack {
              Button {
                first = visible.lowerBound
                last = visible.upperBound - 1
                cursor = first
                stop()
              } label: {
                Label(
                  "\(NSLocalizedString(pick.rating.rawValue,comment:"")) · \(visible.lowerBound)–\(visible.upperBound-1)f",
                  systemImage: pick.rating.icon)
              }
              Spacer()
              Button("Remove", systemImage: "minus.circle") {
                var card = studio.editing.catalog.cards[art] ?? .init()
                card.picks.removeAll { $0.id == pick.id }
                studio.organize(art, card: card)
              }.labelStyle(.iconOnly)
            }.buttonStyle(.borderless)
          }
        }
      }
      Section {
        let count = studio.sourceUseCounts()[art] ?? 0
        NavigationLink {
          SourceUses(studio: studio, art: art, close: close)
        } label: {
          Label("Find uses (\(count))", systemImage: "scope")
        }
        .disabled(count == 0)
        if !source.isStill {
          NavigationLink("Source tracks and channels") {
            SourceTrackPanel(studio: studio, source: source)
          }
          SourceProxyButton(studio: studio, source: source)
        }
      }
      Section("\(last-first+1) frames · \(studio.rate.label)") {
        if source.isStill {
          FrameEntry(
            title: String(localized: "Duration in frames"),
            value: Binding(get: { last + 1 }, set: { last = $0 - 1 }),
            limits: 1...(end + 1))
        } else if source.hasVideo && source.hasAudio {
          Picker("Use", selection: $part) {
            ForEach(TrackContent.allCases, id: \.self) {
              Text(LocalizedStringKey($0.rawValue)).tag($0)
            }
          }
        }
        Picker("Placement", selection: $mode) {
          ForEach(PlacementMode.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
        }
        Text(LocalizedStringKey(mode.explanation)).foregroundStyle(.secondary)
        if mode != .replace {
          Picker("Track", selection: $layer) {
            ForEach(studio.editing.tracks) { t in Text(t.name).tag(t.layer) }
          }
        }
        if !problem.isEmpty { Text(problem).foregroundStyle(.orange) }
        Button("\(NSLocalizedString(mode.rawValue,comment:"")) excerpt") {
          stop()
          if studio.placeSource(
            art: art, range: first..<(last + 1), content: part, mode: mode, layer: layer)
          {
            close()
          } else {
            problem =
              String(
                localized:
                  "Check the track type, locks and duration. Replace needs enough frames to cover the selected clip."
              )
          }
        }.disabled(mode == .replace && !studio.hasSelection)
      }
    }.formStyle(.grouped).navigationTitle(source.name)
      .onAppear {
        guard !initialized else { return }
        initialized = true
        layer = source.hasVideo ? 0 : 1
        if let match { cursor = min(end, max(0, match)) }
        last = source.isStill ? min(end, max(0, Int((studio.rate.fps * 5).rounded()) - 1)) : end
      }
      .onDisappear(perform: stop)
  }
  private func rate(_ value: MediaCatalog.Rating) {
    var card = studio.editing.catalog.cards[art] ?? .init()
    let span = first..<(last + 1)
    card.picks.removeAll { $0.visible(in: end + 1) == span }
    card.picks.append(.init(frames: span, rating: value))
    card.picks.sort { $0.frames.lowerBound < $1.frames.lowerBound }
    ratingProblem =
      studio.organize(art, card: card)
      ? "" : String(localized: "Check the 512-range limit for this source.")
  }
  private func stop() {
    player?.pause()
    player = nil
  }
  private func audition() {
    if player != nil {
      stop()
      return
    }
    let item = AVPlayerItem(asset: source.asset)
    playbackProblem = nil
    item.forwardPlaybackEndTime = studio.rate.time(last + 1)
    let next: AVPlayer
    do { next = try PreviewOutput.player(for: item, hasAudio: source.hasAudio) } catch {
      playbackProblem = error.localizedDescription
      return
    }
    next.seek(to: studio.rate.time(first), toleranceBefore: .zero, toleranceAfter: .zero)
    player = next
    next.play()
  }
}

private struct SourceOrganization: View {
  @ObservedObject var studio: Studio
  let art: Int
  @State private var bin = ""
  @State private var tags = ""
  @State private var rating = MediaCatalog.Rating.neutral
  @State private var problem = ""
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    Form {
      Section("Organize source") {
        TextField("Bin name", text: $bin)
        let bins = studio.editing.catalog.bins
        if !bins.isEmpty {
          Menu("Choose existing bin", systemImage: "folder") {
            Button("Unfiled") { bin = "" }
            ForEach(bins, id: \.self) { name in Button(name) { bin = name } }
          }
        }
        TextField("Tags separated by commas", text: $tags, axis: .vertical).lineLimit(1...5)
        Picker("Rating", selection: $rating) {
          ForEach(MediaCatalog.Rating.allCases, id: \.self) {
            Label(LocalizedStringKey($0.rawValue), systemImage: $0.icon).tag($0)
          }
        }
      }
      if !problem.isEmpty { Text(problem) }
      Button("Save organization") {
        var card = studio.editing.catalog.cards[art] ?? .init()
        card.bin = bin.trimmingCharacters(in: .whitespacesAndNewlines)
        card.tags = MediaCatalog.Card.parseTags(tags)
        card.rating = rating
        if studio.organize(art, card: card) {
          dismiss()
        } else {
          problem = String(
            localized: "Use up to 64 tags. Bin and tag names can have up to 80 characters.")
        }
      }.keyboardShortcut(.defaultAction)
    }.formStyle(.grouped).navigationTitle("Bin, tags and rating")
      .onAppear {
        let initial = studio.editing.catalog.cards[art] ?? .init()
        bin = initial.bin
        tags = initial.tags.joined(separator: ", ")
        rating = initial.rating
      }
  }
}

private struct SourceUses: View {
  @ObservedObject var studio: Studio
  let art: Int
  let close: () -> Void
  @State private var problem = ""

  var body: some View {
    List {
      if !problem.isEmpty { Text(problem).foregroundStyle(.orange) }
      let uses = studio.sourceUses(art)
      if !uses.isEmpty {
        Section(studio.editing.sequenceName ?? String(localized: "Current sequence")) {
          ForEach(uses, id: \.self) { i in
            if studio.clips.indices.contains(i) {
              let clip = studio.clips[i]
              Button {
                studio.seek(studio.start(i), preferring: i)
                close()
              } label: {
                row(
                  layer: studio.editing.tracks[clip.layer].name, position: clip.position,
                  source: clip.sourceOffset, frames: clip.frames, rate: studio.rate)
              }
            }
          }
        }
      }
      ForEach(studio.editing.sequences ?? []) { cut in
        let matches = cut.clips.filter { $0.art == art }.sorted { $0.position < $1.position }
        if !matches.isEmpty {
          Section(cut.name) {
            ForEach(matches, id: \.id) { part in
              Button {
                guard studio.activateSequence(cut.id),
                  let index = studio.clips.firstIndex(where: { $0.id == part.id })
                else {
                  problem = String(
                    localized: "This sequence could not be opened. Check its linked files.")
                  return
                }
                studio.seek(studio.start(index), preferring: index)
                close()
              } label: {
                row(
                  layer: cut.tracks[part.layer].name, position: part.position, source: part.offset,
                  frames: part.length, rate: cut.format?.rate ?? .standard)
              }
            }
          }
        }
      }
    }.navigationTitle("Find uses")
  }

  private func row(layer: String, position: Int, source: Int, frames: Int, rate: FrameRate)
    -> some View
  {
    VStack(alignment: .leading) {
      Text(layer).font(.headline)
      Text(
        "At \(stamp(Double(position)/rate.fps,rate:rate)) · source \(source)–\(source+frames-1)f"
      )
      .font(.callout.monospacedDigit())
    }.frame(minHeight: 44)
  }
}
