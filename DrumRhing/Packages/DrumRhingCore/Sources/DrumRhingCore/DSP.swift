import Foundation

// MARK: - Biquad (Web Audio spec coefficients)

public struct Biquad {
    public enum Kind { case lowpass, highpass, bandpass, peaking, lowshelf, highshelf }
    var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    var z1L = 0.0, z2L = 0.0, z1R = 0.0, z2R = 0.0
    public private(set) var isIdentity = true

    public init() {}

    /// `q` follows Web Audio: dB for low/high-pass, plain Q otherwise.
    public mutating func set(_ kind: Kind, freq: Double, q: Double, gainDB: Double, sampleRate: Double) {
        let nyq = sampleRate / 2
        let f = min(max(freq, 0), nyq) / sampleRate
        let w0 = 2 * Double.pi * f
        let cw = cos(w0), sw = sin(w0)
        let A = pow(10, gainDB / 40)
        var nb0 = 1.0, nb1 = 0.0, nb2 = 0.0, na0 = 1.0, na1 = 0.0, na2 = 0.0
        switch kind {
        case .lowpass:
            let alpha = sw / (2 * pow(10, q / 20))
            nb0 = (1 - cw) / 2; nb1 = 1 - cw; nb2 = (1 - cw) / 2; na0 = 1 + alpha; na1 = -2 * cw; na2 = 1 - alpha
        case .highpass:
            let alpha = sw / (2 * pow(10, q / 20))
            nb0 = (1 + cw) / 2; nb1 = -(1 + cw); nb2 = (1 + cw) / 2; na0 = 1 + alpha; na1 = -2 * cw; na2 = 1 - alpha
        case .bandpass:
            let alpha = sw / (2 * max(q, 0.0001))
            nb0 = alpha; nb1 = 0; nb2 = -alpha; na0 = 1 + alpha; na1 = -2 * cw; na2 = 1 - alpha
        case .peaking:
            let alpha = sw / (2 * max(q, 0.0001))
            nb0 = 1 + alpha * A; nb1 = -2 * cw; nb2 = 1 - alpha * A; na0 = 1 + alpha / A; na1 = -2 * cw; na2 = 1 - alpha / A
        case .lowshelf:
            let alpha = sw / 2 * 2.0.squareRoot(), s = 2 * A.squareRoot() * alpha
            nb0 = A * ((A + 1) - (A - 1) * cw + s); nb1 = 2 * A * ((A - 1) - (A + 1) * cw); nb2 = A * ((A + 1) - (A - 1) * cw - s)
            na0 = (A + 1) + (A - 1) * cw + s; na1 = -2 * ((A - 1) + (A + 1) * cw); na2 = (A + 1) + (A - 1) * cw - s
        case .highshelf:
            let alpha = sw / 2 * 2.0.squareRoot(), s = 2 * A.squareRoot() * alpha
            nb0 = A * ((A + 1) + (A - 1) * cw + s); nb1 = -2 * A * ((A - 1) + (A + 1) * cw); nb2 = A * ((A + 1) + (A - 1) * cw - s)
            na0 = (A + 1) - (A - 1) * cw + s; na1 = 2 * ((A - 1) - (A + 1) * cw); na2 = (A + 1) - (A - 1) * cw - s
        }
        b0 = nb0 / na0; b1 = nb1 / na0; b2 = nb2 / na0; a1 = na1 / na0; a2 = na2 / na0
        isIdentity = (kind == .peaking || kind == .lowshelf || kind == .highshelf) && abs(gainDB) < 1e-9
    }

    public mutating func reset() { z1L = 0; z2L = 0; z1R = 0; z2R = 0 }

    @inline(__always) public mutating func processL(_ x: Double) -> Double {
        let y = b0 * x + z1L
        z1L = b1 * x - a1 * y + z2L
        z2L = b2 * x - a2 * y
        return y
    }
    @inline(__always) public mutating func processR(_ x: Double) -> Double {
        let y = b0 * x + z1R
        z1R = b1 * x - a1 * y + z2R
        z2R = b2 * x - a2 * y
        return y
    }
}

// MARK: - Compressor (soft-knee feed-forward, with Chromium-style auto makeup)

public struct Compressor {
    var threshold = 0.0, knee = 10.0, ratio = 1.0
    var attackCoef = 0.0, releaseCoef = 0.0
    var autoMakeup = 1.0
    var envDB = 0.0  // current gain reduction (≤ 0 dB)
    let sampleRate: Double
    // Look-ahead: the detector hears the signal 6 ms before it is gain-adjusted (as in Chromium).
    private var laL: [Float], laR: [Float]
    private var laPos = 0
    private var peakHold: [Double]
    private var holdPos = 0

