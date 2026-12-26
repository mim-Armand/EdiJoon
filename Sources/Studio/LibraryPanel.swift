import AVKit
import SwiftUI

struct LibraryPanel: View {
  @ObservedObject var studio: Studio
  let add: (Bool) -> Void
  let close: () -> Void
  @State private var search = ""
  @State private var sourceID: Int?
  var body: some View {
    let library = studio.library
    let items = library.keys.filter { key in
      search.isEmpty || library[key]?.name.localizedCaseInsensitiveContains(search) == true
    }.sorted()
    List {
      Section {
        Menu("Add to library", systemImage: "plus") {
          Button("Photos") { add(true) }
          Button("Files") { add(false) }
        }
        if studio.clips.first?.media == nil && !studio.clips.isEmpty {
          Text("Adding your media replaces the sample reel. Undo returns to the sample.")
            .foregroundStyle(.secondary)
        }
        if items.isEmpty {
          ContentUnavailableView(
            search.isEmpty ? "No media yet" : "No matching media",
            systemImage: "film.stack",
            description: Text("Imported files stay here when their last clip is removed."))
        }
      }
      Section("\(items.count) sources") {
        ForEach(items, id: \.self) { key in
          if let media = library[key] {
            Button {
              sourceID = key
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
                  Text(media.name).font(.headline).lineLimit(2).truncationMode(.middle)
                  Text(
                    media.isOffline
                      ? "Offline · relink in Project care"
                      : media.isStill ? "Still image" : stamp(media.duration, rate: studio.rate)
                  )
                  .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption)
              }.padding(.vertical, 4).contentShape(.rect)
            }.buttonStyle(.plain).disabled(media.isOffline)
          }
        }
      }
    }.searchable(text: $search, prompt: "Search filenames")
      .navigationTitle("Media library")
      .navigationDestination(item: $sourceID) { key in
        if let source = studio.library[key] {
          SourcePanel(studio: studio, source: source, art: key, close: close)
        }
      }
  }
}

private struct SourcePanel: View {
  @ObservedObject var studio: Studio
  let source: MediaSource
  let art: Int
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
          .accessibilityLabel(player == nil ? "Play excerpt" : "Stop excerpt")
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
        FrameEntry(title: "In", value: $first, limits: 0...last)
        FrameEntry(title: "Out", value: $last, limits: first...end)
      }
    }
  }
  private func badge(_ text: String) -> some View {
    Text(text).font(.caption2.bold()).padding(6).background(.black.opacity(0.75), in: .capsule)
      .padding(6)
  }
  var body: some View {
    Form {
      Section { viewer }
      Section("\(last-first+1) frames · \(studio.rate.label)") {
        if source.isStill {
          FrameEntry(
            title: "Duration in frames", value: Binding(get: { last + 1 }, set: { last = $0 - 1 }),
            limits: 1...(end + 1))
        } else if source.hasVideo && source.hasAudio {
          Picker("Use", selection: $part) {
            ForEach(TrackContent.allCases, id: \.self) { Text($0.rawValue).tag($0) }
          }
        }
        Picker("Placement", selection: $mode) {
          ForEach(PlacementMode.allCases) { Text($0.rawValue).tag($0) }
        }
        Text(mode.explanation).foregroundStyle(.secondary)
        if mode != .replace {
          Picker("Track", selection: $layer) {
            ForEach(studio.editing.tracks) { t in Text(t.name).tag(t.layer) }
          }
        }
        if !problem.isEmpty { Text(problem).foregroundStyle(.orange) }
        Button(mode.rawValue + " excerpt") {
          stop()
          if studio.placeSource(
            art: art, range: first..<(last + 1), content: part, mode: mode, layer: layer)
          {
            close()
          } else {
            problem =
              "Check the track type, locks and duration. Replace needs enough frames to cover the selected clip."
          }
        }.disabled(mode == .replace && !studio.hasSelection)
      }
    }.formStyle(.grouped).navigationTitle(source.name)
      .onAppear {
        guard !initialized else { return }
        initialized = true
        layer = source.hasVideo ? 0 : 1
        last = source.isStill ? min(end, max(0, Int((studio.rate.fps * 5).rounded()) - 1)) : end
      }
      .onDisappear(perform: stop)
      .onChange(of: first) {
        stop()
        cursor = first
      }
      .onChange(of: last) {
        if !source.isStill {
          stop()
          cursor = last
        }
      }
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
    item.forwardPlaybackEndTime = studio.rate.time(last + 1)
    let next = AVPlayer(playerItem: item)
    next.seek(to: studio.rate.time(first), toleranceBefore: .zero, toleranceAfter: .zero)
    player = next
    next.play()
  }
}
