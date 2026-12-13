// Surface Mode on the wire: one datagram per picture from a phone that looks at the desk.
//
//   "ACS1"  surface packet  (sensor -> host)
//
// It carries the hands AND the geometry of the picture they were seen in (the camera's pinhole, where the
// camera is, the desk's plane) and, where the phone has a depth sensor, how far each landmark is from the
// camera. They travel together because they only mean something together: a landmark is a place in a
// picture, and where that is on the desk depends on the camera of that same picture. A phone in Surface
// Mode sends these instead of hand packets, so the host needs no rule for which phone's hands are which:
// "ACH1" is a hand in the air, "ACS1" is the desk.
//
// The host does the arithmetic (`ACSurface`), so that a recording of these packets can be worked through
// again with better geometry or a better contact rule, without the phone.
//
// Layout, little-endian:
//     0  u32  magic "ACS1"
//     4  u16  version (1)
//     6  u16  flags (`Flags`)
//     8  u32  seq
//    12  u8   hand count (0...2), then three zero bytes
//    16  u64  capture time, sender's clock, ns
//    24  u64  send time, sender's clock, ns
//    32  u16  picture width, u16 picture height (pixels; landmarks are 0...1 of these)
//    36  f32  focal length x, y (pixels)
//    44  f32  principal point x, y (pixels)
//    52  f32  x 12: the camera in the world, as ARKit holds it: its right, its up, its back, its place (m)
//   100  f32  x 4: the desk's plane in the world: n.x, n.y, n.z, d with n · X + d = 0, n pointing up
//   116  per hand: presence f32, handedness f32, 63 f32 landmarks, then 21 u16 depths in millimetres
//        (0: not known)
// At most 720 bytes.
import Foundation
import simd

extension WireMagic {
    public static let surface: UInt32 = 0x3153_4341      // "ACS1"
}

public struct SurfacePacket: Equatable, Sendable {
    public static let version: UInt16 = 1
    public static let headerBytes = 116
    public static let handBytes = WireHand.byteCount + 21 * 2
    public static let maxBytes = headerBytes + 2 * handBytes

    public struct Flags: OptionSet, Sendable {
        public let rawValue: UInt16
        public init(rawValue: UInt16) { self.rawValue = rawValue }
        /// The depths come from a depth sensor (otherwise they are all 0).
        public static let hasDepth = Flags(rawValue: 1)
        /// The plane is one the phone's world tracking found and follows.
        public static let planeTracked = Flags(rawValue: 2)
        /// The plane is a guess from the depth in the middle of the picture, level with gravity.
        public static let planeFromDepth = Flags(rawValue: 4)
        /// The phone's world tracking is working normally (otherwise the camera's place is not to be trusted).
        public static let tracking = Flags(rawValue: 8)
        static let all: Flags = [.hasDepth, .planeTracked, .planeFromDepth, .tracking]
    }

    public struct Hand: Equatable, Sendable {
        public var hand: WireHand
        /// Millimetres from the camera along the way it looks, per landmark; 0 where not known.
        public var depths: [UInt16]
        public init(hand: WireHand, depths: [UInt16] = Array(repeating: 0, count: 21)) {
            self.hand = hand
            self.depths = depths.count == 21 ? depths : Array(repeating: 0, count: 21)
        }
    }

    public var seq: UInt32
    public var captureTimeNs: UInt64
    public var sendTimeNs: UInt64
    public var flags: Flags
    public var imageWidth: UInt16
    public var imageHeight: UInt16
    public var focal: SIMD2<Float>
    public var centre: SIMD2<Float>
    /// The camera's right, up, back and place: the first three rows of the four columns of its transform.
    public var camera: [SIMD3<Float>]
    public var plane: SIMD4<Float>
    public var hands: [Hand]

    public init(seq: UInt32, captureTimeNs: UInt64, sendTimeNs: UInt64, flags: Flags, imageWidth: Int, imageHeight: Int,
                focal: SIMD2<Float>, centre: SIMD2<Float>, camera: [SIMD3<Float>], plane: SIMD4<Float>, hands: [Hand]) {
        precondition(camera.count == 4 && hands.count <= 2)
        self.seq = seq; self.captureTimeNs = captureTimeNs; self.sendTimeNs = sendTimeNs; self.flags = flags
        self.imageWidth = UInt16(clamping: imageWidth); self.imageHeight = UInt16(clamping: imageHeight)
        self.focal = focal; self.centre = centre; self.camera = camera; self.plane = plane; self.hands = hands
    }

    public var byteCount: Int { Self.headerBytes + hands.count * Self.handBytes }

