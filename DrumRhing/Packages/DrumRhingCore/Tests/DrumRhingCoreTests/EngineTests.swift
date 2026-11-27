import XCTest
@testable import DrumRhingCore

final class EngineTests: XCTestCase {
    func makeSession() throws -> DrumSession {
        let raw = try WAV.decode(Data(contentsOf: ParityTests.dir.appendingPathComponent("take.wav")))
        let s = DrumSession(random: SeededRandom(seed: 7))
        guard case .built = s.processIncoming(raw, title: "Test take") else { XCTFail("no loop"); return s }
        return s
    }

    func rms(_ b: AudioBuffer) -> Double {
        var e = 0.0
        for ch in b.channels { for x in ch { e += Double(x) * Double(x) } }
        return (e / Double(max(1, b.frameCount * b.channelCount))).squareRoot()
    }

    func testSessionBuildsLoopAndPattern() throws {
        let s = try makeSession()
        let lp = try XCTUnwrap(s.loop)
        XCTAssertGreaterThan(lp.loopDuration, 0.5)
        XCTAssertEqual(s.pat.voiceOrder, [0, 1])
        XCTAssertFalse(s.pat.classified.isEmpty)
        XCTAssertNotNil(s.pat.naturalSamples[0])
        XCTAssertEqual(s.pat.grid, s.settings.bars * 4 * 4)
        XCTAssertTrue(s.pat.classified.allSatisfy { $0.hid != nil })
    }

    func testExportsAreAudibleAndClean() throws {
        let s = try makeSession()
        for b in [Renderer.loopWAV(s), Renderer.patternWAV(s), Renderer.mixWAV(s)] {
            let buf = try XCTUnwrap(b)
            XCTAssertEqual(buf.channelCount, 2)
            XCTAssertGreaterThan(rms(buf), 0.005)
            XCTAssertTrue(buf.channels.allSatisfy { $0.allSatisfy { $0.isFinite && abs($0) <= 1.5 } })
        }
    }

    func testAllEffectsStayStable() throws {
        let s = try makeSession()
        var m = MasterFXSettings()
        m.eq.gains = [6, -3, 2, 0, 4, -6, 8]
        m.comp.on = true; m.filter.on = true; m.filter.type = .bandpass; m.filter.freq = 1200
        m.drive.on = true; m.delay.on = true; m.delay.fb = 0.85; m.reverb.on = true; m.reverb.size = 1
        m.width.on = true; m.width.amt = 2; m.pan.on = true
        s.mfx = m
        let b = try XCTUnwrap(Renderer.mixWAV(s))
        let peak = b.channels.map { $0.map { abs($0) }.max() ?? 0 }.max() ?? 0
        print("FX stress peak", peak, "nonfinite", b.channels[0].filter { !$0.isFinite }.count)
        XCTAssertTrue(b.channels.allSatisfy { $0.allSatisfy { $0.isFinite && abs($0) < 2 } })
        XCTAssertGreaterThan(rms(b), 0.005)
    }

    func testRealtimeEngineMatchesOfflineLoop() throws {
        let s = try makeSession()
        let eng = PlaybackEngine(sampleRate: 44100, random: SeededRandom(seed: 1))
        eng.setProgram(s.engineProgram())
        eng.send(.playLoop(offset: 0))
        var l = [Float](repeating: 0, count: 512), r = l
        var energy = 0.0
        for _ in 0..<200 {
            l.withUnsafeMutableBufferPointer { lb in r.withUnsafeMutableBufferPointer { rb in
                eng.render(frames: 512, left: lb.baseAddress!, right: rb.baseAddress!)
            } }
            for x in l { energy += Double(x * x) }
        }
        XCTAssertGreaterThan(energy, 1)
        let st = eng.status
        XCTAssertNotNil(st.loopAnchor)
        XCTAssertNotNil(st.phase)
        eng.send(.stopAll)
        l.withUnsafeMutableBufferPointer { lb in r.withUnsafeMutableBufferPointer { rb in
            eng.render(frames: 512, left: lb.baseAddress!, right: rb.baseAddress!)
        } }
        XCTAssertFalse(eng.status.anythingPlaying)
    }

