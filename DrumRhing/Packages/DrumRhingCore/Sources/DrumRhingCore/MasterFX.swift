import Foundation

/// The master chain, in Drum Rhing order:
/// EQ7 → Compressor+makeup → Filter → Drive (parallel) → Ping-pong delay → Reverb → Auto-pan → Width → Limiter → ×0.92
public final class MasterFX {
    public let sampleRate: Double
    static let eqFreqs: [Double] = [60, 150, 400, 1000, 2400, 6000, 15000]

    private var settings = MasterFXSettings()
    private var eq = [Biquad](repeating: Biquad(), count: 7)
    private var eqActive = false
    private var comp: Compressor
    private var compMakeup = 1.0
    private var filter = Biquad()
    private var limiter: Compressor
    private var dLl: DelayLine, dLr: DelayLine, dRl: DelayLine, dRr: DelayLine
    private var delaySamples = 0.0
    private var revL: PartitionedConvolver?, revR: PartitionedConvolver?
    private var revSize = -1.0
    private var lfoPhase = 0.0
    private var spreadHP = Biquad()
    private var spreadDelay: DelayLine
    private static let driveNorm = tanh(35.0)

    public init(sampleRate: Double) {
        self.sampleRate = sampleRate
        comp = Compressor(sampleRate: sampleRate)
        limiter = Compressor(sampleRate: sampleRate)
        limiter.set(threshold: -1.5, knee: 1, ratio: 14, attack: 0.002, release: 0.1)
        let maxD = Int(sampleRate * 2.5) + 4
        dLl = DelayLine(maxSamples: maxD); dLr = DelayLine(maxSamples: maxD)
        dRl = DelayLine(maxSamples: maxD); dRr = DelayLine(maxSamples: maxD)
        spreadDelay = DelayLine(maxSamples: Int(sampleRate * 0.04) + 4)
        spreadHP.set(.highpass, freq: 360, q: 1, gainDB: 0, sampleRate: sampleRate)
        apply(MasterFXSettings(), force: true)
    }

    public func apply(_ m: MasterFXSettings, force: Bool = false) {
        if !force && m == settings { return }
        let old = settings
        settings = m
        eqActive = m.eq.on && m.eq.gains.contains { abs($0) > 1e-9 }
        for i in 0..<7 {
            let kind: Biquad.Kind = i == 0 ? .lowshelf : (i == 6 ? .highshelf : .peaking)
            eq[i].set(kind, freq: Self.eqFreqs[i], q: 1, gainDB: m.eq.on ? (m.eq.gains[safe: i] ?? 0) : 0, sampleRate: sampleRate)
        }
        if !eqActive { for i in 0..<7 { eq[i].reset() } }
        if m.comp.on {
            comp.set(threshold: m.comp.thresh, knee: 10, ratio: m.comp.ratio, attack: m.comp.atk, release: m.comp.rel)
            compMakeup = pow(10, m.comp.makeup / 20)
        } else {
            comp.set(threshold: 0, knee: 10, ratio: 1, attack: 0.01, release: 0.25)
            compMakeup = 1
        }
        if m.filter.on {
            let kind: Biquad.Kind = m.filter.type == .highpass ? .highpass : (m.filter.type == .bandpass ? .bandpass : .lowpass)
            filter.set(kind, freq: m.filter.freq, q: m.filter.type == .bandpass ? 2 : 0.9, gainDB: 0, sampleRate: sampleRate)
            if !old.filter.on || old.filter.type != m.filter.type { filter.reset() }
        }
        delaySamples = max(0.02, m.delay.time) * sampleRate
        if !m.delay.on && old.delay.on { dLl.clear(); dLr.clear(); dRl.clear(); dRr.clear() }
        if m.reverb.on && (revL == nil || abs(m.reverb.size - revSize) > 0.011) {
            let ir = ReverbIR.make(size: m.reverb.size, sampleRate: sampleRate)
            revL = PartitionedConvolver(ir: ir[0]); revR = PartitionedConvolver(ir: ir[1])
            revSize = m.reverb.size
        }
        if !m.reverb.on && old.reverb.on { revL?.reset(); revR?.reset() }
    }

    /// Processes a stereo block in place.
    public func process(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int) {
        let m = settings
        if eqActive {
            for i in 0..<n {
                var x = Double(l[i]), y = Double(r[i])
                for b in 0..<7 { x = eq[b].processL(x); y = eq[b].processR(y) }
                l[i] = Float(x); r[i] = Float(y)
            }
        }
        if !comp.isBypass { comp.process(l, r, n, extraGain: compMakeup) }
        if m.filter.on {
            for i in 0..<n { l[i] = Float(filter.processL(Double(l[i]))); r[i] = Float(filter.processR(Double(r[i]))) }
        }
        if m.drive.on && m.drive.amt > 0 {
            let pre = m.drive.amt * 3.5
            for i in 0..<n {
                l[i] += Float(Self.shape(Double(l[i]) * pre))
                r[i] += Float(Self.shape(Double(r[i]) * pre))
            }
        }
        if m.delay.on {
            let fb = Float(min(0.9, m.delay.fb)), wet = Float(m.delay.mix)
            let ds = delaySamples
            for i in 0..<n {
                // Stereo ping-pong: dL ← input + fb·dR, dR ← fb·dL; dL panned left, dR panned right.
                let aL = dLl.read(ds), aR = dLr.read(ds)
                let bL = dRl.read(ds), bR = dRr.read(ds)
                dLl.write(l[i] + fb * bL); dLr.write(r[i] + fb * bR)
                dRl.write(fb * aL); dRr.write(fb * aR)
                let pl = panStereo(aL, aR, -0.85), pr = panStereo(bL, bR, 0.85)
                l[i] += wet * (pl.0 + pr.0)
                r[i] += wet * (pl.1 + pr.1)
            }
        }
        if m.reverb.on, let cl = revL, let cr = revR {
            let wet = Float(m.reverb.mix)
            for i in 0..<n {
                let wl = cl.process(l[i]), wr = cr.process(r[i])
                l[i] += wet * wl; r[i] += wet * wr
            }
        }
        let lfoInc = 2 * Double.pi * max(0.05, m.pan.rate) / sampleRate
        if m.pan.on && m.pan.depth > 0 {
            for i in 0..<n {
                let p = m.pan.depth * sin(lfoPhase)
                (l[i], r[i]) = panStereo(l[i], r[i], p)
                lfoPhase += lfoInc
            }
        } else {
            lfoPhase += lfoInc * Double(n)
        }
        if lfoPhase > 2 * Double.pi { lfoPhase = lfoPhase.truncatingRemainder(dividingBy: 2 * Double.pi) }
        if m.width.on && abs(m.width.amt - 1) > 1e-6 {
            let width = Float(max(0, min(2, m.width.amt)))
            let spread = Float(max(0, Double(width) - 1) * 0.46)
            let sd = 0.012 * sampleRate
            for i in 0..<n {
                let mid = 0.5 * (l[i] + r[i])
                let side = 0.5 * (l[i] - r[i]) * width
                let hp = Float(spreadHP.processL(Double(mid)))
                let sp = spreadDelay.read(sd) * spread
                spreadDelay.write(hp)
                l[i] = mid + side + sp
                r[i] = mid - side - sp
            }
        }
        limiter.process(l, r, n, extraGain: 0.92)
    }

    @inline(__always) static func shape(_ x: Double) -> Double {
        let c = max(-1, min(1, x))
        return tanh(35 * c) / driveNorm
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { i >= 0 && i < count ? self[i] : nil }
}
