import Foundation

/// One hit in the pattern (a detected onset or a hand-placed one).
public struct Hit: Equatable {
    public var time: Double
    public var energy: Double
    public var frame: Int?
    public var voice: Int
    public var muted: Bool
    public var synthetic: Bool
    public var prob: Double?
    public var hid: Int?
    public var fill: Bool

    public init(time: Double, energy: Double, frame: Int? = nil, voice: Int, muted: Bool = false,
                synthetic: Bool = false, prob: Double? = nil, hid: Int? = nil, fill: Bool = false) {
        self.time = time; self.energy = energy; self.frame = frame; self.voice = voice; self.muted = muted
        self.synthetic = synthetic; self.prob = prob; self.hid = hid; self.fill = fill
    }
}

/// Per-sound character: pitch, envelope, drive, pan, level, reverse.
public struct VoiceParams: Equatable {
    public var atk: Double = 0
    public var dec: Double = 1
    public var drive: Double = 0
    public var lvl: Double = 1
    public var pitch: Double = 0
    public var reverse: Bool = false
    public var pan: Double = 0
    public init() {}
}

public struct PhraseParams: Equatable {
    public var pitch: Double = 0
    public var reverse: Bool = false
    public var lvl: Double = 1
    public var atk: Double = 0.006
    public var dec: Double = 1
    public var startOff: Double = 0
    public var pan: Double = 0
    public init() {}
}

public enum HitSource: String, CaseIterable {
    case asplayed, onesample
    public var label: String { self == .asplayed ? "As recorded" : "One sample/sound" }
}

public struct PatternState: Equatable {
    public var numVoices = 2
    public var voiceOrder: [Int] = []
    public var nextId = 0
    public var nextHid = 1
    public var classified: [Hit] = []
    public var params: [Int: VoiceParams] = [:]
    public var naturalSamples: [Int: AudioBuffer] = [:]
    public var sampleMeta: [Int: SampleMeta] = [:]
    public var quantize: Double = 1
    /// Total steps in the loop (bars × beats × subdivision).
    public var grid = 4
    public var swing: Double = 0
    public var humanize: Double = 0
    public var hitSource: HitSource = .asplayed
    public var names: [Int: String] = [:]
    public var ransomNote = false
    public init() {}

    public func label(for id: Int) -> String {
        if let n = names[id], !n.isEmpty { return n }
        let i = voiceOrder.firstIndex(of: id) ?? id
        return "Sound \(i + 1)"
    }

    public func colorIndex(for id: Int) -> Int {
        let i = voiceOrder.firstIndex(of: id) ?? id
        return i
    }
}

public struct Phrase: Equatable {
    public var buffer: AudioBuffer
    public var name: String
}

public struct PhraseHit: Equatable {
    public var id: Int
    public var time: Double
    public init(id: Int, time: Double) { self.id = id; self.time = time }
}

public struct PhraseState: Equatable {
    public var phrases: [Int: Phrase] = [:]
    public var phraseOrder: [Int] = []
    public var nextId = 0
    public var params: [Int: PhraseParams] = [:]
    public var hits: [PhraseHit] = []
    /// Snap steps per loop (0 = free).
    public var grid = 0
    public init() {}
}

public struct LoopState: Equatable {
    public var buffer: AudioBuffer
    public var onsets: [Onset]
    public var loopDuration: Double
    public var bars: Int
    public var beatsPerBar: Int
    public var padded: Bool
    public var pristineBuffer: AudioBuffer
    public var pristineOnsets: [Onset]
    public var warpSrcTimes: [Double]?
    public var warpDstTimes: [Double]?
    /// Bumped whenever `buffer` changes, so caches keyed on the loop can tell.
    public var version: Int = 0
}

public struct SavedLoop: Equatable, Identifiable {
    public var id = UUID()
    public var name: String
    public var buffer: AudioBuffer
    public var midiNote: Int?
    public var syncLaunch = true
    public var midiKey: String? { midiNote.map(MIDINote.name) }
    public init(name: String, buffer: AudioBuffer, midiNote: Int? = nil, syncLaunch: Bool = true) {
        self.name = name; self.buffer = buffer; self.midiNote = midiNote; self.syncLaunch = syncLaunch
    }
}

public enum TransportAction: String, CaseIterable {
    case playmix, stopall, playpat, stoppat, playloop, stoploop
    public var label: String {
        switch self {
        case .playmix: return "▶Mix"; case .stopall: return "■All"; case .playpat: return "▶Pat"
        case .stoppat: return "■Pat"; case .playloop: return "▶Lp"; case .stoploop: return "■Lp"
        }
    }
}

public enum WheelTarget: String, CaseIterable {
    case filter, drive, reverb, delay, width, pandepth, eqlow, eqhigh
    public var label: String {
        switch self {
        case .filter: return "Filter Cutoff"; case .drive: return "Drive"; case .reverb: return "Reverb Mix"
        case .delay: return "Delay Mix"; case .width: return "Stereo Width"; case .pandepth: return "Auto-Pan Depth"
        case .eqlow: return "EQ Low"; case .eqhigh: return "EQ High"
        }
    }

