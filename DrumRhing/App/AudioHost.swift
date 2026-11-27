import AVFoundation
import DrumRhingCore

/// Drum Rhing's planar audio buffer (CoreAudio also has a type named AudioBuffer).
typealias PCMBuffer = DrumRhingCore.AudioBuffer

/// Owns AVAudioEngine: a source node that pulls from `PlaybackEngine`, plus an input tap used for
/// recording takes/phrases and for voice commands.
final class AudioHost {
    private(set) var engine: PlaybackEngine
    /// Created only after the session is play-and-record: an engine built earlier keeps a
    /// zero-channel microphone input for its whole life.
    private var avEngine: AVAudioEngine
    private var sourceNode: AVAudioSourceNode?
    private var tapInstalled = false
    private var inputConsumers: [String: (AVAudioPCMBuffer) -> Void] = [:]
    private let consumerLock = NSLock()

    /// Called on the main queue when the hardware sample rate changed and a fresh engine was created.
    var onEngineReplaced: (() -> Void)?

    /// Why the last attempt to open the mic failed (shown to the user).
    private(set) var lastInputProblem: String?

    init() {
        Self.configureSession()
        avEngine = AVAudioEngine()
        let rate = AVAudioSession.sharedInstance().sampleRate
        engine = PlaybackEngine(sampleRate: rate > 0 ? rate : 48000)
        attachSource()
        start()
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
            self?.restart()
        }
        nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] note in
            guard let self, (note.object as AnyObject?) === self.avEngine else { return }
            self.restart()
        }
        nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            Self.configureSession()
            self?.restart()
        }
    }

    static func configureSession() {
        let s = AVAudioSession.sharedInstance()
        do {
            try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP, .allowAirPlay])
            try s.setPreferredIOBufferDuration(0.006)
            try s.setActive(true)
        } catch {
            NSLog("DrumRhing: audio session error \(error)")
        }
    }

    private func attachSource() {
        let rate = engine.sampleRate
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else { return }
        let eng = engine
        let node = AVAudioSourceNode(format: format) { _, _, frameCount, abl -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(abl)
            guard buffers.count >= 2,
                  let l = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let r = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            eng.render(frames: Int(frameCount), left: l, right: r)
            return noErr
        }
        avEngine.attach(node)
        avEngine.connect(node, to: avEngine.mainMixerNode, format: format)
        sourceNode = node
    }

    func start() {
        guard !avEngine.isRunning else { return }
        avEngine.prepare()
        do { try avEngine.start() } catch { NSLog("DrumRhing: engine start failed \(error)") }
    }

    /// Bring audio back after an interruption, route change or reset.
    func restart() {
        Self.configureSession()
        let rate = AVAudioSession.sharedInstance().sampleRate
        if rate > 0 && abs(rate - engine.sampleRate) > 1 {
            avEngine.stop()
            if let n = sourceNode { avEngine.detach(n) }
            engine = PlaybackEngine(sampleRate: rate)
            attachSource()
            if tapInstalled {
                avEngine.inputNode.removeTap(onBus: 0)
                tapInstalled = false
                installTapIfNeeded()
            }
            start()
            onEngineReplaced?()
            return
        }
        if !avEngine.isRunning { start() }
    }

    // MARK: Input

    static func requestMicrophone(_ done: @escaping (Bool) -> Void) {
        AVAudioSession.sharedInstance().requestRecordPermission { ok in DispatchQueue.main.async { done(ok) } }
    }

    var inputSampleRate: Double {
        let r = AVAudioSession.sharedInstance().sampleRate
        return r > 0 ? r : 48000
    }

    /// Registers a consumer of microphone buffers (called on the audio input thread).
    @discardableResult
    func addInputConsumer(_ key: String, _ f: @escaping (AVAudioPCMBuffer) -> Void) -> Bool {
        consumerLock.lock(); inputConsumers[key] = f; consumerLock.unlock()
        if installTapIfNeeded() { return true }
        consumerLock.lock(); inputConsumers[key] = nil; consumerLock.unlock()
        return false
    }

    func removeInputConsumer(_ key: String) {
        consumerLock.lock(); inputConsumers[key] = nil; let empty = inputConsumers.isEmpty; consumerLock.unlock()
        if empty && tapInstalled {
            avEngine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
    }

    /// Attaches the microphone tap. Uses the bus's own format (format: nil) so it always matches the
    /// live hardware, and never installs a second tap — both are fatal exceptions in AVAudioEngine.
    /// Throws away the AVAudioEngine and builds a fresh one on the current (play-and-record) session.
    private func rebuildAVEngine() {
        avEngine.stop()
        if tapInstalled { avEngine.inputNode.removeTap(onBus: 0); tapInstalled = false }
        if let n = sourceNode { avEngine.detach(n); sourceNode = nil }
        Self.configureSession()
        avEngine = AVAudioEngine()
        echoCancel = false
        let rate = AVAudioSession.sharedInstance().sampleRate
        if rate > 0 && abs(rate - engine.sampleRate) > 1 {
            engine = PlaybackEngine(sampleRate: rate)
            DispatchQueue.main.async { self.onEngineReplaced?() }
        }
        attachSource()
    }

    /// Attaches the microphone tap. Uses the bus's own format (format: nil) so it always matches the
    /// live hardware, and never installs a second tap — both are fatal exceptions in AVAudioEngine.
    @discardableResult
    private func installTapIfNeeded() -> Bool {
        guard !tapInstalled else { return true }
        lastInputProblem = nil
        let session = AVAudioSession.sharedInstance()
        if session.category != .playAndRecord { Self.configureSession() }
        guard session.isInputAvailable else {
            lastInputProblem = "iOS reports no microphone input right now."
            return false
        }
        var hw = avEngine.inputNode.inputFormat(forBus: 0)
        if hw.channelCount == 0 || hw.sampleRate == 0 {
            // The engine was wired before input existed (e.g. before permission was granted): rebuild it.
            rebuildAVEngine()
            hw = avEngine.inputNode.inputFormat(forBus: 0)
        }
        guard hw.channelCount > 0, hw.sampleRate > 0 else {
            lastInputProblem = "The microphone reported \(hw.channelCount) channels at \(Int(hw.sampleRate)) Hz (route: \(currentInputName))."
            start()
            return false
        }
        avEngine.stop()
        let input = avEngine.inputNode
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: nil) { [weak self] buf, _ in
            guard let self else { return }
            self.consumerLock.lock(); let cs = Array(self.inputConsumers.values); self.consumerLock.unlock()
            for c in cs { c(buf) }
        }
        tapInstalled = true
        start()
        if !avEngine.isRunning {
            input.removeTap(onBus: 0)
            tapInstalled = false
            lastInputProblem = "The audio engine wouldn't start with the microphone on."
            start()
            return false
        }
        return true
    }

    // MARK: Echo cancellation (punch-in over the speaker)

    private var echoCancel = false

    /// True when playback comes out of the phone itself, so the mic will hear the beat.
    var outputIsBuiltIn: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains {
            $0.portType == .builtInSpeaker || $0.portType == .builtInReceiver
        }
    }

    /// Seconds between rendering a sample and hearing it, plus hearing a sound and it reaching our tap.
    var roundTripLatency: Double {
        let s = AVAudioSession.sharedInstance()
        return s.inputLatency + s.outputLatency + s.ioBufferDuration
    }

    /// Voice-processing I/O removes the app's own playback from the microphone signal, so a phrase
    /// punched in over the speaker captures the performer, not the loop bleeding back in.
    func setEchoCancellation(_ on: Bool) {
        guard on != echoCancel else { return }
        let hadTap = tapInstalled
        avEngine.stop()
        if tapInstalled { avEngine.inputNode.removeTap(onBus: 0); tapInstalled = false }
        do {
            try avEngine.inputNode.setVoiceProcessingEnabled(on)
            echoCancel = on
            if on {
                avEngine.inputNode.isVoiceProcessingAGCEnabled = false
                if #available(iOS 17.0, *) {
                    avEngine.inputNode.voiceProcessingOtherAudioDuckingConfiguration =
                        AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
                }
            }
        } catch {
            NSLog("DrumRhing: voice processing \(on ? "on" : "off") failed: \(error)")
        }
        if hadTap { installTapIfNeeded() } else { start() }
    }

    // MARK: Devices

    var availableInputs: [AVAudioSessionPortDescription] { AVAudioSession.sharedInstance().availableInputs ?? [] }

    func setPreferredInput(uid: String?) {
        let s = AVAudioSession.sharedInstance()
        let port = availableInputs.first { $0.uid == uid }
        try? s.setPreferredInput(port)
    }

    var currentInputName: String { AVAudioSession.sharedInstance().currentRoute.inputs.first?.portName ?? "None" }
    var currentOutputName: String { AVAudioSession.sharedInstance().currentRoute.outputs.first?.portName ?? "Speaker" }
}

