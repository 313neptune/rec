import Foundation

/// Gain automation of one triggered sample, mirroring the Web Audio ramps Drum Rhing schedules.
public struct Envelope {
    enum Shape {
        /// Constant level, 8 ms linear release at the end of the slice.
        case natural(lvl: Double, hold: Double, end: Double)
        /// 0.0001 → peak (linear, a), → 0.0005 (exponential, d).
        case attackDecay(peak: Double, a: Double, d: Double)
        /// Phrase: linear attack, hold, exponential release to 0.0006 at `end`.
        case phrase(lvl: Double, a: Double, holdEnd: Double, end: Double)
    }
    let shape: Shape

    @inline(__always) func gain(_ t: Double) -> Float {
        switch shape {
        case let .natural(lvl, hold, end):
            if t < hold { return Float(lvl) }
            if t < end { let f = (t - hold) / max(1e-9, end - hold); return Float(lvl + (0.0005 - lvl) * f) }
            return 0.0005
        case let .attackDecay(peak, a, d):
            if t < a { return Float(0.0001 + (peak - 0.0001) * t / a) }
            if t < a + d { return Float(peak * pow(0.0005 / peak, (t - a) / d)) }
            return 0.0005
        case let .phrase(lvl, a, holdEnd, end):
            if t < a { return Float(0.0001 + (lvl - 0.0001) * t / a) }
            if t < holdEnd { return Float(lvl) }
            if t < end { return Float(lvl * pow(0.0006 / lvl, (t - holdEnd) / max(1e-9, end - holdEnd))) }
            return 0.0006
        }
    }
}

public enum Bus: Int {
    /// Organic loop (× loop level, ducked).
    case loop
    /// Drum hits and pad previews (× pattern level, ducked).
    case pattern
    /// Phrase clips (× phrase level, never ducked).
    case phrase
    /// Straight into the master chain (bank loops, plain exports).
    case direct
}

/// One playing sample.
public struct SampleVoice {
    var channels: [[Float]]
    var frameCount: Int
    var pos: Double
    var endPos: Double
    var rate: Double
    public var startFrame: Int64
    /// Absolute frame where the voice is cut (src.stop), if any.
    var stopFrame: Int64
    var env: Envelope
    var driveK: Double
    var driveNorm: Double
    var pan: Double?
    public var bus: Bus
    public var tag: Int = 0

    /// A drum hit: Drum Rhing's `triggerNatural`.
    public static func hit(sample: AudioBuffer, params p: VoiceParams, at startFrame: Int64, engineRate: Double, bus: Bus = .pattern) -> SampleVoice {
        let rate = pow(2, p.pitch / 12)
        let dur = sample.duration / rate
        let env: Envelope
        if p.atk <= 0.001 && p.dec >= 0.999 {
            env = Envelope(shape: .natural(lvl: max(0.0002, p.lvl), hold: max(0.01, dur - 0.008), end: dur))
        } else {
            env = Envelope(shape: .attackDecay(peak: max(0.0002, p.lvl), a: max(0.001, p.atk), d: max(0.01, max(0.03, dur * p.dec))))
        }
        let stopSec = dur * p.dec + p.atk + 0.2
        let k = p.drive > 0.005 ? p.drive * 60 : 0
        return SampleVoice(channels: sample.channels, frameCount: sample.frameCount, pos: 0, endPos: Double(sample.frameCount),
                           rate: rate * sample.sampleRate / engineRate, startFrame: startFrame,
                           stopFrame: startFrame + Int64(stopSec * engineRate), env: env,
                           driveK: k, driveNorm: k > 0 ? (tanh(k) == 0 ? 1 : tanh(k)) : 1,
                           pan: abs(p.pan) > 0.01 ? max(-1, min(1, p.pan)) : nil, bus: bus)
    }

    /// A phrase clip: Drum Rhing's `triggerPhraseCtx` (trim start/end, pitch, attack, pan, level).
    public static func phrase(sample: AudioBuffer, params p: PhraseParams, at startFrame: Int64, engineRate: Double) -> SampleVoice {
        let rate = pow(2, p.pitch / 12)
        let fullSrc = sample.duration
        let stFrac = max(0, min(0.95, p.startOff))
        let enFrac = max(stFrac + 0.02, min(1, p.dec))
        let offSec = stFrac * fullSrc, regionSec = (enFrac - stFrac) * fullSrc
        let playLen = max(0.03, regionSec / rate)
        let lvl = max(0.0002, p.lvl)
        let a = max(0.002, p.atk == 0 ? 0.006 : p.atk)
        let rel = min(0.06, playLen * 0.3)
        let env = Envelope(shape: .phrase(lvl: lvl, a: a, holdEnd: max(a, playLen - rel), end: playLen))
        let sr = sample.sampleRate
        return SampleVoice(channels: sample.channels, frameCount: sample.frameCount, pos: offSec * sr,
                           endPos: min(Double(sample.frameCount), (offSec + regionSec + 0.02) * sr),
                           rate: rate * sr / engineRate, startFrame: startFrame,
                           stopFrame: startFrame + Int64((playLen + 0.05) * engineRate), env: env,
                           driveK: 0, driveNorm: 1, pan: abs(p.pan) > 0.01 ? max(-1, min(1, p.pan)) : nil, bus: .phrase)
    }