    public func apply(_ v: Double, to m: inout MasterFXSettings) {
        switch self {
        case .filter: m.filter.on = true; m.filter.freq = 120 * pow(150, v)
        case .drive: m.drive.on = v > 0.01; m.drive.amt = v
        case .reverb: m.reverb.on = v > 0.01; m.reverb.mix = v
        case .delay: m.delay.on = v > 0.01; m.delay.mix = v
        case .width: m.width.on = true; m.width.amt = v * 2
        case .pandepth: m.pan.on = v > 0.01; m.pan.depth = v
        case .eqlow: m.eq.on = true; m.eq.gains[0] = (v * 2 - 1) * 12
        case .eqhigh: m.eq.on = true; m.eq.gains[6] = (v * 2 - 1) * 12
        }
    }
}

public struct KeyboardState: Equatable {
    public var transportKeys: [Int: TransportAction] = [:]
    public var rootNote = 48
    /// Voice id the keys play pitched, or nil for off.
    public var sound: Int?
    public var wheelTargets: [WheelTarget] = [.filter, .width, .reverb, .delay]
    public init() {}
}

public enum MIDINote {
    static let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
    public static func name(_ n: Int) -> String {
        let num = max(0, min(127, n))
        return names[num % 12] + String(num / 12 - 1)
    }
    /// "C3", "F#2", "Bb4" or a raw number "60".
    public static func number(_ raw: String) -> Int? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if s.isEmpty { return nil }
        if let n = Int(s) { return (0...127).contains(n) ? n : nil }
        let offsets: [Character: Int] = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11]
        var chars = Array(s.uppercased())
        guard let base = offsets[chars.removeFirst()] else { return nil }
        var semis = base
        if let f = chars.first, f == "#" || f == "B" && chars.count > 1 {
            semis += f == "#" ? 1 : -1; chars.removeFirst()
        }
        guard let oct = Int(String(chars)) else { return nil }
        let n = (oct + 1) * 12 + semis
        return (0...127).contains(n) ? n : nil
    }
}

// MARK: - Master effects

public struct MasterFXSettings: Equatable {
    public struct EQ: Equatable { public var on = true; public var gains: [Double] = [0, 0, 0, 0, 0, 0, 0] }
    public struct Comp: Equatable { public var on = false; public var thresh = -18.0; public var ratio = 4.0; public var atk = 0.01; public var rel = 0.25; public var makeup = 3.0 }
    public enum FilterType: String, CaseIterable { case lowpass, highpass, bandpass
        public var label: String { switch self { case .lowpass: return "Low Pass"; case .highpass: return "High Pass"; case .bandpass: return "Band Pass" } }
    }
    public struct Filter: Equatable { public var on = false; public var type: FilterType = .lowpass; public var freq = 8000.0 }
    public struct Drive: Equatable { public var on = false; public var amt = 0.3 }
    public struct Delay: Equatable { public var on = false; public var time = 0.28; public var fb = 0.35; public var mix = 0.3 }
    public struct Reverb: Equatable { public var on = false; public var size = 0.4; public var mix = 0.3 }
    public struct Width: Equatable { public var on = false; public var amt = 1.4 }
    public struct AutoPan: Equatable { public var on = false; public var rate = 0.5; public var depth = 0.6 }

    public var eq = EQ()
    public var comp = Comp()
    public var filter = Filter()
    public var drive = Drive()
    public var delay = Delay()
    public var reverb = Reverb()
    public var width = Width()
    public var pan = AutoPan()
    public init() {}

    public var summary: String {
        var active: [String] = []
        if eq.on && eq.gains.contains(where: { abs($0) > 0.26 }) { active.append("EQ") }
        if comp.on { active.append("Comp") }
        if filter.on { active.append("Filter") }
        if drive.on { active.append("Drive") }
        if delay.on { active.append("Delay") }
        if reverb.on { active.append("Reverb") }
        if width.on && abs(width.amt - 1) >= 0.02 { active.append("Width") }
        if pan.on { active.append("Pan") }
        return active.isEmpty ? "Master: dry" : "Master: " + active.joined(separator: "+")
    }
}

public enum FXKind: String, CaseIterable, Identifiable {
    case eq, comp, filter, drive, delay, reverb, width, pan
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .eq: return "EQ — 7 Band"; case .comp: return "Compressor"; case .filter: return "Filter"
        case .drive: return "Drive"; case .delay: return "Stereo Delay"; case .reverb: return "Reverb"
        case .width: return "Stereo Width"; case .pan: return "Auto-Pan"
        }
    }
}

public extension MasterFXSettings {
    func isOn(_ k: FXKind) -> Bool {
        switch k {
        case .eq: return eq.on; case .comp: return comp.on; case .filter: return filter.on; case .drive: return drive.on
        case .delay: return delay.on; case .reverb: return reverb.on; case .width: return width.on; case .pan: return pan.on
        }
    }
    mutating func setOn(_ k: FXKind, _ v: Bool) {
        switch k {
        case .eq: eq.on = v; case .comp: comp.on = v; case .filter: filter.on = v; case .drive: drive.on = v
        case .delay: delay.on = v; case .reverb: reverb.on = v; case .width: width.on = v; case .pan: pan.on = v
        }
    }
}
