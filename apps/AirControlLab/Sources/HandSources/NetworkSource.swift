import ACWire
import AppKit
import Foundation
import Network
import Observation

/// The iPhone sensor over UDP: listens on 47470 and advertises `_aircontrol._udp`. Hand packets feed the
/// pipeline immediately (latest wins, nothing is queued), preview JPEGs become the live picture, and the host
/// pings every sender 4 times a second to estimate the clock offset from the pong with the smallest round trip.
@MainActor @Observable final class NetworkSource: HandSource {
    let kind = SourceKind.network
    private(set) var status = "Off"
    private(set) var isActive = false
    private(set) var receiving = false
    private(set) var senderName: String?
    /// Latest preview picture (decoded off the main thread).
    private(set) var preview: CGImage?
    /// The Bonjour name the system confirmed, once it has. macOS only registers the service after the user
    /// has allowed Local Network access for this app; until then a phone cannot find or reach the Mac.
    private(set) var advertisedName: String?
    @ObservationIgnored private var server: UDPServer?
    /// A phone in Surface Mode: its packets (with their time on this Mac's clock) and its pictures, on the main actor.
    @ObservationIgnored var onSurface: ((SurfacePacket, Double) -> Void)?
    @ObservationIgnored var onSurfacePreview: ((CGImage) -> Void)?
    /// A second phone began to send its desk while the first is still sending: it is not used.
    @ObservationIgnored var onSurfaceIgnored: (() -> Void)?
    /// The desk now comes over a new connection: another phone, or the same one's app started again.
    @ObservationIgnored var onSurfaceNew: (() -> Void)?
    @ObservationIgnored private var statusTimer: Timer?
    @ObservationIgnored private var listeningSince: Date?
    /// A phone in Surface Mode is sending (it sends no hands in the air, so `receiving` says nothing of it).
    @ObservationIgnored private var surfaceAt: Date?
    private static let surfaceText = "Receiving the desk from an iPhone (Surface Mode: see Desk)"

    private var waitingText: String {
        if UDPServer.deskAddress != nil { return "Waiting for the iPhone over USB" }
        if let p = UDPServer.otherPort { return "Waiting on UDP \(p): a test copy that no phone is told about (AIRCONTROL_PORT)" }
        if let n = advertisedName { return "Waiting for iPhone… UDP \(WireService.defaultPort), visible on the network as “\(n)”" }
        if let t = listeningSince, Date().timeIntervalSince(t) > 3 {
            return "Listening on UDP \(WireService.defaultPort) but NOT visible on the network: allow Local Network access for Air Control Lab (System Settings › Privacy & Security › Local Network), then switch the source off and on"
        }
        return "Waiting for iPhone… listening on UDP \(WireService.defaultPort), registering \(WireService.type)"
    }

    func start(pipeline: HandPipeline) {
        isActive = true
        let s = UDPServer(pipeline: pipeline)
        // (a server that has been stopped and replaced has nothing more to show or say)
        s.onPreview = { [weak s] img in DispatchQueue.main.async { [weak self] in if let self, self.server === s { self.preview = img } } }
        s.onState = { [weak s] st in DispatchQueue.main.async { [weak self] in if let self, self.server === s { self.apply(st) } } }
        s.onSurface = { [weak s] p, t in DispatchQueue.main.async { [weak self] in
            guard let self, self.server === s else { return }
            self.surfaceAt = Date()
            if !self.receiving, self.status != Self.surfaceText { self.status = Self.surfaceText }
            self.onSurface?(p, t)
        } }
        s.onSurfacePreview = { [weak s] img in DispatchQueue.main.async { [weak self] in if let self, self.server === s { self.onSurfacePreview?(img) } } }
        s.onSurfaceIgnored = { [weak s] in DispatchQueue.main.async { [weak self] in if let self, self.server === s { self.onSurfaceIgnored?() } } }
        s.onSurfaceNew = { [weak s] in DispatchQueue.main.async { [weak self] in if let self, self.server === s { self.onSurfaceNew?() } } }
        server = s
        advertisedName = nil; listeningSince = Date()
        s.start()
        status = waitingText
        // (a phone in Surface Mode that went quiet: back to saying what is being waited for)
        statusTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, let at = self.surfaceAt, Date().timeIntervalSince(at) > 1.5 else { return }
                self.surfaceAt = nil
                if self.isActive, !self.receiving { self.status = self.waitingText }
            }
        }
        // the registration result arrives by callback, or never: re-evaluate the waiting text for a few seconds
        for delay in [3.5, 8.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.isActive, !self.receiving else { return }
                self.status = self.waitingText
            }
        }
    }

    func stop() {
        isActive = false
        server?.stop(); server = nil
        statusTimer?.invalidate(); statusTimer = nil; surfaceAt = nil
        receiving = false; preview = nil; senderName = nil; advertisedName = nil; listeningSince = nil
        status = "Off"
    }

    private func apply(_ st: UDPServer.State) {
        guard isActive else { return }
        switch st {
        case .failed(let e): status = "Listener failed: \(e)"; receiving = false
        case .listening: if !receiving { status = waitingText }
        case .advertised(let name): advertisedName = name; if !receiving { status = waitingText }
        case .receiving(let name): receiving = true; senderName = name; status = "Receiving from \(name)"
        case .idle: receiving = false; status = "Sender went quiet. " + waitingText
        }
    }
}