    public static func phraseRegionLen(sample: AudioBuffer, params p: PhraseParams) -> Double {
        let rate = pow(2, p.pitch / 12)
        let stF = max(0, min(0.95, p.startOff))
        let enF = max(stF + 0.02, min(1, p.dec))
        return max(0.03, (enF - stF) * sample.duration / rate)
    }

    /// Adds this voice into `l`/`r` for the block starting at absolute frame `f0`. Returns false when finished.
    @inline(__always)
    mutating func render(f0: Int64, n: Int, l: UnsafeMutablePointer<Float>, r: UnsafeMutablePointer<Float>, gain: Float, sampleRate: Double) -> Bool {
        if startFrame >= f0 + Int64(n) { return true }
        let first = Int(max(0, startFrame - f0))
        let stereo = channels.count > 1
        let last = frameCount - 1
        if last < 0 { return false }
        return channels[0].withUnsafeBufferPointer { c0 -> Bool in
            (stereo ? channels[1] : channels[0]).withUnsafeBufferPointer { c1 -> Bool in
                for j in first..<n {
                    let fr = f0 + Int64(j)
                    if pos >= endPos || fr >= stopFrame { return false }
                    let i0 = Int(pos), f = Float(pos - Double(i0))
                    let i1 = min(last, i0 + 1)
                    var a = c0[i0] + f * (c0[i1] - c0[i0])
                    var b = stereo ? c1[i0] + f * (c1[i1] - c1[i0]) : a
                    let g = env.gain(Double(fr - startFrame) / sampleRate) * gain
                    a *= g; b *= g
                    if driveK > 0 {
                        a = Float(tanh(driveK * Double(max(-1, min(1, a)))) / driveNorm)
                        b = Float(tanh(driveK * Double(max(-1, min(1, b)))) / driveNorm)
                    }
                    if let p = pan {
                        if stereo { (a, b) = panStereo(a, b, p) } else { (a, b) = panMono(a, p) }
                    }
                    l[j] += a; r[j] += b
                    pos += rate
                }
                return pos < endPos
            }
        }
    }
}

/// A looping (or one-shot) bed: the organic loop, a bank loop, or the varispeed loop of a performance render.
public struct LoopPlayer {
    var channels: [[Float]]
    var frameCount: Int
    /// Absolute frame at which source position 0 plays.
    var anchor: Double
    var rate: Double
    var startFrame: Int64
    var stopFrame: Int64
    var bus: Bus
    var tag: Int = 0

    public init(buffer: AudioBuffer, anchor: Double, startFrame: Int64, stopFrame: Int64 = .max, rate: Double = 1, engineRate: Double, bus: Bus) {
        channels = buffer.channels; frameCount = buffer.frameCount
        self.anchor = anchor; self.rate = rate * buffer.sampleRate / engineRate
        self.startFrame = startFrame; self.stopFrame = stopFrame; self.bus = bus
    }

    @inline(__always)
    func render(f0: Int64, n: Int, l: UnsafeMutablePointer<Float>, r: UnsafeMutablePointer<Float>, gain: Float) {
        guard frameCount > 1 else { return }
        let stereo = channels.count > 1
        let len = Double(frameCount)
        channels[0].withUnsafeBufferPointer { c0 in
            (stereo ? channels[1] : channels[0]).withUnsafeBufferPointer { c1 in
                for j in 0..<n {
                    let fr = f0 + Int64(j)
                    if fr < startFrame || fr >= stopFrame { continue }
                    var p = (Double(fr) - anchor) * rate
                    p = p.truncatingRemainder(dividingBy: len); if p < 0 { p += len }
                    let i0 = Int(p), f = Float(p - Double(i0))
                    let i1 = i0 + 1 < frameCount ? i0 + 1 : 0
                    let a = c0[i0] + f * (c0[i1] - c0[i0])
                    let b = stereo ? c1[i0] + f * (c1[i1] - c1[i0]) : a
                    l[j] += a * gain; r[j] += b * gain
                }
            }
        }
    }
}

