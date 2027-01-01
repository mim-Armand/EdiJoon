import Foundation

// Automation is anchored in recording time. A split, trim, move, copy or
// project clock change keeps every level attached to the original sample.
struct VolumePoint: Hashable, Codable, Sendable {
  var second: Double
  var dB: Double
  var valid: Bool { (0...86400).contains(second) && (-60...12).contains(dB) }
}

struct CreatorAudioSettings: Codable, Hashable, Sendable {
  enum Hum: String, CaseIterable, Codable, Sendable {
    case off = "Off"
    case fifty = "50 Hz"
    case sixty = "60 Hz"
  }
  var points: [VolumePoint] = []
  var noise = 0.0
  var hum = Hum.off
  var sibilance = 0.0
  var room = 0.0
  var bass = 0.0
  var middle = 0.0
  var treble = 0.0
  var compression = 0.0
  var limit = false
  var bypass = false
  // Optional keys keep an untouched recording compatible with earlier cuts.
  var precision: SampleTiming?
  var route: SoundRoute?
  private(set) var privacy: [Range<Double>]?
  static let pointLimit = 4096

  var hasSpecialistEdits: Bool { precision != nil || route != nil || privacy != nil }
  var bus: SoundBus { route?.bus ?? .main }
  var busGain: Double { route?.muted == true ? 0 : route?.gain ?? 1 }
  var delaySeconds: Double { precision?.seconds ?? 0 }
  var redactedRanges: [Range<Double>] { privacy ?? [] }
  var active: Bool {
    privacy != nil || precision != nil || busGain == 0
      || (!bypass
        && (!points.isEmpty || hum != .off || limit || noise != 0 || sibilance != 0
          || room != 0 || bass != 0 || middle != 0 || treble != 0 || compression != 0))
  }
  var isValid: Bool {
    precision?.valid != false && route?.valid != false
      && redactedRanges.count <= Self.pointLimit
      && redactedRanges.allSatisfy { !$0.isEmpty && $0.lowerBound >= 0 && $0.upperBound <= 86400 }
      && zip(redactedRanges, redactedRanges.dropFirst()).allSatisfy {
        $0.upperBound < $1.lowerBound
      }
      && points.count <= Self.pointLimit && points.allSatisfy(\.valid)
      && zip(points, points.dropFirst()).allSatisfy { $0.second < $1.second }
      && [bass, middle, treble].allSatisfy { (-12...12).contains($0) }
      && [noise, sibilance, room, compression].allSatisfy { (0...1).contains($0) }
  }

  @discardableResult
  mutating func redact(_ source: Range<Double>) -> Bool {
    redact([source])
  }

