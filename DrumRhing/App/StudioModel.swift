import AVFoundation
import Combine
import DrumRhingCore
import SwiftUI

enum DeskSource: String, CaseIterable, Identifiable {
    case pattern, loop, mix
    var id: String { rawValue }
    var label: String { switch self { case .pattern: return "Pattern"; case .loop: return "Source loop"; case .mix: return "Full mix" } }
}

enum RecMode { case beat, phrase }
enum PhraseLaneMode { case select, add, erase }
enum AppTab: Hashable { case studio, capture, sound, projects }

enum AssignTarget: Hashable {
    case clear
    case transport(TransportAction)
    case loop(UUID)
}

struct ShareItem: Identifiable { let id = UUID(); let url: URL }

struct PendingConfirm: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let action: String
    let run: () -> Void
}

/// The app's single source of truth: wraps the Swift `DrumSession`, drives the audio engine,
/// recording, MIDI, voice commands and file I/O.
@MainActor
final class StudioModel: ObservableObject {
    @Published private(set) var revision = 0
    @Published var tab: AppTab = .studio
    @Published var source: DeskSource = .pattern
    @Published var pausePoint: Double?
    @Published private(set) var isPlaying = false
    @Published var statusLine = "Ready"
    @Published var transcript = "Try “record”, “stop” or “more swing”." {
        didSet { statusLine = transcript }
    }
    @Published var recMode: RecMode?
    @Published var recSeconds = 0.0
    @Published var micLevel: Float = 0
    @Published var recordError: String?
    @Published var phraseError: String?
    @Published var laneMode: LaneMode = .edit
    @Published var addVoice = 0
    @Published var phraseMode: PhraseLaneMode = .select
    @Published var phraseAddId: Int?
    @Published var selectedClip: Int?
    @Published var fxKind: FXKind = .eq
    @Published var assignMode = false
    @Published var assignTarget: AssignTarget = .clear
    @Published var litKey: Int?
    @Published var wheelValues: [Double] = [0, 0, 0, 0]
    @Published var learningLoop: UUID?
    @Published var midiDevices: [String] = []
    @Published var midiStarted = false
    @Published var voiceActive = false
    @Published var busy: String?
    @Published var progress: Double?
    @Published var share: ShareItem?
    @Published var confirm: PendingConfirm?
    @Published var projectName = ""
    @Published var projectMessage: String?
    @Published var perfSeconds = 120
    @Published var perfBPMText = ""
    @Published var perfComplexity = 0.0
    @Published var perfMessage: String?
    @Published var loopName = ""
    @Published var selectedInputUID: String?
    @Published var importingAudio = false
    /// Phrase punch section open/closed (kept here so a redraw can't snap it shut).
    @Published var phraseOpen = true
    /// After a punch-in, subtract the beat that leaked from the speaker into the mic.
    @Published var cleanBleed = true
    @Published var importingProject = false

    private(set) var session = DrumSession()
    let host = AudioHost()
    private let recorder = TakeRecorder()
    private lazy var speech = SpeechCommands(host: host)
    private let midi = MIDIInput()
    private var timer: Timer?
    private var programQueued = false
    private var phraseStartPos = 0.0
    private var phraseCapture: ReferenceCapture?
    private var loopPausedAt: Double?
    private var patternPausedAt: Double?

    static let maxTake = 20.0, maxPhrase = 15.0

    init() {
        host.onEngineReplaced = { [weak self] in
            Task { @MainActor in self?.pushProgram(); self?.say("Audio restarted") }
        }
        midi.onNoteOn = { [weak self] note, _ in Task { @MainActor in self?.midiNote(note) } }
        midi.onDevicesChanged = { [weak self] names in Task { @MainActor in self?.midiDevices = names } }
        speech.onPhrase = { [weak self] text in Task { @MainActor in self?.handleVoice(text) } }
        speech.onState = { [weak self] text in Task { @MainActor in self?.transcript = text } }
        midi.start()
        midiStarted = true
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        pushProgram()
    }

    // MARK: Plumbing

    var engineStatus: EngineStatus { host.engine.status }
    var hasLoop: Bool { session.loop != nil }