/// Whose hands a network source uses, decided apart from the sockets so that it can be checked without any
/// (`RoutingSelfCheck`). One connection at a time: hands from a second sender are ignored while the owner is
/// sending; when the owner's connection is replaced, or it has sent nothing the pipeline took for a second,
/// another one is let in, and the stream starts again: its clock, its sequence numbers and its hands are its
/// own. Giving the hands up and taking them over are two things (review 10, finding 20): a replaced owner is
/// revoked at once, and whoever sends hands next acquires a stream that was already started again, without
/// starting it a second time. A picture, a clock answer and the name shown are the owner's only.
struct HandOwnership {
    private(set) var owner: Int?
    /// The last time the pipeline TOOK a packet of the owner's: a sender that only repeats itself, or whose
    /// packets all come too late, is not sending hands.
    private var ownerSeen: UInt64 = 0
    /// The stream was started again when the owner was revoked, and nothing has been taken since.
    private var cleared = false
    static let giveWayNs: UInt64 = 1_000_000_000

    enum Decision: Equatable {
        /// The packet is the owner's.
        case owners
        /// Its sender is the owner from here on. `restart`: the stream still holds the owner before, and must
        /// be started again first.
        case acquired(restart: Bool)
        /// Somebody else owns the hands and is sending them.
        case refused
    }

    /// A hand packet came from connection `peer`.
    mutating func hand(from peer: Int, at now: UInt64) -> Decision {
        if owner == peer { return .owners }
        if owner != nil, now &- ownerSeen < Self.giveWayNs { return .refused }
        let restart = !(owner == nil && cleared)
        owner = peer; ownerSeen = now; cleared = false
        return .acquired(restart: restart)
    }

    /// The pipeline took a packet of the owner's.
    mutating func took(at now: UInt64) { ownerSeen = now }

    /// Connection `peer` is over (another one took its place). True: it owned the hands; nobody does now, and
    /// the caller starts the stream again.
    mutating func ended(_ peer: Int) -> Bool {
        guard owner == peer else { return false }
        owner = nil; cleared = true
        return true
    }

    func isOwner(_ peer: Int) -> Bool { owner == peer }
}

/// All networking on one serial queue.
final class UDPServer: @unchecked Sendable {
    enum State { case listening, advertised(String), receiving(String), idle, failed(String) }

    private let queue = DispatchQueue(label: "lab.net", qos: .userInteractive)
    private weak var pipeline: HandPipeline?
    private var listener: NWListener?
    private var peers: [String: Peer] = [:]
    private var pingTimer: DispatchSourceTimer?
    private var probes: [(at: UInt64, offset: Int64, rtt: Int64)] = []
    private var bestOffset: Int64?
    private var bestRTT: Int64?
    private var decodingPreview = false
    private var wasReceiving = false
    /// The picture to show (nil: none, the sender changed and the new one has not sent one yet).
    var onPreview: ((CGImage?) -> Void)?
    var onState: ((State) -> Void)?
    /// A phone that looks at the desk (Surface Mode): its packets with their capture time on this Mac's clock
    /// (seconds; the arrival time until its clock has been measured), and its pictures. Such a phone sends no
    /// hand packets, so it never owns the hands in the air: both kinds of phone can be connected at once.
    var onSurface: ((SurfacePacket, Double) -> Void)?
    var onSurfacePreview: ((CGImage) -> Void)?
    private var surfacePeers: [Int: (offset: Int64?, roundTrip: Int64, at: UInt64)] = [:]
    /// The one phone whose desk is used, and when it last sent. A second phone in Surface Mode is not mixed in:
    /// its frames would be taken for the first one's (seen on the loopback with two senders: every finger
    /// flickered into taps, and nothing put on the desk was found). It takes over once the first has been
    /// quiet for two seconds.
    private var surfaceOwner: (serial: Int, at: UInt64)?
    private var surfaceIgnored: Set<Int> = []
    var onSurfaceIgnored: (() -> Void)?
    var onSurfaceNew: (() -> Void)?
    private var surfaceRecorder: SurfaceRecorder?
    private var surfacePreviews = PreviewReassembler()
    private var decodingSurfacePreview = false