    func testPatternSchedulingHitsEveryCycle() throws {
        let s = try makeSession()
        s.settings.loopLevel = 0
        let eng = PlaybackEngine(sampleRate: 44100, random: SeededRandom(seed: 1))
        eng.setProgram(s.engineProgram())
        eng.send(.playPattern(offset: 0))
        let loopFrames = Int(s.loop!.loopDuration * 44100)
        var l = [Float](repeating: 0, count: 256), r = l
        var perCycle = [Double](repeating: 0, count: 3)
        var f = 0
        while f < loopFrames * 3 {
            l.withUnsafeMutableBufferPointer { lb in r.withUnsafeMutableBufferPointer { rb in
                eng.render(frames: 256, left: lb.baseAddress!, right: rb.baseAddress!)
            } }
            let c = min(2, max(0, f - 1764) / loopFrames)
            for x in l { perCycle[c] += Double(x * x) }
            f += 256
        }
        XCTAssertTrue(perCycle.allSatisfy { $0 > 0.5 }, "\(perCycle)")
        XCTAssertEqual(perCycle[1], perCycle[2], accuracy: perCycle[1] * 0.2)
    }

    func testStepEditsFillsAndUndo() throws {
        let s = try makeSession()
        let before = s.pat.classified.count
        let was = s.cellIsOn(voice: 0, step: 1)
        let now = s.editStep(voice: 0, step: 1)
        XCTAssertNotEqual(was, now)
        XCTAssertTrue(s.undo())
        XCTAssertEqual(s.pat.classified.count, before)
        XCTAssertNotNil(s.writeFill(narrow: false))
        XCTAssertTrue(s.hasFill)
        s.returnFill()
        XCTAssertFalse(s.hasFill)
        s.duplicateVoice(0)
        XCTAssertEqual(s.pat.voiceOrder.count, 3)
        XCTAssertTrue(s.removeVoice(2))
        XCTAssertEqual(s.pat.voiceOrder.count, 2)
    }

    /// Regression: undo after a groove/feel/grid change used to restore hits placed against the old warp
    /// while the loop audio stayed in the new warp, so every hit sliced the wrong audio.
    func testUndoRestoresLoopAndPatternTogether() throws {
        let s = try makeSession()
        let loop0 = try XCTUnwrap(s.loop), pat0 = s.pat
        let firstOrganic = try XCTUnwrap(pat0.classified.first { !$0.synthetic })
        let slice0 = try XCTUnwrap(s.hitSample(firstOrganic))

        s.editStep(voice: 0, step: 3)
        let loop1 = try XCTUnwrap(s.loop), pat1 = s.pat
        s.setFeel(tightness: 0.2, groovePct: 66)
        XCTAssertNotEqual(s.loop?.buffer, loop1.buffer)
        s.setSubdivision(3)

        XCTAssertTrue(s.undo())   // grid
        XCTAssertTrue(s.undo())   // feel
        XCTAssertEqual(s.loop?.buffer, loop1.buffer)
        XCTAssertEqual(s.pat, pat1)
        XCTAssertEqual(s.settings.groovePct, 50)
        XCTAssertTrue(s.undo())   // step edit
        XCTAssertEqual(s.loop?.buffer, loop0.buffer)
        XCTAssertEqual(s.pat, pat0)
        // Each hit slices the same audio it did before any edits.
        let hit = try XCTUnwrap(s.pat.classified.first { $0.hid == firstOrganic.hid })
        XCTAssertEqual(s.hitSample(hit), slice0)

        // And redo walks forward consistently.
        XCTAssertTrue(s.redo()); XCTAssertTrue(s.redo())
        XCTAssertEqual(s.settings.groovePct, 66)
        XCTAssertNotEqual(s.loop?.buffer, loop1.buffer)
        XCTAssertEqual(s.engineProgram().loop, s.loop?.buffer)
    }