    /// Call after every edit: refreshes the UI and (coalesced) re-sends the program to the audio thread.
    func changed(program: Bool = true) {
        revision &+= 1
        guard program, !programQueued else { return }
        programQueued = true
        Task { @MainActor [weak self] in
            self?.programQueued = false
            self?.pushProgram()
        }
    }

    func pushProgram() { host.engine.setProgram(session.engineProgram()) }

    func edit(_ f: (DrumSession) -> Void) { f(session); changed() }

    func binding<T>(_ kp: ReferenceWritableKeyPath<DrumSession, T>, program: Bool = true) -> Binding<T> {
        Binding(get: { self.session[keyPath: kp] }, set: { self.session[keyPath: kp] = $0; self.changed(program: program) })
    }

    func say(_ s: String) { statusLine = s }

    private func tick() {
        let playing = host.engine.status.anythingPlaying
        if playing != isPlaying { isPlaying = playing }
        if recMode != nil {
            recSeconds = recorder.seconds
            micLevel = recorder.takePeak().squareRoot()
            if recSeconds >= (recMode == .phrase ? Self.maxPhrase : Self.maxTake) { stopRecording() }
        }
    }

    // MARK: Transport

    func startDesk() {
        guard hasLoop, recMode != .beat else { return }
        let off = pausePoint ?? 0
        host.engine.send(.stopAll)
        switch source {
        case .pattern:
            host.engine.send(.playPattern(offset: off))
            if !session.phrase.hits.isEmpty { host.engine.send(.playPhrases(offset: off)) }
        case .loop: host.engine.send(.playLoop(offset: off))
        case .mix: host.engine.send(.playMix(offset: off))
        }
        isPlaying = true
        say("Playing " + (source == .mix ? "full mix" : source == .loop ? "source loop" : "pattern"))
    }

    func stopEverything() {
        host.engine.send(.stopAll)
        pausePoint = nil; loopPausedAt = nil; patternPausedAt = nil
        isPlaying = false
    }

    func togglePlay() {
        if isPlaying { stopEverything(); say("Playback stopped") } else { startDesk() }
    }

    func pause() {
        guard hasLoop else { return }
        let pos = engineStatus.position ?? 0
        host.engine.send(.stopAll)
        pausePoint = pos
        isPlaying = false
        say("Playback paused")
    }

    func setSource(_ s: DeskSource) {
        guard recMode == nil else { return }
        source = s
        if isPlaying { startDesk() }
    }

    func playLoopOnly() { host.engine.send(.playLoop(offset: loopPausedAt ?? 0)); loopPausedAt = nil; isPlaying = true }
    func pauseLoopOnly() {
        if let a = engineStatus.loopAnchor, engineStatus.loopFrames > 0 {
            loopPausedAt = (Double(engineStatus.frame) - a).truncatingRemainder(dividingBy: engineStatus.loopFrames) / engineStatus.sampleRate
            host.engine.send(.stopLoop)
        } else { playLoopOnly() }
    }
    func stopLoopOnly() { host.engine.send(.stopLoop); loopPausedAt = nil }

    func playPatternOnly() { host.engine.send(.playPattern(offset: patternPausedAt ?? 0)); patternPausedAt = nil; isPlaying = true }
    func pausePatternOnly() {
        if let a = engineStatus.patternAnchor, engineStatus.loopFrames > 0 {
            patternPausedAt = (Double(engineStatus.frame) - a).truncatingRemainder(dividingBy: engineStatus.loopFrames) / engineStatus.sampleRate
            host.engine.send(.stopPattern)
        } else { playPatternOnly() }
    }
    func stopPatternOnly() { host.engine.send(.stopPattern); patternPausedAt = nil }

    func playMix(from offset: Double = 0) {
        host.engine.send(.stopAll)
        host.engine.send(.playMix(offset: offset))
        isPlaying = true
        transcript = offset == 0 ? "→ Mix synced from downbeat" : "→ Mix resumed in sync"
    }

    func pauseMix() {
        if isPlaying { pause() } else { playMix(from: pausePoint ?? 0); pausePoint = nil }
    }