    private final class Peer {
        let connection: NWConnection
        /// This connection's own number: two connections from the same address are two senders (the phone
        /// connected again: its clock and its sequence numbers start over).
        let serial: Int
        var lastSeen: UInt64
        init(_ c: NWConnection, _ serial: Int, _ t: UInt64) { connection = c; self.serial = serial; lastSeen = t }
    }
    private var nextPeerSerial = 1

    /// The pipeline's source token when this server started: its packets are dropped once another source has taken over.
    private let epoch: Int
    init(pipeline: HandPipeline) { self.pipeline = pipeline; epoch = pipeline.epoch }
    /// The one connection whose hands are used (see `HandOwnership`).
    private var hands = HandOwnership()
    /// The owner's stream, kept on disk (see `LiveRecorder`).
    private var recorder: LiveRecorder?

    /// `AIRCONTROL_PORT=<n>`: a second copy of the app beside the one in use (a check on the loopback). It listens
    /// there and is not announced, so that no phone finds it.
    static let deskAddress = ProcessInfo.processInfo.environment["AIRCONTROL_DESK_ADDRESS"]
    static let otherPort: UInt16? = ProcessInfo.processInfo.environment["AIRCONTROL_PORT"].flatMap { UInt16($0) }

    func start() {
        queue.async { [self] in
            do {
                let params = NWParameters.udp
                params.allowLocalEndpointReuse = true
                let other = Self.otherPort.flatMap { NWEndpoint.Port(rawValue: $0) }
                let port = other ?? NWEndpoint.Port(rawValue: WireService.defaultPort)!
                let l: NWListener
                if let address = Self.deskAddress {
                    guard let ip = IPv4Address(address) else { onState?(.failed("Invalid USB address")); return }
                    params.requiredLocalEndpoint = .hostPort(host: .ipv4(ip), port: port)
                    params.prohibitedInterfaceTypes = [.wifi, .cellular]
                    l = try NWListener(using: params)
                } else {
                    l = try NWListener(using: params, on: port)
                    if other == nil { l.service = NWListener.Service(type: WireService.type) }
                }
                l.stateUpdateHandler = { [weak self] st in
                    switch st {
                    case .ready: self?.onState?(.listening)
                    case .failed(let e): self?.onState?(.failed(e.localizedDescription))
                    default: break
                    }
                }
                l.serviceRegistrationUpdateHandler = { [weak self] change in
                    if case .add(let endpoint) = change, case .service(let name, _, _, _) = endpoint { self?.onState?(.advertised(name)) }
                }
                l.newConnectionHandler = { [weak self] c in self?.accept(c) }
                l.start(queue: queue)
                listener = l
            } catch {
                onState?(.failed(error.localizedDescription))
            }
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 0.25, repeating: .milliseconds(250))
            t.setEventHandler { [weak self] in self?.pingAll() }
            t.resume()
            pingTimer = t
        }
    }

    func stop() {
        queue.async { [self] in
            pingTimer?.cancel(); pingTimer = nil
            listener?.cancel(); listener = nil
            for p in peers.values { p.connection.cancel() }
            peers.removeAll()
            recorder = nil
        }
    }

    private func accept(_ c: NWConnection) {
        let key = "\(c.endpoint)"
        let now = wireNowNs()
        if let old = peers[key] {
            old.connection.cancel()
            // The sender whose hands were used connected again from the same place: its old stream is over by
            // its own doing (review 07, finding 11), so its hands, its clock and its picture go now, and a
            // picture of it still being decoded is not shown (it is no longer the connection at its address:
            // see the preview case). Who sends the hands next is whoever sends a hand packet first, the new
            // connection or another sender. It is not the new connection by right (review 09, finding 9: a
            // connection that reconnected and sent nothing kept a working sender out for a second, and for as
            // long as it kept reconnecting).
            if hands.ended(old.serial) {
                recorder = nil
                pipeline?.reset(stats: true, epoch: epoch, newProducer: true)
                probes.removeAll(); bestOffset = nil; bestRTT = nil
                onPreview?(nil)
            }
        }
        peers[key] = Peer(c, nextPeerSerial, now)
        nextPeerSerial += 1
        c.start(queue: queue)
        receive(c, key: key)
    }

    private func receive(_ c: NWConnection, key: String) {
        c.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            // a connection that has been replaced has nothing more to say
            guard self.peers[key]?.connection === c else { return }
            if let data, !data.isEmpty { self.handle(data, from: key) }
            if error == nil { self.receive(c, key: key) }
        }
    }

    private func handle(_ data: Data, from key: String) {
        let now = wireNowNs()
        guard let peer = peers[key] else { return }
        peer.lastSeen = now
        guard data.count >= 4 else { return }
        let magic = data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
        switch magic {
        case WireMagic.hand:
            guard let p = HandPacket(data) else { return }
            switch hands.hand(from: peer.serial, at: now) {
            case .refused: return
            case .owners: break
            case .acquired(let restart):
                // another sender: nothing of the one before carries over, neither its hands and clock nor its
                // loss count, and whoever was acting on its hands is told they are somebody else's now (once:
                // a stream already started again when the owner before was revoked is not started twice)
                if restart { pipeline?.reset(stats: true, epoch: epoch, newProducer: true) }
                probes.removeAll(); bestOffset = nil; bestRTT = nil
                onPreview?(nil)
                // said on every change of owner, not only the first time anything is received
                wasReceiving = true
                onState?(.receiving(key))
                recorder = LiveRecorder(at: now)        // a stream of its own, a take of its own
            }
            recorder?.hand(data, at: now)
            var age: Double?
            if let off = bestOffset {
                let hostCapture = Int64(bitPattern: p.captureTimeNs) &+ off
                age = Double(Int64(bitPattern: now) &- hostCapture) / 1e6
            }
            if pipeline?.ingest(p, time: Double(p.captureTimeNs) * 1e-9, ageMs: age, epoch: epoch) == true { hands.took(at: now) }
        case WireMagic.surface:
            guard let p = SurfacePacket(data) else { return }
            if let owner = surfaceOwner, owner.serial != peer.serial, now &- owner.at < 2_000_000_000 {
                if surfaceIgnored.insert(peer.serial).inserted { onSurfaceIgnored?() }
                return
            }
            if surfaceOwner?.serial != peer.serial { surfacePreviews = PreviewReassembler(); onSurfaceNew?() }
            surfaceOwner = (peer.serial, now)
            surfaceIgnored.remove(peer.serial)
            if surfacePeers[peer.serial] == nil {
                surfacePeers[peer.serial] = (nil, .max, now)
                surfaceRecorder = SurfaceRecorder(at: now)       // a session of its own, kept like a live take
            }
            surfaceRecorder?.write(data, at: now)
            let offset = surfacePeers[peer.serial]?.offset
            let host = offset.map { Double(Int64(bitPattern: p.captureTimeNs) &+ $0) * 1e-9 } ?? Double(now) * 1e-9
            onSurface?(p, host)
        case WireMagic.preview where surfaceOwner?.serial == peer.serial,
             WireMagic.previewChunk where surfaceOwner?.serial == peer.serial:
            guard let pv = surfacePreviews.receive(data, at: now) else { return }
            surfaceRecorder?.write(magic == WireMagic.preview ? data : pv.encoded(), at: now, picture: true)
            guard !decodingSurfacePreview else { return }
            decodingSurfacePreview = true
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let img = NSBitmapImageRep(data: pv.jpeg)?.cgImage
                self?.queue.async {
                    self?.decodingSurfacePreview = false
                    if let img, self?.surfaceOwner?.serial == peer.serial { self?.onSurfacePreview?(img) }
                }
            }
        case WireMagic.time where surfacePeers[peer.serial] != nil:
            guard let probe = TimeProbe(data), probe.isPong else { return }
            let r = probe.offsetAndRoundTrip(receivedAt: now)
            guard r.roundTripNs >= 0, let known = surfacePeers[peer.serial] else { return }
            // the estimate with the shortest round trip in the last ten seconds
            if known.offset == nil || r.roundTripNs <= known.roundTrip || now &- known.at > 10_000_000_000 {
                surfacePeers[peer.serial] = (r.offsetNs, r.roundTripNs, now)
            }
        case WireMagic.preview:
            // the picture shown, and the name, are those of the sender whose hands are used: a sender of
            // pictures alone is not "receiving from" anybody's hands
            guard let pv = PreviewPacket(data), hands.isOwner(peer.serial) else { return }
            pipeline?.notePreview()
            recorder?.preview(pv.jpeg, at: now)
            guard !decodingPreview else { return }     // latest wins: drop previews while one is decoding
            decodingPreview = true
            let sender = peer.serial
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let img = NSBitmapImageRep(data: pv.jpeg)?.cgImage
                self?.queue.async {
                    guard let self else { return }
                    self.decodingPreview = false
                    // decoded while another sender took over, or while its own connection was replaced: its
                    // picture is not shown over somebody else's hands, nor after its stream ended
                    if let img, self.peers[key]?.serial == sender, self.hands.isOwner(sender) { self.onPreview?(img) }
                }
            }
        case WireMagic.time:
            guard let probe = TimeProbe(data), probe.isPong, hands.isOwner(peer.serial) else { return }
            let r = probe.offsetAndRoundTrip(receivedAt: now)
            guard r.roundTripNs >= 0 else { return }
            probes.append((now, r.offsetNs, r.roundTripNs))
            probes.removeAll { now &- $0.at > 10_000_000_000 }      // 10 s window
            if let best = probes.min(by: { $0.rtt < $1.rtt }) { bestOffset = best.offset; bestRTT = best.rtt }
            pipeline?.setClock(offsetMs: bestOffset.map { Double($0) / 1e6 }, roundTripMs: Double(r.roundTripNs) / 1e6,
                               senders: activePeers(now).count)
        default:
            break
        }
    }

    private func activePeers(_ now: UInt64) -> [Peer] { peers.values.filter { now &- $0.lastSeen < 3_000_000_000 } }

    private func pingAll() {
        let now = wireNowNs()
        surfacePreviews.expire(at: now)
        let active = activePeers(now)
        if active.isEmpty, wasReceiving { wasReceiving = false; onState?(.idle) }
        // forget peers silent for a minute
        for (k, p) in peers where now &- p.lastSeen > 60_000_000_000 { p.connection.cancel(); peers[k] = nil }
        for p in active {
            p.connection.send(content: TimeProbe(ping: wireNowNs()).encoded(), completion: .idempotent)
        }
        if active.isEmpty { pipeline?.setClock(offsetMs: nil, roundTripMs: nil, senders: 0); probes.removeAll(); bestOffset = nil }
    }
}

