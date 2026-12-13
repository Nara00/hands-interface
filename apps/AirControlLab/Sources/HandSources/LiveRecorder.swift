import ACWire
import Foundation

/// What the phone sent in a live session, kept so that a session that felt wrong can be looked at afterwards
/// (the one of 2026-12-08 could not: all that was left of it were counts per second). One folder per stream,
/// `data/captures/live-<date>-<time>/`, in the shape of a take, so Replay and `--selftest` open it:
///
///     track.acrec    every hand packet received, in the order it arrived (the format of `TrackRecording`)
///     arrivals.bin   when each one arrived: a little-endian UInt64 per packet, host nanoseconds (`wireNowNs`)
///     previews/      at most two pictures a second, as they came: <milliseconds since the first packet>.jpg
///
/// Written on a queue of its own, a packet per write (a file cut short still ends on a whole packet). The ten
/// most recent `live-` folders are kept, this one included: rename one to keep it for good. Nothing is
/// recorded when the repository's `data` folder is not found, or with `AIRCONTROL_NO_RECORD=1`.
final class LiveRecorder: @unchecked Sendable {
    static let kept = 10
    static let previewEveryNs: UInt64 = 500_000_000
    let folder: URL
    private let queue = DispatchQueue(label: "lab.record", qos: .utility)
    private let track: FileHandle, arrivals: FileHandle
    private let start: UInt64
    private var lastPreview: UInt64?

    /// `captures`: the folder the take goes in (the repository's `data/captures` when nil).
    init?(at now: UInt64, captures: URL? = RepoLocator.root()?.appendingPathComponent("data/captures"), date: Date = Date()) {
        guard let captures, ProcessInfo.processInfo.environment["AIRCONTROL_NO_RECORD"] != "1" else { return nil }
        let fm = FileManager.default
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        var name = "live-" + stamp.string(from: date), n = 1
        while fm.fileExists(atPath: captures.appendingPathComponent(name).path) { n += 1; name = "live-\(stamp.string(from: date))-\(n)" }
        folder = captures.appendingPathComponent(name)
        let t = folder.appendingPathComponent("track.acrec"), a = folder.appendingPathComponent("arrivals.bin")
        do {
            try fm.createDirectory(at: folder.appendingPathComponent("previews"), withIntermediateDirectories: true)
            try withUnsafeBytes(of: TrackRecording.magic.littleEndian) { Data($0) }.write(to: t)
            try Data().write(to: a)
            track = try FileHandle(forWritingTo: t)
            arrivals = try FileHandle(forWritingTo: a)
            try track.seekToEnd()
        } catch { return nil }
        start = now
        // older sessions go on the recorder's own queue, ahead of its first write: deleting a long one takes
        // a while, and this is called where the packets are received
        queue.async {
            let live = ((try? fm.contentsOfDirectory(at: captures, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.lastPathComponent.hasPrefix("live-") && $0.hasDirectoryPath }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            for u in live.dropLast(Self.kept) { try? fm.removeItem(at: u) }
        }
    }

    deinit { try? track.close(); try? arrivals.close() }

    /// A hand packet as it came off the socket.
    func hand(_ packet: Data, at now: UInt64) {
        queue.async { [self] in
            var record = withUnsafeBytes(of: UInt32(packet.count).littleEndian) { Data($0) }
            record.append(packet)
            try? track.write(contentsOf: record)
            try? arrivals.write(contentsOf: withUnsafeBytes(of: now.littleEndian) { Data($0) })
        }
    }

    /// A preview picture (JPEG): two a second are kept.
    func preview(_ jpeg: Data, at now: UInt64) {
        queue.async { [self] in
            if let l = lastPreview, now &- l < Self.previewEveryNs { return }
            lastPreview = now
            let ms = (now &- start) / 1_000_000
            try? jpeg.write(to: folder.appendingPathComponent("previews/" + String(format: "%08llu.jpg", ms)))
        }
    }

    /// Everything handed over so far is in the files.
    func flush() { queue.sync {} }
}
