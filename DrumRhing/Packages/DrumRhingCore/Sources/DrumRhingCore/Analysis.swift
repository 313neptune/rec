import Foundation

/// JavaScript's Math.round (halves round toward +∞).
@inline(__always) public func jsRound(_ x: Double) -> Double { (x + 0.5).rounded(.down) }

public struct Onset: Equatable {
    public var frame: Int
    public var time: Double
    public var energy: Double
    public init(frame: Int, time: Double, energy: Double) { self.frame = frame; self.time = time; self.energy = energy }
}

public struct TempoEstimate: Equatable {
    public var bpm: Double
    public var phase: Double
    public var confidence: Double
}

public enum BPMMode: String, CaseIterable, Codable {
    case assist, manual, auto
    public var label: String {
        switch self { case .assist: return "Assist"; case .manual: return "Manual"; case .auto: return "Force Auto" }
    }
}

public enum Analysis {
    /// Spectral-flux style onset picker on a 10 ms hop / 20 ms window energy envelope.
    public static func detectOnsets(_ buf: AudioBuffer, k: Double = 1.5) -> [Onset] {
        let sr = buf.sampleRate
        let mono: [Float]
        if buf.channelCount > 1 {
            let c0 = buf.channels[0], c1 = buf.channels[1]
            var m = [Float](repeating: 0, count: c0.count)
            for i in 0..<c0.count { m[i] = abs(c0[i]) > abs(c1[i]) ? c0[i] : c1[i] }
            mono = m
        } else {
            mono = buf.channels.first ?? []
        }
        let hop = Int(jsRound(sr * 0.01)), win = Int(jsRound(sr * 0.02))
        let nf = max(0, (mono.count - win) / hop)
        guard nf > 3 else { return [] }
        var energy = [Float](repeating: 0, count: nf)
        mono.withUnsafeBufferPointer { m in
            for i in 0..<nf {
                var s = 0.0
                let st = i * hop
                for j in 0..<win { let v = Double(m[st + j]); s += v * v }
                energy[i] = Float((s / Double(win)).squareRoot())
            }
        }
        var flux = [Float](repeating: 0, count: nf)
        for i in 1..<nf { let d = Double(energy[i]) - Double(energy[i - 1]); flux[i] = d > 0 ? Float(d) : 0 }
        let ad = 8, mg = 6
        var ons: [Onset] = []
        var lf = -mg
        for i in 2..<(nf - 1) {
            let lo = max(0, i - ad), hi = min(nf, i + ad)
            var m = 0.0
            for k2 in lo..<hi { m += Double(flux[k2]) }
            m /= Double(hi - lo)
            var v = 0.0
            for k2 in lo..<hi { let d = Double(flux[k2]) - m; v += d * d }
            v /= Double(hi - lo)
            let th = m + k * v.squareRoot() + 0.0001
            let f = Double(flux[i])
            if f > th && flux[i] >= flux[i - 1] && flux[i] >= flux[i + 1] && (i - lf) >= mg {
                ons.append(Onset(frame: i, time: Double(i * hop) / sr, energy: Double(energy[i])))
                lf = i
            }
        }
        return ons
    }

