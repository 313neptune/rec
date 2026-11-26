import Foundation

/// Offline bounces: Loop / Pattern / Mix WAVs, loop-bank captures and long performance renders.
public enum Renderer {
    public static let sampleRate = 44100.0

    static func run(_ core: MixCore, frames: Int, progress: ((Double) -> Void)? = nil) -> AudioBuffer {
        var l = [Float](repeating: 0, count: frames), r = l
        let block = 1024
        var f = 0
        l.withUnsafeMutableBufferPointer { lb in r.withUnsafeMutableBufferPointer { rb in
            while f < frames {
                let n = min(block, frames - f)
                core.render(f0: Int64(f), n: n, l: lb.baseAddress! + f, r: rb.baseAddress! + f)
                f += n
                if let p = progress, (f / block) % 64 == 0 { p(Double(f) / Double(frames)) }
            }
        } }
        return AudioBuffer(sampleRate: core.sampleRate, channels: [l, r])
    }

    private static func hitVoices(_ s: DrumSession, bus: Bus, sr: Double) -> [SampleVoice] {
        guard let lp = s.loop else { return [] }
        var out: [SampleVoice] = []
        for o in s.pat.classified where !o.muted {
            guard let smp = s.sampleFor(o) else { continue }
            guard Groove.hitFires(prob: o.prob, random: s.random) else { continue }
            let par = s.pat.params[o.voice] ?? VoiceParams()
            let t = Groove.quantT(o.time, strength: s.pat.quantize, grid: s.pat.grid, loopDur: lp.loopDuration, swing: s.pat.swing)
            let at = max(0, t + Humanizer.offset(amount: s.pat.humanize, phases: s.humanizer.phases(for: o.voice), absT: t))
            out.append(.hit(sample: par.reverse ? smp.reversed() : smp, params: par, at: Int64(at * sr), engineRate: sr, bus: bus))
        }
        return out
    }

    private static func addPhrases(_ s: DrumSession, to core: MixCore, base: Double = 0, stretch: Double = 1, until total: Double? = nil) {
        guard s.loop != nil else { return }
        let sr = core.sampleRate
        for h in s.phrase.hits.sorted(by: { s.phrasePosition($0.time) < s.phrasePosition($1.time) }) {
            guard let ph = s.phrase.phrases[h.id] else { continue }
            let par = s.phrase.params[h.id] ?? PhraseParams()
            let at = base + s.phrasePosition(h.time) * stretch
            if let total, at >= total { continue }
            let fr = Int64(at * sr)
            core.voices.append(.phrase(sample: par.reverse ? ph.buffer.reversed() : ph.buffer, params: par, at: fr, engineRate: sr))
            if let d = DuckEvent.make(at: fr, depth: s.duckDepth, phraseLen: s.phraseRegionLen(h.id)) { core.addDuck(d) }
        }
    }

    /// The (warped) organic loop through the master chain.
    public static func loopWAV(_ s: DrumSession) -> AudioBuffer? {
        guard let lp = s.loop else { return nil }
        let core = MixCore(sampleRate: sampleRate)
        core.fx.apply(s.mfx)
        core.loops.append(LoopPlayer(buffer: lp.buffer, anchor: 0, startFrame: 0, stopFrame: Int64(lp.buffer.frameCount), engineRate: sampleRate, bus: .direct))
        return run(core, frames: Int(jsRound(lp.loopDuration * sampleRate)))
    }

    /// Just the drum pattern through the master chain.
    public static func patternWAV(_ s: DrumSession) -> AudioBuffer? {
        guard let lp = s.loop else { return nil }
        let core = MixCore(sampleRate: sampleRate)
        core.fx.apply(s.mfx)
        core.voices = hitVoices(s, bus: .direct, sr: sampleRate)
        return run(core, frames: max(1, Int(jsRound(lp.loopDuration * sampleRate))))
    }

    /// Loop + pattern + phrases at their levels, with ducking. Also what "Save Current Pattern" stores in the bank.
    public static func mixWAV(_ s: DrumSession) -> AudioBuffer? {
        guard let lp = s.loop else { return nil }
        let core = MixCore(sampleRate: sampleRate)
        core.fx.apply(s.mfx)
        core.levels = (Float(s.settings.loopLevel), Float(s.settings.patternLevel), Float(s.settings.phraseLevel))
        core.loops.append(LoopPlayer(buffer: lp.buffer, anchor: 0, startFrame: 0, stopFrame: Int64(lp.buffer.frameCount), engineRate: sampleRate, bus: .loop))
        core.voices = hitVoices(s, bus: .pattern, sr: sampleRate)
        addPhrases(s, to: core)
        return run(core, frames: max(1, Int(jsRound(lp.loopDuration * sampleRate))))
    }

