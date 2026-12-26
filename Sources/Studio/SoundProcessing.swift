import AVFoundation
import MediaToolbox

// A single tap processes a lane including any pan. Keep the default path
// entirely tap-free. Interleaved and planar float formats share the same DSP.
final class SoundProcessing {
  private struct Segment {
    let start: Double
    let end: Double
    let envelope: [VolumePoint]
    let processor: VoiceProcessor
    let boost: Double
    let enabled: Bool
  }

  private let sections: [SoundSection]
  private let pan: Float
  private var programs: [Segment] = []
  private var channels: [VoiceProcessor] = []
  private var rate = 48000.0
  private var active = -1
  private var next = 0
  private var priorEnd = -1.0
  private var floatPCM = false

  init(_ sections: [SoundSection], pan: Float) {
    self.sections = sections
    self.pan = pan
  }
  private func prepare(_ f: AudioStreamBasicDescription) {
    floatPCM =
      f.mFormatID == kAudioFormatLinearPCM && f.mFormatFlags & kAudioFormatFlagIsFloat != 0
      && f.mBitsPerChannel == 32 && f.mSampleRate > 0
    guard floatPCM else { return }
    rate = f.mSampleRate
    programs.removeAll(keepingCapacity: true)
    // Compile silence into gaps, outside the render callback. The tap
    // zeros gaps without ever passing private samples into filter state.
    // Bypassing effects must not bypass a mute, trim or privacy edit.
    for section in sections where section.settings.busGain > 0 {
      let mix = section.settings
      let fx = mix.bypass ? CreatorAudioSettings() : mix
      let envelope = fx.points.map {
        VolumePoint(second: $0.second - section.offset, dB: $0.dB)
      }
      let processor = VoiceProcessor(fx, rate: rate)
      var cursor = max(section.start, (mix.precision?.lower ?? 0) - section.offset)
      let end = min(section.end, (mix.precision?.upper ?? .infinity) - section.offset)
      func append(until stop: Double) {
        guard stop > cursor else { return }
        programs.append(
          Segment(
            start: cursor, end: stop, envelope: envelope,
            processor: processor, boost: section.boost, enabled: mix.active))
      }
      for range in mix.redactedRanges {
        let start = range.lowerBound - section.offset
        if start >= end { break }
        append(until: start)
        cursor = max(cursor, range.upperBound - section.offset)
      }
      append(until: end)
    }
    channels = Array(
      repeating: VoiceProcessor(.init(), rate: rate), count: Int(f.mChannelsPerFrame))
    active = -1
    next = 0
    priorEnd = -1
  }

  private func find(_ t: Double) -> Int {
    var low = 0
    var high = programs.count
    while low < high {
      let mid = (low + high) / 2
      if programs[mid].end <= t { low = mid + 1 } else { high = mid }
    }
    return low
  }

