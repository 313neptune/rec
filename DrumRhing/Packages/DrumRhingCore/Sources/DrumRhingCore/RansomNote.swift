import Foundation

/// "Ransom Note": rebuilds a hit out of grains cut from OTHER parts of the take,
/// matched on loudness and brightness — the sound keeps its shape but is made of different letters.
public final class RansomNote {
    struct Donor { var start: Int; var region: Int; var rms: Double; var brightness: Double }

    private var loopKey: Int = -1
    private var grain = 0
    private var marks: [Int] = []
    private var source: AudioBuffer?
    private var donors: [Donor] = []
    private var cache: [String: AudioBuffer] = [:]

    public init() {}

    static func grainShape(_ channels: [[Float]], start: Int, length: Int) -> (rms: Double, brightness: Double) {
        var energy = 0.0, edge = 0.0, count = 0
        for data in channels {
            var i = start + 1
            while i < start + length {
                let v = i < data.count ? Double(data[i]) : .nan
                let p = i - 1 < data.count ? Double(data[i - 1]) : .nan
                if v.isNaN { energy = .nan; edge = .nan } else { energy += v * v; edge += abs(v - p) }
                count += 1
                i += 8
            }
        }
        let rms = (energy / Double(max(1, count))).squareRoot()
        return (rms, edge / (Double(max(1, count)) * rms + 0.00001))
    }

    /// Rebuilds the donor bank when the loop (identified by `loopKey`) changes.
    public func prepare(loop: AudioBuffer, onsets: [Onset], loopKey key: Int) {
        if key == loopKey, source != nil { return }
        loopKey = key
        source = loop
        cache = [:]
        let sr = loop.sampleRate
        grain = max(32, Int(jsRound(sr * 0.038)))
        var set = Set([0])
        for o in onsets { set.insert(max(0, Int(jsRound(o.time * sr)))) }
        marks = set.filter { $0 < loop.frameCount }.sorted()
        donors = []
        for region in 0..<marks.count {
            let end = region + 1 < marks.count ? marks[region + 1] : loop.frameCount
            var start = marks[region]
            while start + grain <= end {
                let shape = Self.grainShape(loop.channels, start: start, length: grain)
                if shape.rms > 0.0004 { donors.append(Donor(start: start, region: region, rms: shape.rms, brightness: shape.brightness)) }
                start += max(1, Int((Double(grain) * 0.75).rounded(.down)))
            }
        }
    }

    /// Distinct take regions that have usable grains (needs ≥ 2 to work).
    public var donorRegionCount: Int { Set(donors.map { $0.region }).count }

    /// Grain-substituted version of `target` (a slice that started at `startSec` in the loop).
    public func slice(_ target: AudioBuffer, startSec: Double, cacheKey: String) -> AudioBuffer {
        guard let src = source else { return target }
        let home = Int(jsRound(startSec * src.sampleRate))
        var region = 0
        while region + 1 < marks.count && marks[region + 1] <= home { region += 1 }
        let key = "\(cacheKey)#\(region)#\(target.frameCount)"
        if let hit = cache[key] { return hit }
        let pool = donors.filter { $0.region != region }
        if pool.isEmpty { return target }
        let rate = target.sampleRate, sourceRate = src.sampleRate
        let g = max(4, Int((Double(grain) * rate / sourceRate).rounded(.down)))
        let fade = max(1, Int((Double(g) * 0.22).rounded(.down)))
        let channels = target.channels
        var out = AudioBuffer(sampleRate: rate, channelCount: src.channelCount, frameCount: target.frameCount)
        var previous = -1
        var at = 0
        while at < target.frameCount {
            let length = min(g, target.frameCount - at)
            let shape = Self.grainShape(channels, start: at, length: length)
            if shape.rms < 0.0001 || shape.rms.isNaN { at += g - fade; continue }
            var best = 0, lowest = Double.infinity
            for (gi, d) in pool.enumerated() {
                let score = abs(log(d.rms / shape.rms)) * 0.35 + abs(d.brightness - shape.brightness) + (gi == previous ? 1 : 0)
                if score < lowest { lowest = score; best = gi }
            }
            previous = best
            let donor = pool[best]
            let gain = Float(min(3, shape.rms / donor.rms))
            for c in 0..<src.channelCount {
                let s = src.channels[c]
                out.channels[c].withUnsafeMutableBufferPointer { dest in
                    for i in 0..<length {
                        let e1 = Double(i + 1) / (at != 0 ? Double(fade) : max(1, rate * 0.001))
                        let e2 = Double(g - i) / Double(fade)
                        let e3 = Double(target.frameCount - at - i) / max(1, rate * 0.002)
                        let edge = Float(min(1, e1, e2, e3))
                        let si = donor.start + Int((Double(i) * sourceRate / rate).rounded(.down))
                        if si < s.count { dest[at + i] += s[si] * gain * edge }
                    }
                }
            }
            at += g - fade
        }
        cache[key] = out
        return out
    }
}
