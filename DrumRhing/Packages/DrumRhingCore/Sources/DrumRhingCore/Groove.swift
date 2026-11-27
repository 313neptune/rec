import Foundation

/// GROOVE CORE — a faithful port of Drum Rhing's locked groove functions
/// (quantT, pwlMap, computeWarpTargets, warpBuffer, humanOffset, hitFires).
public enum Groove {
    /// Piecewise-linear map through (xs → ys), extrapolating with slope 1.
    public static func pwlMap(_ t: Double, _ xs: [Double], _ ys: [Double]) -> Double {
        if t <= xs[0] { return ys[0] + (t - xs[0]) }
        for i in 0..<(xs.count - 1) {
            if t <= xs[i + 1] {
                let seg = max(1e-9, xs[i + 1] - xs[i])
                let f = (t - xs[i]) / seg
                return ys[i] + f * (ys[i + 1] - ys[i])
            }
        }
        return ys[ys.count - 1] + (t - xs[xs.count - 1])
    }

    /// Where each hit should land: toward the grid by `tight`, with Linn-style swing on odd steps.
    public static func computeWarpTargets(_ times: [Double], loopDur: Double, steps: Int, tight: Double, swingPct: Double) -> [Double] {
        let gs = loopDur / Double(max(1, steps))
        let delay = gs * ((swingPct - 50) / 50)
        var out = times.map { t -> Double in
            let idx = jsRound(t / gs)
            var g = idx * gs
            if Int(idx) % 2 == 1 { g += delay }
            let n = t + (g - t) * tight
            return max(0.001, min(loopDur - 0.001, n))
        }
        let minGap = 0.004
        if out.count > 1 {
            for i in 1..<out.count where out[i] < out[i - 1] + minGap { out[i] = out[i - 1] + minGap }
            for i in stride(from: out.count - 2, through: 0, by: -1) where out[i] > out[i + 1] - minGap {
                out[i] = max(0.001, out[i + 1] - minGap)
            }
        }
        return out
    }

    /// Elastic time-warp of the whole take so each source hit lands on its target.
    public static func warpBuffer(_ src: AudioBuffer, srcTimes: [Double], dstTimes: [Double], loopDur: Double) -> AudioBuffer {
        let sr = src.sampleRate, len = Int(jsRound(loopDur * sr)), nc = src.channelCount
        let xs = [0] + srcTimes + [loopDur], ys = [0] + dstTimes + [loopDur]
        var out = AudioBuffer(sampleRate: sr, channelCount: nc, frameCount: len)
        for c in 0..<nc {
            src.channels[c].withUnsafeBufferPointer { s in
                out.channels[c].withUnsafeMutableBufferPointer { d in
                    let sc = s.count
                    for seg in 0..<(xs.count - 1) {
                        let s0 = xs[seg] * sr, s1 = xs[seg + 1] * sr
                        let d0 = Int(jsRound(ys[seg] * sr)), d1 = Int(jsRound(ys[seg + 1] * sr))
                        let dl = max(1, d1 - d0), sl = s1 - s0
                        for j in 0..<dl {
                            let di = d0 + j
                            if di < 0 || di >= len { continue }
                            let sp = s0 + (Double(j) / Double(dl)) * sl
                            let i0 = Int(sp.rounded(.down)), f = Float(sp - Double(i0))
                            let a: Float = (i0 >= 0 && i0 < sc) ? s[i0] : 0
                            let b: Float = (i0 + 1 >= 0 && i0 + 1 < sc) ? s[i0 + 1] : a
                            d[di] = a + f * (b - a)
                        }
                    }
                }
            }
        }
        LoopBuilder.declick(&out, 0.003)
        return out
    }

    /// Pattern quantize with swing (swing pushes odd steps by up to a third of a step).
    @inline(__always)
    public static func quantT(_ t: Double, strength: Double, grid: Int, loopDur: Double, swing: Double) -> Double {
        let gs = loopDur / Double(grid)
        let stepIdx = jsRound(t / gs)
        var n = stepIdx * gs
        if swing > 0 && Int(stepIdx) % 2 == 1 { n += gs * swing * 0.33 }
        return t + (n - t) * strength
    }

    /// Like `quantT`, but swings every `pairSteps`-th grid step (2 = swing the off-beat 8ths of a 16th grid).
    /// With `pairSteps` 1 this is exactly `quantT`.
    @inline(__always)
    public static func quantSwing(_ t: Double, strength: Double, grid: Int, loopDur: Double, swing: Double, pairSteps: Int) -> Double {
        if pairSteps <= 1 { return quantT(t, strength: strength, grid: grid, loopDur: loopDur, swing: swing) }
        let gs = loopDur / Double(grid)
        let stepIdx = jsRound(t / gs)
        var n = stepIdx * gs
        let period = 2 * pairSteps
        let k = ((Int(stepIdx) % period) + period) % period
        if swing > 0 && k == pairSteps { n += gs * Double(pairSteps) * swing * 0.33 }
        return t + (n - t) * strength
    }

    public static func quantizePhraseTime(_ t: Double, steps: Int, dur: Double) -> Double {
        if steps == 0 { return t }
        let gs = dur / Double(steps)
        return jsRound(t / gs) * gs
    }
}

/// 1/f-style humanize drift: every sound gets its own slow, correlated timing wander (max ≈ ±22 ms).
public final class Humanizer {
    public struct Phases: Equatable { public var a, b, c: Double }
    public private(set) var phases: [Int: Phases] = [:]
    private let random: RandomSource

    public init(random: RandomSource = SystemRandomSource(), phases: [Int: Phases] = [:]) {
        self.random = random
        self.phases = phases
    }

    public func phases(for voice: Int) -> Phases {
        if let p = phases[voice] { return p }
        let p = Phases(a: random.next() * 6.283, b: random.next() * 6.283, c: random.next() * 6.283)
        phases[voice] = p
        return p
    }

    /// Precomputes phases for these voices so the audio thread never needs to allocate them.
    public func table(for voices: [Int]) -> [Int: Phases] {
        var t: [Int: Phases] = [:]
        for v in voices { t[v] = phases(for: v) }
        return t
    }

    @inline(__always)
    public static func offset(amount h: Double, phases p: Phases?, absT: Double) -> Double {
        guard h > 0.001, let p = p else { return 0 }
        let d = 0.55 * sin(6.283 * 0.031 * absT + p.a) + 0.33 * sin(6.283 * 0.083 * absT + p.b) + 0.12 * sin(6.283 * 0.21 * absT + p.c)
        return d * h * 0.022
    }
}

extension Groove {
    /// Per-hit probability ("chance" hits fire only some cycles).
    @inline(__always)
    public static func hitFires(prob: Double?, random: RandomSource) -> Bool {
        guard let p = prob, p < 1 else { return true }
        return !(random.next() > p)
    }
}
