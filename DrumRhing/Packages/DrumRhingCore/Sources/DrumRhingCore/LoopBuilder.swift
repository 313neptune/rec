import Foundation

public struct LoopResult: Equatable {
    public var buffer: AudioBuffer
    public var onsets: [Onset]
    public var loopDuration: Double
    public var bars: Int
    public var beatsPerBar: Int
    public var padded: Bool
}

public enum LoopError: Error, LocalizedError {
    case noHits
    public var errorDescription: String? { "No hits detected." }
}

public enum LoopBuilder {
    /// Nearest zero crossing within ±r samples.
    public static func snapZX(_ data: [Float], _ idx: Int, _ r: Int) -> Int {
        var best = idx, bd = Int.max
        let lo = max(0, idx - r), hi = min(data.count - 1, idx + r)
        if lo < hi {
            for i in lo..<hi {
                if (data[i] >= 0 && data[i + 1] < 0) || (data[i] < 0 && data[i + 1] >= 0) {
                    let d = abs(i - idx)
                    if d < bd { bd = d; best = i }
                }
            }
        }
        return best
    }

    /// Linear fade in/out of `fadeS` seconds on both ends (in place).
    public static func declick(_ buf: inout AudioBuffer, _ fadeS: Double) {
        let fs = Int(jsRound(fadeS * buf.sampleRate))
        guard fs > 0 else { return }
        for c in 0..<buf.channelCount {
            buf.channels[c].withUnsafeMutableBufferPointer { d in
                let n = d.count
                var i = 0
                while i < fs && i < n { d[i] *= Float(Double(i) / Double(fs)); i += 1 }
                i = 0
                while i < fs && i < n { d[n - 1 - i] *= Float(Double(i) / Double(fs)); i += 1 }
            }
        }
    }

    /// Cuts `bars` of the take starting at the anchor hit (repeating short takes to fill).
    public static func createLoop(raw: AudioBuffer, onsets: [Onset], bpm: Double, bars: Int, beatsPerBar: Int, anchorIdx: Int) throws -> LoopResult {
        let sr = raw.sampleRate, beatDur = 60 / bpm, loopDur = Double(bars * beatsPerBar) * beatDur
        guard !onsets.isEmpty else { throw LoopError.noHits }
        let ai = max(0, min(anchorIdx, onsets.count - 1))
        let data = raw.channels[0]
        let anchorTime = onsets[ai].time
        let ss = snapZX(data, Int(jsRound(anchorTime * sr)), Int(jsRound(0.005 * sr)))
        var es = Int(jsRound((anchorTime + loopDur) * sr))
        var padded = false
        if es > raw.frameCount { padded = true; es = raw.frameCount } else { es = snapZX(data, es, Int(jsRound(0.005 * sr))) }
        let rawLen = es - ss, tgtLen = Int(jsRound(loopDur * sr)), nch = raw.channelCount
        var out = AudioBuffer(sampleRate: sr, channelCount: nch, frameCount: tgtLen)
        for c in 0..<nch {
            let src = raw.channels[c]
            out.channels[c].withUnsafeMutableBufferPointer { dst in
                if !padded {
                    for i in 0..<tgtLen { let j = ss + i; dst[i] = j < src.count ? src[j] : 0 }
                } else {
                    let sl = max(1, rawLen)
                    for i in 0..<tgtLen { let j = ss + (i % sl); dst[i] = j < src.count ? src[j] : 0 }
                }
            }
        }
        declick(&out, 0.003)
        var rel: [Onset] = []
        for o in onsets {
            let r = o.time - anchorTime
            if !padded {
                if r >= 0 && r < loopDur { var c = o; c.time = r; rel.append(c) }
            } else {
                let sd = Double(rawLen) / sr
                if r >= 0 && r < sd {
                    var t = r
                    while t < loopDur { var c = o; c.time = t; rel.append(c); t += sd }
                }
            }
        }
        return LoopResult(buffer: out, onsets: rel, loopDuration: loopDur, bars: bars, beatsPerBar: beatsPerBar, padded: padded)
    }

    /// `lenSec` of audio starting at `startSec`, de-clicked. Nil when out of range.
    public static func extractAround(_ loop: AudioBuffer, startSec: Double, lenSec: Double) -> AudioBuffer? {
        let sr = loop.sampleRate, st = Int(jsRound(startSec * sr))
        let ls = Int(jsRound(max(0.02, lenSec) * sr))
        if ls <= 0 || st >= loop.frameCount { return nil }
        let usable = min(ls, loop.frameCount - st)
        guard usable > 0 else { return nil }
        var nb = loop.slice(start: st, count: usable)
        declick(&nb, min(0.004, Double(usable) / sr / 4))
        return nb
    }

    /// Strips leading/trailing silence from a phrase take; returns trimmed audio and the lead-in that was cut.
    public static func trimSilence(_ buf: AudioBuffer, thresh: Float = 0.012) -> (buffer: AudioBuffer, leadSec: Double) {
        let n = buf.frameCount
        func quiet(_ f: Int) -> Bool { buf.channels.allSatisfy { abs($0[f]) < thresh } }
        var s = 0, e = n - 1
        while s < n && quiet(s) { s += 1 }
        if s == n { return (buf, 0) }
        while e > s && quiet(e) { e -= 1 }
        s = max(0, s - Int(jsRound(buf.sampleRate * 0.01)))
        e = min(n - 1, e + Int(jsRound(buf.sampleRate * 0.02)))
        if e <= s { return (buf, 0) }
        var nb = buf.slice(start: s, count: e - s + 1)
        declick(&nb, 0.004)
        return (nb, Double(s) / buf.sampleRate)
    }
}