/// Accumulates mic audio for a take (thread-safe), with a peak meter.
final class TakeRecorder {
    private let lock = NSLock()
    private var chunks: [[[Float]]] = []
    private(set) var sampleRate: Double = 48000
    private var peak: Float = 0

    private var started = false
    private var startPos: Double?

    func reset(sampleRate: Double) {
        lock.lock(); chunks = []; self.sampleRate = sampleRate; peak = 0; started = false; startPos = nil; lock.unlock()
    }

    /// Runs `f` once, for the first buffer of the take, and remembers its result.
    func markStart(_ f: () -> Double?) {
        lock.lock(); defer { lock.unlock() }
        guard !started else { return }
        started = true
        startPos = f()
    }

    /// Loop position (s) of the take's first sample, when the beat was playing.
    var startPosition: Double? { lock.lock(); defer { lock.unlock() }; return startPos }

    func append(_ buf: AVAudioPCMBuffer) {
        guard let data = buf.floatChannelData else { return }
        let n = Int(buf.frameLength), nc = min(2, Int(buf.format.channelCount))
        var block: [[Float]] = []
        var p: Float = 0
        for c in 0..<nc {
            let arr = Array(UnsafeBufferPointer(start: data[c], count: n))
            var i = 0
            while i < n { p = max(p, abs(arr[i])); i += 4 }
            block.append(arr)
        }
        lock.lock(); chunks.append(block); peak = max(peak, p); sampleRate = buf.format.sampleRate; lock.unlock()
    }

