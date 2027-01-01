import AVFoundation
import Accelerate
import SwiftUI

enum AngleSync {
  // Correlate short-time peak envelopes normalized independently at every lag.
  // Prefix moments and vectorized dot products bound the work and avoid
  // rereading media once the timeline waveform is available.
  static func waveform(
    _ sound: AudioEnvelope, duration: Double, _ angle: AudioEnvelope, length: Double,
    rate: FrameRate
  ) -> Int? {
    let hz = min(120, sound.binsPerSecond, angle.binsPerSecond)
    guard hz >= 10, duration > 0, length > 0 else { return nil }
    struct Signal {
      var peaks = [Double]()
      var sum = [0.0], squares = [0.0]
      init(_ envelope: AudioEnvelope, duration: Double, hz: Double) {
        for i in 0..<Int(min(60, duration) * hz) {
          let x = envelope.peak(from: Double(i) / hz, to: Double(i + 1) / hz)
          peaks.append(x)
          sum.append(sum[i] + x)
          squares.append(squares[i] + x * x)
        }
      }
      func moments(_ first: Int, _ n: Int) -> (sum: Double, variance: Double) {
        let total = sum[first + n] - sum[first]
        return (total, squares[first + n] - squares[first] - total * total / Double(n))
      }
    }
    let a = Signal(sound, duration: duration, hz: hz)
    let b = Signal(angle, duration: length, hz: hz)
    let minimum = max(Int(hz * 0.45), min(a.peaks.count, b.peaks.count) / 2)
    var scores = [(lag: Int, score: Double)]()
    let limit = Int(hz * 15)
    a.peaks.withUnsafeBufferPointer { x in
      b.peaks.withUnsafeBufferPointer { y in
        guard let p = x.baseAddress, let q = y.baseAddress else { return }
        for lag in -limit...limit {
          if Task.isCancelled { return }
          let i = max(0, -lag)
          let j = max(0, lag)
          let n = min(x.count - i, y.count - j)
          guard n >= minimum else { continue }
          let left = a.moments(i, n)
          let right = b.moments(j, n)
          guard left.variance > Double(n) * 1e-7, right.variance > Double(n) * 1e-7 else {
            continue
          }
          var dot = 0.0
          vDSP_dotprD(p + i, 1, q + j, 1, &dot, vDSP_Length(n))
          let covariance = dot - left.sum * right.sum / Double(n)
          scores.append((lag, covariance / sqrt(left.variance * right.variance)))
        }
      }
    }
    guard let best = scores.max(by: { $0.score < $1.score }), best.score > 0.42,
      !scores.contains(where: {
        abs($0.lag - best.lag) > Int(hz * 0.09) && $0.score > best.score - 0.04
      })
    else { return nil }
    return Int((Double(best.lag) * rate.fps / hz).rounded())
  }

  // QuickTime timecode samples are signed big-endian frame counts. Use
  // their own frame duration, including fractional camera rates.
  static func timecode(_ source: MediaSource, rate: FrameRate) async throws -> Int {
    guard let track = try await source.asset.loadTracks(withMediaType: .timecode).first
    else { throw CocoaError(.fileReadUnknown) }
    let reader = try AVAssetReader(asset: source.asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
    guard reader.canAdd(output) else { throw CocoaError(.fileReadUnknown) }
    reader.add(output)
    defer { reader.cancelReading() }
    guard reader.startReading(), let sample = output.copyNextSampleBuffer(),
      let block = CMSampleBufferGetDataBuffer(sample),
      let format = CMSampleBufferGetFormatDescription(sample)
    else { throw CocoaError(.fileReadUnknown) }
    let size: Int
    switch CMFormatDescriptionGetMediaSubType(format) {
    case kCMTimeCodeFormatType_TimeCode32: size = 4
    case kCMTimeCodeFormatType_TimeCode64: size = 8
    default: throw CocoaError(.fileReadUnknown)
    }
    var value: UInt64 = 0
    guard
      CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: &value) == noErr
    else {
      throw CocoaError(.fileReadUnknown)
    }
    let number =
      size == 4
      ? Int64(Int32(bigEndian: Int32(truncatingIfNeeded: value)))
      : Int64(bigEndian: Int64(bitPattern: value))
    let seconds =
      Double(number) * CMTimeCodeFormatDescriptionGetFrameDuration(format).seconds
      - CMSampleBufferGetPresentationTimeStamp(sample).seconds
    guard (0..<86400).contains(seconds) else { throw CocoaError(.fileReadUnknown) }
    return Int((seconds * rate.fps).rounded())
  }