    /// Regression: the second "Add a fill" crashed (exclusivity violation while clearing old fills).
    func testRepeatedFillsDoNotCrash() throws {
        let s = try makeSession()
        for page in [0, 1, 0, 3] {
            s.page = page
            XCTAssertNotNil(s.writeFill(narrow: true))
            XCTAssertNotNil(s.writeFill(narrow: false))
        }
        XCTAssertTrue(s.hasFill)
        s.returnFill()
        XCTAssertFalse(s.hasFill)
    }

    /// Regression: swing only nudged odd 16ths, so beats on 8ths didn't swing at all.
    func testSwingMovesEighthNoteBeats() {
        let s = DrumSession()
        s.loadStarter(bpm: 100)
        XCTAssertTrue(s.removeVoice(3))           // drop the rim (the only part on odd 16ths)
        XCTAssertEqual(s.swingPairSteps, 2)
        let dur = s.loop!.loopDuration, gs = dur / 16
        func times() -> [Double] { s.engineProgram().pattern.map { $0.t }.sorted() }
        let straight = times()
        s.pat.swing = 1
        let swung = times()
        XCTAssertNotEqual(straight, swung)
        // The off-beat 8th (step 2) moves late by a third of an 8th; the downbeat stays put.
        XCTAssertTrue(swung.contains { abs($0 - (2 * gs + 2 * gs * 0.33)) < 1e-9 })
        XCTAssertTrue(swung.contains { abs($0) < 1e-9 })
        // A beat that uses odd 16ths keeps classic 16th swing.
        let t = DrumSession()
        t.loadStarter(bpm: 100)
        XCTAssertEqual(t.swingPairSteps, 1)
    }

    /// A phrase longer than the loop is trimmed to one loop so it can't pile up on itself every cycle.
    func testLongPhraseIsTrimmedToLoop() throws {
        let s = try makeSession()
        let dur = s.loop!.loopDuration
        var long = AudioBuffer(sampleRate: 44100, channelCount: 1, frameCount: Int((dur * 3) * 44100))
        for i in long.channels[0].indices { long.channels[0][i] = Float(sin(Double(i) * 0.03) * 0.4) }
        _ = s.addRecordedPhrase(long, startPos: 0.1)
        let id = s.phrase.phraseOrder[0]
        XCTAssertLessThanOrEqual(s.phraseRegionLen(id), dur + 0.01)
        // Short phrases are left alone.
        var short = AudioBuffer(sampleRate: 44100, channelCount: 1, frameCount: 22050)
        for i in short.channels[0].indices { short.channels[0][i] = 0.3 }
        _ = s.addRecordedPhrase(short, startPos: 0)
        XCTAssertEqual(s.phrase.params[s.phrase.phraseOrder[1]]?.dec, 1)
    }

    func testRansomNoteRebuildsHits() throws {
        let s = try makeSession()
        XCTAssertGreaterThanOrEqual(s.ransomDonorRegions(), 2)
        let o = try XCTUnwrap(s.pat.classified.first { !$0.synthetic })
        let plain = try XCTUnwrap(s.hitSample(o))
        s.pat.ransomNote = true
        let ransomed = try XCTUnwrap(s.hitSample(o))
        XCTAssertEqual(plain.frameCount, ransomed.frameCount)
        XCTAssertNotEqual(plain.channels[0], ransomed.channels[0])
        XCTAssertGreaterThan(rms(ransomed), 0.001)
    }

    func testFeelRemapKeepsHitsInsideLoop() throws {
        let s = try makeSession()
        s.setFeel(tightness: 0.3, groovePct: 66)
        let dur = s.loop!.loopDuration
        XCTAssertTrue(s.pat.classified.allSatisfy { $0.time >= 0 && $0.time < dur })
        s.setSubdivision(3)
        XCTAssertEqual(s.pat.grid, s.settings.bars * 4 * 3)
    }

