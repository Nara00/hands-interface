// Wire format between the sensor (iPhone) and the host (Mac). Little-endian, fixed layout, versioned.
// One hand packet is at most 564 bytes, so it always fits a single UDP datagram: landmarks are sent
// latest-wins, never queued behind a lost packet.
//
// Every message starts with a 4-byte magic:
//   "ACH1"  hand packet      (sensor -> host, one per processed frame)
//   "ACP1"  preview frame    (sensor -> host, a small JPEG now and then; for the live view only)
//   "ACP2"  preview chunk    (sensor -> host, one numbered part of a larger JPEG)
//   "ACT1"  time probe       (host -> sensor: ping; sensor -> host: pong) for clock offset and round trip
// Times are nanoseconds on the SENDER's monotonic clock; the host converts with the offset it
// estimates from time probes. Nothing in a packet is ever trusted as a host-clock time.
import Foundation

public enum WireMagic {
    public static let hand: UInt32 = 0x3148_4341     // "ACH1"
    public static let preview: UInt32 = 0x3150_4341  // "ACP1"
    public static let previewChunk: UInt32 = 0x3250_4341  // "ACP2"
    public static let time: UInt32 = 0x3154_4341     // "ACT1"
}

/// One tracked hand: 21 landmarks, x and y normalised to the image (0...1, origin top-left), z in the
/// tracker's relative units. Landmark i occupies lanes 3i...3i+2 of `landmarks` (lane 63 unused).
public struct WireHand: Equatable, Sendable {
    public var presence: Float
    /// Raw handedness score of the landmark model (>= 0.5 means "Right" in MediaPipe's convention).
    public var handednessRaw: Float
    public var landmarks: SIMD64<Float>

    public init(presence: Float, handednessRaw: Float, landmarks: SIMD64<Float>) {
        self.presence = presence
        self.handednessRaw = handednessRaw
        self.landmarks = landmarks
    }

    @inline(__always) public func point(_ i: Int) -> SIMD3<Float> {
        SIMD3(landmarks[3 * i], landmarks[3 * i + 1], landmarks[3 * i + 2])
    }

    public static let byteCount = 8 + 63 * 4
}

public struct HandPacket: Equatable, Sendable {
    public static let version: UInt16 = 1
    public static let headerBytes = 44
    public static let maxBytes = headerBytes + 2 * WireHand.byteCount

    public var seq: UInt32
    /// Sender clock at the frame's capture timestamp.
    public var captureTimeNs: UInt64
    /// Sender clock when the packet was handed to the socket.
    public var sendTimeNs: UInt64
    public var imageWidth: UInt16
    public var imageHeight: UInt16
    public var ranDetector: Bool
    /// Sender-side cost of this frame, microseconds (saturating): camera delivery (capture timestamp to
    /// callback), crop, inference, everything from callback to send.
    public var deliveryMicros: UInt16
    public var cropMicros: UInt16
    public var inferenceMicros: UInt16
    public var processMicros: UInt16
    /// 0, 1 or 2 hands.
    public var handCount: Int
    public var hand0: WireHand
    public var hand1: WireHand

    public static let noHand = WireHand(presence: 0, handednessRaw: 0, landmarks: SIMD64(repeating: 0))

    public init(seq: UInt32, captureTimeNs: UInt64, sendTimeNs: UInt64, imageWidth: Int, imageHeight: Int,
                ranDetector: Bool = false, deliveryMicros: UInt16 = 0, cropMicros: UInt16 = 0, inferenceMicros: UInt16 = 0,
                processMicros: UInt16 = 0, hands: [WireHand] = []) {
        self.seq = seq
        self.captureTimeNs = captureTimeNs
        self.sendTimeNs = sendTimeNs
        self.imageWidth = UInt16(clamping: imageWidth)
        self.imageHeight = UInt16(clamping: imageHeight)
        self.ranDetector = ranDetector
        self.deliveryMicros = deliveryMicros
        self.cropMicros = cropMicros
        self.inferenceMicros = inferenceMicros
        self.processMicros = processMicros
        handCount = min(hands.count, 2)
        hand0 = hands.count > 0 ? hands[0] : Self.noHand
        hand1 = hands.count > 1 ? hands[1] : Self.noHand
    }