  static func offsets(_ codes: [Int: String], sound: Int, angles: [Int], rate: FrameRate) -> [Int:
    Int]?
  {
    guard let start = CreatorClock.parse(codes[sound] ?? "0", rate: rate, end: rate.frameLimit)
    else { return nil }
    var offsets = [Int: Int]()
    for art in angles {
      guard let frame = CreatorClock.parse(codes[art] ?? "0", rate: rate, end: rate.frameLimit)
      else { return nil }
      offsets[art] = start - frame
    }
    return offsets
  }
}

// All cuts are relative to the first frame present in every selected
// recording. An offset is the camera frame at sound frame zero.
struct AngleAssembly {
  let rate: FrameRate
  let sources: [Int: MediaSource]
  let angles: [Int]
  let sound: Int
  let offsets: [Int: Int]
  let interval: Range<Int>
  init?(studio: Studio, angles: [Int], sound: Int, offsets: [Int: Int]) {
    let sources = studio.library
    guard (2...6).contains(angles.count), Set(angles).count == angles.count,
      let audio = sources[sound], audio.hasAudio, !audio.isOffline
    else { return nil }
    let rate = studio.rate
    var lower = max(0, Int((audio.audioSeconds.lowerBound * rate.fps).rounded(.up)))
    var upper = min(
      Int(audio.frameCount(at: rate)), Int(ceil(audio.audioSeconds.upperBound * rate.fps)))
    for art in angles {
      guard let media = sources[art], media.hasVideo, !media.isStill, !media.isOffline,
        let offset = offsets[art], (-rate.frameLimit...rate.frameLimit).contains(offset),
        art != sound || offset == 0
      else { return nil }
      lower = max(lower, -offset)
      upper = min(upper, Int(media.frameCount(at: rate)) - offset)
    }
    guard lower < upper else { return nil }
    self.rate = rate
    self.sources = sources
    self.angles = angles
    self.sound = sound
    self.offsets = offsets
    interval = lower..<upper
  }

  func clip(_ art: Int, start: Int, length: Int, content: TrackContent) -> Clip {
    let source = sources[art]!
    let offset = content == .sound ? 0 : offsets[art]!
    return Clip(
      id: 1, art: art, title: source.name, duration: Double(length) / rate.fps, gain: 1,
      sourceStart: Double(interval.lowerBound + start + offset) / rate.fps,
      position: start, sourceFrames: source.frameCount(at: rate), media: source, rate: rate,
      content: content)
  }

  func apply(_ changes: [Int: Int], to studio: Studio) -> Bool {
    guard studio.rate == rate, studio.editing.tracks.count <= 30,
      studio.lookup.end <= rate.frameLimit - interval.count,
      changes[0] != nil, changes.count + 1 <= 4096 - studio.clips.count,
      changes.allSatisfy({ (0..<interval.count).contains($0.key) && angles.contains($0.value) }),
      (angles + [sound]).allSatisfy({ studio.sources[$0] == sources[$0] })
    else { return false }
    var state = studio.editing
    let layer = state.tracks.count
    state.tracks.append(EditTrack(layer: layer, name: "Camera angles", content: .picture))
    state.tracks.append(EditTrack(layer: layer + 1, name: "Continuous sound", content: .sound))
    var result = studio.clips
    var serial = studio.nextClipID
    func append(_ part: Clip, layer: Int) {
      var part = part
      part.id = serial
      part.position += studio.lookup.end
      part.layer = layer
      state.items[serial] = ClipOptions(content: part.content)
      serial += 1
      result.append(part)
    }
    let cuts = changes.keys.sorted() + [interval.count]
    for (a, b) in zip(cuts, cuts.dropFirst()) {
      append(clip(changes[a]!, start: a, length: b - a, content: .picture), layer: layer)
    }
    append(clip(sound, start: 0, length: interval.count, content: .sound), layer: layer + 1)
    return studio.applyScene(result, state: state, target: studio.nextClipID)
  }
}