    /// Peak since the last call (for the level meter).
    func takePeak() -> Float { lock.lock(); defer { peak = 0; lock.unlock() }; return peak }

    var seconds: Double {
        lock.lock(); defer { lock.unlock() }
        return Double(chunks.reduce(0) { $0 + ($1.first?.count ?? 0) }) / sampleRate
    }

    func finish() -> PCMBuffer? {
        lock.lock(); let blocks = chunks; chunks = []; lock.unlock()
        guard let first = blocks.first, !first.isEmpty else { return nil }
        let nc = first.count
        var chans = [[Float]](repeating: [], count: nc)
        for b in blocks { for c in 0..<nc { chans[c].append(contentsOf: c < b.count ? b[c] : b[0]) } }
        guard (chans.first?.count ?? 0) > 0 else { return nil }
        return PCMBuffer(sampleRate: sampleRate, channels: chans)
    }
}

enum AudioImport {
    enum ImportError: LocalizedError {
        case tooBig, tooLong, tooShort, unreadable
        var errorDescription: String? {
            switch self {
            case .tooBig: return "Choose a clip under 40 MB."
            case .tooLong: return "Choose a clip of 20 seconds or less."
            case .tooShort: return "The clip is too short."
            case .unreadable: return "That file couldn't be read as audio."
            }
        }
    }

    /// Decodes any audio file iOS understands (WAV, AIFF, MP3, M4A…) to at most two channels.
    static func load(_ url: URL, maxSeconds: Double = 20) throws -> PCMBuffer {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size > 40 * 1024 * 1024 { throw ImportError.tooBig }
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let frames = AVAudioFrameCount(file.length)
        let dur = Double(file.length) / format.sampleRate
        if dur > maxSeconds + 0.01 { throw ImportError.tooLong }
        if dur < 0.1 { throw ImportError.tooShort }
        guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { throw ImportError.unreadable }
        try file.read(into: pcm)
        guard let data = pcm.floatChannelData else { throw ImportError.unreadable }
        let n = Int(pcm.frameLength)
        let chans = (0..<Int(format.channelCount)).map { Array(UnsafeBufferPointer(start: data[$0], count: n)) }
        let buf = PCMBuffer(sampleRate: format.sampleRate, channels: chans)
        return buf.channelCount > 2 ? buf.toStereo() : buf
    }
}
