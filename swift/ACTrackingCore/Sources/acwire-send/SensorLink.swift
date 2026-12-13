// The sensor end of the Air Control wire: one UDP flow to the host, found by Bonjour or given as
// host:port, that carries hand and preview packets out and answers the host's time-probe pings.
//
// This one file is compiled into two programs: the `acwire-send` replay tool (macOS, where `--selfcheck`
// exercises it end to end over the loopback) and the ACProbe app's stream mode (iOS; listed as a source
// in apps/ACProbe/project.yml). It depends only on Network.framework and ACWire.
//
// Threading: every method may be called from any thread. Connection management and ping answering run
// on the link's private serial queue; `sendHand` is cheap enough for a real-time thread (one lock, one
// `Data` of at most 564 bytes, because `NWConnection.send` only takes `Data`; see `sendCost`).
//
// Reconnection: a failed connection is replaced after `retryDelay`. With Bonjour the browser keeps
// running, the connection follows the first advertised host, and is dropped when that host disappears.
// If pings have been arriving and then stop for `staleAfter` seconds the connection is rebuilt as well
// (the host app may have restarted and lost the flow); a host that never pings is never churned.
import ACWire
import Foundation
import Network

final class SensorLink: @unchecked Sendable {
    enum Target: CustomStringConvertible {
        case hostPort(String, UInt16)
        case bonjour(type: String)

        var description: String {
            switch self {
            case .hostPort(let h, let p): return "\(h):\(p)"
            case .bonjour(let t): return "bonjour \(t)"
            }
        }
    }

    struct Counters {
        var handPackets = 0
        var handBytes = 0
        var previews = 0
        var previewBytes = 0
        var pingsAnswered = 0
        var otherMessages = 0
        var sendErrors = 0
        var droppedNotReady = 0
        var connections = 0
        var connected = false
        var endpoint = ""
        var lastPingNs: UInt64 = 0
    }

    let target: Target
    var retryDelay: TimeInterval = 1.0
    var staleAfter: TimeInterval = 5.0
    /// Restrict to one interface type (the self-check uses `.loopback`).
    var requiredInterface: NWInterface.InterfaceType?
    var cableOnly = false
    /// State changes, for logs. Called on the link's queue.
    var onEvent: ((String) -> Void)?

    private let queue = DispatchQueue(label: "aircontrol.sensorlink", qos: .userInteractive)
    private let lock = NSLock()
    private var counters = Counters()
    private var connection: NWConnection?          // guarded by `lock` for readers; mutated on `queue`
    private var connectionReady = false             // guarded by `lock`
    private var connectionStartedNs: UInt64 = 0
    private var browser: NWBrowser?
    private var browseResult: NWEndpoint?
    private var running = false
    private var watchdog: DispatchSourceTimer?

    init(target: Target) { self.target = target }

    var snapshot: Counters { lock.lock(); defer { lock.unlock() }; return counters }

