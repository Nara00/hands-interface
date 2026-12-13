import simd

/// Setup always uses desk metres. The menu painted on the camera and its
/// hit targets come from these same rectangles, including the gaps.
public enum DeskSetupGrid {
    public static func cells(count: Int, in desk: DeskArea) -> [DeskArea] {
        guard (1...6).contains(count), desk.usable else { return [] }
        let columns = count <= 3 ? count : (count == 4 ? 2 : 3)
        let rows = count > 3 ? 2 : 1
        let width = min(0.52, desk.size.x * 0.92)
        let height = min(0.125, desk.size.y * 0.29)
        let cell = SIMD2(width / Double(columns), height)
        let gap = simd_min(cell * 0.04, SIMD2(repeating: 0.005))
        let start = desk.lo + SIMD2((desk.size.x - width) / 2, desk.size.y * 0.055)
        return (0..<count).map { i in
            let origin = start + SIMD2(Double(i % columns), Double(rows - 1 - i / columns)) * cell
            return DeskArea(lo: origin + gap, hi: origin + cell - gap)
        }
    }

    public static func hit(_ point: SIMD2<Double>, cells: [DeskArea]) -> Int? {
        cells.firstIndex { point.x >= $0.lo.x && point.x <= $0.hi.x && point.y >= $0.lo.y && point.y <= $0.hi.y }
    }
}

/// One deliberate contact per choice. A brief loss of landmarks is not a lift.
public struct DeskSetupPress: Sendable {
    private var liftedAt: Double?
    private var start: (id: Int, point: SIMD2<Double>, time: Double)?
    public private(set) var waitingForLift = true
    public private(set) var progress = 0.0
    public init() {}

    public mutating func update(_ touches: [SurfaceTouch], time: Double, hold: Double = 0.16) -> SIMD2<Double>? {
        let down = touches.filter { $0.finger == .index && $0.isDown }
        guard !down.isEmpty else {
            progress = 0
            start = nil
            if liftedAt == nil { liftedAt = time }
            if let liftedAt, time - liftedAt >= 0.10 { waitingForLift = false }
            return nil
        }
        liftedAt = nil
        guard down.count == 1, let tip = down.first else {
            self = Self()
            return nil
        }
        guard !waitingForLift else { return nil }
        guard let start, start.id == tip.id, time >= start.time, simd_distance(tip.at, start.point) < 0.014 else {
            self.start = (tip.id, tip.at, time)
            progress = 0
            return nil
        }
        progress = min(1, (time - start.time) / max(0.05, hold))
        guard progress >= 1 else { return nil }
        self = Self()
        return tip.at
    }
}

/// The four fingertips of one stationary hand open setup. A trackpad swipe
/// or a combination of two hands should not open it.
public struct DeskSetupHold: Sendable {
    private var anchor: (hand: Int, point: SIMD2<Double>, time: Double)?
    private var last = -Double.infinity
    public private(set) var progress = 0.0
    public init() {}

    public mutating func update(_ touches: [SurfaceTouch], time: Double) -> Bool {
        let fingers = touches.filter { $0.finger != .thumb && $0.isDown }
        guard fingers.count == 4, let first = fingers.first, fingers.allSatisfy({ $0.hand == first.hand }),
              Set(fingers.map(\.finger)).count == 4 else {
            self = Self()
            return false
        }
        let centre = fingers.reduce(SIMD2<Double>.zero) { $0 + $1.at } / 4
        defer { last = time }
        guard let anchor, time >= last, time - last < 0.15, first.hand == anchor.hand,
              simd_distance(centre, anchor.point) < 0.02 else {
            self.anchor = (first.hand, centre, time)
            progress = 0
            return false
        }
        progress = min(1, (time - anchor.time) / 1.15)
        return progress >= 1
    }
}