  // Combine all requested mutes once. Never publish a partial set of edits
  // when the final union exceeds the project's range limit.
  @discardableResult
  mutating func redact(_ sources: [Range<Double>]) -> Bool {
    guard !sources.isEmpty else { return false }
    var ranges = redactedRanges
    for source in sources {
      guard source.lowerBound.isFinite, source.upperBound.isFinite else { return false }
      let span = source.clamped(to: 0..<86400)
      guard !span.isEmpty else { return false }
      ranges.append(span)
    }
    ranges.sort { $0.lowerBound < $1.lowerBound }
    var result = [Range<Double>]()
    for range in ranges {
      if let last = result.last, range.lowerBound <= last.upperBound {
        result[result.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
      } else {
        result.append(range)
      }
    }
    guard result.count <= Self.pointLimit else { return false }
    privacy = result
    return true
  }

  mutating func clearRedactions() { privacy = nil }
  var withoutEffects: Self {
    var clean = Self()
    clean.precision = precision
    clean.privacy = privacy
    clean.route = route
    return clean
  }

  mutating func offsetSpecialist(by shift: Double) {
    if var timing = precision {
      timing.lower = timing.lower.map { max(0, $0 - shift) }
      timing.upper = timing.upper.map { max(0, $0 - shift) }
      precision = timing
    }
    let ranges = redactedRanges.compactMap { range -> Range<Double>? in
      guard range.upperBound > shift else { return nil }
      return max(0, range.lowerBound - shift)..<(range.upperBound - shift)
    }
    privacy = ranges.isEmpty ? nil : ranges
  }

  mutating func retimeSpecialist(for clip: Clip, duration: Double, reverse: Bool, ramp: SpeedRamp?)
  {
    guard clip.duration > 0, duration > 0 else { return }
    func map(_ second: Double) -> Double {
      let fraction = max(0, min(1, (second - clip.sourceStart) / clip.duration))
      let output = ramp?.outputFraction(fraction) ?? fraction
      return duration * (reverse ? 1 - output : output)
    }
    if var timing = precision {
      let lower = timing.lower.map(map)
      let upper = timing.upper.map(map)
      timing.lower = reverse ? upper : lower
      timing.upper = reverse ? lower : upper
      timing.delay = Int(
        (Double(timing.delay) * (reverse ? -1 : 1) * duration / clip.duration).rounded())
      precision = timing
    }
    var ranges = redactedRanges.compactMap { range -> Range<Double>? in
      let a = map(range.lowerBound)
      let b = map(range.upperBound)
      return a == b ? nil : min(a, b)..<max(a, b)
    }
    if reverse { ranges.reverse() }
    if ramp != nil {
      // Cover the bounded interpolation error and rounding to the audio clock.
      privacy = nil
      for range in ranges {
        _ = redact(max(0, range.lowerBound - 0.002)..<min(duration, range.upperBound + 0.002))
      }
    } else {
      privacy = ranges.isEmpty ? nil : ranges
    }
  }

  func decibels(at second: Double) -> Double {
    guard let first = points.first, let last = points.last else { return 0 }
    let a = points.last { $0.second <= second } ?? first
    let b = points.first { $0.second >= second } ?? last
    guard b.second > a.second else { return a.dB }
    return a.dB + (b.dB - a.dB) * (second - a.second) / (b.second - a.second)
  }

  mutating func put(_ point: VolumePoint, tolerance: Double) {
    guard point.valid else { return }
    points.removeAll { abs($0.second - point.second) <= tolerance }
    if points.count < Self.pointLimit {
      let i = points.firstIndex { $0.second > point.second } ?? points.count
      points.insert(point, at: i)
    }
  }

  // Smooth attack and release around connected stretches of speech. A short
  // breath doesn't pump the music up and down. Return the same editable
  // control points as manual pencil or pointer edits.
  static func duck(_ windows: [Range<Double>], in times: Range<Double>, by reduction: Double)
    -> [VolumePoint]
  {
    var ranges = [Range<Double>]()
    for span in windows.sorted(by: { $0.lowerBound < $1.lowerBound }) where span.overlaps(times) {
      let visible = span.clamped(to: times)
      if let last = ranges.last, visible.lowerBound - last.upperBound <= 0.52 {
        ranges[ranges.count - 1] = last.lowerBound..<max(last.upperBound, visible.upperBound)
      } else {
        ranges.append(visible)
      }
    }
    var out = [VolumePoint]()
    func add(_ time: Double, _ level: Double) {
      if out.last?.second == time { out.removeLast() }
      out.append(VolumePoint(second: time, dB: level))
    }
    for span in ranges {
      if span.lowerBound > times.lowerBound {
        add(max(times.lowerBound, span.lowerBound - 0.12), 0)
      }
      add(span.lowerBound, -reduction)
      add(span.upperBound, -reduction)
      if span.upperBound < times.upperBound {
        add(min(times.upperBound, span.upperBound + 0.36), 0)
      }
    }
    return out
  }
}

extension Studio {
  @discardableResult
  func setSound(_ value: CreatorAudioSettings, id: Int) -> Bool {
    guard value.isValid, let c = clips.first(where: { $0.id == id }), c.hasAudio, unlocked(c.layer)
    else { return false }
    var state = editing
    state.items[id, default: ClipOptions()].audio = value
    return setState(state)
  }
}

struct SoundSection: Sendable {
  let start: Double
  let end: Double
  let offset: Double
  let settings: CreatorAudioSettings
  let boost: Double
}

// Direct-form II transposed, one state per channel. Designing the filters is
// done once outside the realtime callback.
struct SecondOrder {
  var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
  private var s1 = 0.0, s2 = 0.0
  init(_ b0: Double = 1, _ b1: Double = 0, _ b2: Double = 0, _ a1: Double = 0, _ a2: Double = 0) {
    self.b0 = b0
    self.b1 = b1
    self.b2 = b2
    self.a1 = a1
    self.a2 = a2
  }
  init(hz: Double, rate: Double, q: Double, db: Double?) {
    if db == 0 { return }
    let w = 2 * Double.pi * min(hz / rate, 0.44)
    let alpha = sin(w) / (2 * q)
    let amp = pow(10, (db ?? 0) / 40)
    let d = 1 + alpha / amp
    let gain = db == nil ? 0 : amp
    b0 = (1 + alpha * gain) / d
    b1 = -2 * cos(w) / d
    b2 = (1 - alpha * gain) / d
    a1 = b1
    a2 = (1 - alpha / amp) / d
  }
  mutating func clear() {
    s1 = 0
    s2 = 0
  }
  @inline(__always) mutating func filter(_ x: Double) -> Double {
    let y = x * b0 + s1
    s1 = x * b1 - y * a1 + s2
    s2 = x * b2 - y * a2
    return y
  }
}

struct VoiceProcessor {
  private var bass = SecondOrder(), middle = SecondOrder(), treble = SecondOrder()
  private var notch = SecondOrder(), harmonic = SecondOrder()
  private var level = 0.0, tail = 0.0, hf = 0.0, low = 0.0
  private var release = 0.0, decay = 0.0, smoothing = 0.0
  private var floor = 0.0, room = 0.0, deEss = 0.0, compression = 0.0
  private var notchActive = false, eq = false, limit = false

