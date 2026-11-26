import Foundation

/// The synthesized starter kit (kick, snare, hat, rim) — same recipe and seeds as the web version.
enum Starter {
    static func voice(_ id: Int) -> AudioBuffer {
        let rate = 44100.0
        let seconds = [0.42, 0.24, 0.105, 0.135][id]
        let n = Int((seconds * rate).rounded(.up))
        var data = [Float](repeating: 0, count: n)
        var seed = UInt32(67839 + id)
        var prev = 0.0, low = 0.0
        for i in 0..<n {
            let t = Double(i) / rate
            seed = seed &* 1664525 &+ 1013904223
            let noise = Double(seed) / 2147483648 - 1
            low += 0.38 * (noise - low)
            var value = 0.0
            switch id {
            case 0: value = 0.78 * sin(2 * .pi * (45 * t + 3.2 * (1 - exp(-35 * t)))) * exp(-12 * t) + 0.11 * noise * exp(-310 * t)
            case 1: value = 0.48 * (noise - low) * exp(-18 * t) + 0.32 * sin(2 * .pi * (178 * t + 0.8 * (1 - exp(-30 * t)))) * exp(-30 * t)
            case 2: value = 0.24 * (noise - prev) * exp(-52 * t) + 0.034 * sin(2 * .pi * 7241 * t) * exp(-44 * t)
            default: value = 0.23 * (sin(t * 2 * .pi * 840) + 0.7 * sin(t * 2 * .pi * 1290)) * exp(-58 * t) + 0.21 * noise * exp(-115 * t)
            }
            data[i] = Float(value * min(1, Double(i) / 12, Double(n - i) / 120))
            prev = noise
        }
        return AudioBuffer(sampleRate: rate, channels: [data])
    }

    static func groove(bpm: Double, samples: [AudioBuffer], steps: [[Int]], pans: [Double]) -> AudioBuffer {
        let dur = 240 / bpm, rate = 44100.0
        let len = Int(jsRound(dur * rate))
        var l = [Float](repeating: 0, count: len), r = l
        for (id, st) in steps.enumerated() {
            let wave = samples[id].channels[0]
            for step in st {
                let at = Int(jsRound(Double(step) / 16 * Double(len)))
                let gain = id == 2 && step % 4 != 0 ? 0.66 : 1
                let angle = (pans[id] + 1) * .pi / 4
                let gl = Float(cos(angle)), gr = Float(sin(angle))
                var i = 0
                while i < wave.count && at + i < len {
                    let s = Float(gain) * wave[i] * 0.77
                    l[at + i] += s * gl; r[at + i] += s * gr
                    i += 1
                }
            }
        }
        return AudioBuffer(sampleRate: rate, channels: [l, r])
    }
}
