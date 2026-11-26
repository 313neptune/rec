import Foundation

public enum ProjectError: Error, LocalizedError {
    case notProject, badTiming, badJSON
    public var errorDescription: String? {
        switch self {
        case .notProject: return "Choose a Drum Rhing project file."
        case .badTiming: return "The saved loop has invalid timing."
        case .badJSON: return "The file isn't valid JSON."
        }
    }
}

/// Reads and writes `.drhing.json` projects, compatible with the web version of Drum Rhing.
public enum ProjectFile {
    // MARK: Save

    public static func encode(_ s: DrumSession, name: String) throws -> Data {
        func wav(_ b: AudioBuffer) -> String { WAV.encode(b).base64EncodedString() }
        func onsetJSON(_ o: Onset) -> [String: Any] { ["frame": o.frame, "time": o.time, "energy": o.energy] }
        func hitJSON(_ h: Hit) -> [String: Any] {
            var d: [String: Any] = ["time": h.time, "energy": h.energy, "voice": h.voice, "muted": h.muted]
            if let f = h.frame { d["frame"] = f }
            if h.synthetic { d["synthetic"] = true }
            if let p = h.prob { d["prob"] = p }
            if let hid = h.hid { d["hid"] = hid }
            if h.fill { d["fill"] = true }
            return d
        }
        func params(_ p: VoiceParams) -> [String: Any] {
            ["atk": p.atk, "dec": p.dec, "drive": p.drive, "lvl": p.lvl, "pitch": p.pitch, "reverse": p.reverse ? 1 : 0, "pan": p.pan]
        }
        let st = s.settings
        var proj: [String: Any] = [
            "version": 1,
            "desk": ["title": name.isEmpty ? s.title : name, "starter": s.starter],
            "savedAt": Int(Date().timeIntervalSince1970 * 1000),
            "bpm": s.bpm, "detectedBpm": s.detectedBPM, "confidence": s.confidence, "phase": s.phase, "downbeatIdx": s.downbeatIdx,
            "bars": String(st.bars), "timeSig": String(st.beatsPerBar), "targetBpm": st.targetBPM.map { fmt($0) } ?? "",
            "bpmMode": st.bpmMode.rawValue, "sens": String(st.sensitivity), "grid": String(st.subdivision),
            "numVoices": String(st.numVoices), "origLevel": String(st.loopLevel), "patLevel": String(st.patternLevel),
            "onsets": s.onsets.map(onsetJSON),
            "mfx": mfxJSON(s.mfx),
            "duck": ["depth": s.duckDepth],
        ]
        var pat: [String: Any] = [
            "ransomNote": s.pat.ransomNote,
            "names": Dictionary(uniqueKeysWithValues: s.pat.names.map { (String($0.key), $0.value) }),
            "numVoices": s.pat.numVoices, "voiceOrder": s.pat.voiceOrder, "nextId": s.pat.nextId,
            "classified": s.pat.classified.map(hitJSON),
            "params": Dictionary(uniqueKeysWithValues: s.pat.params.map { (String($0.key), params($0.value)) }),
            "quantize": s.pat.quantize, "grid": s.pat.grid, "swing": s.pat.swing, "humanize": s.pat.humanize,
            "hitSource": s.pat.hitSource.rawValue, "nextHid": s.pat.nextHid,
        ]
        var meta: [String: Any] = [:]
        for id in s.pat.voiceOrder {
            if let m = s.pat.sampleMeta[id] { meta[String(id)] = ["startSec": m.startSec, "baseLen": m.baseLen, "maxLen": m.maxLen] }
            else { meta[String(id)] = NSNull() }
        }
        pat["sampleMeta"] = meta
        proj["pat"] = pat
        var samples: [String: Any] = [:]
        for id in s.pat.voiceOrder { if let b = s.pat.naturalSamples[id] { samples[String(id)] = wav(b) } }
        proj["samples"] = samples
        proj["rawWav"] = s.raw.map(wav) ?? NSNull()
        if let lp = s.loop {
            proj["loopWav"] = wav(lp.buffer)
            proj["loopInfo"] = ["loopDuration": lp.loopDuration, "bars": lp.bars, "beatsPerBar": lp.beatsPerBar,
                                "padded": lp.padded, "onsets": lp.onsets.map(onsetJSON)]
            proj["feel"] = ["tight": st.tightness, "swingPct": st.groovePct]
            proj["warpSrc"] = lp.warpSrcTimes ?? NSNull()
            proj["warpDst"] = lp.warpDstTimes ?? NSNull()
            proj["pristineWav"] = wav(lp.pristineBuffer)
            proj["pristineOnsets"] = lp.pristineOnsets.map(onsetJSON)
        } else {
            proj["loopWav"] = NSNull(); proj["loopInfo"] = NSNull()
        }
        proj["savedLoops"] = s.savedLoops.map { lp -> [String: Any] in
            ["name": lp.name, "midiKey": lp.midiKey ?? NSNull(), "midiNote": lp.midiNote ?? NSNull(),
             "syncLaunch": lp.syncLaunch, "wav": wav(lp.buffer)]
        }
        var phraseNames: [String: Any] = [:], phraseSamples: [String: Any] = [:]
        for id in s.phrase.phraseOrder {
            if let ph = s.phrase.phrases[id] { phraseSamples[String(id)] = wav(ph.buffer); phraseNames[String(id)] = ph.name }
        }
        proj["phrase"] = [
            "grid": s.phrase.grid, "nextId": s.phrase.nextId, "phraseOrder": s.phrase.phraseOrder,
            "params": Dictionary(uniqueKeysWithValues: s.phrase.params.map { (String($0.key), [
                "pitch": $0.value.pitch, "reverse": $0.value.reverse ? 1 : 0, "lvl": $0.value.lvl, "atk": $0.value.atk,
                "dec": $0.value.dec, "startOff": $0.value.startOff, "pan": $0.value.pan] as [String: Any]) }),
            "hits": s.phrase.hits.map { ["id": $0.id, "time": $0.time] },
            "phraseLevel": String(st.phraseLevel), "names": phraseNames, "samples": phraseSamples,
        ] as [String: Any]
        let kb = s.keyboard
        proj["keyboard"] = [
            "transportKeys": Dictionary(uniqueKeysWithValues: kb.transportKeys.map { (String($0.key), $0.value.rawValue) }),
            "kbRootNote": kb.rootNote, "kbSound": kb.sound.map(String.init) ?? "off",
            "wheelTargets": kb.wheelTargets.map { $0.rawValue },
        ] as [String: Any]
        return try JSONSerialization.data(withJSONObject: proj)
    }

    static func mfxJSON(_ m: MasterFXSettings) -> [String: Any] {
        [
            "eq": ["on": m.eq.on, "gains": m.eq.gains],
            "comp": ["on": m.comp.on, "thresh": m.comp.thresh, "ratio": m.comp.ratio, "atk": m.comp.atk, "rel": m.comp.rel, "makeup": m.comp.makeup],
            "filter": ["on": m.filter.on, "type": m.filter.type.rawValue, "freq": m.filter.freq],
            "drive": ["on": m.drive.on, "amt": m.drive.amt],
            "delay": ["on": m.delay.on, "time": m.delay.time, "fb": m.delay.fb, "mix": m.delay.mix],
            "reverb": ["on": m.reverb.on, "size": m.reverb.size, "mix": m.reverb.mix],
            "width": ["on": m.width.on, "amt": m.width.amt],
            "pan": ["on": m.pan.on, "rate": m.pan.rate, "depth": m.pan.depth],
        ]
    }

    // MARK: Load

    public static func decode(_ data: Data, into s: DrumSession, fileName: String) throws {
        guard let proj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw ProjectError.badJSON }
        guard num(proj["version"]) == 1, let pat = proj["pat"] as? [String: Any],
              pat["classified"] is [Any], pat["voiceOrder"] is [Any] else { throw ProjectError.notProject }
        let loopInfo = proj["loopInfo"] as? [String: Any]
        if proj["loopWav"] is String {
            guard let li = loopInfo, (num(li["loopDuration"]) ?? 0) > 0, (num(li["bars"]) ?? 0) > 0,
                  (num(li["beatsPerBar"]) ?? 0) > 0, (num(pat["grid"]) ?? 0) > 0 else { throw ProjectError.badTiming }
        }
        func buf(_ v: Any?) throws -> AudioBuffer? {
            guard let b64 = v as? String, let d = Data(base64Encoded: b64) else { return nil }
            return try WAV.decode(d)
        }
        var st = CaptureSettings()
        st.bars = int(proj["bars"]) ?? 2
        st.beatsPerBar = int(proj["timeSig"]) ?? 4
        st.targetBPM = num(proj["targetBpm"])
        st.bpmMode = BPMMode(rawValue: proj["bpmMode"] as? String ?? "") ?? .assist
        st.sensitivity = num(proj["sens"]) ?? 0.5
        st.subdivision = int(proj["grid"]) ?? 4
        st.numVoices = int(proj["numVoices"]) ?? 2
        st.loopLevel = num(proj["origLevel"]) ?? 1
        st.patternLevel = num(proj["patLevel"]) ?? 1
        if let feel = proj["feel"] as? [String: Any] {
            st.tightness = num(feel["tight"]) ?? 0.9
            st.groovePct = int(feel["swingPct"]) ?? 50
        }
        s.bpm = num(proj["bpm"]) ?? 120
        s.detectedBPM = num(proj["detectedBpm"]) ?? s.bpm
        s.confidence = num(proj["confidence"]) ?? 0
        s.phase = num(proj["phase"]) ?? 0
        s.downbeatIdx = int(proj["downbeatIdx"]) ?? 0
        s.onsets = onsets(proj["onsets"])
        s.raw = try buf(proj["rawWav"])
        if let lb = try buf(proj["loopWav"]), let li = loopInfo {
            let lons = onsets(li["onsets"])
            let pristine = try buf(proj["pristineWav"]) ?? lb
            let pOns = proj["pristineOnsets"] != nil ? onsets(proj["pristineOnsets"]) : lons
            s.loop = LoopState(buffer: lb, onsets: lons, loopDuration: num(li["loopDuration"]) ?? 1,
                               bars: int(li["bars"]) ?? 1, beatsPerBar: int(li["beatsPerBar"]) ?? 4,
                               padded: li["padded"] as? Bool ?? false, pristineBuffer: pristine, pristineOnsets: pOns,
                               warpSrcTimes: (proj["warpSrc"] as? [Any])?.compactMap(num),
                               warpDstTimes: (proj["warpDst"] as? [Any])?.compactMap(num))
            s.loop?.version = Int.random(in: 1_000_000...9_000_000)
        } else {
            s.loop = nil
        }
        var p = PatternState()
        p.ransomNote = pat["ransomNote"] as? Bool ?? false
        p.names = intKeyed(pat["names"]) { $0 as? String }
        p.numVoices = int(pat["numVoices"]) ?? 2
        p.voiceOrder = (pat["voiceOrder"] as? [Any] ?? []).compactMap(int)
        p.nextId = int(pat["nextId"]) ?? p.voiceOrder.count
        p.classified = (pat["classified"] as? [Any] ?? []).compactMap { any -> Hit? in
            guard let d = any as? [String: Any], let t = num(d["time"]) else { return nil }
            return Hit(time: t, energy: num(d["energy"]) ?? 0.75, frame: int(d["frame"]), voice: int(d["voice"]) ?? 0,
                       muted: d["muted"] as? Bool ?? false, synthetic: d["synthetic"] as? Bool ?? false,
                       prob: num(d["prob"]), hid: int(d["hid"]), fill: d["fill"] as? Bool ?? false)
        }
        p.params = intKeyed(pat["params"]) { any -> VoiceParams? in
            guard let d = any as? [String: Any] else { return nil }
            var v = VoiceParams()
            v.atk = num(d["atk"]) ?? 0; v.dec = num(d["dec"]) ?? 1; v.drive = num(d["drive"]) ?? 0
            v.lvl = num(d["lvl"]) ?? 1; v.pitch = num(d["pitch"]) ?? 0; v.reverse = (num(d["reverse"]) ?? 0) != 0
            v.pan = num(d["pan"]) ?? 0
            return v
        }
        p.sampleMeta = intKeyed(pat["sampleMeta"]) { any -> SampleMeta? in
            guard let d = any as? [String: Any], let st = num(d["startSec"]) else { return nil }
            return SampleMeta(startSec: st, baseLen: num(d["baseLen"]) ?? 0.2, maxLen: num(d["maxLen"]) ?? 1)
        }
        p.quantize = num(pat["quantize"]) ?? 1
        p.grid = int(pat["grid"]) ?? 4
        p.swing = num(pat["swing"]) ?? 0
        p.humanize = num(pat["humanize"]) ?? 0
        p.hitSource = HitSource(rawValue: pat["hitSource"] as? String ?? "") ?? .asplayed
        p.nextHid = int(pat["nextHid"]) ?? 1
        if let smp = proj["samples"] as? [String: Any] {
            for (k, v) in smp { if let id = Int(k), let b = try buf(v) { p.naturalSamples[id] = b } }
        }
        // Old saves never gave organic hits ids; give them stable ones now.
        for i in p.classified.indices where !p.classified[i].synthetic && p.classified[i].hid == nil {
            p.nextHid += 1; p.classified[i].hid = p.nextHid
        }
        s.pat = p
        s.duckDepth = num((proj["duck"] as? [String: Any])?["depth"]) ?? 0
        s.mfx = parseMFX(proj["mfx"])
        s.savedLoops = try (proj["savedLoops"] as? [Any] ?? []).compactMap { any -> SavedLoop? in
            guard let d = any as? [String: Any], let b = try buf(d["wav"]) else { return nil }
            return SavedLoop(name: d["name"] as? String ?? "Loop", buffer: b, midiNote: int(d["midiNote"]),
                             syncLaunch: d["syncLaunch"] as? Bool ?? true)
        }
        var kbs = KeyboardState()
        if let kb = proj["keyboard"] as? [String: Any] {
            kbs.transportKeys = intKeyed(kb["transportKeys"]) { TransportAction(rawValue: $0 as? String ?? "") }
            kbs.rootNote = int(kb["kbRootNote"]) ?? 48
            if ![36, 48, 60].contains(kbs.rootNote) { kbs.rootNote = 48 }
            kbs.sound = int(kb["kbSound"])
            if let w = kb["wheelTargets"] as? [Any] {
                for (i, v) in w.enumerated() where i < kbs.wheelTargets.count {
                    if let t = WheelTarget(rawValue: v as? String ?? "") { kbs.wheelTargets[i] = t }
                }
            }
        }
        s.keyboard = kbs
        var ph = PhraseState()
        if let pj = proj["phrase"] as? [String: Any] {
            ph.phraseOrder = (pj["phraseOrder"] as? [Any] ?? []).compactMap(int)
            ph.nextId = int(pj["nextId"]) ?? 0
            ph.grid = int(pj["grid"]) ?? 4
            ph.hits = (pj["hits"] as? [Any] ?? []).compactMap { any -> PhraseHit? in
                guard let d = any as? [String: Any], let id = int(d["id"]), let t = num(d["time"]) else { return nil }
                return PhraseHit(id: id, time: t)
            }
            ph.params = intKeyed(pj["params"]) { any -> PhraseParams? in
                guard let d = any as? [String: Any] else { return nil }
                var v = PhraseParams()
                v.pitch = num(d["pitch"]) ?? 0; v.reverse = (num(d["reverse"]) ?? 0) != 0; v.lvl = num(d["lvl"]) ?? 1
                v.atk = num(d["atk"]) ?? 0.006; v.dec = num(d["dec"]) ?? 1; v.startOff = num(d["startOff"]) ?? 0
                v.pan = num(d["pan"]) ?? 0
                return v
            }
            let names = pj["names"] as? [String: Any] ?? [:]
            if let smp = pj["samples"] as? [String: Any] {
                for (k, v) in smp {
                    if let id = Int(k), let b = try buf(v) { ph.phrases[id] = Phrase(buffer: b, name: names[k] as? String ?? "Phrase \(id)") }
                }
            }
            st.phraseLevel = num(pj["phraseLevel"]) ?? 1
        }
        s.phrase = ph
        s.settings = st
        let desk = proj["desk"] as? [String: Any]
        var title = desk?["title"] as? String ?? ""
        if title.isEmpty {
            title = fileName.replacingOccurrences(of: ".drhing.json", with: "", options: [.caseInsensitive])
                .replacingOccurrences(of: ".json", with: "", options: [.caseInsensitive])
        }
        s.title = title
        s.starter = desk?["starter"] as? Bool ?? false
        s.page = 0
        s.clearUndo()
        s.clearHitCache()
    }

    static func parseMFX(_ any: Any?) -> MasterFXSettings {
        var m = MasterFXSettings()
        guard let d = any as? [String: Any], let eq = d["eq"] as? [String: Any], let gains = eq["gains"] as? [Any] else { return m }
        m.eq.on = eq["on"] as? Bool ?? true
        m.eq.gains = (0..<7).map { num(gains[safe: $0]) ?? 0 }
        if let c = d["comp"] as? [String: Any] {
            m.comp.on = c["on"] as? Bool ?? false; m.comp.thresh = num(c["thresh"]) ?? -18; m.comp.ratio = num(c["ratio"]) ?? 4
            m.comp.atk = num(c["atk"]) ?? 0.01; m.comp.rel = num(c["rel"]) ?? 0.25; m.comp.makeup = num(c["makeup"]) ?? 3
        }
        if let f = d["filter"] as? [String: Any] {
            m.filter.on = f["on"] as? Bool ?? false
            m.filter.type = MasterFXSettings.FilterType(rawValue: f["type"] as? String ?? "") ?? .lowpass
            m.filter.freq = num(f["freq"]) ?? 8000
        }
        if let v = d["drive"] as? [String: Any] { m.drive.on = v["on"] as? Bool ?? false; m.drive.amt = num(v["amt"]) ?? 0.3 }
        if let v = d["delay"] as? [String: Any] {
            m.delay.on = v["on"] as? Bool ?? false; m.delay.time = num(v["time"]) ?? 0.28
            m.delay.fb = num(v["fb"]) ?? 0.35; m.delay.mix = num(v["mix"]) ?? 0.3
        }
        if let v = d["reverb"] as? [String: Any] { m.reverb.on = v["on"] as? Bool ?? false; m.reverb.size = num(v["size"]) ?? 0.4; m.reverb.mix = num(v["mix"]) ?? 0.3 }
        if let v = d["width"] as? [String: Any] { m.width.on = v["on"] as? Bool ?? false; m.width.amt = num(v["amt"]) ?? 1 }
        if let v = d["pan"] as? [String: Any] { m.pan.on = v["on"] as? Bool ?? false; m.pan.rate = num(v["rate"]) ?? 0.5; m.pan.depth = num(v["depth"]) ?? 0 }
        return m
    }

    // MARK: Helpers

    static func num(_ v: Any?) -> Double? {
        switch v {
        case let d as Double: return d.isFinite ? d : nil
        case let i as Int: return Double(i)
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s.trimmingCharacters(in: .whitespaces))
        default: return nil
        }
    }

    static func int(_ v: Any?) -> Int? { num(v).map { Int($0) } }

    static func onsets(_ v: Any?) -> [Onset] {
        (v as? [Any] ?? []).compactMap { any in
            guard let d = any as? [String: Any], let t = num(d["time"]) else { return nil }
            return Onset(frame: int(d["frame"]) ?? 0, time: t, energy: num(d["energy"]) ?? 0)
        }
    }

    static func intKeyed<T>(_ v: Any?, _ f: (Any) -> T?) -> [Int: T] {
        var out: [Int: T] = [:]
        for (k, val) in v as? [String: Any] ?? [:] { if let id = Int(k), let x = f(val) { out[id] = x } }
        return out
    }
}
