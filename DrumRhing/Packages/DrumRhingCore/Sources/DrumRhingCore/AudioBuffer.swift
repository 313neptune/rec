import Foundation

/// Planar float audio, the Swift twin of a Web Audio `AudioBuffer`.
public struct AudioBuffer: Equatable {
    public var sampleRate: Double
    public var channels: [[Float]]

    public init(sampleRate: Double, channels: [[Float]]) {
        self.sampleRate = sampleRate
        self.channels = channels
    }

    public init(sampleRate: Double, channelCount: Int, frameCount: Int) {
        self.sampleRate = sampleRate
        self.channels = Array(repeating: [Float](repeating: 0, count: max(0, frameCount)), count: max(1, channelCount))
    }

    public var channelCount: Int { channels.count }
    public var frameCount: Int { channels.first?.count ?? 0 }
    public var duration: Double { sampleRate > 0 ? Double(frameCount) / sampleRate : 0 }
    public var isEmpty: Bool { frameCount == 0 }

    /// Copy of frames `[start, start+count)`, zero-filled past the end.
    public func slice(start: Int, count: Int) -> AudioBuffer {
        let n = max(0, count)
        var out = AudioBuffer(sampleRate: sampleRate, channelCount: channelCount, frameCount: n)
        let total = frameCount
        for c in 0..<channelCount {
            channels[c].withUnsafeBufferPointer { src in
                out.channels[c].withUnsafeMutableBufferPointer { dst in
                    for i in 0..<n {
                        let j = start + i
                        if j >= 0 && j < total { dst[i] = src[j] }
                    }
                }
            }
        }
        return out
    }

    public func reversed() -> AudioBuffer {
        AudioBuffer(sampleRate: sampleRate, channels: channels.map { Array($0.reversed()) })
    }

    /// Stereo copy (mono is duplicated, >2 channels are folded to L/R).
    public func toStereo() -> AudioBuffer {
        if channelCount == 2 { return self }
        if channelCount == 1 { return AudioBuffer(sampleRate: sampleRate, channels: [channels[0], channels[0]]) }
        var l = [Float](repeating: 0, count: frameCount), r = l
        for (c, ch) in channels.enumerated() {
            for i in 0..<frameCount { if c % 2 == 0 { l[i] += ch[i] } else { r[i] += ch[i] } }
        }
        let gl = 1 / Float((channelCount + 1) / 2), gr = 1 / Float(channelCount / 2)
        for i in 0..<frameCount { l[i] *= gl; r[i] *= gr }
        return AudioBuffer(sampleRate: sampleRate, channels: [l, r])
    }

    /// Linear-interpolated sample-rate conversion (used for imports that are not at engine rate).
    public func resampled(to newRate: Double) -> AudioBuffer {
        if abs(newRate - sampleRate) < 0.5 || frameCount == 0 { return AudioBuffer(sampleRate: newRate, channels: channels) }
        let ratio = sampleRate / newRate
        let outCount = max(1, Int((Double(frameCount) / ratio).rounded()))
        let chans: [[Float]] = channels.map { src in
            var dst = [Float](repeating: 0, count: outCount)
            let last = src.count - 1
            for i in 0..<outCount {
                let p = Double(i) * ratio
                let i0 = min(last, Int(p)), i1 = min(last, i0 + 1)
                let f = Float(p - Double(i0))
                dst[i] = src[i0] + f * (src[i1] - src[i0])
            }
            return dst
        }
        return AudioBuffer(sampleRate: newRate, channels: chans)
    }

    /// Min/max peaks per column, for waveform drawing.
    public func peaks(columns: Int) -> (mins: [Float], maxs: [Float]) {
        let w = max(1, columns)
        var mins = [Float](repeating: 0, count: w), maxs = mins
        let spp = max(1, frameCount / w)
        for x in 0..<w {
            let st = x * spp
            var mn: Float = 1, mx: Float = -1
            for ch in channels {
                var i = 0
                while i < spp && st + i < ch.count { let v = ch[st + i]; if v < mn { mn = v }; if v > mx { mx = v }; i += 1 }
            }
            if mn > mx { mn = 0; mx = 0 }
            mins[x] = mn; maxs[x] = mx
        }
        return (mins, maxs)
    }
}

/// Source of uniform randoms in [0, 1). Injected so tests and renders can be reproducible.
public protocol RandomSource: AnyObject {
    func next() -> Double
}

public final class SystemRandomSource: RandomSource {
    private var g = SystemRandomNumberGenerator()
    public init() {}
    public func next() -> Double { Double.random(in: 0..<1, using: &g) }
}

/// Small deterministic generator (xorshift64*).
public final class SeededRandom: RandomSource {
    private var state: UInt64
    public init(seed: UInt64) { state = seed == 0 ? 0x9E3779B97F4A7C15 : seed }
    public func next() -> Double {
        state ^= state >> 12; state ^= state << 25; state ^= state >> 27
        let v = state &* 2685821657736338717
        return Double(v >> 11) / Double(1 << 53)
    }
}

@inline(__always) func safeModulo(_ v: Double, _ d: Double) -> Double {
    guard d > 0 else { return 0 }
    let r = v.truncatingRemainder(dividingBy: d)
    return r < 0 ? r + d : r
}

@inline(__always) func clamp<T: Comparable>(_ v: T, _ lo: T, _ hi: T) -> T { min(hi, max(lo, v)) }
