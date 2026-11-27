import Foundation

/// Removes the app's own playback from a phrase recorded over the phone speaker.
///
/// We know exactly what was played (the reference), so after the punch-out we:
/// 1. find the speaker→mic delay (GCC-PHAT cross-correlation),
/// 2. learn the speaker/room response with a partitioned frequency-domain NLMS filter (two passes,
///    so the start of the take is cleaned as well as the end) and subtract the predicted bleed,
/// 3. gently suppress what's left in time-frequency bins where the predicted bleed dominates.
/// Playback is never touched — this all runs on the finished recording.
public enum BleedCanceller {
    public struct Result {
        public var buffer: AudioBuffer
        /// Lag (in samples) of the bleed relative to the reference.
        public var lag: Int
        /// How much quieter the bleed got, in dB (estimated from the linear stage).
        public var reductionDB: Double
    }

    /// Cleans every channel of `mic` using the mono `reference` (same sample rate as `mic`).
    public static func clean(mic: AudioBuffer, reference ref: [Float]) -> Result {
        guard mic.frameCount > 2048, ref.count > 2048 else { return Result(buffer: mic, lag: 0, reductionDB: 0) }
        let sr = mic.sampleRate
        let monoMic: [Float] = mic.channelCount == 1 ? mic.channels[0]
            : (0..<mic.frameCount).map { i in mic.channels.reduce(0) { $0 + $1[i] } / Float(mic.channelCount) }
        let lag = estimateLag(mic: monoMic, ref: ref, minLag: -Int(0.25 * sr), maxLag: Int(0.75 * sr))
        // Shift the reference so ref[n] lines up with the bleed in mic[n], leaving 2 ms of slack for the filter.
        let slack = Int(0.002 * sr)
        let shift = lag - slack
        var aligned = [Float](repeating: 0, count: mic.frameCount)
        for n in 0..<mic.frameCount {
            let j = n - shift
            if j >= 0 && j < ref.count { aligned[n] = ref[j] }
        }
        var out = mic
        var reduction = 0.0
        for c in 0..<mic.channelCount {
            let (e, y) = adaptiveCancel(mic: mic.channels[c], ref: aligned)
            reduction += reductionDB(mic: mic.channels[c], residual: e)
            out.channels[c] = suppressResidual(e, echo: y)
        }
        return Result(buffer: out, lag: lag, reductionDB: reduction / Double(mic.channelCount))
    }

    // MARK: Delay

    /// Lag L (samples) such that mic[n] best matches ref[n - L], searched within [minLag, maxLag].
    public static func estimateLag(mic: [Float], ref: [Float], minLag: Int, maxLag: Int) -> Int {
        let len = min(max(mic.count, ref.count), 1 << 18)
        var n = 1; while n < 2 * len { n <<= 1 }
        let fft = FFT(size: n)
        var mr = [Double](repeating: 0, count: n), mi = mr, rr = mr, ri = mr
        for i in 0..<min(len, mic.count) { mr[i] = Double(mic[i]) }
        for i in 0..<min(len, ref.count) { rr[i] = Double(ref[i]) }
        mr.withUnsafeMutableBufferPointer { a in mi.withUnsafeMutableBufferPointer { b in fft.transform(a.baseAddress!, b.baseAddress!, inverse: false) } }
        rr.withUnsafeMutableBufferPointer { a in ri.withUnsafeMutableBufferPointer { b in fft.transform(a.baseAddress!, b.baseAddress!, inverse: false) } }
        // Cross-spectrum with PHAT weighting (whitened, so the sharpest alignment wins).
        for k in 0..<n {
            let re = mr[k] * rr[k] + mi[k] * ri[k]
            let im = mi[k] * rr[k] - mr[k] * ri[k]
            let mag = max(1e-12, (re * re + im * im).squareRoot())
            mr[k] = re / mag; mi[k] = im / mag
        }
        mr.withUnsafeMutableBufferPointer { a in mi.withUnsafeMutableBufferPointer { b in fft.transform(a.baseAddress!, b.baseAddress!, inverse: true) } }
        var best = 0, bestV = -Double.infinity
        for lag in minLag...maxLag {
            let idx = lag >= 0 ? lag : n + lag
            guard idx >= 0 && idx < n else { continue }
            if mr[idx] > bestV { bestV = mr[idx]; best = lag }
        }
        return best
    }

    // MARK: Linear stage (whole-take Wiener estimate of the speaker→mic response)

    static let taps = 2048   // ~43 ms at 48 kHz: speaker, enclosure and near reflections

