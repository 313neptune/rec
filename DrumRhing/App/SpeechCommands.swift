import AVFoundation
import Speech

/// Continuous on-device speech → short command phrases, sharing the app's microphone tap.
final class SpeechCommands {
    var onPhrase: ((String) -> Void)?
    var onState: ((String) -> Void)?

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private weak var host: AudioHost?
    private var active = false
    private var lastText = ""
    private var settle: DispatchWorkItem?
    private let requestLock = NSLock()

    init(host: AudioHost) { self.host = host }

    var isActive: Bool { active }

    func start() {
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async {
                guard status == .authorized else {
                    self.onState?("Speech recognition is off — allow it in Settings › Privacy › Speech Recognition.")
                    return
                }
                AudioHost.requestMicrophone { ok in
                    guard ok else { self.onState?("Mic permission blocked — allow microphone access for voice commands."); return }
                    guard let r = self.recognizer, r.isAvailable else { self.onState?("Voice commands aren't available right now."); return }
                    self.active = true
                    self.host?.addInputConsumer("speech") { [weak self] buf in
                        guard let self else { return }
                        self.requestLock.lock(); let req = self.request; self.requestLock.unlock()
                        req?.append(buf)
                    }
                    self.beginTask()
                    self.onState?("Listening")
                }
            }
        }
    }

    func stop() {
        active = false
        settle?.cancel()
        endTask()
        host?.removeInputConsumer("speech")
    }

    private func beginTask() {
        guard active, let recognizer else { return }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        requestLock.lock(); request = req; requestLock.unlock()
        lastText = ""
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, self.active else { return }
                if let result {
                    let text = result.bestTranscription.formattedString
                    if result.isFinal { self.deliver(text); return }
                    if text != self.lastText {
                        self.lastText = text
                        self.settle?.cancel()
                        let w = DispatchWorkItem { [weak self] in self?.deliver(text) }
                        self.settle = w
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: w)
                    }
                } else if error != nil {
                    // Recognition times out on silence; keep listening while armed.
                    self.restartTask()
                }
            }
        }
    }

    private func deliver(_ text: String) {
        settle?.cancel()
        let t = text.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty { onPhrase?(t) }
        restartTask()
    }

    private func restartTask() {
        endTask()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.beginTask() }
    }

    private func endTask() {
        requestLock.lock(); request?.endAudio(); request = nil; requestLock.unlock()
        task?.cancel(); task = nil
    }
}
