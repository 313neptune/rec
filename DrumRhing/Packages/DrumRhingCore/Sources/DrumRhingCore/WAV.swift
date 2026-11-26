import Foundation

public enum WAVError: Error, LocalizedError {
    case notWAV, unsupportedFormat(String), truncated
    public var errorDescription: String? {
        switch self {
        case .notWAV: return "Not a WAV file."
        case .unsupportedFormat(let s): return "Unsupported WAV format (\(s))."
        case .truncated: return "The WAV data is incomplete."
        }
    }
}

public enum WAV {
    /// 16-bit PCM, interleaved — byte-for-byte the same as Drum Rhing's `encodeWAV`.
    public static func encode(_ buffer: AudioBuffer) -> Data {
        let nc = buffer.channelCount, nf = buffer.frameCount, sr = Int(buffer.sampleRate.rounded())
        let ba = nc * 2, ds = nf * ba
        var bytes = [UInt8](repeating: 0, count: 44 + ds)
        func ws(_ o: Int, _ s: String) { for (i, b) in s.utf8.enumerated() { bytes[o + i] = b } }
        func u32(_ o: Int, _ v: Int) { let x = UInt32(truncatingIfNeeded: v); for i in 0..<4 { bytes[o + i] = UInt8((x >> (8 * UInt32(i))) & 0xFF) } }
        func u16(_ o: Int, _ v: Int) { let x = UInt16(truncatingIfNeeded: v); bytes[o] = UInt8(x & 0xFF); bytes[o + 1] = UInt8(x >> 8) }
        ws(0, "RIFF"); u32(4, 36 + ds); ws(8, "WAVE"); ws(12, "fmt "); u32(16, 16)
        u16(20, 1); u16(22, nc); u32(24, sr); u32(28, sr * ba); u16(32, ba); u16(34, 16)
        ws(36, "data"); u32(40, ds)
        var off = 44
        bytes.withUnsafeMutableBufferPointer { out in
            for i in 0..<nf {
                for c in 0..<nc {
                    var s = buffer.channels[c][i]
                    if !(s > -1) { s = -1 } else if s > 1 { s = 1 }
                    let v = s < 0 ? s * 32768 : s * 32767
                    let q = Int16(clamping: Int(v))   // truncates toward zero like DataView.setInt16
                    let u = UInt16(bitPattern: q)
                    out[off] = UInt8(u & 0xFF); out[off + 1] = UInt8(u >> 8); off += 2
                }
            }
        }
        return Data(bytes)
    }

    public static func decode(_ data: Data) throws -> AudioBuffer {
        let b = [UInt8](data)
        guard b.count >= 12, String(bytes: b[0..<4], encoding: .ascii) == "RIFF",
              String(bytes: b[8..<12], encoding: .ascii) == "WAVE" else { throw WAVError.notWAV }
        func u16(_ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 }
        func u32(_ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 | Int(b[o + 2]) << 16 | Int(b[o + 3]) << 24 }
        var pos = 12
        var format = 0, channels = 0, rate = 0, bits = 0
        var dataStart = -1, dataLen = 0
        while pos + 8 <= b.count {
            let id = String(bytes: b[pos..<pos + 4], encoding: .ascii) ?? ""
            let len = u32(pos + 4)
            let body = pos + 8
            if id == "fmt " {
                guard body + 16 <= b.count else { throw WAVError.truncated }
                format = u16(body); channels = u16(body + 2); rate = u32(body + 4); bits = u16(body + 14)
                if format == 0xFFFE && len >= 26 && body + 26 <= b.count { format = u16(body + 24) }
            } else if id == "data" {
                dataStart = body; dataLen = min(len, b.count - body)
                break
            }
            pos = body + len + (len & 1)
        }
        guard dataStart >= 0, channels > 0, rate > 0 else { throw WAVError.truncated }
        let bps = bits / 8
        guard bps > 0 else { throw WAVError.unsupportedFormat("\(bits)-bit") }
        let frames = dataLen / (bps * channels)
        var out = AudioBuffer(sampleRate: Double(rate), channelCount: channels, frameCount: frames)
        for c in 0..<channels {
            out.channels[c].withUnsafeMutableBufferPointer { dst in
                for i in 0..<frames {
                    let o = dataStart + (i * channels + c) * bps
                    var v: Float
                    switch (format, bits) {
                    case (1, 8): v = (Float(b[o]) - 128) / 128
                    case (1, 16): v = Float(Int16(bitPattern: UInt16(u16(o)))) / 32768
                    case (1, 24):
                        var x = Int(b[o]) | Int(b[o + 1]) << 8 | Int(b[o + 2]) << 16
                        if x & 0x800000 != 0 { x -= 0x1000000 }
                        v = Float(x) / 8388608
                    case (1, 32): v = Float(Int32(bitPattern: UInt32(u32(o)))) / 2147483648
                    case (3, 32): v = Float(bitPattern: UInt32(u32(o)))
                    case (3, 64):
                        var raw: UInt64 = 0
                        for k in 0..<8 { raw |= UInt64(b[o + k]) << (8 * UInt64(k)) }
                        v = Float(Double(bitPattern: raw))
                    default: v = 0
                    }
                    dst[i] = v
                }
            }
            if ![(1, 8), (1, 16), (1, 24), (1, 32), (3, 32), (3, 64)].contains(where: { $0 == (format, bits) }) {
                throw WAVError.unsupportedFormat("format \(format), \(bits)-bit")
            }
        }
        return out
    }
}
