import ACSurface
import SwiftUI

/// Keep frame-by-frame observations here so a moving finger needn't rebuild the guide or editor.
struct SurfaceDeskStatus: View {
    let hub: SurfaceHub

    var phone: String { hub.status.receiving ? "Phone connected" : "Phone disconnected" }
    var desk: String {
        guard hub.status.receiving else { return "Desk not found" }
        if hub.status.deskFound { return "Desk found" }
        return hub.status.deskGuessed ? "Desk found by depth" : "Looking for desk"
    }
    var actions: String { hub.model.isArmed && !hub.standIn ? "Armed" : "Shown only" }
    var seat: String {
        let side = ["behind the phone", "left of the phone", "facing the phone", "right of the phone"][hub.quarterTurns]
        return hub.seatIsAutomatic ? "Seat · Auto (\(side))" : "Seat · \(side)"
    }

    var fingers: String {
        // A packet without a desk plane can leave the last good frame in the model.
        guard hub.status.receiving, hub.status.deskFound || hub.status.deskGuessed else { return "No fingers seen" }
        let touches = hub.model.frame.touches
        guard !touches.isEmpty else { return "No fingers seen" }
        let hands = Dictionary(grouping: touches, by: \.hand)
        return hands.keys.sorted().map { hand in
            let tips = hands[hand, default: []].sorted { $0.finger.rawValue < $1.finger.rawValue }
            let prefix = hands.count > 1 ? "Hand \(hand + 1) · " : ""
            var parts = [prefix + (tips.count == 1 ? "1 finger" : "\(tips.count) fingers")]
            for down in [true, false] {
                let names = tips.filter { $0.isDown == down }.map { String(describing: $0.finger) }
                if !names.isEmpty {
                    parts.append((down ? "● Touching  " : "○ Hovering  ") + names.joined(separator: ", "))
                }
            }
            return parts.joined(separator: "     ")
        }.joined(separator: "\n")
    }

    private var message: String {
        let s = hub.status
        guard s.receiving else { return "Waiting for iPhone" }
        if s.reframing { return "Adjusting view…" }
        guard s.deskFound || s.deskGuessed else { return s.lookingDown < 25 ? "Tilt iPhone down" : "Looking for desk" }
        return s.tracking ? "Desk connected" : "Tracking paused"
    }

    var body: some View {
        let s = hub.status
        let ready = s.receiving && !s.reframing && (s.deskFound || s.deskGuessed) && s.tracking
        HStack(spacing: 9) {
            Circle().fill(ready ? Theme.pinch : EditorStyle.warning).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(message).font(EditorStyle.body(14, .semibold))
                if ready {
                    Text(s.hasDepth ? "\(s.hands) \(s.hands == 1 ? "hand" : "hands") · \(s.packetsPerSecond) fps" : "No depth · taps and knocks")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
        .lineLimit(1)
        .help(s.receiving ? "\(desk) • \(seat)\n\(fingers)\n\(actions)" : "Start Desk on the iPhone. You can edit areas while offline.")
    }
}
