import SwiftUI

struct MixerPanel: View {
  @ObservedObject var studio: Studio
  let togglePlayback: () -> Void
  @State private var reader = MeterReader()
  @State private var window: MeterWindow?
  @State private var hold: [Int: AudioPeak] = [:]
  @State private var measurementIssue: String?
  @State private var retry = 0
  @State private var lastBin: Int?
  @State private var error: String?

  private var bin: Int { max(0, Int(studio.time * Double(MeterWindow.binsPerSecond))) }
  private struct Key: Equatable {
    let playback: Studio.PlaybackKey
    let block: Int
    let retry: Int
  }
  private var key: Key { Key(playback: studio.playbackKey, block: bin / 60, retry: retry) }

  var body: some View {
    let levels = window?.key == studio.playbackKey ? window?.levels(at: bin) ?? [:] : [:]
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        Button(action: togglePlayback) {
          Label(
            studio.playing ? "Pause" : "Play",
            systemImage: studio.playing ? "pause.fill" : "play.fill")
        }.keyboardShortcut(.space, modifiers: []).disabled(!studio.imported || studio.clips.isEmpty)
        Text(stamp(studio.time, rate: studio.rate)).monospacedDigit()
        Spacer()
        Button("Reset peaks") { hold = levels }
      }.padding()
      Divider()
      Form {
        if !studio.imported {
          Text("Import a recording to monitor audio. The sample reel is silent.")
        } else if let measurementIssue {
          Label(measurementIssue, systemImage: "exclamationmark.triangle")
            .accessibilityIdentifier("meterMeasurementIssue")
          Button("Retry") { retry &+= 1 }
        } else if window?.key != studio.playbackKey {
          ProgressView("Measuring levels")
        }
        if let error { Label(error, systemImage: "exclamationmark.triangle") }
        Section {
          MeterStrip(
            title: "Master", value: levels[MeterWindow.master] ?? AudioPeak(),
            held: hold[MeterWindow.master] ?? AudioPeak())
          LevelFader(title: "Master gain", value: studio.editing.masterGain) { gain in
            change { studio.setMasterGain(gain) }
          }
        } footer: {
          Text(
            "Peak levels show the mixed sound at the playhead. Reduce gain if a peak reaches 0 dBFS. Release a fader to apply it in one edit."
          )
        }
        ForEach(studio.editing.tracks.filter { $0.content != .picture }) { track in
          Section {
            MeterStrip(
              title: track.name, value: levels[track.layer] ?? AudioPeak(),
              held: hold[track.layer] ?? AudioPeak())
            HStack {
              if track.locked { Image(systemName: "lock.fill").accessibilityLabel("Track locked") }
              Toggle("Mute", isOn: flag(track, \.mute))
                .accessibilityLabel("Mute " + track.name)
              Toggle("Solo", isOn: flag(track, \.solo))
                .accessibilityLabel("Solo " + track.name)
              Spacer()
              Button("Reset") {
                var next = track
                next.mute = false
                next.solo = false
                next.gain = 1
                next.pan = 0
                update(next)
              }.disabled(
                track.mute == false && track.solo == false && track.gain == 1 && track.pan == 0
              )
              .accessibilityLabel("Reset " + track.name)
            }.toggleStyle(.button)
            LevelFader(title: "Gain", value: track.gain) { gain in
              var next = track
              next.gain = gain
              update(next)
            }
            LevelFader(title: "Pan", value: track.pan, pan: true) { pan in
              var next = track
              next.pan = pan
              update(next)
            }
          }.disabled(track.locked)
        }
      }.formStyle(.grouped)
    }
    .navigationTitle("Mixer")
    .task(id: key) {
      let request = key
      do {
        let result = try await reader.read(
          studio.clips, key: request.playback, start: request.block * 60)
        guard !Task.isCancelled, key == request else { return }
        window = result
        measurementIssue = nil
        measure(result)
      } catch {
        guard !Task.isCancelled, key == request else { return }
        window = nil
        measurementIssue = String(localized: "Couldn’t measure these recordings.")
        #if os(macOS)
          if let issue = error as? AudioProcessingUnavailable {
            measurementIssue = issue.localizedDescription
          }
        #endif
      }
    }
    .onChange(of: bin) {
      if let window, window.key == studio.playbackKey { measure(window) }
    }
  }

  private func measure(_ window: MeterWindow) {
    let current = bin
    let previous = studio.playing ? lastBin ?? current : current
    let first = previous < current && current - previous <= 30 ? previous + 1 : current
    var next = hold
    for point in first...current {
      for (track, level) in window.levels(at: point) {
        next[track] = next[track, default: AudioPeak()].merging(level)
      }
    }
    if next != hold { hold = next }
    lastBin = current
  }

  private func flag(_ track: EditTrack, _ property: WritableKeyPath<EditTrack, Bool>) -> Binding<
    Bool
  > {
    Binding(
      get: { track[keyPath: property] },
      set: { value in
        var next = track
        next[keyPath: property] = value
        update(next)
      })
  }

  private func update(_ track: EditTrack) {
    guard studio.editing.tracks.indices.contains(track.layer),
      track != studio.editing.tracks[track.layer], !track.locked
    else { return }
    change { studio.updateTrack(track) }
  }

  private func change(_ apply: () -> Bool) {
    let playing = studio.playing
    if apply() {
      error = nil
      if playing { studio.playing = true }
    } else {
      error = "Couldn’t apply this change."
    }
  }
}