    public init(sampleRate: Double) {
        self.sampleRate = sampleRate
        let n = max(1, Int(0.006 * sampleRate))
        laL = [Float](repeating: 0, count: n); laR = laL
        peakHold = [Double](repeating: 0, count: n)
    }

    public mutating func set(threshold: Double, knee: Double, ratio: Double, attack: Double, release: Double) {
        self.threshold = threshold; self.knee = max(0, knee); self.ratio = max(1, ratio)
        attackCoef = exp(-1 / (max(0.0005, attack) * sampleRate))
        releaseCoef = exp(-1 / (max(0.005, release) * sampleRate))
        let full = staticCurve(0)   // output dB for a 0 dBFS input
        autoMakeup = pow(pow(10, -full / 20), 0.6)
    }

    /// Output level (dB) for an input level (dB); knee spans [T, T+K] like Web Audio.
    @inline(__always) func staticCurve(_ x: Double) -> Double {
        if ratio <= 1.0001 { return x }
        let t = threshold, k = knee
        if x <= t { return x }
        if k > 0 && x < t + k {
            let d = x - t
            return x + (1 / ratio - 1) * d * d / (2 * k)
        }
        let kneeOut = t + k + (1 / ratio - 1) * k / 2   // value at x = t + k
        return kneeOut + (x - t - k) / ratio
    }

    public var isBypass: Bool { ratio <= 1.0001 }

    /// Processes a stereo block in place; `extraGain` is multiplied after compression.
    public mutating func process(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int, extraGain: Double = 1) {
        let mk = autoMakeup * extraGain
        let la = laL.count
        for i in 0..<n {
            let inL = l[i], inR = r[i]
            // Peak over the look-ahead window, so gain is already down when a transient arrives.
            peakHold[holdPos] = max(abs(Double(inL)), abs(Double(inR)))
            holdPos += 1; if holdPos == la { holdPos = 0 }
            var peak = 0.0
            for v in peakHold where v > peak { peak = v }
            l[i] = laL[laPos]; r[i] = laR[laPos]
            laL[laPos] = inL; laR[laPos] = inR
            laPos += 1; if laPos == la { laPos = 0 }
            let xdb = peak > 1e-9 ? 20 * log10(peak) : -180
            let target = staticCurve(xdb) - xdb   // ≤ 0
            if target < envDB { envDB = attackCoef * envDB + (1 - attackCoef) * target }
            else { envDB = releaseCoef * envDB + (1 - releaseCoef) * target }
            let g = Float(pow(10, envDB / 20) * mk)
            l[i] *= g; r[i] *= g
        }
    }
}

// MARK: - Fractional delay line

struct DelayLine {
    var buf: [Float]
    var w = 0
    init(maxSamples: Int) { buf = [Float](repeating: 0, count: max(2, maxSamples)) }
    @inline(__always) mutating func write(_ x: Float) { buf[w] = x; w += 1; if w == buf.count { w = 0 } }
    /// Value written `d` samples ago (d ≥ 1).
    @inline(__always) func read(_ d: Double) -> Float {
        let n = buf.count
        let dd = min(max(1, d), Double(n - 1))
        let i = Int(dd), f = Float(dd - Double(i))
        var a = w - i; if a < 0 { a += n }
        var b = a - 1; if b < 0 { b += n }
        return buf[a] + f * (buf[b] - buf[a])
    }
    mutating func clear() { for i in buf.indices { buf[i] = 0 } }
}

// MARK: - Equal-power stereo panner (Web Audio StereoPannerNode)

@inline(__always) func panStereo(_ l: Float, _ r: Float, _ p: Double) -> (Float, Float) {
    let pan = max(-1, min(1, p))
    if pan <= 0 {
        let x = (pan + 1) * Double.pi / 2
        let gl = Float(cos(x)), gr = Float(sin(x))
        return (l + r * gl, r * gr)
    } else {
        let x = pan * Double.pi / 2
        let gl = Float(cos(x)), gr = Float(sin(x))
        return (l * gl, r + l * gr)
    }
}

@inline(__always) func panMono(_ x: Float, _ p: Double) -> (Float, Float) {
    let a = (max(-1, min(1, p)) + 1) / 2 * Double.pi / 2
    return (x * Float(cos(a)), x * Float(sin(a)))
}
