import XCTest
@testable import DrumRhingCore

final class PerformanceTests: XCTestCase {
    /// Real-time headroom of the live engine with every effect on (run with `-c release` for real numbers).
    func testRealtimeHeadroom() throws {
        let raw = try WAV.decode(Data(contentsOf: ParityTests.dir.appendingPathComponent("take.wav")))
        let s = DrumSession(random: SeededRandom(seed: 2))
        _ = s.processIncoming(raw, title: "bench")
        s.mfx.comp.on = true; s.mfx.filter.on = true; s.mfx.drive.on = true; s.mfx.delay.on = true
        s.mfx.reverb.on = true; s.mfx.reverb.size = 1; s.mfx.width.on = true; s.mfx.pan.on = true
        s.mfx.eq.gains = [3, 0, 0, 2, 0, 0, -2]
        let eng = PlaybackEngine(sampleRate: 44100, random: SeededRandom(seed: 1))
        eng.setProgram(s.engineProgram())
        eng.send(.playMix(offset: 0))
        var l = [Float](repeating: 0, count: 512), r = l
        let seconds = 10.0
        let blocks = Int(seconds * 44100 / 512)
        let t0 = Date()
        for _ in 0..<blocks {
            l.withUnsafeMutableBufferPointer { lb in r.withUnsafeMutableBufferPointer { rb in
                eng.render(frames: 512, left: lb.baseAddress!, right: rb.baseAddress!)
            } }
        }
        let el = Date().timeIntervalSince(t0)
        print(String(format: "REALTIME: %.1fs of audio in %.3fs (%.1f%% of one core)", seconds, el, el / seconds * 100))
    }
}
