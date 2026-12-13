import Foundation

/// A recorded stream of hand packets: "ACR1", then repeated [u32 length][packet bytes]. Written by
/// `perception/scripts/export_tracks.py` from benchmark results and by the host when it records a live
/// session; replayed by the host app and by tests. `captureTimeNs` carries the recording's own timeline.
public enum TrackRecording {
    public static let magic: UInt32 = 0x3152_4341   // "ACR1"

    public static func read(_ url: URL) throws -> [HandPacket] {
        let d = try Data(contentsOf: url, options: .mappedIfSafe)
        var out: [HandPacket] = []
        try d.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard raw.count >= 4, UInt32(littleEndian: raw.loadUnaligned(as: UInt32.self)) == magic else {
                throw CocoaError(.fileReadCorruptFile)
            }
            var o = 4
            while o + 4 <= raw.count {
                let n = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: o, as: UInt32.self)))
                o += 4
                guard n > 0, o + n <= raw.count else { throw CocoaError(.fileReadCorruptFile) }
                if let p = HandPacket(UnsafeRawBufferPointer(rebasing: raw[o..<(o + n)])) { out.append(p) }
                o += n
            }
        }
        return out
    }

    public static func write(_ packets: [HandPacket], to url: URL) throws {
        var d = Data()
        withUnsafeBytes(of: magic.littleEndian) { d.append(contentsOf: $0) }
        for p in packets {
            let e = p.encoded()
            withUnsafeBytes(of: UInt32(e.count).littleEndian) { d.append(contentsOf: $0) }
            d.append(e)
        }
        try d.write(to: url, options: .atomic)
    }
}
