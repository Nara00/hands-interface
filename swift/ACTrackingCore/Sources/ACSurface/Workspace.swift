// The person's own interface, as data: which parts of the desk and which things on it do what.
//
//     trigger + physical target + conditions = action
//
// Everything here is `Codable`: a workspace is a JSON file that can be read, edited by hand, kept and shared.
// Nothing here acts: `MappingEngine` decides what a frame's events ask for, and the application carries the
// actions out (and refuses the ones that were never authorised).
import Foundation
import simd

/// A flat shape on the desk, metres, workspace frame.
public enum Shape: Codable, Equatable, Sendable {
    /// `angle`: how the rectangle is turned about its centre, radians.
    case rect(centre: SIMD2<Double>, size: SIMD2<Double>, angle: Double)
    case circle(centre: SIMD2<Double>, radius: Double)
    case polygon([SIMD2<Double>])

    public var centre: SIMD2<Double> {
        switch self {
        case .rect(let c, _, _), .circle(let c, _): return c
        case .polygon(let p): return p.isEmpty ? .zero : p.reduce(.zero, +) / Double(p.count)
        }
    }

    public func contains(_ p: SIMD2<Double>) -> Bool {
        switch self {
        case .rect(let c, let size, let angle):
            let q = Self.local(p, c, angle)
            return abs(q.x) <= size.x / 2 && abs(q.y) <= size.y / 2
        case .circle(let c, let r):
            return simd_length(p - c) <= r
        case .polygon(let pts):
            guard pts.count >= 3 else { return false }
            var inside = false
            var j = pts.count - 1
            for i in pts.indices {
                let a = pts[i], b = pts[j]
                if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
                j = i
            }
            return inside
        }
    }

    /// `p` as the shape sees it: 0...1 across and along a rectangle (0, 0 at its near-left corner as the person
    /// faces it), -1...1 from the centre of a circle, nil for a polygon or a point outside.
    public func unit(_ p: SIMD2<Double>) -> SIMD2<Double>? {
        switch self {
        case .rect(let c, let size, let angle):
            guard size.x > 0, size.y > 0, contains(p) else { return nil }
            let q = Self.local(p, c, angle)
            return SIMD2(q.x / size.x + 0.5, q.y / size.y + 0.5)
        case .circle(let c, let r):
            guard r > 0, contains(p) else { return nil }
            return (p - c) / r
        case .polygon:
            return nil
        }
    }

    /// The shape moved and turned as a thing it is attached to has been since it was drawn.
    public func moved(by d: SIMD2<Double>, turnedBy a: Double, about pivot: SIMD2<Double>) -> Shape {
        func t(_ p: SIMD2<Double>) -> SIMD2<Double> {
            let q = p - pivot, c = cos(a), s = sin(a)
            return pivot + d + SIMD2(q.x * c - q.y * s, q.x * s + q.y * c)
        }
        switch self {
        case .rect(let c, let size, let angle): return .rect(centre: t(c), size: size, angle: angle + a)
        case .circle(let c, let r): return .circle(centre: t(c), radius: r)
        case .polygon(let p): return .polygon(p.map(t))
        }
    }

    static func local(_ p: SIMD2<Double>, _ c: SIMD2<Double>, _ angle: Double) -> SIMD2<Double> {
        let q = p - c, co = cos(-angle), si = sin(-angle)
        return SIMD2(q.x * co - q.y * si, q.x * si + q.y * co)
    }

    /// `p` from the shape's middle, along the shape's own sides for a rectangle (so "to the right on a turned
    /// trackpad" is to the right), along the desk's for the others. Metres.
    public func local(_ p: SIMD2<Double>) -> SIMD2<Double> {
        switch self {
        case .rect(let c, _, let angle): return Self.local(p, c, angle)
        case .circle, .polygon: return p - centre
        }
    }

    /// As `unit`, for a point that may have slid out: the nearest place inside. Nil for a polygon.
    public func unitClamped(_ p: SIMD2<Double>) -> SIMD2<Double>? {
        switch self {
        case .rect(_, let size, _):
            guard size.x > 0, size.y > 0 else { return nil }
            let q = local(p)
            return simd_clamp(SIMD2(q.x / size.x + 0.5, q.y / size.y + 0.5), SIMD2(repeating: 0), SIMD2(repeating: 1))
        case .circle(let c, let r):
            guard r > 0 else { return nil }
            let q = (p - c) / r, l = simd_length(q)
            return l > 1 ? q / l : q
        case .polygon:
            return nil
        }
    }

    public var area: Double {
        switch self {
        case .rect(_, let size, _): return size.x * size.y
        case .circle(_, let r): return .pi * r * r
        case .polygon(let p):
            guard p.count >= 3 else { return 0 }
            var a = 0.0
            for i in p.indices { let q = p[(i + 1) % p.count]; a += p[i].x * q.y - q.x * p[i].y }
            return abs(a) / 2
        }
    }
}

