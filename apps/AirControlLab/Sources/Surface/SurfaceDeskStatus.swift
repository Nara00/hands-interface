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

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 16) {
                Text(phone).foregroundStyle(hub.status.receiving ? Theme.pinch : .orange)
                Text(desk)
                Text(actions).foregroundStyle(hub.model.isArmed && !hub.standIn ? Theme.pinch : .secondary)
                Text(seat)
            }
            .font(EditorStyle.body(16, .bold))
            Text(fingers).font(EditorStyle.body(15, .medium)).monospacedDigit()
        }
        // The split view probes at zero width. Don't let one line per character set the window's
        // minimum height. Two lines leave room for the finger readout of both hands.
        .lineLimit(2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