  init(_ settings: CreatorAudioSettings, rate: Double) {
    release = exp(-1 / (rate * 0.025))
    decay = exp(-1 / (rate * 0.26))
    smoothing = exp(-2 * .pi * min(5200.0, rate * 0.38) / rate)
    floor = settings.noise == 0 ? 0 : pow(10, (-65 + 35 * settings.noise) / 20)
    room = settings.room
    deEss = settings.sibilance
    compression = settings.compression
    limit = settings.limit
    eq = settings.bass != 0 || settings.middle != 0 || settings.treble != 0
    bass = SecondOrder(hz: 115, rate: rate, q: 0.6, db: settings.bass)
    middle = SecondOrder(hz: 1350, rate: rate, q: 0.65, db: settings.middle)
    treble = SecondOrder(hz: 7500, rate: rate, q: 0.6, db: settings.treble)
    notchActive = settings.hum != .off
    if notchActive {
      let fundamental = settings.hum == .fifty ? 50.0 : 60.0
      notch = SecondOrder(hz: fundamental, rate: rate, q: 12, db: nil)
      harmonic = SecondOrder(hz: fundamental * 2, rate: rate, q: 15, db: nil)
    }
  }
  @inline(__always) mutating func process(_ input: Double, gain: Double) -> Double {
    var sample = input
    if notchActive { sample = harmonic.filter(notch.filter(sample)) }
    if eq { sample = treble.filter(middle.filter(bass.filter(sample))) }
    let magnitude = abs(sample)
    level = max(magnitude, level * release)
    // Reduce the low-level space between words and the decaying room tail.
    if floor > 0 {
      let t = min(1, level / floor)
      sample *= 0.06 + 0.94 * t * t * (3 - 2 * t)
    }
    if room > 0 {
      tail = max(magnitude, tail * decay)
      sample *= 1 - room * 0.85 * max(0, 1 - 3 * level / max(tail, 1e-7))
    }
    if deEss > 0 {
      low = sample + (low - sample) * smoothing
      let high = sample - low
      hf = max(abs(high), hf * release)
      sample -= high * deEss * min(1, max(0, 2.8 * (hf / max(level, 0.003) - 0.36)))
    }
    if compression > 0 && level > 0.125 {
      sample *= 1 - compression * 0.8 * (1 - 0.125 / level)
    }
    sample *= gain
    return limit ? max(-0.89125, min(0.89125, sample)) : sample
  }
}