    public func encoded() -> Data {
        var d = Data(count: byteCount)
        d.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            var o = 0
            func put<T: FixedWidthInteger>(_ v: T) { buffer.storeBytes(of: v.littleEndian, toByteOffset: o, as: T.self); o += MemoryLayout<T>.size }
            func putF(_ v: Float) { put(v.bitPattern) }
            put(WireMagic.surface); put(Self.version); put(flags.rawValue)
            put(seq); put(UInt8(hands.count)); put(UInt8(0)); put(UInt16(0))
            put(captureTimeNs); put(sendTimeNs)
            put(imageWidth); put(imageHeight)
            putF(focal.x); putF(focal.y); putF(centre.x); putF(centre.y)
            for c in camera { putF(c.x); putF(c.y); putF(c.z) }
            putF(plane.x); putF(plane.y); putF(plane.z); putF(plane.w)
            for h in hands {
                putF(h.hand.presence); putF(h.hand.handednessRaw)
                for i in 0..<63 { putF(h.hand.landmarks[i]) }
                for z in h.depths { put(z) }
            }
        }
        return d
    }

    /// Nil when the bytes are not exactly one surface packet of this version: wrong magic or version, a length
    /// that does not match the hand count, flags or reserved bytes this version does not define, a picture of
    /// no size, or a number that is not finite. Whether the numbers make sense as a camera over a desk is for
    /// the consumer to judge.
    public init?(_ data: Data) {
        guard data.count >= Self.headerBytes else { return nil }
        let parsed: SurfacePacket? = data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var o = 0
            func get<T: FixedWidthInteger>(_: T.Type) -> T {
                let v = T(littleEndian: bytes.loadUnaligned(fromByteOffset: o, as: T.self)); o += MemoryLayout<T>.size; return v
            }
            var finite = true
            func getF() -> Float { let f = Float(bitPattern: get(UInt32.self)); finite = finite && f.isFinite; return f }
            guard get(UInt32.self) == WireMagic.surface, get(UInt16.self) == Self.version else { return nil }
            let flags = Flags(rawValue: get(UInt16.self))
            let seq = get(UInt32.self)
            let n = Int(get(UInt8.self))
            guard get(UInt8.self) == 0, get(UInt16.self) == 0, n <= 2, flags.isSubset(of: .all),
                  bytes.count == Self.headerBytes + n * Self.handBytes else { return nil }
            let capture = get(UInt64.self), send = get(UInt64.self)
            let w = get(UInt16.self), h = get(UInt16.self)
            let focal = SIMD2(getF(), getF()), centre = SIMD2(getF(), getF())
            let camera = (0..<4).map { _ in SIMD3(getF(), getF(), getF()) }
            let plane = SIMD4(getF(), getF(), getF(), getF())
            var hands: [Hand] = []
            for _ in 0..<n {
                let p = getF(), s = getF()
                var lm = SIMD64<Float>(repeating: 0)
                for i in 0..<63 { lm[i] = getF() }
                let depths = (0..<21).map { _ in get(UInt16.self) }
                hands.append(Hand(hand: WireHand(presence: p, handednessRaw: s, landmarks: lm), depths: depths))
            }
            guard finite, w > 0, h > 0 else { return nil }
            return SurfacePacket(seq: seq, captureTimeNs: capture, sendTimeNs: send, flags: flags, imageWidth: Int(w), imageHeight: Int(h),
                                 focal: focal, centre: centre, camera: camera, plane: plane, hands: hands)
        }
        guard let parsed else { return nil }
        self = parsed
    }
}

/// A recorded surface session: "ACSR", then repeated [u64 arrival time, host clock, ns][u32 length][bytes],
/// where the bytes are a datagram as it arrived: a surface packet, or a preview JPEG's packet. Written by the
/// host while a phone looks at the desk, so that everything downstream can be run again on what was seen.
public enum SurfaceRecording {
    public static let magic: UInt32 = 0x5253_4341       // "ACSR"

    public static func header() -> Data { withUnsafeBytes(of: magic.littleEndian) { Data($0) } }

    public static func entry(_ datagram: Data, arrivedNs: UInt64) -> Data {
        var d = Data(capacity: 12 + datagram.count)
        withUnsafeBytes(of: arrivedNs.littleEndian) { d.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(datagram.count).littleEndian) { d.append(contentsOf: $0) }
        d.append(datagram)
        return d
    }

    /// Every entry of a recording, in order. A cut-off last entry (a session that ended abruptly) is left out.
    public static func read(_ url: URL) throws -> [(arrivedNs: UInt64, datagram: Data)] {
        let d = try Data(contentsOf: url, options: .mappedIfSafe)
        guard d.count >= 4, d.prefix(4) == header() else { throw CocoaError(.fileReadCorruptFile) }
        var out: [(UInt64, Data)] = []
        var o = 4
        while o + 12 <= d.count {
            let t = d.subdata(in: o..<(o + 8)).withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)) }
            let n = Int(d.subdata(in: (o + 8)..<(o + 12)).withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) })
            o += 12
            guard n > 0, o + n <= d.count else { break }
            out.append((t, d.subdata(in: o..<(o + n))))
            o += n
        }
        return out
    }
}
