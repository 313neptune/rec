import Foundation

/// Everything the audio thread needs to play the current session, prepared on the main thread.
public struct EngineProgram {
    public struct PatternEvent {
        /// Loop position after quantize/swing, wrapped into [0, loopDuration).
        public var t: Double
        public var voice: Int
        public var sample: AudioBuffer
        public var params: VoiceParams
        public var prob: Double?
    }
    public struct PhraseEvent {
        public var t: Double
        public var sample: AudioBuffer
        public var params: PhraseParams
        public var regionLen: Double
    }

    public var loop: AudioBuffer?
    public var loopDuration: Double = 1
    public var pattern: [PatternEvent] = []
    public var phrases: [PhraseEvent] = []
    public var humanize: Double = 0
    public var humPhases: [Int: Humanizer.Phases] = [:]
    public var loopLevel: Double = 1
    public var patternLevel: Double = 1
    public var phraseLevel: Double = 1
    public var duckDepth: Double = 0
    public var fx = MasterFXSettings()
    public init() {}
}

public enum EngineCommand {
    case playLoop(offset: Double)
    case stopLoop
    case playPattern(offset: Double)
    case stopPattern
    case playPhrases(offset: Double)
    case stopPhrases
    /// Start the phrase lane locked to whatever beat is already playing.
    case joinPhrases
    /// Loop + pattern + phrases from the same downbeat.
    case playMix(offset: Double)
    case playBank(buffer: AudioBuffer, sync: Bool)
    case stopBank
    case previewHit(sample: AudioBuffer, params: VoiceParams)
    case previewPhrase(sample: AudioBuffer, params: PhraseParams, regionLen: Double)
    case stopAll
}

/// Transport snapshot the UI reads for playheads.
public struct EngineStatus: Equatable {
    public var frame: Int64 = 0
    public var sampleRate: Double = 44100
    public var loopAnchor: Double?
    public var patternAnchor: Double?
    public var phraseAnchor: Double?
    public var bankStart: Int64?
    public var bankFrames: Int = 0
    public var loopFrames: Double = 0

    public var anythingPlaying: Bool { loopAnchor != nil || patternAnchor != nil || phraseAnchor != nil || bankStart != nil }

    /// 0…1 position in the loop of whichever layer is driving the clock.
    public var phase: Double? {
        guard loopFrames > 0 else { return nil }
        let origin = patternAnchor ?? loopAnchor ?? phraseAnchor ?? bankStart.map(Double.init)
        guard let o = origin else { return nil }
        return safeModulo(Double(frame) - o, loopFrames) / loopFrames
    }
    /// Position (seconds) inside the loop, for pause/resume.
    public var position: Double? { phase.map { $0 * loopFrames / sampleRate } }
}

/// A copy of exactly what the engine sent to the speakers, kept while a phrase is punched in so the
/// beat's bleed into the mic can be removed afterwards.
public final class ReferenceCapture {
    private let lock = NSLock()
    private var data: [Float]
    private var count = 0
    private var active = true
    public let sampleRate: Double

    init(seconds: Double, sampleRate: Double) {
        self.sampleRate = sampleRate
        data = [Float](repeating: 0, count: Int(seconds * sampleRate))
    }

    func append(_ l: UnsafePointer<Float>, _ r: UnsafePointer<Float>, _ n: Int) {
        lock.lock(); defer { lock.unlock() }
        guard active else { return }
        let m = min(n, data.count - count)
        for i in 0..<m { data[count + i] = 0.5 * (l[i] + r[i]) }
        count += m
    }

    var isActive: Bool { lock.lock(); defer { lock.unlock() }; return active }

    /// Stops capturing and returns the mono output that was played.
    public func finish() -> [Float] {
        lock.lock(); defer { lock.unlock() }
        active = false
        return Array(data[0..<count])
    }
}

/// Real-time sequencer + mixer. `render` runs on the audio thread; everything else on any thread.
public final class PlaybackEngine {
    public let sampleRate: Double
    private let core: MixCore
    private let random: RandomSource

    // Cross-thread mailbox.
    private let lock = NSLock()
    private var pendingProgram: EngineProgram?
    private var pendingCommands: [EngineCommand] = []
    private var publishedStatus = EngineStatus()
    private var pendingCapture: ReferenceCapture?
    private var capture: ReferenceCapture?

    // Audio-thread state.
    private var program = EngineProgram()
    private var frame: Int64 = 0
    private var loopAnchor: Double?
    private var patternAnchor: Double?, patternCursor: Double = 0
    private var phraseAnchor: Double?, phraseCursor: Double = 0
    private var bank: (start: Int64, frames: Int)?
    private let lookahead: Double

    private struct Pending { var frame: Int64; var voice: SampleVoice; var duck: DuckEvent? }
    private var pending: [Pending] = []

    private static let tagLoop = 1, tagBank = 2

    public init(sampleRate: Double, random: RandomSource = SystemRandomSource()) {
        self.sampleRate = sampleRate
        self.random = random
        core = MixCore(sampleRate: sampleRate)
        lookahead = 0.06 * sampleRate
        pending.reserveCapacity(128)
    }