    /// Phrases are heard with the groove: join the running beat, or start the pattern with them.
    func playPhrasesOnly() {
        let st = engineStatus
        if st.patternAnchor != nil || st.loopAnchor != nil {
            host.engine.send(.joinPhrases)
        } else {
            if source == .loop { source = .pattern }
            startDesk()
        }
        isPlaying = true
    }
    func stopPhrasesOnly() { host.engine.send(.stopPhrases) }

    func padHit(_ id: Int) {
        guard recMode == nil, let (s, p) = session.previewSample(id) else { return }
        host.engine.send(.previewHit(sample: s, params: p))
    }

    func previewPhrase(_ id: Int) {
        guard let ph = session.phrase.phrases[id] else { return }
        let p = session.phrase.params[id] ?? PhraseParams()
        host.engine.send(.previewPhrase(sample: p.reverse ? ph.buffer.reversed() : ph.buffer, params: p, regionLen: session.phraseRegionLen(id)))
    }

    // MARK: Recording

    /// Ask before replacing an edited take (like the web version's confirm()).
    func guardTakeChange(_ then: @escaping () -> Void) {
        if !hasLoop || (session.starter && session.undoStack.isEmpty) { then(); return }
        confirm = PendingConfirm(title: "Replace this take?", message: "Replace this take and its pattern with new audio? Save the project first if you want to keep it.", action: "Replace", run: then)
    }

    func toggleRecord(_ mode: RecMode) {
        if let m = recMode { if m == mode { stopRecording() }; return }
        if mode == .beat { guardTakeChange { self.startRecording(.beat) } } else { startRecording(.phrase) }
    }

    private func startRecording(_ mode: RecMode) {
        if mode == .phrase && !hasLoop { phraseError = "Make a beat loop first, then record a phrase"; return }
        recordError = nil; phraseError = nil
        AudioHost.requestMicrophone { ok in
            Task { @MainActor [weak self] in self?.beginRecording(mode, permitted: ok) }
        }
    }

    private func beginRecording(_ mode: RecMode, permitted ok: Bool) {
        guard ok else {
            let msg = "Could not open the microphone. Allow microphone access in Settings, or choose Import audio."
            if mode == .phrase { phraseError = msg } else { recordError = msg }
            return
        }
        if mode == .beat {
            tab = .capture
            stopEverything()
            session.incomingTitle = "Microphone take"
        } else {
            // Connect the mic BEFORE the groove starts (connecting restarts the audio engine); once
            // connected it stays connected, so punching in and out never touches playback.
            if !host.inputReady && !host.prepareInput() {
                phraseError = "Couldn't open the microphone. " + (host.lastInputProblem ?? "") + " Try again."
                return
            }
            // Punch-in is a performance: get the groove going so there's something to play over.
            if !isPlaying {
                if source == .loop { source = .pattern }
                startDesk()
            }
            let st = engineStatus
            phraseStartPos = (st.patternAnchor != nil || st.loopAnchor != nil || st.phraseAnchor != nil) ? (st.position ?? 0) : (pausePoint ?? 0)
            // Keep a silent copy of exactly what we play, to remove its bleed from the take afterwards.
            phraseCapture = cleanBleed ? host.engine.startCapture(seconds: Self.maxPhrase + 3) : nil
        }
        recorder.reset(sampleRate: host.inputSampleRate)
        let rec = recorder
        var consumer: (AVAudioPCMBuffer) -> Void = { rec.append($0) }
        if mode == .phrase {
            // Place the phrase where it was actually performed: the loop position heard when the first
            // captured sample was sung/played, allowing for buffer length and round-trip latency.
            let eng = host.engine
            let latency = host.roundTripLatency
            consumer = { buf in
                rec.markStart {
                    let st = eng.status
                    guard st.patternAnchor != nil || st.loopAnchor != nil || st.phraseAnchor != nil, let pos = st.position else { return nil }
                    return pos - Double(buf.frameLength) / buf.format.sampleRate - latency
                }
                rec.append(buf)
            }
        }
        guard host.addInputConsumer("record", consumer) else {
            let msg = "Couldn't open the microphone. " + (host.lastInputProblem ?? "") + " Try again, or choose Import audio."
            if mode == .phrase { phraseError = msg } else { recordError = msg }
            return
        }
        recMode = mode
        recSeconds = 0
        say(mode == .phrase ? "Recording phrase…" : "Recording…")
    }

