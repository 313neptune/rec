import CoreMIDI
import Foundation

/// Listens to every CoreMIDI source (USB / class-compliant keyboards, connected
/// Bluetooth MIDI devices) and forwards short messages to the web app, which
/// sees them through a small Web MIDI polyfill (WebKit has no Web MIDI).
final class MIDIInputBridge {
    struct Device { let id: String; let name: String; let manufacturer: String }

    /// Called on the main queue whenever devices appear or disappear.
    var onDevicesChanged: (([Device]) -> Void)?
    /// Called on the main queue for each MIDI message (status + data bytes).
    var onMessage: ((String, [UInt8]) -> Void)?

    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private var started = false
    private var connected = Set<MIDIEndpointRef>()

    func start() {
        guard !started else { return }
        started = true

        var status = MIDIClientCreateWithBlock("Drum Rhing" as CFString, &client) { [weak self] notification in
            if notification.pointee.messageID == .msgSetupChanged {
                DispatchQueue.main.async { self?.refresh(notify: true) }
            }
        }
        guard status == noErr else { NSLog("DrumRhing: MIDI client failed (\(status))"); return }

        status = MIDIInputPortCreateWithBlock(client, "Drum Rhing Input" as CFString, &port) { [weak self] packetList, srcRef in
            let id = String(UInt(bitPattern: srcRef))
            var messages: [[UInt8]] = []
            for packet in packetList.unsafeSequence() {
                let length = Int(packet.pointee.length)
                let bytes: [UInt8] = withUnsafeBytes(of: packet.pointee.data) { Array($0.prefix(length)) }
                messages.append(contentsOf: MIDIInputBridge.split(bytes))
            }
            guard !messages.isEmpty else { return }
            DispatchQueue.main.async {
                for message in messages { self?.onMessage?(id, message) }
            }
        }
        guard status == noErr else { NSLog("DrumRhing: MIDI input port failed (\(status))"); return }

        refresh(notify: false)
    }

    func currentDevices() -> [Device] {
        (0..<MIDIGetNumberOfSources()).compactMap { index in
            let source = MIDIGetSource(index)
            guard source != 0 else { return nil }
            return Device(id: String(UInt(source)),
                          name: Self.string(source, kMIDIPropertyDisplayName) ?? "MIDI Input",
                          manufacturer: Self.string(source, kMIDIPropertyManufacturer) ?? "")
        }
    }

    private func refresh(notify: Bool) {
        var present = Set<MIDIEndpointRef>()
        for index in 0..<MIDIGetNumberOfSources() {
            let source = MIDIGetSource(index)
            guard source != 0 else { continue }
            present.insert(source)
            if !connected.contains(source) {
                MIDIPortConnectSource(port, source, UnsafeMutableRawPointer(bitPattern: UInt(source)))
            }
        }
        connected = present
        if notify { onDevicesChanged?(currentDevices()) }
    }

    private static func string(_ object: MIDIObjectRef, _ property: CFString) -> String? {
        var value: Unmanaged<CFString>?
        guard MIDIObjectGetStringProperty(object, property, &value) == noErr, let cf = value else { return nil }
        return cf.takeRetainedValue() as String
    }

    /// Splits a raw byte stream into individual MIDI messages (handles running status, skips SysEx).
    static func split(_ bytes: [UInt8]) -> [[UInt8]] {
        var out: [[UInt8]] = []
        var i = 0
        var running: UInt8 = 0
        while i < bytes.count {
            let byte = bytes[i]
            if byte >= 0xF8 { out.append([byte]); i += 1; continue }          // realtime
            if byte == 0xF0 {                                                // SysEx: skip
                while i < bytes.count && bytes[i] != 0xF7 { i += 1 }
                i += 1
                continue
            }
            let status: UInt8
            if byte & 0x80 != 0 {
                status = byte
                running = byte < 0xF0 ? byte : 0
                i += 1
            } else {
                guard running != 0 else { i += 1; continue }
                status = running
            }
            let dataCount: Int
            switch status & 0xF0 {
            case 0xC0, 0xD0: dataCount = 1
            case 0xF0: dataCount = status == 0xF2 ? 2 : (status == 0xF1 || status == 0xF3 ? 1 : 0)
            default: dataCount = 2
            }
            let end = min(i + dataCount, bytes.count)
            out.append([status] + bytes[i..<end])
            i = end
        }
        return out
    }
}