/// Sidechain duck on the beat bus, retriggered by each phrase (latest trigger wins, like cancelScheduledValues).
public struct DuckEvent {
    public var start: Int64
    public var depth: Double
    public var hold: Double
    public var rel: Double

    public static func make(at start: Int64, depth: Double, phraseLen: Double) -> DuckEvent? {
        guard depth > 0.01 else { return nil }
        return DuckEvent(start: start, depth: depth, hold: min(max(0.05, phraseLen * 0.7), 0.5), rel: 0.16 + 0.3 * depth)
    }

    @inline(__always) func gain(at frame: Int64, sampleRate: Double) -> Float {
        let t = Double(frame - start) / sampleRate
        if t < 0 { return 1 }
        let low = 1 - depth * 0.85, atk = 0.015
        if t < atk { return Float(1 + (low - 1) * t / atk) }
        if t < atk + hold { return Float(low) }
        if t < atk + hold + rel { return Float(low + (1 - low) * (t - atk - hold) / rel) }
        return 1
    }
}

/// Bus summing + duck + master chain, shared by live playback and offline renders.
public final class MixCore {
    public let sampleRate: Double
    public let fx: MasterFX
    var voices: [SampleVoice] = []
    var loops: [LoopPlayer] = []
    var ducks: [DuckEvent] = []
    var levels: (loop: Float, pattern: Float, phrase: Float) = (1, 1, 1)
    private var beatL: [Float], beatR: [Float]

    public init(sampleRate: Double, maxBlock: Int = 4096) {
        self.sampleRate = sampleRate
        fx = MasterFX(sampleRate: sampleRate)
        beatL = [Float](repeating: 0, count: maxBlock); beatR = beatL
        voices.reserveCapacity(256)
    }

    func render(f0: Int64, n: Int, l: UnsafeMutablePointer<Float>, r: UnsafeMutablePointer<Float>) {
        if n > beatL.count { beatL = [Float](repeating: 0, count: n); beatR = beatL }
        for j in 0..<n { l[j] = 0; r[j] = 0 }
        beatL.withUnsafeMutableBufferPointer { bl in beatR.withUnsafeMutableBufferPointer { br in
            let BL = bl.baseAddress!, BR = br.baseAddress!
            for j in 0..<n { BL[j] = 0; BR[j] = 0 }
            for lp in loops {
                switch lp.bus {
                case .loop: lp.render(f0: f0, n: n, l: BL, r: BR, gain: levels.loop)
                case .pattern: lp.render(f0: f0, n: n, l: BL, r: BR, gain: levels.pattern)
                case .phrase: lp.render(f0: f0, n: n, l: l, r: r, gain: levels.phrase)
                case .direct: lp.render(f0: f0, n: n, l: l, r: r, gain: 1)
                }
            }
            var i = 0
            while i < voices.count {
                let alive: Bool
                switch voices[i].bus {
                case .loop: alive = voices[i].render(f0: f0, n: n, l: BL, r: BR, gain: levels.loop, sampleRate: sampleRate)
                case .pattern: alive = voices[i].render(f0: f0, n: n, l: BL, r: BR, gain: levels.pattern, sampleRate: sampleRate)
                case .phrase: alive = voices[i].render(f0: f0, n: n, l: l, r: r, gain: levels.phrase, sampleRate: sampleRate)
                case .direct: alive = voices[i].render(f0: f0, n: n, l: l, r: r, gain: 1, sampleRate: sampleRate)
                }
                if alive { i += 1 } else { voices.swapAt(i, voices.count - 1); voices.removeLast() }
            }
            // Ducking: the newest duck that has started governs each frame.
            if ducks.isEmpty {
                for j in 0..<n { l[j] += BL[j]; r[j] += BR[j] }
            } else {
                var di = -1
                for j in 0..<n {
                    let fr = f0 + Int64(j)
                    while di + 1 < ducks.count && ducks[di + 1].start <= fr { di += 1 }
                    let g: Float = di >= 0 ? ducks[di].gain(at: fr, sampleRate: sampleRate) : 1
                    l[j] += BL[j] * g; r[j] += BR[j] * g
                }
                // Forget ducks that a newer one has replaced.
                let end = f0 + Int64(n)
                while ducks.count > 1 && ducks[1].start <= end { ducks.removeFirst() }
                if ducks.count == 1 {
                    let d = ducks[0]
                    let done = d.start + Int64((0.015 + d.hold + d.rel) * sampleRate)
                    if done < end { ducks.removeAll() }
                }
            }
        } }
        fx.process(l, r, n)
    }

    func addDuck(_ d: DuckEvent) {
        // A later trigger cancels anything scheduled after it.
        ducks.removeAll { $0.start >= d.start }
        ducks.append(d)
    }
}
