import Foundation

/// A scroll read from the hand's height above the phone: the hand goes up and the page goes up with it
/// (asked for in the first live session, 2026-12-09; before, the pinched hand slid over the desk). Used by the
/// hand on the Mac (`DeskDriver`) and by the Reader.
///
/// The height comes from the apparent size of the palm (`Pointer.space.y`), the coarsest of the three axes.
/// Its error grows in proportion to the height, so what is followed is the logarithm: equal ratios scroll
/// equally. A hand held still reads as trembling by about 1 % (ledger C-2), so the page follows the height
/// through a slack of `band` either way: it rests while the hand trembles inside the slack, and follows
/// without delay once the hand moves. The reading also shifts while the fingers close (2.5 % at the median),
/// so whoever uses this starts it when the pinch commits, not when it begins.
struct LiftScroll {
    /// Points per unit of the logarithm of the height: 1800 is about 70 points per centimetre at 25 cm.
    static let gain = 1800.0
    /// The slack, in the logarithm: 0.008 is 2 mm at 25 cm.
    static let band = 0.008
    static func lift(_ height: Double) -> Double { log(max(height, 0.01)) }

    private var followed: Double
    init(height: Double) { followed = Self.lift(height) }

    /// What the page moves by on this frame, in points: negative is up (the hand rose).
    mutating func step(height: Double, gain: Double = LiftScroll.gain, band: Double = LiftScroll.band) -> Double {
        let raw = Self.lift(height), was = followed
        if raw > followed + band { followed = raw - band } else if raw < followed - band { followed = raw + band }
        return (was - followed) * gain
    }
}
