import Foundation

public struct CaptureSettings: Equatable {
    public var sensitivity = 0.5
    public var bars = 2
    public var beatsPerBar = 4
    public var targetBPM: Double? = 120
    public var bpmMode: BPMMode = .assist
    public var tightness = 0.9
    public var groovePct = 50
    /// Steps per beat: 2 = 8th, 4 = 16th, 3 = 8th triplets.
    public var subdivision = 4
    public var numVoices = 2
    public var loopLevel = 1.0
    public var patternLevel = 1.0
    public var phraseLevel = 1.0
    public init() {}

    public static let barsOptions = [1, 2, 4, 8]
    public static let timeSignatures: [(value: Int, label: String)] = [(4, "4/4"), (3, "3/4"), (6, "6/8"), (5, "5/4"), (7, "7/8"), (2, "2/4")]
    public static let grooves: [(value: Int, label: String)] = [(50, "Straight (50%)"), (54, "Loose (54%)"), (58, "Swing (58%)"), (62, "Deep (62%)"), (66, "Triplet (66%)"), (70, "Drunk (70%)")]
    public static let subdivisions: [(value: Int, label: String)] = [(2, "8th"), (4, "16th"), (3, "8th trip.")]
    public static let phraseGrids: [(value: Int, label: String)] = [(0, "Free"), (1, "1 / loop"), (2, "2 / loop"), (4, "4 / loop"), (8, "8"), (16, "16")]

    public var timeSignatureLabel: String { Self.timeSignatures.first { $0.value == beatsPerBar }?.label ?? "\(beatsPerBar)/4" }
}

public enum LaneMode { case edit, add, erase, chance }

/// The whole Drum Rhing session and every editing action. Main-thread only.
public final class DrumSession {
    public var raw: AudioBuffer?
    public var onsets: [Onset] = []
    public var bpm = 120.0
    public var detectedBPM = 120.0
    public var phase = 0.0
    public var confidence = 0.0
    public var downbeatIdx = 0
    public var loop: LoopState?
    public var pat = PatternState()
    public var phrase = PhraseState()
    public var duckDepth = 0.0
    public var mfx = MasterFXSettings()
    public var settings = CaptureSettings()
    public var savedLoops: [SavedLoop] = []
    public var keyboard = KeyboardState()
    public var title = "Untitled take"
    public var starter = false
    public var incomingTitle = "Microphone take"
    public var page = 0
    public var fillVariant = 0
    /// Warnings worth showing under the capture card.
    public var analyzeWarning: String?
    public var loopNotice: String?

    /// One undo step: the pattern AND the (warped) loop it was placed against, plus the settings that
    /// shape the warp. Restoring only the pattern would leave hits pointing at the wrong audio.
    public struct UndoState {
        var pat: PatternState
        var loop: LoopState?
        var subdivision: Int
        var tightness: Double
        var groovePct: Int
        var numVoices: Int
    }
    public private(set) var undoStack: [UndoState] = []
    public private(set) var redoStack: [UndoState] = []
    static let undoLimit = 40

    public let humanizer: Humanizer
    let ransom = RansomNote()
    let random: RandomSource
    private var hitCache: [Int: (time: Double, len: Double, buffer: AudioBuffer)] = [:]
    private var loopVersionCounter = 0
    private var starterSamples: [AudioBuffer] = []

    public init(random: RandomSource = SystemRandomSource()) {
        self.random = random
        humanizer = Humanizer(random: random)
    }

    /// An independent copy for background rendering (audio buffers are shared copy-on-write).
    public func snapshot() -> DrumSession {
        let c = DrumSession(random: SystemRandomSource(), humanizerPhases: humanizer.phases)
        c.raw = raw; c.onsets = onsets; c.bpm = bpm; c.detectedBPM = detectedBPM; c.phase = phase
        c.confidence = confidence; c.downbeatIdx = downbeatIdx; c.loop = loop; c.pat = pat; c.phrase = phrase
        c.duckDepth = duckDepth; c.mfx = mfx; c.settings = settings; c.savedLoops = savedLoops
        c.keyboard = keyboard; c.title = title; c.starter = starter
        return c
    }

    init(random: RandomSource, humanizerPhases: [Int: Humanizer.Phases]) {
        self.random = random
        humanizer = Humanizer(random: random, phases: humanizerPhases)
    }

    // MARK: Undo

    public func pushUndo() {
        guard loop != nil else { return }
        undoStack.append(currentUndoState())
        if undoStack.count > Self.undoLimit { undoStack.removeFirst() }
        redoStack = []
    }