    func testPhrasePunchAndDuck() throws {
        let s = try makeSession()
        var tone = AudioBuffer(sampleRate: 44100, channelCount: 1, frameCount: 44100)
        for i in 10000..<30000 { tone.channels[0][i] = Float(sin(Double(i) * 0.05) * 0.5) }
        let idx = s.addRecordedPhrase(tone, startPos: 0.25)
        XCTAssertEqual(idx, 0)
        XCTAssertEqual(s.phrase.phraseOrder.count, 1)
        s.duckDepth = 0.8
        XCTAssertNotNil(Renderer.mixWAV(s))
        XCTAssertEqual(s.engineProgram().phrases.count, 1)
    }

    func testPerformanceRender() throws {
        let s = try makeSession()
        let b = try XCTUnwrap(Renderer.performance(s, seconds: 6, targetBPM: s.bpm * 0.8, complexity: 0.6))
        XCTAssertEqual(b.frameCount, 6 * 44100)
        XCTAssertGreaterThan(rms(b), 0.005)
        XCTAssertEqual(Renderer.performanceFileName(seconds: 90, bpm: 101.6), "drum-rhing-1m30s-102bpm.wav")
    }

    func testProjectRoundTrip() throws {
        let s = try makeSession()
        s.mfx.reverb.on = true
        s.pat.swing = 0.3
        s.savedLoops.append(SavedLoop(name: "A", buffer: Renderer.mixWAV(s)!, midiNote: 60))
        s.keyboard.transportKeys[62] = .playmix
        _ = s.addRecordedPhrase(AudioBuffer(sampleRate: 44100, channels: [[Float](repeating: 0.2, count: 4000)]), startPos: 0.1)
        let data = try ProjectFile.encode(s, name: "My Project")
        let t = DrumSession()
        try ProjectFile.decode(data, into: t, fileName: "x.drhing.json")
        XCTAssertEqual(t.title, "My Project")
        XCTAssertEqual(t.pat.classified.count, s.pat.classified.count)
        XCTAssertEqual(t.pat.voiceOrder, s.pat.voiceOrder)
        XCTAssertEqual(t.pat.swing, 0.3)
        XCTAssertTrue(t.mfx.reverb.on)
        XCTAssertEqual(t.loop?.buffer.frameCount, s.loop?.buffer.frameCount)
        XCTAssertEqual(t.savedLoops.first?.midiNote, 60)
        XCTAssertEqual(t.keyboard.transportKeys[62], .playmix)
        XCTAssertEqual(t.phrase.phraseOrder.count, 1)
        XCTAssertEqual(t.settings.bars, s.settings.bars)
        XCTAssertNotNil(Renderer.mixWAV(t))
    }

    func testLoadsWebStyleProject() throws {
        // Numbers saved as strings, the way the web version stores <select> values.
        let json = """
        {"version":1,"bpm":100,"bars":"1","timeSig":"4","targetBpm":"100","bpmMode":"assist","sens":"1.5","grid":"4","numVoices":"2",
         "origLevel":"0.8","patLevel":"1","onsets":[],"mfx":{"eq":{"on":true,"gains":[0,0,0,0,0,0,0]}},
         "pat":{"voiceOrder":[0],"classified":[{"time":0.1,"energy":0.5,"voice":0,"muted":false}],"params":{"0":{"atk":0,"dec":1,"drive":0,"lvl":1,"pitch":2,"reverse":1,"pan":0}},"grid":16},
         "rawWav":null,"loopWav":null}
        """
        let s = DrumSession()
        try ProjectFile.decode(Data(json.utf8), into: s, fileName: "Groove.drhing.json")
        XCTAssertEqual(s.title, "Groove")
        XCTAssertEqual(s.settings.loopLevel, 0.8)
        XCTAssertEqual(s.pat.params[0]?.pitch, 2)
        XCTAssertEqual(s.pat.params[0]?.reverse, true)
        XCTAssertThrowsError(try ProjectFile.decode(Data("{\"version\":2}".utf8), into: s, fileName: "x"))
    }

