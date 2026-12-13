// What a surface sensor reports, once per frame: the layer between perception and interaction.
//
// Air Control began as hands in the air over a phone lying on the desk (`ACInteraction`). Surface Mode is the
// desk itself: a phone that looks at it from above or from the side reports where fingertips, things and
// sounds are ON the desk, and everything above this file (regions, the trackpad, mappings, actions) is
// written against these types and never against a camera. The same types can be fed by a recording, by a
// script, or by the Mac's own trackpad (a development stand-in with real fingers and certain contact).
//
// Units: metres on the desk plane, in the workspace frame (x to the user's right, y away from the user),
// and seconds on the host clock. Nothing here knows about pixels.
import Foundation
import simd

public enum Finger: Int, Codable, Sendable, CaseIterable { case thumb, index, middle, ring, little }

/// One fingertip over or on the desk.
public struct SurfaceTouch: Equatable, Sendable, Identifiable {
    /// The same number for as long as this finger of this hand stays tracked.
    public var id: Int
    /// Which hand it belongs to (the sensor's own number: stable while the hand is tracked).
    public var hand: Int
    public var finger: Finger
    public var at: SIMD2<Double>
    /// Metres above the desk, when the sensor can tell (a depth sensor, a second view); nil when it cannot.
    public var height: Double?
    /// 0...1: how sure the sensor is that the fingertip touches the desk on this frame.
    public var contact: Double
    /// The contact estimator's decision, with its hysteresis: what gestures are built on.
    public var isDown: Bool

    public init(id: Int, hand: Int = 0, finger: Finger = .index, at: SIMD2<Double>, height: Double? = nil, contact: Double = 1, isDown: Bool = true) {
        self.id = id; self.hand = hand; self.finger = finger; self.at = at; self.height = height; self.contact = contact; self.isDown = isDown
    }
}

/// A hand over the desk, as far as the desk is concerned: where a knock of it would land, and what it hides.
public struct SurfaceHand: Equatable, Sendable, Identifiable {
    public var id: Int
    /// Its middle knuckle (the joint a knock is made with), straight down onto the desk.
    public var knuckle: SIMD2<Double>
    public var palm: SIMD2<Double>
    /// Landmark zero in desk metres, when visible. The convex outline loses which point was the wrist.
    public var wrist: SIMD2<Double>?
    /// What of the desk it covers, as a convex outline, counter-clockwise: things under it are not seen.
    public var outline: [SIMD2<Double>]

    public init(id: Int, knuckle: SIMD2<Double>, palm: SIMD2<Double>, outline: [SIMD2<Double>] = []) {
        self.id = id; self.knuckle = knuckle; self.palm = palm; self.outline = outline
    }
}

/// A thing lying on the desk that is not a hand.
public struct SurfaceObject: Equatable, Sendable, Identifiable {
    /// The tracker's number: the same while the thing stays in view.
    public var id: Int
    /// The workspace's own name for it (`Thing.id`), once it has been recognised as one the person set up.
    /// Nil: not known, or not told apart from another that looks the same (ambiguity is reported, not guessed).
    public var identity: String?
    /// Its outline on the desk, counter-clockwise, and the middle of it.
    public var outline: [SIMD2<Double>]
    public var centre: SIMD2<Double>
    /// How it is turned, radians, continuous across full turns (differences are safe to use as a dial). Nil for
    /// a thing whose turning cannot be seen (a plain disc).
    public var angle: Double?
    /// What is written on it, when something is and it was read. Untrusted text: never run, only offered.
    public var text: String?
    /// Its colour, taken as a whole: red, green and blue, 0...1 (sRGB), as the camera saw it under this light.
    public var colour: SIMD3<Double>?
    /// A hand covers it: where it is and how it is turned are what was last seen.
    public var isCovered: Bool
    /// A sustained, clear view for showing an unrecognised thing. A named control can still move or be covered.
    public var isSettled = true
    /// Multiple tracks match the same saved control.
    public var isAmbiguous = false
    public var hasAppearance = false

    public init(id: Int, identity: String? = nil, outline: [SIMD2<Double>], centre: SIMD2<Double>, angle: Double? = nil, text: String? = nil,
                colour: SIMD3<Double>? = nil, isCovered: Bool = false) {
        self.id = id; self.identity = identity; self.outline = outline; self.centre = centre; self.angle = angle; self.text = text
        self.colour = colour; self.isCovered = isCovered
    }
}

/// Something the microphones heard begin: a fingertip tap, a knuckle knock, or neither.
public struct SoundOnset: Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case tap, knock, other }
    /// When it began, host clock.
    public var time: Double
    public var kind: Kind
    /// Decibels above the noise floor at that moment.
    public var strength: Double
    /// 0...1: how sure the detector is that it was an impact on the desk and not speech, music, typing or the
    /// app's own feedback sounds.
    public var confidence: Double

    public init(time: Double, kind: Kind = .tap, strength: Double = 20, confidence: Double = 1) {
        self.time = time; self.kind = kind; self.strength = strength; self.confidence = confidence
    }
}

/// Everything known about the desk at one moment.
public struct SurfaceFrame: Sendable {
    public var time: Double
    public var touches: [SurfaceTouch]
    public var hands: [SurfaceHand]
    public var objects: [SurfaceObject]
    /// Sounds that began since the previous frame.
    public var onsets: [SoundOnset]

    public init(time: Double, touches: [SurfaceTouch] = [], hands: [SurfaceHand] = [], objects: [SurfaceObject] = [], onsets: [SoundOnset] = []) {
        self.time = time; self.touches = touches; self.hands = hands; self.objects = objects; self.onsets = onsets
    }
}