    public var hands: [WireHand] { handCount == 0 ? [] : (handCount == 1 ? [hand0] : [hand0, hand1]) }

    /// Encoded size of this packet.
    public var byteCount: Int { Self.headerBytes + handCount * WireHand.byteCount }

    /// Writes the packet into `buffer` (at least `byteCount` bytes) without allocating; returns the size.
    @discardableResult
    public func encode(into buffer: UnsafeMutableRawBufferPointer) -> Int {
        precondition(buffer.count >= byteCount)
        var o = 0
        func put<T: FixedWidthInteger>(_ v: T) { buffer.storeBytes(of: v.littleEndian, toByteOffset: o, as: T.self); o += MemoryLayout<T>.size }
        func putF(_ v: Float) { put(v.bitPattern) }
        put(WireMagic.hand); put(Self.version); put(UInt16(handCount) | (ranDetector ? 0x100 : 0))
        put(seq); put(captureTimeNs); put(sendTimeNs)
        put(imageWidth); put(imageHeight)
        put(deliveryMicros); put(cropMicros); put(inferenceMicros); put(processMicros)
        put(UInt32(0))                                    // reserved
        for k in 0..<handCount {
            let h = k == 0 ? hand0 : hand1
            putF(h.presence); putF(h.handednessRaw)
            for i in 0..<63 { putF(h.landmarks[i]) }
        }
        return o
    }

    public func encoded() -> Data {
        var d = Data(count: byteCount)
        d.withUnsafeMutableBytes { _ = encode(into: $0) }
        return d
    }

    /// Nil when the bytes are not exactly one hand packet of a version this build understands: wrong magic or
    /// version, a length that does not match the hand count, flag bits or reserved bytes this version does not
    /// define, an image of no size, or a number that is not finite. Whether the numbers make sense as a hand is
    /// for the consumer to judge (`InteractionEngine` drops a hand it cannot use).
    public init?(_ bytes: UnsafeRawBufferPointer) {
        guard bytes.count >= Self.headerBytes else { return nil }
        var o = 0
        func get<T: FixedWidthInteger>(_: T.Type) -> T {
            let v = T(littleEndian: bytes.loadUnaligned(fromByteOffset: o, as: T.self)); o += MemoryLayout<T>.size; return v
        }
        func getF() -> Float { Float(bitPattern: get(UInt32.self)) }
        guard get(UInt32.self) == WireMagic.hand, get(UInt16.self) == Self.version else { return nil }
        let flags = get(UInt16.self)
        let n = Int(flags & 0xff)
        guard n <= 2, flags & ~0x1ff == 0, bytes.count == Self.headerBytes + n * WireHand.byteCount else { return nil }
        seq = get(UInt32.self); captureTimeNs = get(UInt64.self); sendTimeNs = get(UInt64.self)
        imageWidth = get(UInt16.self); imageHeight = get(UInt16.self)
        deliveryMicros = get(UInt16.self); cropMicros = get(UInt16.self); inferenceMicros = get(UInt16.self); processMicros = get(UInt16.self)
        guard get(UInt32.self) == 0, imageWidth > 0, imageHeight > 0 else { return nil }
        ranDetector = flags & 0x100 != 0
        handCount = n
        var hs = [Self.noHand, Self.noHand]
        for k in 0..<n {
            let p = getF(), s = getF()
            var lm = SIMD64<Float>(repeating: 0)
            var finite = p.isFinite && s.isFinite
            for i in 0..<63 { lm[i] = getF(); finite = finite && lm[i].isFinite }
            guard finite else { return nil }
            hs[k] = WireHand(presence: p, handednessRaw: s, landmarks: lm)
        }
        hand0 = hs[0]; hand1 = hs[1]
    }

    public init?(_ data: Data) {
        guard let p = data.withUnsafeBytes({ HandPacket($0) }) else { return nil }
        self = p
    }
}

