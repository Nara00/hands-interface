import Foundation
import Observation
import SwiftUI

/// Calibrating or ready: the one thing the Desk screen has to say on every tab.
///
/// The object finder learns what the empty desk looks like in the first whole second with no hand in the
/// picture, and finds nothing until then. With hands that cannot leave the picture (they are on the Mac's
/// trackpad, in view) that second never comes, and nothing on screen said which of the two states it was.
/// The decision is pure (what the hub already reports in, a state and its words out).
enum DeskReadiness: Equatable {
    /// What keeps the empty desk from being learnt.
    enum Blocker: Equatable { case hand, noPicture }

    case noPhone
    case noDesk
    case cameraMoving
    case calibrating(Blocker?)
    /// `movedSince`: the phone was moved after the desk was learnt, so what was learnt may not fit.
    case ready(learntAt: Date?, movedSince: Bool)

    struct Input: Equatable {
        var receiving = true
        var deskSeen = true
        var tracking = true
        /// The hub is following a move of the phone.
        var reframing = false
        /// The finder has not had its hand-free second yet.
        var learning = false
        var hands = 0
        /// Pictures arrive (the finder works on them; tracking alone teaches it nothing).
        var hasPicture = true
    }

    /// When the empty desk was last learnt, and whether the phone moved after that.
    struct Memory: Equatable {
        private(set) var learntAt: Date?
        private(set) var movedSince = false
        /// Nil until the first look: a desk already learnt then has no known time.
        private var wasLearning: Bool?

        mutating func see(learning: Bool, moving: Bool, now: Date) {
            if learning { learntAt = nil; movedSince = false }
            else if wasLearning == true { learntAt = now; movedSince = false }
            else if moving { movedSince = true }
            wasLearning = learning
        }
    }

    static func state(_ i: Input, memory: Memory = Memory()) -> DeskReadiness {
        guard i.receiving else { return .noPhone }
        if i.reframing { return .cameraMoving }
        guard i.deskSeen, i.tracking else { return .noDesk }
        if i.learning { return .calibrating(!i.hasPicture ? .noPicture : (i.hands > 0 ? .hand : nil)) }
        return .ready(learntAt: memory.learntAt, movedSince: memory.movedSince)
    }

    /// What to do about it, in a sentence (for the Camera page, which has the room).
    var detail: String {
        switch self {
        case .noPhone: return "Start Desk on the iPhone."
        case .noDesk: return "The phone does not see a desk yet."
        case .cameraMoving: return "The phone is moving. Controls are paused until it is still."
        case .calibrating(.hand): return "A hand is in the phone's picture. Take both hands out of view for one second: the empty desk is learnt then."
        case .calibrating(.noPicture): return "The phone sends no picture yet, and the empty desk is learnt from pictures."
        case .calibrating(nil): return "Learning the empty desk. Keep your hands out of view for one second."
        case .ready(_, true): return "The phone moved after the desk was learnt. Choose Learn the empty desk again."
        case .ready: return "The empty desk is learnt. Hands can be anywhere in the picture."
        }
    }

    /// Hands may be anywhere and objects are looked for.
    var isReady: Bool { if case .ready(_, false) = self { return true }; return false }
    var isCalibrating: Bool { if case .calibrating = self { return true }; return false }

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    var title: String {
        switch self {
        case .noPhone: return "No phone"
        case .noDesk: return "Not calibrated · no desk in view yet"
        case .cameraMoving: return "Camera moving · wait until it is still"
        case .calibrating(.hand): return "Calibrating · take hands out of view for 1 s"
        case .calibrating(.noPicture): return "Calibrating · no camera picture yet"
        case .calibrating(nil): return "Calibrating · learning the empty desk"
        case .ready(_, true): return "Phone moved · learn the empty desk again"
        case .ready(let at?, false): return "Ready · learnt \(Self.clock.string(from: at)) · hands can be anywhere"
        case .ready(nil, false): return "Ready · hands can be anywhere"
        }
    }

