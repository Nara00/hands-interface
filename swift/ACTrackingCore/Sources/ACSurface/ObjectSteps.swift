import Foundation

/// A physical detent on a desk control. Clockwise and right are positive.
public struct ObjectSteps: Codable, Hashable, Sendable {
    public enum Output: Codable, Hashable, Sendable {
        case apps
        case windows
        case numbers(count: Int)
        case shortcuts(forward: KeyStroke, back: KeyStroke)
    }

    public var output: Output
    /// Degrees on a dial, centimetres on a horizontal slide.
    public var interval: Double
    public var reversed: Bool

    public init(_ output: Output, trigger: Trigger, interval: Double? = nil, reversed: Bool = false) {
        self.output = output
        self.interval = interval ?? (trigger == .turn ? 25 : 4)
        self.reversed = reversed
    }

    public func stroke(forward: Bool, number: Int?) -> KeyStroke? {
        switch output {
        case .apps: return nil
        case .windows: return KeyStroke(key: 50, modifiers: forward ? [.command] : [.command, .shift])
        case .shortcuts(let next, let previous): return forward ? next : previous
        case .numbers(let count):
            let codes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
            guard let number, (2...9).contains(count), (1...count).contains(number) else { return nil }
            return KeyStroke(key: codes[number - 1], modifiers: [.command])
        }
    }
}

/// Keep a numbered selector across separate nudges. A fast movement may
/// skip numbers, but must never send a burst of unrelated keyboard actions.
struct StepCounter: Sendable {
    let control: ObjectSteps
    var number = 1
    var remainder = 0.0
    var last = -Double.infinity

    mutating func advance(_ event: InteractionEvent) -> (direction: Double, number: Double?)? {
        guard event.trigger == .turn || event.trigger == .move else { return nil }
        let turning = event.trigger == .turn
        guard control.interval.isFinite, control.interval >= (turning ? 8 : 1.5) else { return nil }
        if event.phase != .changed { remainder = 0; return nil }
        let delta = event.value.x * (turning ? -180 / .pi : 100)
        guard delta.isFinite, abs(delta) <= (turning ? 90 : 40) else { remainder = 0; return nil }
        remainder += delta * (control.reversed ? -1 : 1)
        let whole = (remainder / control.interval).rounded(.towardZero)
        guard whole != 0 else { return nil }
        remainder -= whole * control.interval
        guard event.time - last >= 0.12 else { return nil }
        last = event.time
        var slot: Double?
        if case .numbers(let count) = control.output {
            guard (2...9).contains(count) else { return nil }
            let next = ((number - 1 + Int(whole)) % count + count) % count + 1
            guard next != number else { return nil }
            number = next
            slot = Double(number)
        }
        return (whole > 0 ? 1 : -1, slot)
    }
}