/// A complete JPEG of the camera image, for the live view. Not part of the tracking path.
public struct PreviewPacket: Sendable {
    public static let headerBytes = 24
    public static let maxJPEGBytes = 512 * 1024
    fileprivate static let chunkHeaderBytes = headerBytes + 4
    fileprivate static let chunkBytes = 16 * 1024 - chunkHeaderBytes
    public var seq: UInt32
    public var captureTimeNs: UInt64
    public var width: UInt16
    public var height: UInt16
    public var jpeg: Data

    public init(seq: UInt32, captureTimeNs: UInt64, width: Int, height: Int, jpeg: Data) {
        self.seq = seq; self.captureTimeNs = captureTimeNs
        self.width = UInt16(clamping: width); self.height = UInt16(clamping: height); self.jpeg = jpeg
    }

    private func header(_ magic: UInt32, capacity: Int) -> Data {
        var d = Data(capacity: capacity)
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        put(magic); put(seq); put(captureTimeNs); put(width); put(height); put(UInt32(jpeg.count))
        return d
    }

    /// Keep complete pictures in the original format for recordings and older senders.
    public func encoded() -> Data {
        var d = header(WireMagic.preview, capacity: Self.headerBytes + jpeg.count)
        d.append(jpeg)
        return d
    }

    /// ACP2 repeats the frame metadata and total JPEG length, then adds a zero-based UInt16
    /// index and UInt16 count. Fixed payload sizes except for the tail make gaps detectable.
    public func datagrams() -> [Data]? {
        guard !jpeg.isEmpty, jpeg.count <= Self.maxJPEGBytes else { return nil }
        if Self.headerBytes + jpeg.count <= 16 * 1024 { return [encoded()] }
        let count = (jpeg.count + Self.chunkBytes - 1) / Self.chunkBytes
        return (0..<count).map { index in
            let start = jpeg.startIndex + index * Self.chunkBytes
            let end = min(start + Self.chunkBytes, jpeg.endIndex)
            var d = header(WireMagic.previewChunk, capacity: Self.chunkHeaderBytes + end - start)
            withUnsafeBytes(of: UInt16(index).littleEndian) { d.append(contentsOf: $0) }
            withUnsafeBytes(of: UInt16(count).littleEndian) { d.append(contentsOf: $0) }
            d.append(jpeg[start..<end])
            return d
        }
    }

    public init?(_ data: Data) {
        guard data.count >= Self.headerBytes else { return nil }
        func get<T: FixedWidthInteger>(_ o: Int, _: T.Type) -> T {
            data.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: o, as: T.self)) }
        }
        guard get(0, UInt32.self) == WireMagic.preview else { return nil }
        seq = get(4, UInt32.self); captureTimeNs = get(8, UInt64.self)
        width = get(16, UInt16.self); height = get(18, UInt16.self)
        let n = Int(get(20, UInt32.self))
        guard data.count >= Self.headerBytes + n else { return nil }
        jpeg = data.subdata(in: (data.startIndex + Self.headerBytes)..<(data.startIndex + Self.headerBytes + n))
    }
}

/// One sender, one picture in flight. Remember the newest capture even after delivery or
/// expiry so late duplicates cannot restart it. Only the receiver clock measures the timeout.
public struct PreviewReassembler {
    private var newest: UInt64?
    private var startedNs: UInt64 = 0
    private var pending: PreviewPacket?
    private var received: Set<Int> = []

    public init() {}

    public mutating func expire(at now: UInt64) {
        if pending != nil, now &- startedNs >= 200_000_000 { pending = nil }
    }