    /// Long-form take of the whole mix at a new tempo. `complexity` evolves density and dynamics only (never pitch).
    public static func performance(_ s: DrumSession, seconds total: Double, targetBPM: Double?, complexity c: Double,
                                   progress: ((Double) -> Void)? = nil) -> AudioBuffer? {
        guard let lp = s.loop else { return nil }
        var target = targetBPM ?? s.bpm
        if !target.isFinite || target <= 0 { target = s.bpm }
        target = max(40, min(260, target))
        let r = s.bpm / target
        let loopDur = lp.loopDuration, cycleDur = loopDur * r
        let sr = sampleRate
        let core = MixCore(sampleRate: sr)
        core.fx.apply(s.mfx)
        core.levels = (Float(s.settings.loopLevel), Float(s.settings.patternLevel), Float(s.settings.phraseLevel))
        let totalFrames = Int(jsRound(total * sr))
        // Tape-style varispeed of the organic loop.
        core.loops.append(LoopPlayer(buffer: lp.buffer, anchor: 0, startFrame: 0, stopFrame: Int64(totalFrames), rate: 1 / r, engineRate: sr, bus: .loop))
        let hum = max(s.pat.humanize, c * 0.5)
        let organic = s.pat.classified.filter { !$0.muted }
        let gs16 = (loopDur / Double(max(4, s.pat.grid))) * r
        let rnd = s.random
        func trigger(_ o: Hit, at: Double, _ par: VoiceParams) {
            guard at >= 0 && at < total, let smp = s.sampleFor(o) else { return }
            core.voices.append(.hit(sample: par.reverse ? smp.reversed() : smp, params: par, at: Int64(max(0, at) * sr), engineRate: sr))
        }
        var cyc = 0
        var base = 0.0
        while base < total {
            for o in organic {
                if s.pat.naturalSamples[o.voice] == nil { continue }
                if !Groove.hitFires(prob: o.prob, random: rnd) { continue }
                let isAnchor = o.time < 0.02
                if c > 0 && cyc > 0 && !isAnchor && rnd.next() < c * 0.10 { continue }
                var par = s.pat.params[o.voice] ?? VoiceParams()
                if c > 0 {
                    let wave = 1 + 0.14 * c * sin(6.283 * (Double(cyc) / 16) + o.time * 2.7)
                    par.lvl *= max(0.25, wave)
                }
                let t = Groove.quantT(o.time, strength: s.pat.quantize, grid: s.pat.grid, loopDur: loopDur, swing: s.pat.swing) * r
                let at = base + t + Humanizer.offset(amount: hum, phases: s.humanizer.phases(for: o.voice), absT: base + t)
                trigger(o, at: at, par)
            }
            if c > 0 && cyc > 0 && !organic.isEmpty {
                let nGhost = (rnd.next() < c * 0.5 ? 1 : 0) + ((c >= 0.35 && cyc % 8 == 7) ? 2 : 0)
                for _ in 0..<nGhost {
                    let o = organic[min(organic.count - 1, Int(rnd.next() * Double(organic.count)))]
                    var par = s.pat.params[o.voice] ?? VoiceParams()
                    par.lvl *= 0.35
                    let dir: Double = rnd.next() < 0.5 ? -1 : 1
                    let t = Groove.quantT(o.time, strength: s.pat.quantize, grid: s.pat.grid, loopDur: loopDur, swing: s.pat.swing) * r + dir * gs16
                    let at = base + t + Humanizer.offset(amount: hum, phases: s.humanizer.phases(for: o.voice), absT: base + t)
                    trigger(o, at: at, par)
                }
            }
            addPhrases(s, to: core, base: base, stretch: r, until: total)
            cyc += 1
            base += cycleDur
        }
        core.voices.sort { $0.startFrame < $1.startFrame }
        // Feed voices in time order so the active list stays small.
        let all = core.voices
        core.voices = []
        var l = [Float](repeating: 0, count: totalFrames), rr = l
        let block = 1024
        var f = 0, next = 0
        l.withUnsafeMutableBufferPointer { lb in rr.withUnsafeMutableBufferPointer { rb in
            while f < totalFrames {
                let n = min(block, totalFrames - f)
                while next < all.count && all[next].startFrame < Int64(f + n) { core.voices.append(all[next]); next += 1 }
                core.render(f0: Int64(f), n: n, l: lb.baseAddress! + f, r: rb.baseAddress! + f)
                f += n
                if let p = progress, (f / block) % 64 == 0 { p(Double(f) / Double(totalFrames)) }
            }
        } }
        return AudioBuffer(sampleRate: sr, channels: [l, rr])
    }

    public static func performanceFileName(seconds total: Double, bpm: Double) -> String {
        let t = Int(total)
        let label = t >= 60 ? "\(t / 60)m" + (t % 60 != 0 ? "\(t % 60)s" : "") : "\(t)s"
        return "drum-rhing-\(label)-\(Int(jsRound(bpm)))bpm.wav"
    }
}