    private func currentUndoState() -> UndoState {
        UndoState(pat: pat, loop: loop, subdivision: settings.subdivision, tightness: settings.tightness,
                  groovePct: settings.groovePct, numVoices: settings.numVoices)
    }

    private func restore(_ u: UndoState) {
        pat = u.pat
        if let l = u.loop, l.loopDuration == loop?.loopDuration { loop = l }
        settings.subdivision = u.subdivision
        settings.tightness = u.tightness
        settings.groovePct = u.groovePct
        settings.numVoices = u.numVoices
        clearHitCache()
    }

    @discardableResult public func undo() -> Bool {
        guard let s = undoStack.popLast() else { return false }
        redoStack.append(currentUndoState()); restore(s); return true
    }

    @discardableResult public func redo() -> Bool {
        guard let s = redoStack.popLast() else { return false }
        undoStack.append(currentUndoState()); restore(s); return true
    }

    public func clearUndo() { undoStack = []; redoStack = [] }

    func clearHitCache() { hitCache = [:] }

    private func bumpLoopVersion() {
        loopVersionCounter += 1
        loop?.version = loopVersionCounter
    }

    // MARK: Capture → loop

    public enum IncomingResult { case built, notEnoughHits, failed(String) }

    /// Analyse a new take and build the loop + pattern from it (Drum Rhing's `autoProcessAndPlay`).
    public func processIncoming(_ buf: AudioBuffer, title: String) -> IncomingResult {
        let prior = (raw, onsets, bpm, phase, detectedBPM, confidence, downbeatIdx)
        let hadLoop = loop != nil
        raw = buf
        analyzeWarning = nil
        let best = Analysis.autoDetectBest(buf)
        onsets = best.onsets
        detectedBPM = best.tempo.bpm; phase = best.tempo.phase; confidence = best.tempo.confidence
        settings.sensitivity = best.k
        let pick = Analysis.chooseWorkingBPM(detected: detectedBPM, confidence: confidence, typed: settings.targetBPM, mode: settings.bpmMode)
        bpm = pick.bpm
        settings.targetBPM = bpm
        if !pick.usedAuto, let first = onsets.first { phase = first.time }
        downbeatIdx = Analysis.findDownbeat(onsets, bpm: bpm, phase: phase)
        if onsets.count < 2 {
            let msg = "Not enough hits to build a loop — try tapping a clearer steady beat."
            if hadLoop { (raw, onsets, bpm, phase, detectedBPM, confidence, downbeatIdx) = prior }
            analyzeWarning = msg
            return .notEnoughHits
        }
        if !pick.usedAuto {
            analyzeWarning = "BPM assist heard \(fmt(detectedBPM)) BPM at \(Int(jsRound(confidence * 100)))% confidence, so it is using the editable BPM value (\(fmt(bpm))). Enter the real BPM and tap Rebuild if needed."
        }
        let bpb = settings.beatsPerBar
        let autoBars = Analysis.autoDetectBars(buf, onsets: onsets, bpm: bpm, downbeatIdx: downbeatIdx, beatsPerBar: bpb)
        settings.bars = autoBars
        pat.quantize = 1
        do {
            let lr = try LoopBuilder.createLoop(raw: buf, onsets: onsets, bpm: bpm, bars: autoBars, beatsPerBar: bpb, anchorIdx: downbeatIdx)
            prepareCapturedPattern(title: title)
            installLoop(lr)
            pat.grid = autoBars * bpb * settings.subdivision
            applyLoopFeel(remap: false)
            clearUndo()
            runClassify()
            return .built
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private func installLoop(_ lr: LoopResult) {
        loop = LoopState(buffer: lr.buffer, onsets: lr.onsets, loopDuration: lr.loopDuration, bars: lr.bars,
                         beatsPerBar: lr.beatsPerBar, padded: lr.padded, pristineBuffer: lr.buffer,
                         pristineOnsets: lr.onsets, warpSrcTimes: nil, warpDstTimes: nil)
        bumpLoopVersion()
        loopNotice = lr.padded ? "Recording shorter than the detected loop length — material repeated to fill." : nil
    }

    private func prepareCapturedPattern(title: String) {
        pat.ransomNote = false
        if starter { settings.numVoices = 2; settings.loopLevel = 1; settings.patternLevel = 1 }
        starter = false
        self.title = title
        page = 0
        pat.classified = []; pat.params = [:]; pat.names = [:]
        pat.hitSource = .asplayed
        pat.humanize = 0; pat.swing = 0
        phrase = PhraseState()
    }

    /// Re-detect hits at the current sensitivity (before tapping Rebuild).
    public func runAnalysis() {
        guard let raw else { return }
        onsets = Analysis.detectOnsets(raw, k: settings.sensitivity)
        let res = Analysis.autocorrelationBPM(onsets)
        detectedBPM = res.bpm; phase = res.phase; confidence = res.confidence
        let pick = Analysis.chooseWorkingBPM(detected: detectedBPM, confidence: confidence, typed: settings.targetBPM, mode: settings.bpmMode)
        bpm = pick.bpm
        settings.targetBPM = bpm
        if !pick.usedAuto, let first = onsets.first { phase = first.time }
        downbeatIdx = Analysis.findDownbeat(onsets, bpm: bpm, phase: phase)
        analyzeWarning = onsets.count < 3 ? "Few hits detected — tap more beats, or lower sensitivity." : nil
    }

    /// Tap on the raw waveform near a hit to make it the downbeat.
    public func setDownbeat(near time: Double) {
        guard !onsets.isEmpty else { return }
        var bi = 0, bd = Double.infinity
        for (i, o) in onsets.enumerated() { let d = abs(o.time - time); if d < bd { bd = d; bi = i } }
        if bd < 0.1 { downbeatIdx = bi }
    }

    /// Drum Rhing's "Rebuild Loop".
    public func rebuildLoop() throws {
        guard let raw else { throw LoopError.noHits }
        let bars = settings.bars, bpb = settings.beatsPerBar
        let typed = settings.targetBPM
        let loopBPM = (typed.map { $0.isFinite && $0 >= 40 && $0 <= 240 } ?? false) ? typed! : bpm
        if starter { starter = false; pat.names = [:]; pat.classified = [] }
        bpm = loopBPM
        let lr = try LoopBuilder.createLoop(raw: raw, onsets: onsets, bpm: loopBPM, bars: bars, beatsPerBar: bpb, anchorIdx: downbeatIdx)
        installLoop(lr)
        pat.grid = bars * bpb * settings.subdivision
        applyLoopFeel(remap: false)
        runClassify()
    }

    /// Organic warp ("Feel"): pull the whole take toward the grid + groove.
    public func applyLoopFeel(remap: Bool) {
        guard var lp = loop else { return }
        let tight = settings.tightness, sw = Double(settings.groovePct)
        let dur = lp.loopDuration
        var inner = lp.pristineOnsets.map { $0.time }.filter { $0 > 0.012 && $0 < dur - 0.012 }.sorted()
        inner = inner.enumerated().filter { i, t in i == 0 || t - inner[i - 1] > 0.006 }.map { $0.1 }
        let oldSrc = lp.warpSrcTimes, oldDst = lp.warpDstTimes
        let steps = max(4, pat.grid == 0 ? 16 : pat.grid)
        let targets = Groove.computeWarpTargets(inner, loopDur: dur, steps: steps, tight: tight, swingPct: sw)
        let xs = [0] + inner + [dur], ys = [0] + targets + [dur]
        lp.buffer = Groove.warpBuffer(lp.pristineBuffer, srcTimes: inner, dstTimes: targets, loopDur: dur)
        lp.onsets = lp.pristineOnsets.map { var o = $0; o.time = max(0, min(dur - 0.001, Groove.pwlMap(o.time, xs, ys))); return o }
        lp.warpSrcTimes = inner; lp.warpDstTimes = targets
        loop = lp
        bumpLoopVersion()
        clearHitCache()
        if remap {
            let inv: (Double) -> Double = { t in
                if let s = oldSrc, let d = oldDst, !s.isEmpty { return Groove.pwlMap(t, [0] + d + [dur], [0] + s + [dur]) }
                return t
            }
            let fwd: (Double) -> Double = { Groove.pwlMap($0, xs, ys) }
            for i in pat.classified.indices { pat.classified[i].time = max(0, min(dur - 0.001, fwd(inv(pat.classified[i].time)))) }
            pat.classified.sort { $0.time < $1.time }
            for id in pat.voiceOrder {
                guard var m = pat.sampleMeta[id] else { continue }
                m.startSec = max(0, min(dur - 0.05, fwd(inv(m.startSec))))
                m.maxLen = max(0.05, dur - m.startSec - 0.002)
                m.baseLen = min(m.baseLen, m.maxLen)
                pat.sampleMeta[id] = m
                if let nb = LoopBuilder.extractAround(lp.buffer, startSec: m.startSec, lenSec: m.baseLen) { pat.naturalSamples[id] = nb }
            }
        }
    }

    /// Split the take's hits into `numVoices` sounds and slice a representative sample for each.
    public func runClassify() {
        guard let lp = loop else { return }
        pat.names = [:]
        let nv = settings.numVoices
        pat.numVoices = nv
        let preservedAdds = pat.classified.filter { $0.synthetic }
        let oldParams = pat.params
        let labels = Classifier.classify(lp.buffer, onsets: lp.onsets, voices: nv)
        var cls: [Hit] = lp.onsets.enumerated().map { i, o in
            Hit(time: o.time, energy: o.energy, frame: o.frame, voice: labels[safe: i] ?? 0)
        }
        for var a in preservedAdds { a.voice = min(a.voice, nv - 1); cls.append(a) }
        cls.sort { $0.time < $1.time }
        for i in cls.indices where !cls[i].synthetic && cls[i].hid == nil {
            pat.nextHid += 1; cls[i].hid = pat.nextHid
        }
        pat.classified = cls
        pat.voiceOrder = Array(0..<nv)
        pat.nextId = nv
        var np: [Int: VoiceParams] = [:]
        for vi in 0..<nv { np[vi] = oldParams[vi] ?? VoiceParams() }
        pat.params = np
        pat.naturalSamples = [:]; pat.sampleMeta = [:]
        clearHitCache()
        let sorted = lp.onsets.sorted { $0.time < $1.time }
        for vi in 0..<nv {
            let vo = pat.classified.filter { $0.voice == vi }
            if let ex = Classifier.extractNatural(lp.buffer, voiceHits: vo, allOnsets: sorted) {
                pat.naturalSamples[vi] = ex.buffer; pat.sampleMeta[vi] = ex.meta
            }
        }
    }

    public func setNumVoices(_ n: Int) {
        guard loop != nil else { settings.numVoices = n; return }
        pushUndo()
        settings.numVoices = n
        analyzeWarning = n >= 4 ? "Heads up: splitting into \(n) sounds from tone alone gets noisier above ~3 — you may need to fix a few hits afterward (tap top half to cycle)." : nil
        runClassify()
    }

    public func setSubdivision(_ g: Int, recordUndo: Bool = true) {
        if recordUndo { pushUndo() }
        settings.subdivision = g
        guard let lp = loop else { return }
        pat.grid = lp.bars * lp.beatsPerBar * g
        applyLoopFeel(remap: true)
    }

    public func setFeel(tightness: Double? = nil, groovePct: Int? = nil, recordUndo: Bool = true) {
        if recordUndo { pushUndo() }
        if let t = tightness { settings.tightness = t }
        if let g = groovePct { settings.groovePct = g }
        if loop != nil { applyLoopFeel(remap: true) }
    }

    // MARK: Pattern lane (waveform with hit markers)

    /// Returns a short message describing what happened.
    @discardableResult
    public func tapPatternLane(time ct: Double, bottomHalf: Bool, mode: LaneMode, addVoice: Int) -> String? {
        guard let lp = loop else { return nil }
        var nearIdx = -1, nd = Double.infinity
        for (i, o) in pat.classified.enumerated() { let d = abs(o.time - ct); if d < nd { nd = d; nearIdx = i } }
        switch mode {
        case .chance:
            guard nearIdx >= 0, nd < 0.1 else { return nil }
            pushUndo()
            let cur = pat.classified[nearIdx].prob ?? 1
            let next = cur > 0.99 ? 0.75 : (cur > 0.7 ? 0.5 : (cur > 0.45 ? 0.25 : 1))
            pat.classified[nearIdx].prob = next > 0.99 ? nil : next
            return "→ Hit fires \(Int(jsRound((pat.classified[nearIdx].prob ?? 1) * 100)))% of cycles"
        case .erase:
            guard nearIdx >= 0, nd < 0.1 else { return nil }
            pushUndo(); pat.classified.remove(at: nearIdx); clearHitCache()
            return "→ Erased hit"
        case .add:
            guard nearIdx < 0 || nd >= 0.08 else { return nil }
            pushUndo()
            let useId = pat.voiceOrder.contains(addVoice) ? addVoice : (pat.voiceOrder.first ?? 0)
            let t = max(0, min(lp.loopDuration - 0.001, ct))
            pat.classified.append(Hit(time: t, energy: 0.75, voice: useId, synthetic: true))
            pat.classified.sort { $0.time < $1.time }
            clearHitCache()
            return "→ Added hit to \(pat.label(for: useId))"
        case .edit:
            guard nearIdx >= 0, nd < 0.08 else { return nil }
            pushUndo()
            if bottomHalf { pat.classified[nearIdx].muted.toggle() }
            else {
                let order = pat.voiceOrder
                let pos = order.firstIndex(of: pat.classified[nearIdx].voice) ?? -1
                pat.classified[nearIdx].voice = order[(pos + 1) % max(1, order.count)]
            }
            return nil
        }
    }

    public func setAllMuted(_ muted: Bool) {
        for i in pat.classified.indices { pat.classified[i].muted = muted }
    }

    // MARK: Sounds

    public func duplicateVoice(_ id: Int) {
        pushUndo()
        let newId = pat.nextId; pat.nextId += 1
        pat.naturalSamples[newId] = pat.naturalSamples[id]
        pat.params[newId] = pat.params[id] ?? VoiceParams()
        if let m = pat.sampleMeta[id] { pat.sampleMeta[newId] = m }
        let idx = pat.voiceOrder.firstIndex(of: id) ?? (pat.voiceOrder.count - 1)
        pat.voiceOrder.insert(newId, at: idx + 1)
        let copies = pat.classified.filter { $0.voice == id }.map { h -> Hit in var c = h; c.voice = newId; c.synthetic = true; return c }
        pat.classified.append(contentsOf: copies)
        pat.classified.sort { $0.time < $1.time }
    }

    @discardableResult public func removeVoice(_ id: Int) -> Bool {
        guard pat.voiceOrder.count > 1 else { return false }
        pushUndo()
        pat.classified.removeAll { $0.voice == id }
        pat.voiceOrder.removeAll { $0 == id }
        pat.params[id] = nil; pat.naturalSamples[id] = nil
        return true
    }

    /// Save a lengthened slice as a new, separate sound (no hits yet).
    @discardableResult public func forkVoice(_ id: Int) -> Int {
        pushUndo()
        let newId = pat.nextId; pat.nextId += 1
        pat.naturalSamples[newId] = pat.naturalSamples[id]
        pat.params[newId] = pat.params[id] ?? VoiceParams()
        if let m = pat.sampleMeta[id] { pat.sampleMeta[newId] = m }
        let idx = pat.voiceOrder.firstIndex(of: id) ?? (pat.voiceOrder.count - 1)
        pat.voiceOrder.insert(newId, at: idx + 1)
        return newId
    }

    /// "Source Len": pull more (or less) of the recording after the sound's representative hit.
    public func setSourceLength(_ id: Int, _ v: Double) {
        guard let lp = loop, var m = pat.sampleMeta[id] else { return }
        if let nb = LoopBuilder.extractAround(lp.buffer, startSec: m.startSec, lenSec: v) {
            pat.naturalSamples[id] = nb; m.baseLen = v; pat.sampleMeta[id] = m
        }
    }

    // MARK: Step sequencer

    public func stepOf(_ h: Hit) -> Int {
        guard let lp = loop, pat.grid > 0 else { return 0 }
        return Int(jsRound(h.time / lp.loopDuration * Double(pat.grid))) % pat.grid
    }

    public func cellIsOn(voice id: Int, step: Int) -> Bool {
        pat.classified.contains { $0.voice == id && !$0.muted && stepOf($0) == step }
    }

    public func pageSize(narrow: Bool) -> Int {
        let bars = loop?.bars ?? 1
        return min(max(1, Int(jsRound(Double(pat.grid) / Double(bars)))), narrow ? 8 : 16)
    }

    /// Toggle a cell: mutes/unmutes hits already there, or adds a hand-placed hit. Returns true when the cell is now on.
    @discardableResult public func editStep(voice id: Int, step: Int) -> Bool {
        guard let lp = loop else { return false }
        let idxs = pat.classified.indices.filter { pat.classified[$0].voice == id && stepOf(pat.classified[$0]) == step }
        pushUndo()
        if !idxs.isEmpty {
            let on = idxs.contains { !pat.classified[$0].muted }
            for i in idxs { pat.classified[i].muted = on }
        } else {
            pat.classified.append(Hit(time: Double(step) / Double(pat.grid) * lp.loopDuration, energy: 0.75, voice: id, synthetic: true))
        }
        pat.classified.sort { $0.time < $1.time }
        clearHitCache()
        return cellIsOn(voice: id, step: step)
    }

    public var hasFill: Bool { pat.classified.contains { $0.fill } }

    /// Writes a fill into the last beat of the bar on the current page. Returns the bar number (1-based).
    @discardableResult public func writeFill(narrow: Bool) -> Int? {
        guard let lp = loop else { return nil }
        let voices = pat.voiceOrder.filter { pat.naturalSamples[$0] != nil }
        guard !voices.isEmpty else { return nil }
        let total = pat.grid, barSteps = total / max(1, lp.bars)
        let bar = (page * pageSize(narrow: narrow)) / max(1, barSteps)
        let end = (bar + 1) * barSteps, count = settings.subdivision, start = end - count
        let patterns = [[0, 2, 3], [1, 3], [0, 1, 3], [0, 1, 2, 3]]
        let selection = patterns[fillVariant % patterns.count]
        fillVariant += 1
        pushUndo()
        // Work out what to drop first: calling stepOf (which reads `pat`) inside a closure that is
        // mutating `pat.classified` is an exclusivity violation and traps at runtime.
        let stale = Set(pat.classified.indices.filter { i in
            let h = pat.classified[i]
            guard h.fill else { return false }
            let st = stepOf(h)
            return st >= start && st < end
        })
        pat.classified = pat.classified.enumerated().filter { !stale.contains($0.offset) }.map { $0.element }
        for (i, v) in selection.enumerated() {
            let step = start + min(count - 1, v * count / 4)
            let id = voices[(i + fillVariant) % voices.count]
            let order = [id] + voices.filter { $0 != id }
            if let target = order.first(where: { !cellIsOn(voice: $0, step: step) }) {
                pat.classified.append(Hit(time: Double(step) / Double(total) * lp.loopDuration, energy: 0.65, voice: target, synthetic: true, fill: true))
            }
        }
        pat.classified.sort { $0.time < $1.time }
        page = (end - 1) / pageSize(narrow: narrow)
        clearHitCache()
        return bar + 1
    }

    public func returnFill() {
        guard hasFill else { return }
        pushUndo()
        pat.classified.removeAll { $0.fill }
        clearHitCache()
    }

    /// Distinct regions Ransom Note can borrow from.
    public func ransomDonorRegions() -> Int {
        guard let lp = loop else { return 0 }
        ransom.prepare(loop: lp.buffer, onsets: lp.onsets, loopKey: lp.version)
        return ransom.donorRegionCount
    }

    // MARK: Swing

    /// Grid steps per swing pair. Swing moves the off-beat of each pair; on a 16th grid where nothing sits on
    /// the in-between 16ths, swinging 16ths would move nothing, so swing the 8ths instead.
    public var swingPairSteps: Int {
        guard settings.subdivision == 4, let lp = loop, pat.grid > 0 else { return 1 }
        let gs = lp.loopDuration / Double(pat.grid)
        let usesOddSixteenths = pat.classified.contains { !$0.muted && Int(jsRound($0.time / gs)) % 2 != 0 }
        return usesOddSixteenths ? 1 : 2
    }

    /// Where a hit plays inside the loop after quantize + swing (not wrapped).
    public func playTime(_ o: Hit, pairSteps: Int) -> Double {
        guard let lp = loop else { return o.time }
        return Groove.quantSwing(o.time, strength: pat.quantize, grid: pat.grid, loopDur: lp.loopDuration, swing: pat.swing, pairSteps: pairSteps)
    }

    // MARK: Samples for playback

    private func hitSliceLen(_ o: Hit) -> Double {
        let dur = loop?.loopDuration ?? 1
        var next: Double?
        for h in pat.classified where h.time > o.time + 0.012 && (next == nil || h.time < next!) { next = h.time }
        let gap = next.map { $0 - o.time } ?? (dur - o.time)
        return min(0.9, max(0.12, gap * 1.6))
    }

    private func ransomize(_ buf: AudioBuffer, startSec: Double, key: String) -> AudioBuffer {
        guard pat.ransomNote, let lp = loop else { return buf }
        ransom.prepare(loop: lp.buffer, onsets: lp.onsets, loopKey: lp.version)
        return ransom.slice(buf, startSec: startSec, cacheKey: key)
    }

    /// The audio an individual hit plays: its own slice ("as recorded") or nil to use the sound's sample.
    public func hitSample(_ o: Hit) -> AudioBuffer? {
        guard pat.hitSource == .asplayed, !o.synthetic, let lp = loop, let hid = o.hid else { return nil }
        let len = hitSliceLen(o)
        if let c = hitCache[hid], c.time == o.time, c.len == len { return ransomize(c.buffer, startSec: o.time, key: "h\(hid)") }
        guard let buf = LoopBuilder.extractAround(lp.buffer, startSec: max(0, o.time - 0.002), lenSec: len) else { return nil }
        hitCache[hid] = (o.time, len, buf)
        return ransomize(buf, startSec: o.time, key: "h\(hid)")
    }

    public func voiceSample(_ id: Int) -> AudioBuffer? {
        guard let b = pat.naturalSamples[id] else { return nil }
        return ransomize(b, startSec: pat.sampleMeta[id]?.startSec ?? 0, key: "v\(id)")
    }

    func sampleFor(_ o: Hit) -> AudioBuffer? {
        guard pat.naturalSamples[o.voice] != nil else { return nil }
        return hitSample(o) ?? voiceSample(o.voice)
    }

    // MARK: Engine program

    public func engineProgram() -> EngineProgram {
        var p = EngineProgram()
        p.fx = mfx
        p.loopLevel = settings.loopLevel; p.patternLevel = settings.patternLevel; p.phraseLevel = settings.phraseLevel
        p.duckDepth = duckDepth
        p.humanize = pat.humanize
        p.humPhases = humanizer.table(for: pat.voiceOrder + pat.classified.map { $0.voice })
        guard let lp = loop else { return p }
        p.loop = lp.buffer
        p.loopDuration = lp.loopDuration
        let dur = lp.loopDuration
        let pairs = swingPairSteps
        for o in pat.classified where !o.muted {
            guard let s = sampleFor(o) else { continue }
            let par = pat.params[o.voice] ?? VoiceParams()
            let t = safeModulo(playTime(o, pairSteps: pairs), dur)
            p.pattern.append(.init(t: t, voice: o.voice, sample: par.reverse ? s.reversed() : s, params: par, prob: o.prob))
        }
        p.pattern.sort { $0.t < $1.t }
        for h in phrase.hits {
            guard let ph = phrase.phrases[h.id] else { continue }
            let par = phrase.params[h.id] ?? PhraseParams()
            let t = phrasePosition(h.time)
            p.phrases.append(.init(t: t, sample: par.reverse ? ph.buffer.reversed() : ph.buffer, params: par,
                                   regionLen: SampleVoice.phraseRegionLen(sample: ph.buffer, params: par)))
        }
        return p
    }

    /// The sample + params a pad or keyboard key plays for a sound.
    public func previewSample(_ id: Int) -> (AudioBuffer, VoiceParams)? {
        guard let s = voiceSample(id) else { return nil }
        let par = pat.params[id] ?? VoiceParams()
        return (par.reverse ? s.reversed() : s, par)
    }

    // MARK: Phrases

    public func phrasePosition(_ t: Double) -> Double {
        guard let lp = loop else { return t }
        return safeModulo(Groove.quantizePhraseTime(t, steps: phrase.grid, dur: lp.loopDuration), lp.loopDuration)
    }

    public func phraseRegionLen(_ id: Int) -> Double {
        guard let ph = phrase.phrases[id] else { return 0.1 }
        return SampleVoice.phraseRegionLen(sample: ph.buffer, params: phrase.params[id] ?? PhraseParams())
    }

    /// Adds a punched-in phrase. `startPos` is the loop position (s) when recording began. Returns the new hit index.
    @discardableResult
    public func addRecordedPhrase(_ buf: AudioBuffer, startPos: Double) -> Int? {
        let (trimmed, lead) = LoopBuilder.trimSilence(buf)
        let id = phrase.nextId; phrase.nextId += 1
        phrase.phrases[id] = Phrase(buffer: trimmed, name: "Phrase \(phrase.phraseOrder.count + 1)")
        var params = PhraseParams()
        // A phrase longer than the loop would retrigger on top of itself every cycle; trim it to one loop.
        if let lp = loop, trimmed.duration > lp.loopDuration, trimmed.duration > 0 {
            params.dec = max(0.1, lp.loopDuration / trimmed.duration)
        }
        phrase.params[id] = params
        phrase.phraseOrder.append(id)
        guard loop != nil else { return nil }
        phrase.hits.append(PhraseHit(id: id, time: phrasePosition(startPos + lead)))
        return phrase.hits.count - 1
    }

    public func addPhraseHit(id: Int, at t: Double) -> Int? {
        guard phrase.phrases[id] != nil, loop != nil else { return nil }
        phrase.hits.append(PhraseHit(id: id, time: phrasePosition(t)))
        return phrase.hits.count - 1
    }

    public func nudgePhraseHit(_ index: Int, sign: Double) {
        guard let lp = loop, phrase.hits.indices.contains(index) else { return }
        let step = phrase.grid > 0 ? lp.loopDuration / Double(phrase.grid) : 0.01
        phrase.hits[index].time = phrasePosition(phrasePosition(phrase.hits[index].time) + sign * step)
    }

    public func removePhrase(_ id: Int) {
        phrase.phraseOrder.removeAll { $0 == id }
        phrase.phrases[id] = nil; phrase.params[id] = nil
        phrase.hits.removeAll { $0.id == id }
    }

    // MARK: Take lifecycle

    public func deleteTake() {
        raw = nil; onsets = []; loop = nil; starter = false; title = "Untitled take"
        phrase.hits = []
        analyzeWarning = nil; loopNotice = nil
    }

    /// "Clear current take": everything except the loop bank.
    public func resetAll() {
        deleteTake()
        pat = PatternState()
        phrase = PhraseState()
        clearUndo()
        bpm = 120; detectedBPM = 120; confidence = 0; phase = 0; downbeatIdx = 0
        duckDepth = 0
    }

    // MARK: Starter groove

    static let demoSteps = [[0, 6, 10], [4, 12], [0, 2, 4, 6, 8, 10, 12, 14], [3, 11, 15]]
    public static let kitNames = ["Kick", "Snare", "Hi-hat", "Rim"]
    static let starterPan = [0.0, 0.0, -0.82, 0.88]

    /// A synthesized one-bar groove so there's something to play before the first recording.
    public func loadStarter(bpm newBPM: Double = 96) {
        if starterSamples.isEmpty { starterSamples = (0..<4).map(Starter.voice) }
        let b = max(40, min(240, newBPM.rounded()))
        let buf = Starter.groove(bpm: b, samples: starterSamples, steps: Self.demoSteps, pans: Self.starterPan)
        let dur = 240 / b
        var ons: [Onset] = []
        var hits: [Hit] = []
        for (id, steps) in Self.demoSteps.enumerated() {
            for s in steps {
                let t = Double(s) / 16 * dur
                ons.append(Onset(frame: Int(t * 100), time: t, energy: id == 2 && s % 4 != 0 ? 0.5 : 0.8))
                hits.append(Hit(time: t, energy: 0.8, voice: id, synthetic: true))
            }
        }
        ons.sort { $0.time < $1.time }
        hits.sort { $0.time < $1.time }
        raw = buf; onsets = ons; bpm = b; detectedBPM = b; confidence = 1; phase = 0; downbeatIdx = 0
        settings.bars = 1; settings.beatsPerBar = 4; settings.subdivision = 4; settings.targetBPM = b
        loop = LoopState(buffer: buf, onsets: ons, loopDuration: dur, bars: 1, beatsPerBar: 4, padded: false,
                         pristineBuffer: buf, pristineOnsets: ons, warpSrcTimes: nil, warpDstTimes: nil)
        bumpLoopVersion()
        pat = PatternState()
        pat.numVoices = 4; pat.voiceOrder = [0, 1, 2, 3]; pat.nextId = 4; pat.grid = 16
        pat.classified = hits
        for id in 0..<4 {
            var p = VoiceParams(); p.pan = Self.starterPan[id]
            pat.params[id] = p
            pat.naturalSamples[id] = starterSamples[id]
            pat.names[id] = Self.kitNames[id]
        }
        phrase = PhraseState()
        starter = true; title = "Starter groove"; page = 0
        settings.loopLevel = 0; settings.patternLevel = 1
        clearUndo(); clearHitCache()
    }

    /// Starter only: re-render the groove at a new tempo, keeping edits.
    public func changeStarterTempo(_ value: Double) {
        guard starter, let lp = loop else { return }
        let b = max(40, min(240, value.rounded()))
        guard b != bpm else { return }
        let ratio = (240 / b) / lp.loopDuration
        let buf = Starter.groove(bpm: b, samples: starterSamples, steps: Self.demoSteps, pans: Self.starterPan)
        for i in pat.classified.indices { pat.classified[i].time *= ratio }
        for i in phrase.hits.indices { phrase.hits[i].time *= ratio }
        // Old undo steps hold the previous tempo's audio; scaling them can't make them match, so drop them.
        clearUndo()
        onsets = onsets.map { var o = $0; o.time *= ratio; return o }
        bpm = b; detectedBPM = b; raw = buf; settings.targetBPM = b
        loop = LoopState(buffer: buf, onsets: onsets, loopDuration: 240 / b, bars: 1, beatsPerBar: 4, padded: false,
                         pristineBuffer: buf, pristineOnsets: onsets, warpSrcTimes: nil, warpDstTimes: nil)
        bumpLoopVersion()
        clearHitCache()
    }

    // MARK: Summaries

    public var patternSummary: String {
        let gridLabel = [2: "8th", 4: "16th", 3: "8th-trip"][settings.subdivision] ?? "16th"
        let swingPct = Int(jsRound(pat.swing * 100))
        let nv = pat.voiceOrder.isEmpty ? settings.numVoices : pat.voiceOrder.count
        return "\(nv) sounds · \(gridLabel) grid · Q \(Int(jsRound(pat.quantize * 100)))%" + (swingPct > 0 ? " · swing \(swingPct)%" : "")
    }

    public var setupSummary: String {
        "\(settings.bars) bars · \(settings.timeSignatureLabel) · BPM \(settings.targetBPM.map(fmt) ?? "auto") · \(settings.bpmMode.rawValue)"
    }
}

func fmt(_ v: Double) -> String {
    if v == v.rounded() { return String(Int(v)) }
    return String(format: "%.1f", v)
}