/// A part of the desk that does something. It need not be marked on the desk in any way.
public struct Region: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// A trackpad: pointer, click, scroll, zoom, the three- and four-finger gestures (`TrackpadRecognizer`).
        case trackpad
        /// Taps, knocks, holds and swipes, each mapped to an action.
        case button
        /// A value from where a finger is along the region's longer side.
        case slider
        /// Two values from where a finger is.
        case pad
        /// Strokes: where a finger or a pen draws.
        case canvas
    }
    public var id: String
    public var name: String
    public var kind: Kind
    public var shape: Shape
    /// The thing this region belongs to (`Thing.id`): it then moves and turns with that thing. Nil: a place
    /// on the desk.
    public var attachedTo: String?
    /// Where regions overlap the higher number takes the touch; equal numbers: the smaller region.
    public var priority: Int
    public var isEnabled: Bool

    public init(id: String = UUID().uuidString, name: String, kind: Kind, shape: Shape, attachedTo: String? = nil, priority: Int = 0, isEnabled: Bool = true) {
        self.id = id; self.name = name; self.kind = kind; self.shape = shape; self.attachedTo = attachedTo; self.priority = priority; self.isEnabled = isEnabled
    }
}

/// A thing the person has made part of the interface: a bottle cap that is a dial, a note that is a button.
/// What it IS does not decide what it does: its mappings do.
public struct Thing: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// What it looked like when it was set up, for knowing it again: opaque to everything but the object
    /// tracker (a feature print, its size, its colours, what is written on it).
    public var appearance: Data
    /// What was written on it, as read then. Untrusted.
    public var text: String?
    /// Where it was and how it was turned when its regions were drawn (they are stored in that pose).
    public var homeCentre: SIMD2<Double>
    public var homeAngle: Double

    public init(id: String = UUID().uuidString, name: String, appearance: Data = Data(), text: String? = nil, homeCentre: SIMD2<Double> = .zero, homeAngle: Double = 0) {
        self.id = id; self.name = name; self.appearance = appearance; self.text = text; self.homeCentre = homeCentre; self.homeAngle = homeAngle
    }
}

public enum Direction: String, Codable, Sendable, CaseIterable { case left, right, up, down }

/// What happened, without the numbers: the part of an event a mapping is chosen by.
public enum Trigger: Codable, Hashable, Sendable {
    case touchDown, touchUp
    /// `count` taps in a row (1, 2, 3) with `fingers` fingers at once, seen (and, where a microphone hears it,
    /// heard) to touch.
    case tap(count: Int, fingers: Int)
    /// `count` knocks in a row, heard; where they fell is what was seen at that moment.
    case knock(count: Int)
    /// A finger resting for the mapping's hold time.
    case hold(fingers: Int)
    case swipe(Direction, fingers: Int)
    /// Continuous, each with a value: two fingers closing or opening (a ratio), turning (radians), a finger
    /// along a slider (0...1) or on a pad (two values), a thing turned (radians) or slid (metres).
    case pinch, rotate, slide, turn, move
    /// A thing put down on the desk, or taken away.
    case placed, removed
}

/// Something that happened on one frame, to one target.
public struct InteractionEvent: Equatable, Sendable {
    /// A `Region.id`, a `Thing.id`, or `Workspace.everywhere`.
    public var target: String
    public var trigger: Trigger
    /// For the continuous triggers: the change since the previous event of the same gesture (a ratio for
    /// `pinch`, radians for `rotate` and `turn`, metres for `move`), or the place for `slide` (0...1, the
    /// second value for a pad). Zero otherwise.
    public var value: SIMD2<Double>
    public var phase: Phase
    public var time: Double
    /// Where on the desk it happened.
    public var at: SIMD2<Double>
    /// Which finger a `slide` belongs to (its touch's id), so that two fingers on one pad or canvas stay two.
    public var source: Int

    public enum Phase: String, Codable, Sendable { case began, changed, ended, cancelled, once }

    public init(target: String, trigger: Trigger, value: SIMD2<Double> = .zero, phase: Phase = .once, time: Double, at: SIMD2<Double> = .zero, source: Int = 0) {
        self.target = target; self.trigger = trigger; self.value = value; self.phase = phase; self.time = time; self.at = at; self.source = source
    }
}

/// When a mapping applies. Every field that is set must hold.
public struct Condition: Codable, Equatable, Sendable {
    /// The application in front, by bundle identifier.
    public var app: String?
    /// A thing that must be on the desk (`Thing.id`): a token that switches a mode.
    public var present: String?
    /// A thing that must not be.
    public var absent: String?