    func stopRecording() {
        guard let mode = recMode else { return }
        host.removeInputConsumer("record")
        recMode = nil
        micLevel = 0
        guard let buf = recorder.finish() else {
            if mode == .phrase { phraseError = "No audio captured." } else { recordError = "No audio captured." }
            return
        }
        if mode == .phrase {
            let startPos = recorder.startPosition ?? phraseStartPos
            let reference = phraseCapture?.finish() ?? []
            let refRate = host.engine.sampleRate
            phraseCapture = nil
            guard cleanBleed, reference.count > 4096 else { placePhrase(buf, startPos: startPos); return }
            busy = "Cleaning phrase…"
            say("Removing the beat's bleed from your phrase…")
            Task.detached(priority: .userInitiated) {
                let ref = abs(refRate - buf.sampleRate) > 1
                    ? PCMBuffer(sampleRate: refRate, channels: [reference]).resampled(to: buf.sampleRate).channels[0]
                    : reference
                let result = BleedCanceller.clean(mic: buf, reference: ref)
                await MainActor.run {
                    self.busy = nil
                    self.placePhrase(result.buffer, startPos: startPos)
                    if result.reductionDB > 1 { self.say(String(format: "Phrase placed · beat bleed cut by %.0f dB", result.reductionDB)) }
                }
            }
        } else {
            processIncoming(buf, title: session.incomingTitle)
        }
    }

    private func placePhrase(_ buf: PCMBuffer, startPos: Double) {
        let idx = session.addRecordedPhrase(buf, startPos: startPos)
        selectedClip = idx
        phraseAddId = session.phrase.phraseOrder.last
        pushProgram()
        let st = engineStatus
        if st.phraseAnchor == nil && (st.patternAnchor != nil || st.loopAnchor != nil) { host.engine.send(.joinPhrases) }
        changed()
        say("Phrase placed")
    }

    func processIncoming(_ buf: PCMBuffer, title: String) {
        say("Analyzing…")
        busy = "Analyzing…"
        Task { @MainActor [self] in
            await Task.yield()
            let result = session.processIncoming(buf, title: title)
            busy = nil
            switch result {
            case .built:
                pausePoint = nil
                source = .pattern
                laneMode = .edit
                addVoice = session.pat.voiceOrder.first ?? 0
                selectedClip = nil
                changed()
                pushProgram()
                tab = .studio
                startDesk()
                say("Take sliced and ready")
            case .notEnoughHits:
                changed()
                say("Not enough hits")
            case .failed(let msg):
                recordError = "Loop error: " + msg
                changed()
            }
        }
    }