/// What a phone in Surface Mode sent, kept so that the session can be worked through again: one folder per
/// session, `data/captures/surface-<date>-<time>/surface.acsrec` (`SurfaceRecording`: every datagram with when
/// it arrived; at most two pictures a second). Git-ignored like every capture: it shows the person's hands
/// and desk. Nothing is recorded when the repository's `data` folder is not found, or with
/// `AIRCONTROL_NO_RECORD=1`.
final class SurfaceRecorder: @unchecked Sendable {
    private let queue = DispatchQueue(label: "lab.record.surface", qos: .utility)
    private let file: FileHandle
    private var lastPicture: UInt64?

    init?(at now: UInt64, captures: URL? = RepoLocator.root()?.appendingPathComponent("data/captures"), date: Date = Date()) {
        guard let captures, ProcessInfo.processInfo.environment["AIRCONTROL_NO_RECORD"] != "1" else { return nil }
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let folder = captures.appendingPathComponent("surface-" + stamp.string(from: date))
        let url = folder.appendingPathComponent("surface.acsrec")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try SurfaceRecording.header().write(to: url)
            file = try FileHandle(forWritingTo: url)
            try file.seekToEnd()
        } catch { return nil }
    }

    deinit { try? file.close() }

    func write(_ datagram: Data, at now: UInt64, picture: Bool = false) {
        queue.async { [self] in
            if picture {
                if let l = lastPicture, now &- l < 500_000_000 { return }
                lastPicture = now
            }
            try? file.write(contentsOf: SurfaceRecording.entry(datagram, arrivedNs: now))
        }
    }
}