    public init(app: String? = nil, present: String? = nil, absent: String? = nil) { self.app = app; self.present = present; self.absent = absent }
}

/// The state conditions are judged against.
public struct Context: Equatable, Sendable {
    public var frontApp: String?
    public var thingsPresent: Set<String>
    public init(frontApp: String? = nil, thingsPresent: Set<String> = []) { self.frontApp = frontApp; self.thingsPresent = thingsPresent }

    public func satisfies(_ c: Condition) -> Bool {
        if let app = c.app, app != frontApp { return false }
        if let t = c.present, !thingsPresent.contains(t) { return false }
        if let t = c.absent, thingsPresent.contains(t) { return false }
        return true
    }
}

public struct Mapping: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    /// A `Region.id`, a `Thing.id`, or `Workspace.everywhere`.
    public var target: String
    public var trigger: Trigger
    public var conditions: Condition
    public var action: Action
    /// For the continuous triggers: what the value drives (then `action` is `.none`), and how.
    public var drives: Drive?
    public var curve: Drive.Curve
    /// The person has said yes to this mapping running what it runs. Scripts, shell commands and shortcuts
    /// never run without it, whoever wrote the workspace file and whatever was written on a piece of paper.
    public var isAuthorized: Bool

    public init(id: String = UUID().uuidString, target: String, trigger: Trigger, conditions: Condition = Condition(), action: Action = .none,
                drives: Drive? = nil, curve: Drive.Curve = Drive.Curve(), isAuthorized: Bool = false) {
        self.id = id; self.target = target; self.trigger = trigger; self.conditions = conditions; self.action = action
        self.drives = drives; self.curve = curve; self.isAuthorized = isAuthorized
    }
}

/// One arrangement of the desk: its regions, its things, and what they do.
public struct Workspace: Codable, Equatable, Sendable {
    /// The target of a mapping that applies anywhere on the desk.
    public static let everywhere = "everywhere"
    public static let version = 1

    public var version = Workspace.version
    public var name: String
    public var regions: [Region]
    public var things: [Thing]
    public var mappings: [Mapping]
    /// Mappings cannot be changed by what is seen on the desk (no "new thing: what should it do?") until unlocked.
    public var isLocked: Bool
    /// Two marks on the desk (a sticker, a scratch, the corners of a mat), where they were when the regions
    /// were drawn: touching them again after the phone was moved puts every region back on its desk
    /// (`DeskFrame.registered`). Nil: none were set, and the regions hang from the phone.
    public var marks: [SIMD2<Double>]?
    /// The person's crop in desk metres. Absent in older files and when fitting to the camera.
    public var deskArea: DeskArea?
    /// The region (`Region.id`) new objects must lie in to be shown and offered as controls: the part of the
    /// desk the person keeps them on. Nil, or a region that no longer exists: the whole desk. The finder
    /// outlines whatever differs from the empty desk it learnt, and a desk in use holds a laptop, a glass and
    /// the person's own arms; this says which of it is hers to use. Absent in older files.
    public var objectZone: String?

    public init(name: String, regions: [Region] = [], things: [Thing] = [], mappings: [Mapping] = [], isLocked: Bool = false) {
        self.name = name; self.regions = regions; self.things = things; self.mappings = mappings; self.isLocked = isLocked
    }

    public init(from decoder: Decoder) throws {
        let file = try decoder.container(keyedBy: CodingKeys.self)
        version = try file.decode(Int.self, forKey: .version)
        name = try file.decode(String.self, forKey: .name)
        regions = try file.decode([Region].self, forKey: .regions)
        things = try file.decode([Thing].self, forKey: .things)
        mappings = try file.decode([Mapping].self, forKey: .mappings)
        // The dispatcher looks up the mapping by ID when checking permission for its action.
        var ids = Set<String>()
        for mapping in mappings where !ids.insert(mapping.id).inserted {
            throw DecodingError.dataCorruptedError(forKey: .mappings, in: file, debugDescription: "Duplicate mapping ID \(mapping.id)")
        }
        isLocked = try file.decode(Bool.self, forKey: .isLocked)
        marks = try file.decodeIfPresent([SIMD2<Double>].self, forKey: .marks)
        deskArea = try file.decodeIfPresent(DeskArea.self, forKey: .deskArea)
        objectZone = try file.decodeIfPresent(String.self, forKey: .objectZone)
    }

    public func encoded() throws -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try e.encode(self)
    }

    /// Nil for a file of a version this build does not know.
    public static func decode(_ data: Data) throws -> Workspace? {
        let w = try JSONDecoder().decode(Workspace.self, from: data)
        return w.version == Workspace.version ? w : nil
    }
}