    func start() {
        queue.async { [self] in
            guard !running else { return }
            running = true
            switch target {
            case .hostPort(let h, let p):
                connect(to: .hostPort(host: NWEndpoint.Host(h), port: NWEndpoint.Port(rawValue: p) ?? 47470))
            case .bonjour(let type):
                startBrowser(type: type)
            }
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 1, repeating: 1)
            t.setEventHandler { [weak self] in self?.checkStale() }
            t.resume()
            watchdog = t
        }
    }

    func stop() {
        queue.sync {
            running = false
            watchdog?.cancel(); watchdog = nil
            browser?.cancel(); browser = nil
            dropConnection()
        }
    }

    // MARK: sending

    /// Sends one encoded hand packet. Returns false (and counts a drop) when no connection is ready.
    @discardableResult
    func sendHand(_ bytes: UnsafeRawBufferPointer) -> Bool {
        lock.lock()
        guard let c = connection, connectionReady else {
            counters.droppedNotReady += 1
            lock.unlock()
            return false
        }
        counters.handPackets += 1
        counters.handBytes += bytes.count
        lock.unlock()
        // NWConnection only accepts Data: one allocation and a copy of <= 564 bytes per packet.
        c.send(content: Data(bytes: bytes.baseAddress!, count: bytes.count), completion: .idempotent)
        return true
    }

    @discardableResult
    func sendPreview(_ data: Data) -> Bool {
        lock.lock()
        guard let c = connection, connectionReady else { lock.unlock(); return false }
        counters.previews += 1
        counters.previewBytes += data.count
        lock.unlock()
        c.send(content: data, completion: .contentProcessed { [weak self] e in
            if e != nil { self?.bump { $0.sendErrors += 1 } }
        })
        return true
    }

    private func bump(_ f: (inout Counters) -> Void) { lock.lock(); f(&counters); lock.unlock() }

    // MARK: connection management (on `queue`)

    private func parameters() -> NWParameters {
        let p = NWParameters.udp
        p.serviceClass = .interactiveVideo   // latency-sensitive traffic class
        // The USB link can be classified as "other" on an iPhone.
        if cableOnly { p.prohibitedInterfaceTypes = [.wifi, .cellular] }
        if let i = requiredInterface { p.requiredInterfaceType = i }
        return p
    }

    private func startBrowser(type: String) {
        let b = NWBrowser(for: .bonjour(type: type, domain: nil), using: parameters())
        b.stateUpdateHandler = { [weak self] s in
            guard let self else { return }
            switch s {
            case .failed(let e):
                self.onEvent?("browser failed: \(e); restarting")
                b.cancel()
                self.queue.asyncAfter(deadline: .now() + self.retryDelay) { [weak self] in
                    guard let self, self.running else { return }
                    self.startBrowser(type: type)
                }
            case .waiting(let e): self.onEvent?("browser waiting: \(e)")
            default: break
            }
        }
        b.browseResultsChangedHandler = { [weak self] results, _ in self?.browseChanged(results) }
        browser = b
        b.start(queue: queue)
        onEvent?("browsing for \(type)")
    }

    private func browseChanged(_ results: Set<NWBrowser.Result>) {
        guard running else { return }
        if let current = browseResult, !results.contains(where: { $0.endpoint == current }) {
            onEvent?("host \(current) disappeared")
            browseResult = nil
            dropConnection()
        }
        if browseResult == nil, let first = results.sorted(by: { "\($0.endpoint)" < "\($1.endpoint)" }).first {
            browseResult = first.endpoint
            onEvent?("found host \(first.endpoint)")
            connect(to: first.endpoint)
        }
    }

    private func connect(to endpoint: NWEndpoint) {
        dropConnection()
        let c = NWConnection(to: endpoint, using: parameters())
        c.stateUpdateHandler = { [weak self, weak c] s in
            guard let self, let c else { return }
            self.connectionState(c, s, endpoint)
        }
        lock.lock()
        connection = c
        connectionReady = false
        counters.connections += 1
        counters.endpoint = "\(endpoint)"
        lock.unlock()
        connectionStartedNs = wireNowNs()
        c.start(queue: queue)
        receive(on: c)
    }

    private func connectionState(_ c: NWConnection, _ s: NWConnection.State, _ endpoint: NWEndpoint) {
        lock.lock()
        let isCurrent = connection === c
        lock.unlock()
        guard isCurrent else { return }
        switch s {
        case .ready:
            lock.lock(); connectionReady = true; counters.connected = true; lock.unlock()
            onEvent?("connected to \(c.currentPath?.remoteEndpoint.map { "\($0)" } ?? "\(endpoint)")")
        case .failed(let e):
            onEvent?("connection failed: \(e); retrying in \(retryDelay) s")
            dropConnection()
            scheduleReconnect()
        case .waiting(let e):
            // UDP "waiting" usually means no route; NWConnection retries by itself, but a rebuilt flow
            // also picks up a new address after a network change.
            onEvent?("connection waiting: \(e)")
            lock.lock(); connectionReady = false; counters.connected = false; lock.unlock()
        case .cancelled:
            break
        default:
            break
        }
    }

    private func scheduleReconnect() {
        queue.asyncAfter(deadline: .now() + retryDelay) { [weak self] in
            guard let self, self.running else { return }
            self.lock.lock(); let has = self.connection != nil; self.lock.unlock()
            if has { return }
            switch self.target {
            case .hostPort(let h, let p):
                self.connect(to: .hostPort(host: NWEndpoint.Host(h), port: NWEndpoint.Port(rawValue: p) ?? 47470))
            case .bonjour:
                if let e = self.browseResult { self.connect(to: e) }   // otherwise wait for the browser
            }
        }
    }

    private func dropConnection() {
        lock.lock()
        let c = connection
        connection = nil
        connectionReady = false
        counters.connected = false
        lock.unlock()
        c?.stateUpdateHandler = nil
        c?.cancel()
    }

    private func checkStale() {
        guard running else { return }
        let snap = snapshot
        guard snap.connected, snap.lastPingNs > 0 else { return }
        let now = wireNowNs()
        let quiet = Double(now &- snap.lastPingNs) / 1e9
        let age = Double(now &- connectionStartedNs) / 1e9
        if quiet > staleAfter && age > staleAfter {
            onEvent?(String(format: "no ping for %.1f s; rebuilding the connection", quiet))
            dropConnection()
            switch target {
            case .hostPort: scheduleReconnect()
            case .bonjour:
                // Re-resolve: the host may have come back on another address or port.
                browseResult = nil
                if let b = browser, case .bonjour(let type) = target {
                    b.cancel(); browser = nil
                    startBrowser(type: type)
                }
            }
        }
    }

    // MARK: receiving (time probes)

    private func receive(on c: NWConnection) {
        c.receiveMessage { [weak self, weak c] data, _, _, error in
            let t1 = wireNowNs()
            guard let self, let c else { return }
            if let data, !data.isEmpty { self.handle(data, receivedAt: t1, on: c) }
            if error == nil, c.state != .cancelled {
                self.receive(on: c)
            }
        }
    }

    private func handle(_ data: Data, receivedAt t1: UInt64, on c: NWConnection) {
        if let probe = TimeProbe(data), !probe.isPong {
            let pong = probe.pong(receivedAt: t1, sentAt: wireNowNs())
            c.send(content: pong.encoded(), completion: .idempotent)
            bump { $0.pingsAnswered += 1; $0.lastPingNs = t1 }
        } else {
            bump { $0.otherMessages += 1 }
        }
    }
}