struct MulticamPanel: View {
  @ObservedObject var studio: Studio
  @State private var angles = Set<Int>()
  @State private var sound = -1
  @State private var codes = [Int: String]()
  @State private var offsets = [Int: Int]()
  @State private var work: Task<Void, Never>?
  @State private var issue = ""
  var body: some View {
    let library = studio.library.filter { !$0.value.isOffline }
    let cameras = library.keys.filter {
      library[$0]?.hasVideo == true && library[$0]?.isStill == false
    }.sorted()
    let sounds = library.keys.filter { library[$0]?.hasAudio == true }.sorted()
    let ids = angles.sorted()
    List {
      if cameras.count < 2 || sounds.isEmpty {
        ContentUnavailableView(
          "Add recordings", systemImage: "video.badge.plus",
          description: Text(
            "Import two or more videos and at least one recording with sound into the library."))
      } else {
        Section {
          Picker("Keep sound from", selection: $sound) {
            ForEach(sounds, id: \.self) { id in Text(library[id]?.name ?? "").tag(id) }
          }.disabled(work != nil)
          ForEach(cameras, id: \.self) { id in
            Toggle(
              library[id]?.name ?? "",
              isOn: Binding(
                get: { angles.contains(id) },
                set: { checked in
                  if checked { angles.insert(id) } else { angles.remove(id) }
                })
            ).disabled(work != nil || (angles.count >= 6 && !angles.contains(id)))
          }
        } header: {
          Text("Choose 2–6 cameras")
        }
        if angles.count >= 2 && sounds.contains(sound) {
          Section {
            if work != nil {
              ProgressView("Matching recordings…")
              Button("Cancel") { cancel() }
            } else {
              Button("Match waveforms", systemImage: "waveform") {
                synchronize(library, byWaveform: true)
              }
              .disabled(ids.contains { library[$0]?.hasAudio != true })
              DisclosureGroup("Recording start timecodes") {
                ForEach([sound] + ids.filter { $0 != sound }, id: \.self) { id in
                  VStack(alignment: .leading) {
                    Text(library[id]?.name ?? "").font(.caption)
                    TextField(
                      library[id]?.name ?? "",
                      text: Binding(get: { codes[id] ?? "00:00:00:00" }, set: { codes[id] = $0 })
                    )
                    .textFieldStyle(.roundedBorder).monospacedDigit().labelsHidden()
                    .accessibilityLabel(library[id]?.name ?? "")
                  }
                }
                Button("Read embedded timecodes") { synchronize(library, byWaveform: false) }
                Button("Align timecodes") {
                  if let values = AngleSync.offsets(
                    codes, sound: sound, angles: ids, rate: studio.rate)
                  {
                    offsets = values
                    issue = "Aligned at project rate."
                  } else {
                    issue = "Enter valid start times as HH:MM:SS:FF at \(studio.rate.label)."
                  }
                }
              }
            }
            if !issue.isEmpty { Text(issue).font(.footnote) }
          } header: {
            Text("Synchronize")
          } footer: {
            Text(
              "Waveforms compare the first minute within ±15 seconds. For silent cameras or larger offsets, enter start times at \(studio.rate.label)."
            )
          }
          Section {
            ForEach(ids.filter { $0 != sound }, id: \.self) { id in
              VStack(alignment: .leading) {
                Text(library[id]?.name ?? "").lineLimit(1)
                FrameEntry(
                  title: "Offset",
                  value: Binding(get: { offsets[id] ?? 0 }, set: { offsets[id] = $0 }),
                  limits: (-studio.rate.frameLimit)...studio.rate.frameLimit)
              }
            }
            if let assembly = AngleAssembly(
              studio: studio, angles: ids, sound: sound, offsets: offsets)
            {
              NavigationLink {
                AngleSwitcher(studio: studio, assembly: assembly)
              } label: {
                Label(
                  "Cut angles · \(CreatorClock.display(assembly.interval.count,rate:studio.rate))",
                  systemImage: "rectangle.split.2x2")
              }
            } else {
              Text("No shared frames. Check the offsets.")
            }
          } header: {
            Text("Fine-tune in frames")
          } footer: {
            Text(
              "A positive offset skips the beginning of that camera. Only the time shared by all recordings is included."
            )
          }
          .disabled(work != nil)
        }
      }
    }
    .navigationTitle("Multicam")
    .onAppear {
      if !sounds.contains(sound) { sound = sounds.first ?? -1 }
      if angles.isEmpty { angles = Set(cameras.prefix(2)) }
    }
    .onChange(of: angles, initial: true) { _, _ in reset() }
    .onChange(of: sound) { _, _ in reset() }
    .onDisappear { cancel() }
  }