    public func setProgram(_ p: EngineProgram) {
        lock.lock(); pendingProgram = p; lock.unlock()
    }

    public func send(_ c: EngineCommand) {
        lock.lock(); pendingCommands.append(c); lock.unlock()
    }

    /// Starts recording the engine's own output (allocated here, off the audio thread).
    public func startCapture(seconds: Double) -> ReferenceCapture {
        let c = ReferenceCapture(seconds: seconds, sampleRate: sampleRate)
        lock.lock(); pendingCapture = c; lock.unlock()
        return c
    }

    public var status: EngineStatus {
        lock.lock(); defer { lock.unlock() }
        return publishedStatus
    }

    // MARK: Audio thread

    public func render(frames n: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        if lock.try() {
            if let p = pendingProgram { applyProgram(p); pendingProgram = nil }
            if let c = pendingCapture { capture = c; pendingCapture = nil }
            let cmds = pendingCommands
            pendingCommands.removeAll(keepingCapacity: true)
            lock.unlock()
            for c in cmds { handle(c) }
        }
        let f0 = frame
        let end = f0 + Int64(n)
        let loopFrames = program.loopDuration * sampleRate
        if loopFrames > 0 {
            if let a = patternAnchor { schedulePattern(anchor: a, loopFrames: loopFrames, f0: f0, horizon: Double(end) + lookahead) }
            if let a = phraseAnchor { schedulePhrases(anchor: a, loopFrames: loopFrames, f0: f0, horizon: Double(end) + lookahead) }
        }
        // Move due events into the mixer.
        var i = 0
        while i < pending.count {
            if pending[i].frame < end {
                let p = pending[i]
                core.voices.append(p.voice)
                if let d = p.duck { core.addDuck(d) }
                pending.remove(at: i)
            } else { i += 1 }
        }
        // Bank loop hand-over (sync launch replaces the old loop at its boundary).
        if core.loops.contains(where: { $0.tag == Self.tagBank }) {
            let banks = core.loops.filter { $0.tag == Self.tagBank }
            if let newest = banks.max(by: { $0.startFrame < $1.startFrame }), newest.startFrame <= end {
                bank = (newest.startFrame, newest.frameCount)
            }
        }
        core.levels = (Float(program.loopLevel), Float(program.patternLevel), Float(program.phraseLevel))
        core.render(f0: f0, n: n, l: left, r: right)
        if let c = capture {
            if c.isActive { c.append(left, right, n) } else { capture = nil }
        }
        frame = end
        core.loops.removeAll { $0.stopFrame <= end }

        if lock.try() {
            publishedStatus = EngineStatus(frame: frame, sampleRate: sampleRate, loopAnchor: loopAnchor,
                                           patternAnchor: patternAnchor, phraseAnchor: phraseAnchor,
                                           bankStart: bank?.start, bankFrames: bank?.frames ?? 0, loopFrames: loopFrames)
            lock.unlock()
        }
    }

    private func applyProgram(_ p: EngineProgram) {
        let oldDur = program.loopDuration
        program = p
        core.fx.apply(p.fx)
        // Keep the organic loop layer in step with a rebuilt or re-warped loop.
        if let a = loopAnchor {
            core.loops.removeAll { $0.tag == Self.tagLoop }
            if let lb = p.loop {
                var lp = LoopPlayer(buffer: lb, anchor: a, startFrame: frame, engineRate: sampleRate, bus: .loop)
                lp.tag = Self.tagLoop
                core.loops.append(lp)
            } else { loopAnchor = nil }
        }
        if abs(oldDur - p.loopDuration) > 1e-6 {
            // Tempo or length changed: keep playing from the same relative position.
            patternCursor = Double(frame); phraseCursor = Double(frame)
        }
    }

    private func handle(_ c: EngineCommand) {
        let start = Double(frame) + 0.04 * sampleRate
        switch c {
        case .playLoop(let off): startLoop(at: start, offset: off)
        case .stopLoop: stopLoop()
        case .playPattern(let off): startPattern(at: start, offset: off)
        case .stopPattern: stopPattern()
        case .playPhrases(let off): startPhrases(at: start, offset: off)
        case .stopPhrases: stopPhrases()
        case .joinPhrases:
            guard phraseAnchor == nil, let a = patternAnchor ?? loopAnchor, !program.phrases.isEmpty else { break }
            phraseAnchor = a
            phraseCursor = Double(frame)
        case .playMix(let off):
            let s = Double(frame) + 0.06 * sampleRate
            startLoop(at: s, offset: off); startPattern(at: s, offset: off); startPhrases(at: s, offset: off)
        case let .playBank(buffer, sync): playBank(buffer, sync: sync)
        case .stopBank: stopBank()
        case let .previewHit(sample, params):
            core.voices.append(.hit(sample: sample, params: params, at: frame + Int64(0.003 * sampleRate), engineRate: sampleRate))
        case let .previewPhrase(sample, params, len):
            let at = frame + Int64(0.02 * sampleRate)
            core.voices.append(.phrase(sample: sample, params: params, at: at, engineRate: sampleRate))
            if let d = DuckEvent.make(at: at, depth: program.duckDepth, phraseLen: len) { core.addDuck(d) }
        case .stopAll:
            stopLoop(); stopPattern(); stopPhrases(); stopBank()
            core.voices.removeAll()
        }
    }

