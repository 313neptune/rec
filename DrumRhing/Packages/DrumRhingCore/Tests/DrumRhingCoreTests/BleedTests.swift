import XCTest
@testable import DrumRhingCore

final class BleedTests: XCTestCase {
    /// Simulated punch-in over the phone speaker: mic = (beat through speaker + room, delayed, slightly
    /// distorted) + the performer. The cleaner should remove most of the beat and keep the voice.
    func testRemovesSpeakerBleedAndKeepsVoice() throws {
        let sr = 48000.0
        let n = Int(sr * 6)
        let rnd = SeededRandom(seed: 11)
        // Reference: a drum-ish loop (decaying noise bursts + low thumps) every 1/8 s.
        var ref = [Float](repeating: 0, count: n + 20000)
        var t = 0
        var k = 0
        while t < ref.count {
            let len = 3000
            for i in 0..<len where t + i < ref.count {
                let env = exp(-Double(i) / (k % 4 == 0 ? 1200 : 300))
                let s = (k % 4 == 0 ? sin(Double(i) * 0.012) * 0.8 : (rnd.next() * 2 - 1) * 0.5) * env
                ref[t + i] += Float(s)
            }
            t += Int(sr / 8); k += 1
        }
        // Speaker+room response: short decaying random IR.
        var ir = [Double](repeating: 0, count: 900)
        for i in ir.indices { ir[i] = (rnd.next() * 2 - 1) * exp(-Double(i) / 150) * 0.6 }
        ir[0] = 0.5
        let delay = 4100   // ~85 ms: output + input latency
        var bleed = [Float](repeating: 0, count: n)
        for m in 0..<n {
            var acc = 0.0
            let base = m - delay
            for (i, h) in ir.enumerated() where base - i >= 0 && base - i < ref.count { acc += h * Double(ref[base - i]) }
            bleed[m] = Float(tanh(acc * 1.3) / 1.3)   // a little speaker nonlinearity
        }
        // Performer: a voice-like tone with vibrato from 2 s to 5 s.
        var voice = [Float](repeating: 0, count: n)
        for m in Int(2 * sr)..<Int(5 * sr) {
            let tt = Double(m) / sr
            voice[m] = Float(0.25 * sin(2 * .pi * (220 * tt + 3 * sin(2 * .pi * 5 * tt))) + 0.08 * sin(2 * .pi * 660 * tt))
        }
        let mic = (0..<n).map { bleed[$0] + voice[$0] + Float((rnd.next() * 2 - 1) * 0.001) }
        let micBuf = AudioBuffer(sampleRate: sr, channels: [mic])

        let r = BleedCanceller.clean(mic: micBuf, reference: ref)
        XCTAssertEqual(Double(r.lag), Double(delay), accuracy: 60)
        let out = r.buffer.channels[0]

        func energy(_ x: [Float], _ a: Double, _ b: Double) -> Double {
            var e = 0.0
            for i in Int(a * sr)..<Int(b * sr) { e += Double(x[i] * x[i]) }
            return e
        }
        // Beat-only stretch after convergence (5.2–6 s): how much bleed is left?
        let before = energy(mic, 5.2, 5.95), after = energy(out, 5.2, 5.95)
        let removedDB = 10 * log10(before / after)
        // Start of the take (0.2–1.8 s) is cleaned too, thanks to the second pass.
        let earlyDB = 10 * log10(energy(mic, 0.2, 1.8) / energy(out, 0.2, 1.8))
        // Voice stretch: output should still correlate strongly with the performer.
        var dot = 0.0, vv = 0.0, oo = 0.0
        for i in Int(2.5 * sr)..<Int(4.5 * sr) { dot += Double(out[i] * voice[i]); vv += Double(voice[i] * voice[i]); oo += Double(out[i] * out[i]) }
        let corr = dot / (vv * oo).squareRoot()
        let micCorr: Double = {
            var d2 = 0.0, m2 = 0.0
            for i in Int(2.5 * sr)..<Int(4.5 * sr) { d2 += Double(mic[i] * voice[i]); m2 += Double(mic[i] * mic[i]) }
            return d2 / (vv * m2).squareRoot()
        }()
        print(String(format: "BLEED: lag %d, removed %.1f dB late / %.1f dB early, voice corr %.3f (raw mic %.3f)", r.lag, removedDB, earlyDB, corr, micCorr))
        XCTAssertGreaterThan(removedDB, 15)
        XCTAssertGreaterThan(earlyDB, 10)
        XCTAssertGreaterThan(corr, 0.9)
        XCTAssertGreaterThan(corr, micCorr)
    }

    func testSilentReferenceLeavesTakeAlone() {
        let sr = 48000.0
        var mic = AudioBuffer(sampleRate: sr, channelCount: 1, frameCount: 48000)
        for i in 0..<48000 { mic.channels[0][i] = Float(sin(Double(i) * 0.05) * 0.3) }
        let r = BleedCanceller.clean(mic: mic, reference: [Float](repeating: 0, count: 48000))
        var diff = 0.0, e = 0.0
        for i in 2000..<46000 { let d = Double(r.buffer.channels[0][i] - mic.channels[0][i]); diff += d * d; e += Double(mic.channels[0][i] * mic.channels[0][i]) }
        XCTAssertLessThan(diff / e, 0.01)
    }

    func testEngineCapturesWhatItPlays() throws {
        let raw = try WAV.decode(Data(contentsOf: ParityTests.dir.appendingPathComponent("take.wav")))
        let s = DrumSession(random: SeededRandom(seed: 3))
        _ = s.processIncoming(raw, title: "t")
        let eng = PlaybackEngine(sampleRate: 48000, random: SeededRandom(seed: 1))
        eng.setProgram(s.engineProgram())
        eng.send(.playMix(offset: 0))
        let cap = eng.startCapture(seconds: 2)
        var l = [Float](repeating: 0, count: 480), r = l
        var played: [Float] = []
        for _ in 0..<50 {
            l.withUnsafeMutableBufferPointer { a in r.withUnsafeMutableBufferPointer { b in eng.render(frames: 480, left: a.baseAddress!, right: b.baseAddress!) } }
            for i in 0..<480 { played.append(0.5 * (l[i] + r[i])) }
        }
        let ref = cap.finish()
        XCTAssertEqual(ref.count, played.count)
        XCTAssertEqual(ref, played)
        XCTAssertGreaterThan(ref.map { abs($0) }.max() ?? 0, 0.01)
    }
}
