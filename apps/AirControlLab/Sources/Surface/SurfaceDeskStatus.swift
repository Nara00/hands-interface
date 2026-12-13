import ACSurface
import SwiftUI

/// Whether the phone has ever sent, and since when it is quiet. "Waiting for iPhone" was the same words for
/// a phone that never started and for one that was working and stopped (the screen locked, the app went to
/// the background, the link dropped): the second needs to say so, and what to do.
struct PhoneLink: Equatable {
    /// When a phone that was sending went quiet, seconds on the caller's clock. Nil: never sent, or sending.
    private(set) var stoppedAt: Double?
    private var was = false

    mutating func see(receiving: Bool, now: Double) {
        if receiving { stoppedAt = nil } else if was { stoppedAt = now }
        was = receiving
    }

    /// The headline and the line under it while nothing arrives.
    func words(now: Double) -> (head: String, advice: String) {
        guard let stoppedAt else {
            return ("Waiting for iPhone", "Nothing received yet · start the phone's sensor (apps/ACProbe/surface.sh)")
        }
        let quiet = max(0, now - stoppedAt)
        let time = quiet < 90 ? String(format: "%.0f s", quiet) : String(format: "%.0f min", quiet / 60)
        return ("iPhone stopped sending", "Nothing for \(time) · unlock it and keep ACProbe open")
    }

    static let stoppedHelp = "The iPhone was sending and stopped. Unlock it and keep ACProbe open in front. If nothing changes in a few seconds the sensor needs a restart: plugging the cable in again does not bring it back. You can keep editing areas meanwhile."
}

/// Keep frame-by-frame observations here so a moving finger needn't rebuild the guide or editor.
struct SurfaceDeskStatus: View {
    let hub: SurfaceHub
    @State private var link = PhoneLink()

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

    /// The tooltip, in words that need no glossary: the status properties above keep the short forms.
    var summary: String {
        let s = hub.status
        let found = s.deskFound ? "Desk found." : s.deskGuessed ? "Desk found from depth alone (less steady: keep the phone still)." : "Looking for the desk."
        let side = ["behind the phone", "left of the phone", "facing the phone", "right of the phone"][hub.quarterTurns]
        let sitting = "You sit \(side)" + (hub.seatIsAutomatic ? " (detected; change it under Desk settings › My seat)." : ".")
        let sending = hub.model.isArmed && !hub.standIn ? "Mac actions are on: gestures control this Mac."
                                                        : "Mac actions are off: gestures are shown in Activity, not sent."
        return "\(found) \(sitting)\n\(fingers)\n\(sending)"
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
                Text(s.receiving ? message : link.words(now: 0).head).font(EditorStyle.body(14, .semibold))
                if !s.receiving {
                    // Counts the quiet seconds; a second is fine enough and only ticks while nothing arrives.
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(link.words(now: Date.timeIntervalSinceReferenceDate).advice)
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                } else if ready {
                    Text(s.hasDepth ? "\(s.hands) \(s.hands == 1 ? "hand" : "hands") · \(s.packetsPerSecond) fps" : "No depth · taps and knocks")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
        .lineLimit(1)
        .help(s.receiving ? summary
              : link.stoppedAt != nil ? PhoneLink.stoppedHelp : "Start Desk on the iPhone. You can edit areas while offline.")
        .onChange(of: s.receiving, initial: true) { _, receiving in
            link.see(receiving: receiving, now: Date.timeIntervalSinceReferenceDate)
        }
    }
}