    public mutating func receive(_ data: Data, at now: UInt64) -> PreviewPacket? {
        expire(at: now)
        guard data.count >= PreviewPacket.headerBytes else { return nil }
        func get<T: FixedWidthInteger>(_ offset: Int, _: T.Type) -> T {
            data.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: T.self)) }
        }
        let magic = get(0, UInt32.self)
        let capture = get(8, UInt64.self)
        if let newest, capture < newest { return nil }
        if magic == WireMagic.preview {
            guard capture != newest, let frame = PreviewPacket(data) else { return nil }
            newest = capture
            pending = nil
            return frame
        }

        let header = PreviewPacket.chunkHeaderBytes, size = PreviewPacket.chunkBytes
        guard magic == WireMagic.previewChunk, data.count >= header else { return nil }
        let seq = get(4, UInt32.self), width = get(16, UInt16.self), height = get(18, UInt16.self)
        let total = Int(get(20, UInt32.self))
        let index = Int(get(24, UInt16.self)), count = Int(get(26, UInt16.self))
        let offset = index * size
        guard width > 0, height > 0, total > 0, total <= PreviewPacket.maxJPEGBytes,
              count == (total + size - 1) / size, index < count,
              data.count == header + min(size, total - offset) else { return nil }

        if capture != newest {
            newest = capture
            startedNs = now
            received.removeAll(keepingCapacity: true)
            pending = PreviewPacket(seq: seq, captureTimeNs: capture, width: Int(width), height: Int(height),
                                    jpeg: Data(count: total))
        }
        guard pending?.seq == seq, pending?.width == width, pending?.height == height,
              pending?.jpeg.count == total, received.insert(index).inserted else { return nil }
        pending?.jpeg.replaceSubrange(offset..<(offset + data.count - header), with: data.dropFirst(header))
        guard received.count == count else { return nil }
        defer { pending = nil }
        return pending
    }
}

/// Clock probe. The host sends a ping with its own time; the sensor echoes it with its receive and
/// send times. offset = ((t0 - t1) + (t3 - t2)) / 2 is host clock minus sensor clock (add it to a sensor
/// time to get host time; this is what `offsetAndRoundTrip()` computes); round trip =
/// (t3 - t0) - (t2 - t1). The estimate with the smallest round trip is the one to trust.
public struct TimeProbe: Equatable, Sendable {
    public static let byteCount = 32
    public var isPong: Bool
    public var hostSendNs: UInt64          // t0
    public var sensorReceiveNs: UInt64     // t1 (0 in a ping)
    public var sensorSendNs: UInt64        // t2 (0 in a ping)

    public init(ping hostSendNs: UInt64) { isPong = false; self.hostSendNs = hostSendNs; sensorReceiveNs = 0; sensorSendNs = 0 }

    public func pong(receivedAt t1: UInt64, sentAt t2: UInt64) -> TimeProbe {
        var p = self; p.isPong = true; p.sensorReceiveNs = t1; p.sensorSendNs = t2; return p
    }

    public func encoded() -> Data {
        var d = Data(capacity: Self.byteCount)
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        put(WireMagic.time); put(UInt32(isPong ? 1 : 0)); put(hostSendNs); put(sensorReceiveNs); put(sensorSendNs)
        return d
    }

    public init?(_ data: Data) {
        guard data.count >= Self.byteCount else { return nil }
        func get<T: FixedWidthInteger>(_ o: Int, _: T.Type) -> T {
            data.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: o, as: T.self)) }
        }
        guard get(0, UInt32.self) == WireMagic.time else { return nil }
        isPong = get(4, UInt32.self) == 1
        hostSendNs = get(8, UInt64.self); sensorReceiveNs = get(16, UInt64.self); sensorSendNs = get(24, UInt64.self)
    }

    /// Host-side: offset (sensor clock + offset = host clock) and round trip from a pong received at `t3`.
    public func offsetAndRoundTrip(receivedAt t3: UInt64) -> (offsetNs: Int64, roundTripNs: Int64) {
        let a = Int64(bitPattern: hostSendNs &- sensorReceiveNs), b = Int64(bitPattern: t3 &- sensorSendNs)
        let rt = Int64(bitPattern: t3 &- hostSendNs) - Int64(bitPattern: sensorSendNs &- sensorReceiveNs)
        return ((a + b) / 2, rt)
    }
}

/// Monotonic nanoseconds (does not stop while the device sleeps). The one clock every packet uses.
@inline(__always) public func wireNowNs() -> UInt64 { clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) }

/// Bonjour service the HOST advertises and the sensor looks for.
public enum WireService {
    public static let type = "_aircontrol._udp"
    public static let defaultPort: UInt16 = 47470
}