    static func selfCheck() -> [String: Any] {
        var failures: [String] = []
        func check(_ name: String, _ result: Bool) { if !result { failures.append(name) } }
        check("noPhone", state(Input(receiving: false)) == .noPhone)
        check("noDesk", state(Input(deskSeen: false)) == .noDesk && state(Input(tracking: false)) == .noDesk)
        check("movingComesFirst", state(Input(reframing: true, learning: true, hands: 1)) == .cameraMoving)
        let blocked = state(Input(learning: true, hands: 1))
        check("handBlocksLearning", blocked == .calibrating(.hand) && blocked.title.contains("take hands out of view") && !blocked.isReady && blocked.isCalibrating)
        check("learningWithNoHand", state(Input(learning: true)) == .calibrating(nil) && state(Input(learning: true)).title == "Calibrating · learning the empty desk")
        check("noPictureBlocksLearning", state(Input(learning: true, hands: 1, hasPicture: false)) == .calibrating(.noPicture))
        // once learnt, hands in view change nothing
        let ready = state(Input(hands: 2))
        check("readyWithHands", ready == .ready(learntAt: nil, movedSince: false) && ready.isReady && ready.title == "Ready · hands can be anywhere")

        var memory = Memory()
        let noon = Date(timeIntervalSinceReferenceDate: 12 * 3600)
        memory.see(learning: false, moving: false, now: noon)
        check("alreadyLearntHasNoTime", memory.learntAt == nil)
        memory.see(learning: true, moving: false, now: noon)
        memory.see(learning: false, moving: false, now: noon + 5)
        check("remembersWhenLearnt", memory.learntAt == noon + 5 && !memory.movedSince)
        let learnt = state(Input(hands: 1), memory: memory)
        check("readySaysWhen", learnt.isReady && learnt.title.hasPrefix("Ready · learnt ") && learnt.title.hasSuffix("hands can be anywhere"))
        memory.see(learning: false, moving: true, now: noon + 9)
        let moved = state(Input(), memory: memory)
        check("moveAsksToLearnAgain", moved == .ready(learntAt: noon + 5, movedSince: true) && !moved.isReady && moved.title.contains("learn the empty desk again"))
        memory.see(learning: true, moving: false, now: noon + 12)
        check("learningAgainForgets", memory.learntAt == nil && !memory.movedSince)
        memory.see(learning: false, moving: false, now: noon + 14)
        check("learntAgain", state(Input(), memory: memory).isReady && memory.learntAt == noon + 14)
        return ["pass": failures.isEmpty, "failures": failures]
    }
}

/// What the views share: the state now, and when the desk was learnt. One per app, like the hub.
@MainActor @Observable final class DeskReadinessStore {
    static let shared = DeskReadinessStore()
    var memory = DeskReadiness.Memory()

    func state(_ hub: SurfaceHub) -> DeskReadiness {
        let s = hub.status
        return DeskReadiness.state(DeskReadiness.Input(
            receiving: s.receiving, deskSeen: s.deskFound || s.deskGuessed, tracking: s.tracking, reframing: s.reframing,
            learning: s.learning, hands: s.hands, hasPicture: hub.phonePicture != nil), memory: memory)
    }
}

/// The state in the Desk screen's top bar, the same on Map, Camera and Canvas. It keeps one height and one
/// line whatever it says, so nothing beside it moves.
struct DeskReadinessBadge: View {
    let hub: SurfaceHub

    var body: some View {
        let store = DeskReadinessStore.shared
        let state = store.state(hub)
        let tint = state.isReady ? Theme.pinch : EditorStyle.warning
        HStack(spacing: 7) {
            Image(systemName: state.isReady ? "checkmark.circle.fill" : (state.isCalibrating ? "hourglass" : "exclamationmark.circle"))
            Text(state.title).font(EditorStyle.body(13, .semibold))
        }
        .foregroundStyle(tint)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        // (one width for every state: the tabs beside it must not shift when a hand comes into view)
        .padding(.horizontal, 10).frame(width: 350, height: 28, alignment: .leading)
        .background(tint.opacity(0.10), in: Capsule())
        .help("Calibrating: the phone is learning what the empty desk looks like and needs one second with no hand in its picture. Until then no object is found. Ready: the desk is learnt and hands can be anywhere. To choose the moment yourself, use Camera › Learn the empty desk.")
        // (the top bar is on every tab, so this is where the moments are noted)
        .onChange(of: hub.status.learning, initial: true) { _, learning in
            store.memory.see(learning: learning, moving: hub.status.reframing, now: Date())
        }
        .onChange(of: hub.status.reframing) { _, moving in
            store.memory.see(learning: hub.status.learning, moving: moving, now: Date())
        }
    }
}
