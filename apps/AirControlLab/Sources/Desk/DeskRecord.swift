import CoreGraphics
import Foundation

/// A desktop that only keeps a list: the real `SystemPointer` posts into it, so that a recorded take can be
/// read as what its hands would have done on the Mac (the self-test's `desk` section), and nothing reaches
/// the real one. Every switch on, a 1512 x 982 point screen.
@MainActor final class DeskRecord {
    var now = 0.0
    private var at: CGPoint?
    private var gestures: [[String: Any]] = []
    private var down: (t: Double, at: CGPoint, dragged: Double)?
    private var scroll: (t: Double, vertical: Bool, points: Double, coast: Double)?
    private weak var made: SystemPointer?

    func pointer() -> SystemPointer {
        let p = SystemPointer(desk: .init(
            post: { [unowned self] type, q in
                switch type {
                case .leftMouseDown: self.down = (self.now, q, 0)
                case .leftMouseDragged: if let d = self.down { self.down = (d.t, d.at, max(d.dragged, hypot(q.x - d.at.x, q.y - d.at.y))) }
                case .leftMouseUp:
                    if let d = self.down {
                        self.gestures.append(["kind": d.dragged > 0 ? "drag" : "click", "t": d.t, "seconds": self.now - d.t, "points": d.dragged.rounded()])
                    }
                    self.down = nil
                default: break
                }
                self.at = q
                return true
            },
            location: { [unowned self] in self.at },
            bounds: { CGRect(x: 0, y: 0, width: 1512, height: 982) },
            scroll: { [unowned self] phase, d in
                let amount = Double(abs(d.dx) > abs(d.dy) ? d.dx : d.dy)
                switch phase {
                case .began: self.close(); self.scroll = (self.now, abs(d.dy) >= abs(d.dx), amount, 0)
                case .changed: if let s = self.scroll { self.scroll = (s.t, abs(d.dy) >= abs(d.dx), s.points + amount, 0) }
                case .coastBegan, .coast: if let s = self.scroll { self.scroll = (s.t, s.vertical, s.points, s.coast + amount) }
                case .ended, .coastEnded: break
                }
                return true
            },
            pull: { [unowned self] way in self.gestures.append(["kind": "pull", "t": self.now, "way": way.rawValue]); return nil }))
        p.does = .init(clicks: true, scrolls: true, pulls: true)
        p.setEnabled(true)
        made = p
        return p
    }

    private func close() {
        guard let s = scroll else { return }
        gestures.append(["kind": "scroll", "t": s.t, "vertical": s.vertical, "points": s.points.rounded(), "coastPoints": s.coast.rounded()])
        scroll = nil
    }

    /// Every gesture in order, with its time counted from `start` (the recording's first packet).
    func summary(from start: Double) -> [String: Any] {
        close()
        let list = gestures.map { g -> [String: Any] in
            var g = g
            g["t"] = (((g["t"] as? Double ?? start) - start) * 100).rounded() / 100
            if let s = g["seconds"] as? Double { g["seconds"] = (s * 100).rounded() / 100 }
            return g
        }.sorted { ($0["t"] as? Double ?? 0) < ($1["t"] as? Double ?? 0) }
        var counts: [String: Int] = [:]
        for g in list { counts[g["kind"] as? String ?? "?", default: 0] += 1 }
        // (hand control that had stopped itself part of the way would have left the rest of the take unread)
        return ["gestures": list, "counts": counts, "stillOnAtTheEnd": made?.isEnabled ?? false]
    }
}