  private func reset() {
    cancel()
    offsets = Dictionary(uniqueKeysWithValues: angles.map { ($0, 0) })
    issue = ""
  }
  private func cancel() {
    work?.cancel()
    work = nil
  }

  private func synchronize(_ sources: [Int: MediaSource], byWaveform: Bool) {
    guard let reference = sources[sound] else { return }
    let rate = studio.rate
    let ids = angles.sorted()
    issue = ""
    work = Task { @MainActor in
      defer { if !Task.isCancelled { work = nil } }
      var matches = offsets
      var starts = codes
      var failed = [String]()
      if byWaveform {
        for id in [sound] + ids { if let source = sources[id] { source.waveform.start(source) } }
        await reference.waveform.start(reference)?.value
      }
      for id in [sound] + ids.filter({ $0 != sound }) {
        guard let source = sources[id], !Task.isCancelled else { return }
        if !byWaveform {
          if let frame = try? await AngleSync.timecode(source, rate: rate) {
            starts[id] = CreatorClock.display(frame, rate: rate)
          } else {
            failed.append(source.name)
          }
        } else if id != sound {
          await source.waveform.start(source)?.value
          guard let a = reference.waveform.envelope, let b = source.waveform.envelope else {
            failed.append(source.name)
            continue
          }
          let task = Task.detached(priority: .userInitiated) {
            AngleSync.waveform(
              a, duration: reference.duration, b, length: source.duration, rate: rate)
          }
          if let offset = await withTaskCancellationHandler(
            operation: { await task.value }, onCancel: { task.cancel() })
          {
            matches[id] = offset
          } else {
            failed.append(source.name)
          }
        }
      }
      guard !Task.isCancelled else { return }
      if byWaveform {
        offsets = matches
      } else {
        codes = starts
        if failed.isEmpty,
          let values = AngleSync.offsets(starts, sound: sound, angles: ids, rate: rate)
        {
          offsets = values
        }
      }
      issue =
        failed.isEmpty
        ? "Aligned. Review the offsets before cutting."
        : "Check manually · \(failed.joined(separator:", ")). No reliable match."
    }
  }
}

