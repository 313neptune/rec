import CoreMIDI
import Foundation

/// Listens to every CoreMIDI source (USB class-compliant keyboards, paired Bluetooth MIDI)
/// and reports note-ons on the main queue.
final class MIDIInput {
    var onNoteOn: ((_ note: Int, _ velocity: Int) -> Void)?
    var onDevicesChanged: ((_ names: [String]) -> Void)?

    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private var started = false
    private var connected = Set<MIDIEndpointRef>()

    func start() {
        guard !started else { return }
        started = true
        var status = MIDIClientCreateWithBlock("Drum Rhing" as CFString, &client) { [weak self] note in
            if note.pointee.messageID == .msgSetupChanged {
                DispatchQueue.main.async { self?.refresh() }
            }
        }
        guard status == noErr else { NSLog("DrumRhing: MIDI client failed \(status)"); return }
        status = MIDIInputPortCreateWithBlock(client, "Drum Rhing Input" as CFString, &port) { [weak self] list, _ in
            var notes: [(Int, Int)] = []
            for packet in list.unsafeSequence() {
                let length = Int(packet.pointee.length)
                let bytes: [UInt8] = withUnsafeBytes(of: packet.pointee.data) { Array($0.prefix(length)) }
                notes.append(contentsOf: MIDIInput.noteOns(bytes))
            }
            guard !notes.isEmpty else { return }
            DispatchQueue.main.async { for (n, v) in notes { self?.onNoteOn?(n, v) } }
        }
        guard status == noErr else { NSLog("DrumRhing: MIDI port failed \(status)"); return }
        refresh()
    }

    var deviceNames: [String] {
        (0..<MIDIGetNumberOfSources()).compactMap { i in
            let src = MIDIGetSource(i)
            guard src != 0 else { return nil }
            var value: Unmanaged<CFString>?
            guard MIDIObjectGetStringProperty(src, kMIDIPropertyDisplayName, &value) == noErr, let cf = value else { return "MIDI input" }
            return cf.takeRetainedValue() as String
        }
    }

    private func refresh() {
        var present = Set<MIDIEndpointRef>()
        for i in 0..<MIDIGetNumberOfSources() {
            let src = MIDIGetSource(i)
            guard src != 0 else { continue }
            present.insert(src)
            if !connected.contains(src) { MIDIPortConnectSource(port, src, nil) }
        }
        connected = present
        onDevicesChanged?(deviceNames)
    }

    /// Note-on messages (velocity > 0) in a raw MIDI byte stream, honouring running status.
    static func noteOns(_ bytes: [UInt8]) -> [(Int, Int)] {
        var out: [(Int, Int)] = []
        var i = 0
        var running: UInt8 = 0
        while i < bytes.count {
            let b = bytes[i]
            if b >= 0xF8 { i += 1; continue }
            if b == 0xF0 { while i < bytes.count && bytes[i] != 0xF7 { i += 1 }; i += 1; continue }
            let status: UInt8
            if b & 0x80 != 0 { status = b; running = b < 0xF0 ? b : 0; i += 1 } else {
                guard running != 0 else { i += 1; continue }
                status = running
            }
            let count: Int
            switch status & 0xF0 {
            case 0xC0, 0xD0: count = 1
            case 0xF0: count = status == 0xF2 ? 2 : (status == 0xF1 || status == 0xF3 ? 1 : 0)
            default: count = 2
            }
            guard i + count <= bytes.count else { break }
            if status & 0xF0 == 0x90 && count == 2 && bytes[i + 1] > 0 { out.append((Int(bytes[i]), Int(bytes[i + 1]))) }
            i += count
        }
        return out
    }
}