  private func process(_ list: UnsafeMutablePointer<AudioBufferList>, count: Int, time: CMTimeRange)
  {
    guard count > 0 else { return }
    let buffers = UnsafeMutableAudioBufferListPointer(list)
    guard floatPCM, time.start.isNumeric else {
      // Fail closed if a decoder cannot supply timed floating-point PCM.
      for buffer in buffers {
        if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
      }
      return
    }
    let start = time.start.seconds
    if abs(start - priorEnd) * rate > 1.5 {
      active = -1
      next = find(start)
    }
    priorEnd = start + Double(count) / rate
    var i = 0
    while i < count {
      // Allow for sub-millionth-of-a-sample floating-point error when
      // rational edit boundaries coincide with an exact sample.
      let t = start + (Double(i) + 1e-6) / rate
      while next < programs.count && programs[next].end <= t { next += 1 }
      let clip = next < programs.count && programs[next].start <= t ? next : -1
      var stop = count
      var firstGain = 1.0
      var ratio = 1.0
      func edge(_ end: Double) -> Int {
        max(i + 1, min(count, Int(((end - start) * rate - 1e-6).rounded(.up))))
      }
      if clip >= 0 {
        let segment = programs[clip]
        if active != clip {
          for c in channels.indices { channels[c] = segment.processor }
        }
        stop = edge(segment.end)
        let points = segment.envelope
        if !points.isEmpty {
          var lo = 0
          var hi = points.count
          while lo < hi {
            let mid = (lo + hi) / 2
            if points[mid].second <= t { lo = mid + 1 } else { hi = mid }
          }
          let a = points[max(0, lo - 1)]
          let b = points[min(lo, points.count - 1)]
          if lo < points.count { stop = min(stop, edge(b.second)) }
          if a.second < b.second {
            // Interpolate in dB, matching the graph and compact project copies.
            // A fixed ratio avoids a logarithm or power per sample.
            let span = b.second - a.second
            let slope = b.dB - a.dB
            firstGain = pow(10, (a.dB + slope * ((t - a.second) / span)) / 20)
            if stop > i + 1 { ratio = pow(10, slope / (span * rate * 20)) }
          } else {
            firstGain = pow(10, a.dB / 20)
          }
        }
        firstGain *= segment.boost
      } else if next < programs.count {
        stop = edge(programs[next].start)
      }
      active = clip
      var channel = 0
      for buffer in buffers {
        let stride = Int(buffer.mNumberChannels)
        guard stride > 0, let data = buffer.mData else { continue }
        let samples = data.assumingMemoryBound(to: Float.self)
        let end = min(stop, Int(buffer.mDataByteSize) / 4 / stride)
        guard i < end else { continue }
        for local in 0..<stride {
          defer { channel += 1 }
          guard channels.indices.contains(channel) else { continue }
          let weight: Float = channel == 0 ? min(1, 1 - pan) : (channel == 1 ? min(1, 1 + pan) : 1)
          // A resampling filter can output a few samples of pre-roll in a gap.
          // Keep gaps silent so that no unprocessed peak leaks across a cut.
          if clip < 0 {
            for frame in i..<end { samples[frame * stride + local] = 0 }
            continue
          }
          if !programs[clip].enabled {
            if weight != 1 {
              for frame in i..<end { samples[frame * stride + local] *= weight }
            }
            continue
          }
          var gain = firstGain
          for frame in i..<end {
            let slot = frame * stride + local
            let input = samples[slot]
            let output = Float(channels[channel].process(Double(input), gain: gain))
            samples[slot] = output * weight
            gain *= ratio
          }
        }
      }
      i = stop
    }
  }

  static func tap(_ sections: [SoundSection], pan: Float) throws -> MTAudioProcessingTap {
    let context = Unmanaged.passRetained(SoundProcessing(sections, pan: pan))
    var callbacks = MTAudioProcessingTapCallbacks(
      version: 0, clientInfo: context.toOpaque(),
      init: { _, info, storage in storage.pointee = info },
      finalize: { tap in
        Unmanaged<SoundProcessing>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
      },
      prepare: { tap, _, format in
        let p = Unmanaged<SoundProcessing>.fromOpaque(MTAudioProcessingTapGetStorage(tap))
          .takeUnretainedValue()
        p.prepare(format.pointee)
      },
      unprepare: nil,
      process: { tap, requested, _, list, count, flags in
        var time = CMTimeRange.invalid
        guard MTAudioProcessingTapGetSourceAudio(tap, requested, list, flags, &time, count) == noErr
        else {
          count.pointee = 0
          return
        }
        let p = Unmanaged<SoundProcessing>.fromOpaque(MTAudioProcessingTapGetStorage(tap))
          .takeUnretainedValue()
        p.process(list, count: count.pointee, time: time)
      })
    var tap: MTAudioProcessingTap?
    guard
      MTAudioProcessingTapCreate(
        nil, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap) == noErr,
      let tap
    else {
      context.release()
      throw CocoaError(.fileReadUnsupportedScheme)
    }
    return tap
  }
}