    private func startLoop(at start: Double, offset: Double) {
        guard let lb = program.loop else { return }
        stopLoop()
        let off = safeModulo(offset, program.loopDuration) * sampleRate
        let anchor = start - off
        loopAnchor = anchor
        var lp = LoopPlayer(buffer: lb, anchor: anchor, startFrame: Int64(start), engineRate: sampleRate, bus: .loop)
        lp.tag = Self.tagLoop
        core.loops.append(lp)
    }

    private func stopLoop() {
        loopAnchor = nil
        core.loops.removeAll { $0.tag == Self.tagLoop }
    }

    private func startPattern(at start: Double, offset: Double) {
        stopPattern()
        let off = safeModulo(offset, program.loopDuration) * sampleRate
        patternAnchor = start - off
        patternCursor = start
    }

    private func stopPattern() {
        patternAnchor = nil
        pending.removeAll { $0.voice.bus == .pattern }
        core.voices.removeAll { $0.bus == .pattern }
    }

    private func startPhrases(at start: Double, offset: Double) {
        stopPhrases()
        guard !program.phrases.isEmpty else { return }
        let off = safeModulo(offset, program.loopDuration) * sampleRate
        phraseAnchor = start - off
        phraseCursor = start
    }

    private func stopPhrases() {
        phraseAnchor = nil
        pending.removeAll { $0.voice.bus == .phrase }
        core.voices.removeAll { $0.bus == .phrase }
    }

    private func playBank(_ buffer: AudioBuffer, sync: Bool) {
        let now = frame + Int64(0.02 * sampleRate)
        var startAt = now
        if sync, let cur = bank, cur.frames > 0 {
            let elapsed = frame - cur.start
            let cycles = max(1, elapsed / Int64(cur.frames) + 1)
            startAt = max(now, cur.start + cycles * Int64(cur.frames))
            for i in core.loops.indices where core.loops[i].tag == Self.tagBank { core.loops[i].stopFrame = startAt }
        } else {
            core.loops.removeAll { $0.tag == Self.tagBank }
            bank = (startAt, buffer.frameCount)
        }
        var lp = LoopPlayer(buffer: buffer, anchor: Double(startAt), startFrame: startAt, engineRate: sampleRate, bus: .direct)
        lp.tag = Self.tagBank
        core.loops.append(lp)
    }

    private func stopBank() {
        bank = nil
        core.loops.removeAll { $0.tag == Self.tagBank }
    }

    private func schedulePattern(anchor: Double, loopFrames: Double, f0: Int64, horizon: Double) {
        var cursor = max(patternCursor, Double(f0) - 0.008 * sampleRate)
        while cursor < horizon - 0.5 {
            let cycle = ((cursor - anchor + 0.5) / loopFrames).rounded(.down)
            let base = anchor + cycle * loopFrames
            let end = min(horizon, base + loopFrames)
            let minT = (cursor - base) / sampleRate, maxT = (end - base) / sampleRate
            for e in program.pattern where e.t >= minT && e.t < maxT {
                guard Groove.hitFires(prob: e.prob, random: random) else { continue }
                let slot = base + e.t * sampleRate
                let human = Humanizer.offset(amount: program.humanize, phases: program.humPhases[e.voice], absT: slot / sampleRate)
                var at = slot + human * sampleRate
                if at < Double(f0) - 0.02 * sampleRate { continue }
                at = max(Double(f0), at)
                let v = SampleVoice.hit(sample: e.sample, params: e.params, at: Int64(at), engineRate: sampleRate)
                pending.append(Pending(frame: Int64(at), voice: v, duck: nil))
            }
            cursor = end
        }
        patternCursor = cursor
    }

    private func schedulePhrases(anchor: Double, loopFrames: Double, f0: Int64, horizon: Double) {
        var cursor = max(phraseCursor, Double(f0))
        while cursor < horizon - 0.5 {
            let cycle = ((cursor - anchor + 0.5) / loopFrames).rounded(.down)
            let base = anchor + cycle * loopFrames
            let end = min(horizon, base + loopFrames)
            let minT = (cursor - base) / sampleRate, maxT = (end - base) / sampleRate
            for e in program.phrases where e.t >= minT && e.t < maxT {
                let at = base + e.t * sampleRate
                if at < Double(f0) - 0.02 * sampleRate { continue }
                let fr = Int64(max(Double(f0), at))
                let v = SampleVoice.phrase(sample: e.sample, params: e.params, at: fr, engineRate: sampleRate)
                pending.append(Pending(frame: fr, voice: v, duck: DuckEvent.make(at: fr, depth: program.duckDepth, phraseLen: e.regionLen)))
            }
            cursor = end
        }
        phraseCursor = cursor
    }
}
