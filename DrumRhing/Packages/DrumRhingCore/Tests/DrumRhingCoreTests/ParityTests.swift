import XCTest
@testable import DrumRhingCore

/// Compares the Swift port against Drum Rhing's original JavaScript, run in Node on the same take
/// (Fixtures/make-fixtures.js writes take.wav + expected.json).
final class ParityTests: XCTestCase {
    static let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
    var raw: AudioBuffer!
    var exp: [String: Any]!

    override func setUpWithError() throws {
        raw = try WAV.decode(Data(contentsOf: Self.dir.appendingPathComponent("take.wav")))
        exp = try JSONSerialization.jsonObject(with: Data(contentsOf: Self.dir.appendingPathComponent("expected.json"))) as? [String: Any]
    }

    func d(_ k: String) -> Double { (exp[k] as! NSNumber).doubleValue }
    func arr(_ k: String) -> [Double] { (exp[k] as! [Any]).map { ($0 as! NSNumber).doubleValue } }
    func pairs(_ k: String) -> [[Double]] { (exp[k] as! [Any]).map { ($0 as! [Any]).map { ($0 as! NSNumber).doubleValue } } }

    func testOnsetsMatch() {
        let ons = Analysis.detectOnsets(raw, k: 1.5)
        let e = pairs("onsets15")
        XCTAssertEqual(ons.count, e.count)
        for (o, x) in zip(ons, e) {
            XCTAssertEqual(o.frame, Int(x[0]))
            XCTAssertEqual(o.time, x[1], accuracy: 1e-9)
            XCTAssertEqual(o.energy, x[2], accuracy: 1e-6)
        }
    }

    func testFullPipelineMatches() throws {
        let best = Analysis.autoDetectBest(raw)
        XCTAssertEqual(best.k, d("bestK"))
        XCTAssertEqual(best.onsets.count, pairs("bestOnsets").count)
        XCTAssertEqual(best.tempo.bpm, d("bpm"), accuracy: 1e-9)
        XCTAssertEqual(best.tempo.confidence, d("conf"), accuracy: 1e-6)
        XCTAssertEqual(best.tempo.phase, d("phase"))
        let db = Analysis.findDownbeat(best.onsets, bpm: best.tempo.bpm, phase: best.tempo.phase)
        XCTAssertEqual(db, Int(d("downbeat")))
        let bars = Analysis.autoDetectBars(raw, onsets: best.onsets, bpm: best.tempo.bpm, downbeatIdx: db, beatsPerBar: 4)
        XCTAssertEqual(bars, Int(d("bars")))

        let lr = try LoopBuilder.createLoop(raw: raw, onsets: best.onsets, bpm: best.tempo.bpm, bars: bars, beatsPerBar: 4, anchorIdx: db)
        XCTAssertEqual(lr.buffer.frameCount, Int(d("loopLen")))
        XCTAssertEqual(lr.loopDuration, d("loopDur"), accuracy: 1e-12)
        XCTAssertEqual(lr.onsets.map { $0.time }.count, arr("loopOnsets").count)
        for (a, b) in zip(lr.onsets.map { $0.time }, arr("loopOnsets")) { XCTAssertEqual(a, b, accuracy: 1e-12) }
        let probes = [0, 10, 1000, 5000, 20000, lr.buffer.frameCount - 5]
        for (i, e) in zip(probes, pairs("loopProbe")) {
            XCTAssertEqual(Double(lr.buffer.channels[0][i]), e[0], accuracy: 1e-6)
            XCTAssertEqual(Double(lr.buffer.channels[1][i]), e[1], accuracy: 1e-6)
        }

        let dur = lr.loopDuration, steps = bars * 16
        var inner = lr.onsets.map { $0.time }.filter { $0 > 0.012 && $0 < dur - 0.012 }.sorted()
        inner = inner.enumerated().filter { i, t in i == 0 || t - inner[i - 1] > 0.006 }.map { $0.1 }
        let targets = Groove.computeWarpTargets(inner, loopDur: dur, steps: steps, tight: 0.9, swingPct: 58)
        XCTAssertEqual(targets.count, arr("targets").count)
        for (a, b) in zip(targets, arr("targets")) { XCTAssertEqual(a, b, accuracy: 1e-12) }
        let warped = Groove.warpBuffer(lr.buffer, srcTimes: inner, dstTimes: targets, loopDur: dur)
        let wp = [3, 777, 4321, 12345, 30000, warped.frameCount - 10]
        for (i, e) in zip(wp, pairs("warpProbe")) {
            XCTAssertEqual(Double(warped.channels[0][i]), e[0], accuracy: 1e-6)
            XCTAssertEqual(Double(warped.channels[1][i]), e[1], accuracy: 1e-6)
        }
        let xs = [0] + inner + [dur], ys = [0] + targets + [dur]
        var wOns = lr.onsets
        for i in wOns.indices { wOns[i].time = max(0, min(dur - 0.001, Groove.pwlMap(wOns[i].time, xs, ys))) }
        for (a, b) in zip(wOns.map { $0.time }, arr("warpedOnsets")) { XCTAssertEqual(a, b, accuracy: 1e-12) }

        XCTAssertEqual(Classifier.classify(warped, onsets: wOns, voices: 3), arr("labels3").map { Int($0) })
        let labels2 = Classifier.classify(warped, onsets: wOns, voices: 2)
        XCTAssertEqual(labels2, arr("labels2").map { Int($0) })

        let q = [0.01, 0.13, 0.29, 0.47, 1.11].map { Groove.quantT($0, strength: 0.8, grid: steps, loopDur: dur, swing: 0.4) }
        for (a, b) in zip(q, arr("quant")) { XCTAssertEqual(a, b, accuracy: 1e-12) }

        let hits = wOns.enumerated().map { i, o in Hit(time: o.time, energy: o.energy, voice: labels2[i]) }
        let nat = Classifier.extractNatural(warped, voiceHits: hits.filter { $0.voice == 1 }, allOnsets: wOns.sorted { $0.time < $1.time })!
        let en = exp["natural"] as! [String: Any]
        XCTAssertEqual(nat.meta.startSec, (en["startSec"] as! NSNumber).doubleValue, accuracy: 1e-12)
        XCTAssertEqual(nat.meta.baseLen, (en["baseLen"] as! NSNumber).doubleValue, accuracy: 1e-12)
        XCTAssertEqual(nat.meta.maxLen, (en["maxLen"] as! NSNumber).doubleValue, accuracy: 1e-12)
        XCTAssertEqual(nat.buffer.frameCount, (en["len"] as! NSNumber).intValue)
        for (i, e) in zip([5, 100, 1000], (en["probe"] as! [Any]).map { ($0 as! NSNumber).doubleValue }) {
            XCTAssertEqual(Double(nat.buffer.channels[0][i]), e, accuracy: 1e-6)
        }
    }
}