private struct LevelFader: View {
  let title: String
  let value: Double
  var pan = false
  let apply: (Double) -> Void
  @State private var draft: Double?
  @State private var dragging = false

  private var level: Double {
    draft ?? (pan ? value * 100 : value <= 0 ? -60 : min(6, max(-59.9, 20 * log10(value))))
  }
  private var label: String {
    if pan {
      return level == 0 ? "Center" : "\(level < 0 ? "L" : "R") \(Int(abs(level)))%"
    }
    return level <= -60 ? "−∞ dB" : level.formatted(.number.precision(.fractionLength(1))) + " dB"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack {
        Text(title)
        Spacer()
        Text(label).monospacedDigit()
      }
      Slider(
        value: Binding(
          get: { level },
          set: { proposed in
            draft = proposed
            if !dragging {
              Task { @MainActor in if !dragging { commit() } }
            }
          }), in: pan ? -100...100 : -60...6, step: pan ? 1 : 0.1,
        onEditingChanged: { changing in
          dragging = changing
          if !changing { commit() }
        }
      )
      .accessibilityLabel(title)
      .accessibilityValue(label)
    }
  }

  private func commit() {
    guard let draft else { return }
    self.draft = nil
    let next = pan ? draft / 100 : draft <= -60 ? 0 : pow(10, draft / 20)
    if abs(value - next) > 0.000001 { apply(next) }
  }
}

private struct MeterStrip: View {
  let title: String
  let value: AudioPeak
  let held: AudioPeak
  private var peak: Float { max(value.louder, held.louder) }
  private var reading: String {
    guard peak > 0 else { return "−∞ dBFS" }
    return (20 * log10(peak)).formatted(.number.precision(.fractionLength(1))) + " dBFS"
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(title).font(.headline)
        Spacer()
        if peak >= 1 {
          Label("Over", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        Text(reading).font(.callout).monospacedDigit()
      }
      bar("L", value.left, held.left)
      bar("R", value.right, held.right)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(title + " peak")
    .accessibilityValue((peak >= 1 ? "Overload, " : "") + reading)
  }

  private func fraction(_ channel: Float) -> CGFloat {
    CGFloat(min(1, max(0, (20 * log10(max(0.001, channel)) + 60) / 60)))
  }

  private func bar(_ name: String, _ channel: Float, _ peak: Float) -> some View {
    HStack(spacing: 6) {
      Text(name).font(.caption).monospaced().foregroundStyle(.secondary)
      GeometryReader { geometry in
        let width = geometry.size.width
        ZStack(alignment: .leading) {
          Capsule().fill(Color.secondary.opacity(0.22))
          Capsule().fill(channel >= 1 ? Color.orange : TimelineDesign.tandem.focus)
            .frame(width: width * fraction(channel))
          if peak > 0 {
            Rectangle().fill(.primary).frame(width: 2).offset(x: max(0, width * fraction(peak) - 2))
          }
        }
      }.frame(height: 8)
    }
  }
}