    /// Autocorrelation of an energy-weighted onset train (2 ms resolution, 40–240 BPM lags).
    public static func autocorrelationBPM(_ onsets: [Onset]) -> TempoEstimate {
        guard onsets.count >= 2 else { return TempoEstimate(bpm: 120, phase: 0, confidence: 0) }
        let dur = onsets[onsets.count - 1].time + 0.5, res = 0.002
        let len = Int(jsRound(dur / res))
        var train = [Float](repeating: 0, count: len)
        for o in onsets {
            let i = Int(jsRound(o.time / res))
            if i < len { train[i] += Float(o.energy) }
        }
        let minLag = Int(jsRound(0.25 / res)), maxLag = Int(jsRound(1.5 / res))
        var bestLag = minLag, bestCorr = -Double.infinity, sumCorr = 0.0
        // The train is sparse: correlate only over its non-zero entries.
        let nz = train.indices.filter { train[$0] != 0 }
        if maxLag >= minLag {
            for lag in minLag...maxLag {
                var corr = 0.0
                for i in nz where i + lag < len {
                    let other = train[i + lag]
                    if other != 0 { corr += Double(train[i]) * Double(other) }
                }
                if corr > bestCorr { bestCorr = corr; bestLag = lag }
                sumCorr += corr
            }
        }
        let period = Double(bestLag) * res
        var bpm = 60 / period
        while bpm < 70 { bpm *= 2 }
        while bpm > 180 { bpm /= 2 }
        // The original's phase search steps in units smaller than one bin, so it always settles on 0.
        let phaseTime = 0.0
        let meanCorr = sumCorr / Double(maxLag - minLag + 1)
        let conf = meanCorr > 0 ? min(1, bestCorr / meanCorr / 5) : 0
        return TempoEstimate(bpm: jsRound(bpm * 10) / 10, phase: phaseTime, confidence: min(1, conf))
    }

    public static func findDownbeat(_ onsets: [Onset], bpm: Double, phase: Double) -> Int {
        guard !onsets.isEmpty else { return 0 }
        let beatDur = 60 / bpm
        var bi = 0, bd = Double.infinity
        for i in 0..<min(onsets.count, 12) {
            let rel = onsets[i].time - phase
            let nearest = jsRound(rel / beatDur) * beatDur
            let dist = abs(rel - nearest)
            if dist < bd { bd = dist; bi = i }
        }
        return bi
    }

    public struct BestDetection {
        public var k: Double
        public var onsets: [Onset]
        public var tempo: TempoEstimate
    }

    /// Tries several sensitivities and keeps the one with the most confident tempo.
    public static func autoDetectBest(_ raw: AudioBuffer) -> BestDetection {
        var best: (BestDetection, Double)?
        for k in [0.5, 0.8, 1.2, 1.5, 2.0, 2.5] {
            let onsets = detectOnsets(raw, k: k)
            if onsets.count < 2 { continue }
            let res = autocorrelationBPM(onsets)
            let score = res.confidence * min(1, Double(onsets.count) / 4)
            if best == nil || score > best!.1 { best = (BestDetection(k: k, onsets: onsets, tempo: res), score) }
        }
        if let b = best { return b.0 }
        let onsets = detectOnsets(raw, k: 1.5)
        return BestDetection(k: 1.5, onsets: onsets, tempo: autocorrelationBPM(onsets))
    }

    public static func autoDetectBars(_ raw: AudioBuffer, onsets: [Onset], bpm: Double, downbeatIdx: Int, beatsPerBar: Int) -> Int {
        let totalDur = raw.duration
        let downbeatTime = onsets.isEmpty ? 0 : onsets[min(downbeatIdx, onsets.count - 1)].time
        let available = max(0.1, totalDur - downbeatTime)
        let barDur = (60 / bpm) * Double(beatsPerBar), rawBars = available / barDur
        var best = 1, bestDiff = Double.infinity
        for b in [1, 2, 4, 8] {
            let bd = Double(b)
            let diff = bd <= rawBars ? (rawBars - bd) : (bd - rawBars) + 100
            if diff < bestDiff { bestDiff = diff; best = b }
        }
        return best
    }

    public struct BPMChoice: Equatable { public var bpm: Double; public var usedAuto: Bool; public var reason: String }

    public static func chooseWorkingBPM(detected: Double, confidence: Double, typed: Double?, mode: BPMMode) -> BPMChoice {
        let typedOk = typed.map { $0.isFinite && $0 >= 40 && $0 <= 240 } ?? false
        let manual = typedOk ? typed! : 120
        switch mode {
        case .manual: return BPMChoice(bpm: manual, usedAuto: false, reason: "manual")
        case .auto: return BPMChoice(bpm: detected, usedAuto: true, reason: "forced")
        case .assist:
            if confidence >= 0.55 { return BPMChoice(bpm: detected, usedAuto: true, reason: "confident") }
            return BPMChoice(bpm: manual, usedAuto: false, reason: "low confidence")
        }
    }
}