    /// Estimates the bleed path H = S_xd / S_xx averaged over the whole take (Welch). The performer is
    /// uncorrelated with the beat, so singing over it averages out instead of derailing the estimate
    /// (the classic "double-talk" failure of live adaptive filters). Returns (mic − bleed, bleed).
    static func adaptiveCancel(mic d: [Float], ref x: [Float]) -> ([Float], [Float]) {
        let N = 8192, hop = 2048
        guard d.count >= N else { return (d, [Float](repeating: 0, count: d.count)) }
        let fft = FFT(size: N)
        let win = (0..<N).map { 0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(N)) }
        var sxdR = [Double](repeating: 0, count: N), sxdI = sxdR, sxx = sxdR
        var xr = sxdR, xi = sxdR, dr = sxdR, di = sxdR
        var start = 0
        while start + N <= d.count {
            for i in 0..<N {
                xr[i] = Double(x[start + i]) * win[i]; xi[i] = 0
                dr[i] = Double(d[start + i]) * win[i]; di[i] = 0
            }
            xr.withUnsafeMutableBufferPointer { a in xi.withUnsafeMutableBufferPointer { b in fft.transform(a.baseAddress!, b.baseAddress!, inverse: false) } }
            dr.withUnsafeMutableBufferPointer { a in di.withUnsafeMutableBufferPointer { b in fft.transform(a.baseAddress!, b.baseAddress!, inverse: false) } }
            for k in 0..<N {
                sxdR[k] += xr[k] * dr[k] + xi[k] * di[k]
                sxdI[k] += xr[k] * di[k] - xi[k] * dr[k]
                sxx[k] += xr[k] * xr[k] + xi[k] * xi[k]
            }
            start += hop
        }
        let meanPow = sxx.reduce(0, +) / Double(N)
        guard meanPow > 1e-12 else { return (d, [Float](repeating: 0, count: d.count)) }
        let reg = 1e-3 * meanPow
        var hr = [Double](repeating: 0, count: N), hi = hr
        for k in 0..<N { hr[k] = sxdR[k] / (sxx[k] + reg); hi[k] = sxdI[k] / (sxx[k] + reg) }
        hr.withUnsafeMutableBufferPointer { a in hi.withUnsafeMutableBufferPointer { b in fft.transform(a.baseAddress!, b.baseAddress!, inverse: true) } }
        // Causal impulse response, faded out at the end.
        var h = [Float](repeating: 0, count: taps)
        let fade = 256
        for i in 0..<taps {
            let g = i >= taps - fade ? Double(taps - i) / Double(fade) : 1
            h[i] = Float(hr[i] * g)
        }
        // Predicted bleed = reference convolved with h (partitioned FFT convolution, latency-corrected).
        let block = 512
        let conv = PartitionedConvolver(ir: h, block: block)
        var y = [Float](repeating: 0, count: d.count)
        for n in 0..<(d.count + block) {
            let v = conv.process(n < x.count ? x[n] : 0)
            let o = n - block
            if o >= 0 && o < d.count { y[o] = v }
        }
        var e = d
        for n in 0..<d.count { e[n] = d[n] - y[n] }
        return (e, y)
    }

    static func reductionDB(mic: [Float], residual: [Float]) -> Double {
        var a = 0.0, b = 0.0
        for i in 0..<min(mic.count, residual.count) { a += Double(mic[i] * mic[i]); b += Double(residual[i] * residual[i]) }
        return b > 0 && a > 0 ? 10 * log10(a / b) : 0
    }

    // MARK: Residual suppression (gentle Wiener-style gain where predicted bleed dominates)

    static func suppressResidual(_ e: [Float], echo y: [Float]) -> [Float] {
        let N = 1024, hop = 256
        guard e.count > N else { return e }
        let fft = FFT(size: N)
        let win = (0..<N).map { 0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(N)) }
        var out = [Double](repeating: 0, count: e.count + N)
        var norm = [Double](repeating: 0, count: e.count + N)
        var gPrev = [Double](repeating: 1, count: N / 2 + 1)
        var er = [Double](repeating: 0, count: N), ei = er, yr = er, yi = er
        let leak = 0.35, gMin = 0.12
        var start = 0
        while start + N <= e.count {
            for i in 0..<N { er[i] = Double(e[start + i]) * win[i]; ei[i] = 0; yr[i] = Double(y[start + i]) * win[i]; yi[i] = 0 }
            er.withUnsafeMutableBufferPointer { a in ei.withUnsafeMutableBufferPointer { b in fft.transform(a.baseAddress!, b.baseAddress!, inverse: false) } }
            yr.withUnsafeMutableBufferPointer { a in yi.withUnsafeMutableBufferPointer { b in fft.transform(a.baseAddress!, b.baseAddress!, inverse: false) } }
            for k in 0...(N / 2) {
                let pe = er[k] * er[k] + ei[k] * ei[k]
                let py = yr[k] * yr[k] + yi[k] * yi[k]
                var g = 1 - leak * py / (pe + 1e-12)
                g = max(gMin, min(1, g))
                g = 0.6 * g + 0.4 * gPrev[k]   // smooth over time to avoid warbly artifacts
                gPrev[k] = g
                er[k] *= g; ei[k] *= g
                if k > 0 && k < N / 2 { er[N - k] = er[k]; ei[N - k] = -ei[k] }
            }
            er.withUnsafeMutableBufferPointer { a in ei.withUnsafeMutableBufferPointer { b in fft.transform(a.baseAddress!, b.baseAddress!, inverse: true) } }
            for i in 0..<N { out[start + i] += er[i] * win[i]; norm[start + i] += win[i] * win[i] }
            start += hop
        }
        var res = e
        for i in 0..<e.count where norm[i] > 1e-6 { res[i] = Float(out[i] / norm[i]) }
        return res
    }
}