private struct AngleSwitcher: View {
  @ObservedObject var studio: Studio
  let assembly: AngleAssembly
  @State private var cuts = [Int: Int]()
  @State private var cursor = 0
  @State private var player: AVPlayer?
  @State private var issue = ""
  @State private var preview: Studio?
  @Environment(\.dismiss) private var dismiss
  private var last: Int { assembly.interval.count - 1 }
  private var relativeFrame: Int {
    guard let t = player?.currentTime(), t.isNumeric else { return cursor }
    return min(last, max(0, assembly.rate.frame(at: t) - assembly.interval.lowerBound))
  }
  var body: some View {
    let order = cuts.keys.sorted()
    let active = cuts[order.last(where: { $0 <= cursor }) ?? 0]
    List {
      Section {
        LazyVGrid(
          columns: [GridItem(.adaptive(minimum: 128, maximum: 330), spacing: 8)], spacing: 10
        ) {
          ForEach(assembly.angles.indices, id: \.self) { index in
            let art = assembly.angles[index]
            if let source = assembly.sources[art] {
              Button {
                let frame = relativeFrame
                cuts[frame] = art
                preview = nil
              } label: {
                VStack(alignment: .leading, spacing: 4) {
                  MediaStill(
                    source: source,
                    frame: assembly.interval.lowerBound + cursor + (assembly.offsets[art] ?? 0),
                    quality: .preview, rate: assembly.rate, trackingEdge: true
                  )
                  .aspectRatio(16 / 9, contentMode: .fit).clipShape(
                    RoundedRectangle(cornerRadius: 6)
                  )
                  .overlay {
                    RoundedRectangle(cornerRadius: 6).stroke(
                      active == art ? Color.accentColor : .clear, lineWidth: 3)
                  }
                  Label(
                    "\(index+1) · \(source.name)",
                    systemImage: active == art ? "checkmark.circle.fill" : "circle"
                  )
                  .font(.caption).lineLimit(1)
                }.contentShape(Rectangle())
              }.buttonStyle(.plain)
                .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: [])
                .accessibilityLabel("Cut to camera \(index+1), \(source.name)").accessibilityValue(
                  active == art ? "Current angle" : "")
            }
          }
        }
        HStack {
          Button {
            if player == nil { play() } else { stop() }
          } label: {
            Image(systemName: player == nil ? "play.fill" : "pause.fill").frame(
              width: 40, height: 40)
          }.buttonStyle(.borderless).keyboardShortcut(.space, modifiers: [])
            .accessibilityLabel(player == nil ? "Play" : "Pause")
          if last > 0 {
            Slider(
              value: Binding(
                get: { Double(cursor) },
                set: {
                  stop()
                  cursor = Int($0)
                }), in: 0...Double(last), step: 1
            )
            .accessibilityLabel("Shared frame")
          }
        }
        Stepper(
          CreatorClock.display(cursor, rate: assembly.rate),
          value: Binding(
            get: { cursor },
            set: {
              stop()
              cursor = $0
            }), in: 0...last
        )
        .font(.body.monospacedDigit())
        if let name = assembly.sources[assembly.sound]?.name {
          Label(name, systemImage: "speaker.wave.2").font(.footnote).lineLimit(1)
        }
      } footer: {
        Text("Tap an angle or press its number to cut at the playhead. Sound stays continuous.")
      }
      Section {
        if let preview {
          ReviewPlayer(studio: preview, start: studio.lookup.end)
        }
        Button("Review sequence") {
          stop()
          if let draft = try? studio.auditionCopy(), assembly.apply(cuts, to: draft) {
            preview = draft
            issue = ""
          } else {
            failure()
          }
        }
        Button("Append to timeline") {
          stop()
          if assembly.apply(cuts, to: studio) { dismiss() } else { failure() }
        }.buttonStyle(.borderedProminent)
        if !issue.isEmpty { Text(issue).font(.footnote) }
      } footer: {
        Text("Adds editable picture cuts and a single sound clip on two new tracks.")
      }
      Section("Angle changes") {
        ForEach(order, id: \.self) { frame in
          HStack {
            Button {
              stop()
              cursor = frame
            } label: {
              Text(
                "\(CreatorClock.display(frame,rate:assembly.rate)) · \(assembly.sources[cuts[frame] ?? -1]?.name ?? "")"
              )
              .font(.subheadline.monospacedDigit()).lineLimit(1)
            }.buttonStyle(.borderless)
            Spacer()
            if frame > 0 {
              Button(role: .destructive) {
                cuts[frame] = nil
                preview = nil
              } label: {
                Image(systemName: "trash").frame(width: 40, height: 40)
              }.buttonStyle(.borderless).accessibilityLabel("Remove angle change")
            }
          }
        }
      }
    }.navigationTitle("Cut angles")
      .onAppear { if cuts.isEmpty { cuts[0] = assembly.angles.first } }
      .onDisappear { stop() }
      .task(id: player) {
        guard let player else { return }
        await player.seek(
          to: assembly.rate.time(assembly.interval.lowerBound + cursor), toleranceBefore: .zero,
          toleranceAfter: .zero)
        guard !Task.isCancelled else { return }
        player.play()
        while !Task.isCancelled {
          if player.currentItem == nil || player.status == .failed
            || player.currentItem?.status == .failed
          {
            issue = "Couldn’t play the sound source."
            stop()
            break
          }
          cursor = relativeFrame
          if cursor >= last
            || (player.timeControlStatus == .paused && player.currentItem?.status == .readyToPlay)
          {
            stop()
            break
          }
          do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
        }
      }
  }

  private func play() {
    guard let sound = assembly.sources[assembly.sound] else { return }
    do {
      #if os(iOS)
        try AVAudioSession.sharedInstance().prepareEditorPlayback()
      #endif
      let item = AVPlayerItem(asset: sound.asset)
      item.forwardPlaybackEndTime = assembly.rate.time(assembly.interval.upperBound)
      player = try PreviewOutput.player(for: item, hasAudio: sound.hasAudio)
      if cursor >= last { cursor = 0 }
      preview = nil
      issue = ""
    } catch { issue = error.localizedDescription }
  }

  private func stop() {
    player?.pause()
    player = nil
  }
  private func failure() {
    issue = "Check media availability and leave space for two tracks and the new cuts."
  }
}