    func testWAVRoundTrip() throws {
        var b = AudioBuffer(sampleRate: 48000, channelCount: 2, frameCount: 100)
        for i in 0..<100 { b.channels[0][i] = Float(i) / 100; b.channels[1][i] = -Float(i) / 100 }
        let d = WAV.encode(b)
        XCTAssertEqual(d.count, 44 + 400)
        let back = try WAV.decode(d)
        XCTAssertEqual(back.sampleRate, 48000)
        XCTAssertEqual(back.channels[0][50], 0.5, accuracy: 1e-4)
        XCTAssertEqual(back.channels[1][99], -0.99, accuracy: 1e-4)
    }

    func testStarterGroove() {
        let s = DrumSession()
        s.loadStarter(bpm: 96)
        XCTAssertTrue(s.starter)
        XCTAssertEqual(s.pat.voiceOrder.count, 4)
        XCTAssertEqual(s.pat.grid, 16)
        XCTAssertTrue(s.cellIsOn(voice: 0, step: 0))
        XCTAssertTrue(s.cellIsOn(voice: 1, step: 4))
        s.changeStarterTempo(120)
        XCTAssertEqual(s.loop!.loopDuration, 2, accuracy: 1e-9)
        XCTAssertTrue(s.cellIsOn(voice: 1, step: 4))
        XCTAssertNotNil(Renderer.patternWAV(s))
    }

    func testVoiceCommands() {
        XCTAssertEqual(VoiceCommand.parse("Play"), .play)
        XCTAssertEqual(VoiceCommand.parse("more swing please"), .swing(more: true))
        XCTAssertEqual(VoiceCommand.parse("turn on the reverb"), .fx(.reverb, .on))
        XCTAssertEqual(VoiceCommand.parse("switch to three four"), .setTimeSigAndRebuild(4))
        XCTAssertEqual(VoiceCommand.parse("change it to 3/4"), .setTimeSigAndRebuild(4))
        XCTAssertEqual(VoiceCommand.parse("record a phrase"), .recordPhrase)
        XCTAssertEqual(VoiceCommand.parse("stop recording"), .stopRecording)
        XCTAssertEqual(VoiceCommand.parse("make it lo-fi"), .lofi)
        XCTAssertEqual(VoiceCommand.parse("play the drums"), .playPattern)
        XCTAssertEqual(VoiceCommand.parse("save this loop"), .saveLoop)
        XCTAssertEqual(VoiceCommand.parse("less ducking"), .duck(less: true))
        XCTAssertEqual(VoiceCommand.parse("unmute all"), .muteAll(false))
        if case .unknown = VoiceCommand.parse("banana") {} else { XCTFail() }
    }

    func testMIDINoteNames() {
        XCTAssertEqual(MIDINote.name(60), "C4")
        XCTAssertEqual(MIDINote.name(48), "C3")
        XCTAssertEqual(MIDINote.number("C3"), 48)
        XCTAssertEqual(MIDINote.number("F#2"), 42)
        XCTAssertEqual(MIDINote.number("Bb4"), 70)
        XCTAssertEqual(MIDINote.number("61"), 61)
        XCTAssertNil(MIDINote.number("H2"))
    }

    func testConvolverMatchesDirectConvolution() {
        var ir = [Float](repeating: 0, count: 1500)
        let rnd = SeededRandom(seed: 3)
        for i in ir.indices { ir[i] = Float(rnd.next() * 2 - 1) * Float(exp(-Double(i) / 300)) }
        var x = [Float](repeating: 0, count: 4000)
        for i in x.indices { x[i] = Float(rnd.next() * 2 - 1) }
        let conv = PartitionedConvolver(ir: ir, block: 256)
        let y = x.map { conv.process($0) }
        // y is delayed by one block.
        for n in stride(from: 600, to: 3500, by: 97) {
            var ref = 0.0
            for k in 0..<ir.count where n - k >= 0 { ref += Double(ir[k]) * Double(x[n - k]) }
            XCTAssertEqual(Double(y[n + 256]), ref, accuracy: 1e-3)
        }
    }
}