    func importAudio(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let buf = try AudioImport.load(url)
            stopEverything()
            session.incomingTitle = url.deletingPathExtension().lastPathComponent
            processIncoming(buf, title: session.incomingTitle)
        } catch {
            recordError = "Import failed. " + error.localizedDescription
            say("Audio import failed")
        }
    }

    func rebuildLoop() {
        do {
            stopEverything()
            try session.rebuildLoop()
            changed()
            pushProgram()
        } catch {
            recordError = "Loop error: " + error.localizedDescription
        }
    }

    func loadStarter() {
        stopEverything()
        session.loadStarter()
        changed(); pushProgram()
        startDesk()
        say("Starter groove loaded — record your own take any time")
    }

    func changeStarterTempo(_ bpm: Double) {
        let wasPlaying = isPlaying
        stopEverything()
        session.changeStarterTempo(bpm)
        changed(); pushProgram()
        if wasPlaying { startDesk() }
    }

    private var tempoTaps: [Date] = []
    func tapTempo() {
        let now = Date()
        if let last = tempoTaps.last, now.timeIntervalSince(last) > 1.5 { tempoTaps = [] }
        tempoTaps.append(now)
        tempoTaps = Array(tempoTaps.suffix(6))
        if tempoTaps.count >= 2 {
            let dt = now.timeIntervalSince(tempoTaps[0]) / Double(tempoTaps.count - 1)
            changeStarterTempo(max(40, min(240, 60 / dt)))
        } else { say("Tap again to set the tempo") }
    }

    func clearTake() {
        confirm = PendingConfirm(title: "Clear the current take?", message: "Clear the current take and its edits? Saved loop-bank entries will stay available.", action: "Clear") { [self] in
            stopEverything()
            session.resetAll()
            selectedClip = nil
            changed()
            say("Take cleared")
        }
    }

    // MARK: Pattern editing helpers

    func undo() { if session.undo() { changed(); transcript = "→ Undid last change" } }
    func redo() { if session.redo() { changed(); transcript = "→ Redid change" } }

    func editStep(voice: Int, step: Int) {
        guard recMode == nil else { return }
        let on = session.editStep(voice: voice, step: step)
        changed()
        if on && !isPlaying { padHit(voice) }
    }

    func writeFill(narrow: Bool) {
        if let bar = session.writeFill(narrow: narrow) {
            changed(); say("Fill on the last beat of bar \(bar) · Return for the original beat")
        }
    }

    func returnFill() { session.returnFill(); changed(); say("Back to your beat") }

    func toggleRansom() {
        guard hasLoop, recMode == nil else { return }
        if !session.pat.ransomNote && session.ransomDonorRegions() < 2 {
            say("Ransom Note needs two recorded sounds. Try a tap and a clap.")
            return
        }
        session.pushUndo()
        session.pat.ransomNote.toggle()
        changed()
        if session.pat.ransomNote {
            if source == .loop { source = .pattern; if isPlaying { startDesk() } }
            if !isPlaying { pushProgram(); startDesk() }
        }
        say(session.pat.ransomNote ? "Ransom Note on · hits rebuilt from other pieces of your take" : "Original hit sounds restored")
    }

    func tapLane(time: Double, bottomHalf: Bool) {
        if let msg = session.tapPatternLane(time: time, bottomHalf: bottomHalf, mode: laneMode, addVoice: addVoice) { transcript = msg }
        changed()
    }

    // MARK: Phrase lane

    /// Each placed clip has its own row in the lane, so a tap anywhere in a row means that clip.
    func phraseLaneTap(time: Double, row: Int) {
        guard session.loop != nil else { return }
        let hitIndex: Int? = session.phrase.hits.indices.contains(row) ? row : nil
        switch phraseMode {
        case .erase:
            if let h = hitIndex { session.phrase.hits.remove(at: h); selectedClip = nil }
        case .add:
            if let id = phraseAddId ?? session.phrase.phraseOrder.last, let idx = session.addPhraseHit(id: id, at: time) {
                selectedClip = idx
            }
            phraseMode = .select
        case .select:
            selectedClip = hitIndex
        }
        changed()
    }

    func movePhrase(_ index: Int, to time: Double) {
        guard session.phrase.hits.indices.contains(index) else { return }
        session.phrase.hits[index].time = session.phrasePosition(time)
        changed()
    }

    func nudgeClip(_ sign: Double) {
        guard let i = selectedClip else { return }
        session.nudgePhraseHit(i, sign: sign)
        changed()
    }

    // MARK: Keyboard + MIDI

    func performKey(_ note: Int) {
        litKey = note
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 140_000_000)
            if self?.litKey == note { self?.litKey = nil }
        }
        if assignMode { bindKey(note); return }
        if let tr = session.keyboard.transportKeys[note] { runTransport(tr); return }
        if let lp = session.savedLoops.first(where: { $0.midiNote == note }) { playBank(lp.id); return }
        if let vid = session.keyboard.sound, session.pat.voiceOrder.contains(vid), let (s, p) = session.previewSample(vid) {
            var par = p
            par.pitch += Double(note - session.keyboard.rootNote)
            host.engine.send(.previewHit(sample: s, params: par))
        }
    }

    private func bindKey(_ note: Int) {
        session.keyboard.transportKeys[note] = nil
        for i in session.savedLoops.indices where session.savedLoops[i].midiNote == note { session.savedLoops[i].midiNote = nil }
        switch assignTarget {
        case .clear: transcript = "→ Key cleared"
        case .transport(let t):
            session.keyboard.transportKeys[note] = t
            transcript = "→ Assigned \(t.label) to \(MIDINote.name(note))"
        case .loop(let id):
            if let i = session.savedLoops.firstIndex(where: { $0.id == id }) {
                for j in session.savedLoops.indices where session.savedLoops[j].midiNote == note { session.savedLoops[j].midiNote = nil }
                session.savedLoops[i].midiNote = note
                transcript = "→ Assigned \"\(session.savedLoops[i].name)\" to \(MIDINote.name(note))"
            }
        }
        changed(program: false)
    }

    func runTransport(_ t: TransportAction) {
        switch t {
        case .playmix: playMix()
        case .stopall: stopEverything()
        case .playpat: if engineStatus.patternAnchor == nil { playPatternOnly() }
        case .stoppat: stopPatternOnly()
        case .playloop: playLoopOnly()
        case .stoploop: stopLoopOnly()
        }
    }

    private func midiNote(_ note: Int) {
        if let id = learningLoop, let i = session.savedLoops.firstIndex(where: { $0.id == id }) {
            for j in session.savedLoops.indices where session.savedLoops[j].midiNote == note { session.savedLoops[j].midiNote = nil }
            session.keyboard.transportKeys[note] = nil
            session.savedLoops[i].midiNote = note
            learningLoop = nil
            transcript = "Assigned \"\(session.savedLoops[i].name)\" to \(MIDINote.name(note))"
            changed(program: false)
            return
        }
        performKey(note)
    }

    func setWheel(_ i: Int, _ v: Double) {
        wheelValues[i] = v
        session.keyboard.wheelTargets[i].apply(v, to: &session.mfx)
        changed()
    }

    // MARK: Loop bank

    func saveToBank() {
        guard hasLoop else { return }
        let name = loopName.trimmingCharacters(in: .whitespaces).isEmpty ? "Loop \(session.savedLoops.count + 1)" : loopName
        let snap = session.snapshot()
        busy = "Saving loop…"
        Task.detached(priority: .userInitiated) {
            let buf = Renderer.mixWAV(snap)
            await MainActor.run {
                self.busy = nil
                guard let buf else { return }
                self.session.savedLoops.append(SavedLoop(name: name, buffer: buf))
                self.loopName = ""
                self.changed(program: false)
                self.transcript = "→ Saved \"\(name)\" to the loop bank"
            }
        }
    }

    func playBank(_ id: UUID) {
        guard let lp = session.savedLoops.first(where: { $0.id == id }) else { return }
        let syncing = lp.syncLaunch && engineStatus.bankStart != nil
        host.engine.send(.playBank(buffer: lp.buffer, sync: lp.syncLaunch))
        isPlaying = true
        transcript = syncing ? "→ \"\(lp.name)\" queued — starts when this loop ends" : "→ Playing \"\(lp.name)\""
    }

    func stopBank() { host.engine.send(.stopBank) }

    func deleteBank(_ id: UUID) {
        stopBank()
        session.savedLoops.removeAll { $0.id == id }
        changed(program: false)
    }

    func setLoopKey(_ id: UUID, text: String) {
        guard let i = session.savedLoops.firstIndex(where: { $0.id == id }) else { return }
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { session.savedLoops[i].midiNote = nil }
        else if let n = MIDINote.number(t) {
            for j in session.savedLoops.indices where session.savedLoops[j].midiNote == n { session.savedLoops[j].midiNote = nil }
            session.savedLoops[i].midiNote = n
        }
        changed(program: false)
    }

    // MARK: Files

    static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    private func writeAndShare(_ data: Data, name: String) {
        let clean = name.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: "_")
        var url = Self.documents.appendingPathComponent(clean)
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = Self.documents.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"); n += 1
        }
        do {
            try data.write(to: url, options: .atomic)
            share = ShareItem(url: url)
            say("Saved to Files › Drum Rhing › \(url.lastPathComponent)")
        } catch {
            say("Couldn't save: \(error.localizedDescription)")
        }
    }

    enum ExportKind { case loop, pattern, mix }

    func export(_ kind: ExportKind) {
        guard hasLoop else { return }
        let snap = session.snapshot()
        busy = "Rendering…"
        Task.detached(priority: .userInitiated) {
            let buf: PCMBuffer?
            let name: String
            switch kind {
            case .loop: buf = Renderer.loopWAV(snap); name = "drum-rhing-loop.wav"
            case .pattern: buf = Renderer.patternWAV(snap); name = "drum-rhing-pattern.wav"
            case .mix: buf = Renderer.mixWAV(snap); name = "drum-rhing-mix.wav"
            }
            let data = buf.map(WAV.encode)
            await MainActor.run {
                self.busy = nil
                if let data { self.writeAndShare(data, name: name) }
            }
        }
    }

    func exportBank(_ id: UUID) {
        guard let lp = session.savedLoops.first(where: { $0.id == id }) else { return }
        writeAndShare(WAV.encode(lp.buffer), name: lp.name.replacingOccurrences(of: " ", with: "_") + ".wav")
    }

    func renderPerformance() {
        guard hasLoop else { return }
        let snap = session.snapshot()
        let secs = Double(perfSeconds)
        let bpm = Double(perfBPMText.trimmingCharacters(in: .whitespaces))
        let c = perfComplexity
        let target = max(40, min(260, bpm ?? session.bpm))
        busy = "Rendering performance…"
        progress = 0
        perfMessage = "Rendering \(perfSeconds)s at \(fmtBPM(target)) BPM…"
        Task.detached(priority: .userInitiated) {
            let buf = Renderer.performance(snap, seconds: secs, targetBPM: target, complexity: c) { p in
                Task { @MainActor in self.progress = p }
            }
            let data = buf.map(WAV.encode)
            await MainActor.run {
                self.busy = nil; self.progress = nil
                guard let data else { self.perfMessage = "Render failed."; return }
                let name = Renderer.performanceFileName(seconds: secs, bpm: target)
                self.perfMessage = "Rendered \(name)" + (c > 0 ? " · evolution \(Int(c * 100))%" : " · static")
                self.writeAndShare(data, name: name)
            }
        }
    }

    func saveProject() {
        let name = projectName.trimmingCharacters(in: .whitespaces)
        let snap = session.snapshot()
        busy = "Packing project…"
        Task.detached(priority: .userInitiated) {
            let result = Result { try ProjectFile.encode(snap, name: name) }
            await MainActor.run {
                self.busy = nil
                switch result {
                case .success(let data):
                    let fn = (name.isEmpty ? "drum-rhing-project" : name).replacingOccurrences(of: " ", with: "_") + ".drhing.json"
                    self.projectMessage = "Saved \(fn)"
                    self.writeAndShare(data, name: fn)
                case .failure(let e):
                    self.projectMessage = "Save failed: " + e.localizedDescription
                }
            }
        }
    }

    func loadProject(_ url: URL) {
        guard recMode == nil else { say("Finish recording before opening a project"); return }
        let access = url.startAccessingSecurityScopedResource()
        let data = try? Data(contentsOf: url)
        if access { url.stopAccessingSecurityScopedResource() }
        guard let data else { projectMessage = "Load failed: couldn't read the file."; return }
        busy = "Loading project…"
        let fileName = url.lastPathComponent
        Task.detached(priority: .userInitiated) {
            let fresh = DrumSession()
            let result = Result { try ProjectFile.decode(data, into: fresh, fileName: fileName) }
            await MainActor.run {
                self.busy = nil
                switch result {
                case .success:
                    self.stopEverything()
                    self.session = fresh
                    self.projectName = fresh.title
                    self.selectedClip = nil
                    self.addVoice = fresh.pat.voiceOrder.first ?? 0
                    self.changed(); self.pushProgram()
                    self.tab = .studio
                    self.projectMessage = "Project loaded."
                    self.say("Project loaded")
                case .failure(let e):
                    self.projectMessage = "Load failed: " + e.localizedDescription
                    self.say("Load failed: " + e.localizedDescription)
                }
            }
        }
    }

    // MARK: Voice commands

    func toggleVoice() {
        if voiceActive { speech.stop(); voiceActive = false; transcript = "Voice commands off" }
        else { voiceActive = true; speech.start() }
    }

    func handleVoice(_ text: String) {
        transcript = "“\(text)”"
        let cmd = VoiceCommand.parse(text)
        let s = session
        switch cmd {
        case .startOver: stopEverything(); s.resetAll(); changed(); transcript = "→ Starting over"
        case .deleteTake:
            if s.raw != nil || s.loop != nil { stopEverything(); s.deleteTake(); changed(); transcript = "→ Take deleted, ready to record again" }
            else { transcript = "Nothing to delete yet" }
        case .muteAll(let m):
            if s.pat.classified.isEmpty { transcript = "No pattern loaded yet" }
            else { s.setAllMuted(m); changed(); transcript = m ? "→ All hits muted" : "→ All hits unmuted" }
        case .setTimeSigAndRebuild(let sig):
            s.settings.beatsPerBar = sig; rebuildLoop(); transcript = "→ Time sig set to \(sig), rebuilding loop"
        case .rebuild: rebuildLoop(); transcript = "→ Rebuilding loop"
        case .recordPhrase:
            if recMode == nil && hasLoop { toggleRecord(.phrase); transcript = "→ Recording phrase — perform over the beat" }
            else { transcript = "Make a beat loop first, then record a phrase" }
        case .record: if recMode == nil { toggleRecord(.beat) }; transcript = "→ Recording"
        case .stopRecording: stopRecording(); transcript = "→ Stopped recording"
        case .pause: if isPlaying { pause() }; transcript = "→ Paused"
        case .stop: if recMode != nil { stopRecording() } else { stopEverything() }; transcript = "→ Stopped"
        case .lofi: s.mfx.applyLofi(); changed(); transcript = "→ Lo-fi: drive up, highs shaved, comp on"
        case let .fx(fx, change): transcript = s.mfx.apply(fx, change); changed()
        case .filter(let on): s.mfx.filter.on = on; changed(); transcript = on ? "→ filter on" : "→ filter off"
        case .tighten: s.pushUndo(); s.pat.quantize = 1; changed(); transcript = "→ Tightened (full lock)"
        case .loosen: s.pushUndo(); s.pat.quantize = max(0, s.pat.quantize - 0.25); changed(); transcript = "→ Loosened groove"
        case .swing(let more):
            s.pushUndo(); s.pat.swing = more ? min(1, s.pat.swing + 0.15) : max(0, s.pat.swing - 0.15); changed()
            transcript = more ? "→ More swing" : "→ Less swing"
        case .playMix: if hasLoop { playMix() }; transcript = "→ Playing mix"
        case .playPattern: if engineStatus.patternAnchor == nil { playPatternOnly() }; transcript = "→ Playing pattern"
        case .playPhrases: playPhrasesOnly(); transcript = "→ Playing phrase lane"
        case .playLoop: playLoopOnly(); transcript = "→ Playing loop"
        case .play: if hasLoop { playMix() }; transcript = "→ Playing"
        case .saveLoop: if hasLoop { saveToBank(); transcript = "→ Saving loop to bank" } else { transcript = "Nothing to save yet" }
        case .wider: s.mfx.width.on = true; s.mfx.width.amt = min(2, s.mfx.width.amt + 0.3); changed(); transcript = "→ Wider"
        case .humanize(let less):
            s.pushUndo(); s.pat.humanize = less ? max(0, s.pat.humanize - 0.25) : min(1, s.pat.humanize + 0.25); changed()
            transcript = "→ Humanize \(Int((s.pat.humanize * 100).rounded()))%"
        case .duck(let less):
            s.duckDepth = less ? max(0, s.duckDepth - 0.3) : min(1, s.duckDepth + 0.3); changed()
            transcript = "→ Duck \(Int((s.duckDepth * 100).rounded()))%"
        case .unknown(let t):
            transcript = "Didn't catch a command in: “\(t)” — try: play / stop / record / save loop / more reverb / lo-fi / tighten / more swing"
        }
    }

    // MARK: Inputs

    func selectInput(_ uid: String?) {
        selectedInputUID = uid
        host.setPreferredInput(uid: uid)
    }
}

func fmtBPM(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }
