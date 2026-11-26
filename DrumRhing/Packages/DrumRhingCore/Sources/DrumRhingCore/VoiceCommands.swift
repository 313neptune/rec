import Foundation

/// What a spoken phrase asks for. Parsing mirrors Drum Rhing's `handleVoiceCmd` keyword rules.
public enum VoiceCommand: Equatable {
    case startOver
    case deleteTake
    case muteAll(Bool)
    case setTimeSigAndRebuild(Int)
    case rebuild
    case recordPhrase
    case record
    case stopRecording
    case pause
    case stop
    case lofi
    public enum FX: String { case reverb, delay, echo, drive, width, comp }
    public enum FXChange: Equatable { case on, off, more, less }
    case fx(FX, FXChange)
    case filter(on: Bool)
    case tighten
    case loosen
    case swing(more: Bool)
    case playMix, playPattern, playPhrases, playLoop
    case play
    case saveLoop
    case wider
    case humanize(less: Bool)
    case duck(less: Bool)
    case unknown(String)

    public static func parse(_ txt: String) -> VoiceCommand {
        let lowered = txt.lowercased()
        var t = String(lowered.unicodeScalars.map { CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789 /-\t\n").contains($0) ? Character($0) : " " })
        t = t.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        func has(_ pattern: String) -> Bool { t.range(of: pattern, options: .regularExpression) != nil }

        if has("\\b(start over|reset everything|clear everything|begin again|scrap everything)\\b") { return .startOver }
        if has("\\b(delete (this|that|the)? ?take|rewind|undo (the )?(take|recording)|scrap (this|that) take|trash (this|that))\\b") { return .deleteTake }
        if has("\\b(mute all|unmute all|mute everything|unmute everything)\\b") { return .muteAll(!has("unmute")) }

        let words = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9]
        var foundSig: Int?
        for pattern in ["(\\d)\\s*[/\\-]\\s*(\\d)", "(one|two|three|four|five|six|seven|eight|nine)[\\s\\-]+(one|two|three|four|five|six|seven|eight|nine)"] {
            if let re = try? NSRegularExpression(pattern: pattern),
               let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
               let r = Range(m.range(at: 2), in: t) {
                let w = String(t[r]); foundSig = words[w] ?? Int(w); break
            }
        }
        let wantsRebuildVerb = has("\\b(change|switch|scrap|recreate|rebuild|run it again|redo|regenerate|let'?s (do|try))\\b")
        if let sig = foundSig, [2, 3, 4, 5, 6, 7].contains(sig), wantsRebuildVerb { return .setTimeSigAndRebuild(sig) }
        if wantsRebuildVerb && has("\\b(rebuild|recreate|run it again|redo|regenerate)\\b") { return .rebuild }
        if has("\\b(record|grab|capture)\\b") && has("\\b(phrase|sample|long|vocal|word)\\b") { return .recordPhrase }
        if has("\\b(start record|begin record|record this|hit record|start recording)\\b") || t == "record" { return .record }
        if has("\\bstop record") { return .stopRecording }
        if has("\\b(pause|hold it|freeze)\\b") { return .pause }
        if has("\\b(stop|stop playback|stop it|halt|cut it|stop the (loop|pattern|music|beat))\\b") { return .stop }
        if has("\\b(lo-?fi|dirty|make it dirty|grungy|grimy)\\b") { return .lofi }
        var fxMatch: FX?
        for name in ["reverb", "delay", "echo", "drive", "width", "comp"] where has("\\b\(name)\\b") { fxMatch = FX(rawValue: name); break }
        if let fx = fxMatch {
            if has("\\b(turn on|turn up|enable|add)\\b") { return .fx(fx, .on) }
            if has("\\b(turn off|disable|remove|kill|no more)\\b") { return .fx(fx, .off) }
            if has("\\bmore\\b") { return .fx(fx, .more) }
            if has("\\bless\\b") { return .fx(fx, .less) }
        }
        if has("\\bfilter\\b") {
            if has("\\b(turn off|disable|remove|kill)\\b") { return .filter(on: false) }
            if has("\\b(turn on|enable|add)\\b") { return .filter(on: true) }
        }
        if has("\\btighten\\b") { return .tighten }
        if has("\\bloosen\\b") || (has("\\bmore\\b") && has("\\bgroove\\b")) { return .loosen }
        if has("\\bmore\\b") && has("\\bswing\\b") { return .swing(more: true) }
        if has("\\bless\\b") && has("\\bswing\\b") { return .swing(more: false) }
        let saysPlay = has("\\b(play|start|go|run|hit it|drop it)\\b") && !has("\\b(record)\\b")
        if saysPlay && has("\\b(mix|everything|all of it|both|whole thing)\\b") { return .playMix }
        if saysPlay && has("\\b(pattern|drums|sounds|hits)\\b") { return .playPattern }
        if saysPlay && has("\\b(phrase|sample|vocal|word)\\b") { return .playPhrases }
        if saysPlay && has("\\b(loop|original|take|recording)\\b") { return .playLoop }
        if saysPlay && has("\\b(beat|music|song|track|jam|groove)\\b") { return .playMix }
        if has("^(play|play it|play that|go|start)$") { return .play }
        if has("\\b(save|keep) (this|that|the)? ?(loop|one)\\b") || has("^save( it)?$") { return .saveLoop }
        if has("\\b(wider|more width|stereo)\\b") { return .wider }
        if has("\\b(human|humanize|drift|drunk|looser feel)\\b") { return .humanize(less: has("\\b(less|no more|off|kill)\\b")) }
        if has("\\b(duck|ducking|sidechain|pump)\\b") { return .duck(less: has("\\b(less|no more|off|kill)\\b")) }
        return .unknown(txt)
    }
}

extension MasterFXSettings {
    /// Applies a voice FX change; returns the transcript text.
    public mutating func apply(_ fx: VoiceCommand.FX, _ change: VoiceCommand.FXChange) -> String {
        let cfg: (get: Double, onVal: Double, step: Double, max: Double)
        switch fx {
        case .reverb: cfg = (reverb.mix, 0.3, 0.12, 1)
        case .delay, .echo: cfg = (delay.mix, 0.3, 0.12, 1)
        case .drive: cfg = (drive.amt, 0.35, 0.12, 1)
        case .width: cfg = (width.amt, 1.5, 0.2, 2)
        case .comp: cfg = (comp.on ? 1 : 0, 1, 1, 1)
        }
        let v: Double
        switch change {
        case .on: v = cfg.onVal
        case .off: v = 0
        case .more: v = min(cfg.max, cfg.get + cfg.step)
        case .less: v = max(0, cfg.get - cfg.step)
        }
        switch fx {
        case .reverb: reverb.mix = v; reverb.on = v > 0.01
        case .delay, .echo: delay.mix = v; delay.on = v > 0.01
        case .drive: drive.amt = v; drive.on = v > 0.01
        case .width: width.amt = v; width.on = true
        case .comp: comp.on = v > 0.01
        }
        switch change {
        case .on: return "→ \(fx.rawValue) on"
        case .off: return "→ \(fx.rawValue) off"
        case .more: return "→ more \(fx.rawValue)"
        case .less: return "→ less \(fx.rawValue)"
        }
    }

    public mutating func applyLofi() {
        drive.on = true; drive.amt = min(1, drive.amt + 0.3)
        eq.on = true
        eq.gains[6] = max(-12, eq.gains[6] - 5); eq.gains[5] = max(-12, eq.gains[5] - 3); eq.gains[0] = min(12, eq.gains[0] + 2)
        comp.on = true
    }
}
