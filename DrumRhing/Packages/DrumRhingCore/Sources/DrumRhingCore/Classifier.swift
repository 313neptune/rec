import Foundation

public struct SampleMeta: Equatable {
    public var startSec: Double
    public var baseLen: Double
    public var maxLen: Double
    public init(startSec: Double, baseLen: Double, maxLen: Double) { self.startSec = startSec; self.baseLen = baseLen; self.maxLen = maxLen }
}

public enum Classifier {
    /// One-pole split: RMS of the low part and of the high residue.
    public static func bandRatio(_ s: ArraySlice<Float>) -> (lo: Double, hi: Double) {
        var lp = 0.0, lowE = 0.0, hiE = 0.0
        let a = 0.15
        for x32 in s {
            let x = Double(x32)
            lp += a * (x - lp)
            let hp = x - lp
            lowE += lp * lp; hiE += hp * hp
        }
        let n = Double(s.count)
        return (lo: (lowE / n).squareRoot(), hi: (hiE / n).squareRoot())
    }

    /// 1-D k-means; labels come back ordered by centroid (0 = darkest).
    public static func kmeans1D(_ vals: [Double], k kIn: Int, iters: Int = 25) -> [Int] {
        guard !vals.isEmpty else { return [] }
        let k = max(1, min(kIn, vals.count))
        let sv = vals.sorted()
        var c: [Double] = (0..<k).map { i in
            let idx = Int(((Double(i) + 0.5) / Double(k) * Double(sv.count)).rounded(.down))
            return sv[min(idx, sv.count - 1)]
        }
        var asgn = [Int](repeating: 0, count: vals.count)
        for _ in 0..<iters {
            for i in 0..<vals.count {
                var b = 0, bd = Double.infinity
                for j in 0..<k { let d = abs(vals[i] - c[j]); if d < bd { bd = d; b = j } }
                asgn[i] = b
            }
            var sm = [Double](repeating: 0, count: k), ct = [Int](repeating: 0, count: k)
            for i in 0..<vals.count { sm[asgn[i]] += vals[i]; ct[asgn[i]] += 1 }
            for j in 0..<k where ct[j] > 0 { c[j] = sm[j] / Double(ct[j]) }
        }
        let order = (0..<k).sorted { a, b in c[a] < c[b] || (c[a] == c[b] && a < b) }
        var rl = [Int](repeating: 0, count: k)
        for (n, o) in order.enumerated() { rl[o] = n }
        return asgn.map { rl[$0] }
    }

    /// Brightness of the 50 ms after each hit, clustered into `nv` sounds.
    public static func classify(_ loop: AudioBuffer, onsets: [Onset], voices nv: Int) -> [Int] {
        let sr = loop.sampleRate, ws = Int(jsRound(0.05 * sr))
        let bright: [Double] = onsets.map { o in
            let start = Int(jsRound(o.time * sr))
            var low = 0.0, high = 0.0
            for ch in loop.channels {
                let s0 = min(max(0, start), ch.count), s1 = min(ch.count, max(s0, start + ws))
                let band = bandRatio(ch[s0..<s1])
                low += band.lo; high += band.hi
            }
            return high / (low + high + 1e-6)
        }
        return kmeans1D(bright, k: min(nv, max(1, onsets.count)))
    }

    /// The loudest hit of a sound becomes its representative slice.
    public static func extractNatural(_ loop: AudioBuffer, voiceHits: [Hit], allOnsets sorted: [Onset]) -> (buffer: AudioBuffer, meta: SampleMeta)? {
        guard var lx = voiceHits.first else { return nil }
        for o in voiceHits where o.energy > lx.energy { lx = o }
        let sr = loop.sampleRate
        var nt = Double(loop.frameCount) / sr
        for o in sorted where o.time > lx.time + 0.01 { nt = o.time; break }
        let md = min(0.9, max(0.12, (nt - lx.time) * 1.6 - 0.004))
        let startSec = lx.time
        let maxLen = max(0.05, Double(loop.frameCount) / sr - startSec - 0.002)
        guard let b = LoopBuilder.extractAround(loop, startSec: startSec, lenSec: md) else { return nil }
        return (b, SampleMeta(startSec: startSec, baseLen: md, maxLen: maxLen))
    }
}
