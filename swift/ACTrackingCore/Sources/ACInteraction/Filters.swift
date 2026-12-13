import Foundation

/// One Euro filter (Casiez, Roussel, Vogel 2012): a low-pass whose cutoff rises with speed, so a still
/// hand is smoothed hard and a fast hand is followed with little lag. Parameters are per signal and are
/// meant to be tuned on recorded tracks, not guessed.
public struct OneEuroFilter: Sendable {
    public var minCutoff: Double
    public var beta: Double
    public var dCutoff: Double
    private var x: Double?
    private var dx = 0.0
    private var lastTime = 0.0

    public init(minCutoff: Double = 1.5, beta: Double = 0.02, dCutoff: Double = 1.0) {
        self.minCutoff = minCutoff; self.beta = beta; self.dCutoff = dCutoff
    }

    @inline(__always) private static func alpha(_ cutoff: Double, _ dt: Double) -> Double {
        let tau = 1.0 / (2.0 * Double.pi * cutoff)
        return 1.0 / (1.0 + tau / dt)
    }

    public mutating func reset() { x = nil; dx = 0 }

    /// `t` in seconds on any monotonic clock.
    public mutating func filter(_ value: Double, at t: Double) -> Double {
        guard let prev = x, t > lastTime else { x = value; lastTime = t; dx = 0; return value }
        let dt = t - lastTime
        let rawD = (value - prev) / dt
        dx += Self.alpha(dCutoff, dt) * (rawD - dx)
        let out = prev + Self.alpha(minCutoff + beta * abs(dx), dt) * (value - prev)
        x = out; lastTime = t
        return out
    }
}

public struct OneEuroFilter2D: Sendable {
    private var fx: OneEuroFilter
    private var fy: OneEuroFilter

    public init(minCutoff: Double = 1.5, beta: Double = 0.02, dCutoff: Double = 1.0) {
        fx = OneEuroFilter(minCutoff: minCutoff, beta: beta, dCutoff: dCutoff)
        fy = fx
    }

    public mutating func reset() { fx.reset(); fy.reset() }

    public mutating func filter(_ p: SIMD2<Double>, at t: Double) -> SIMD2<Double> {
        SIMD2(fx.filter(p.x, at: t), fy.filter(p.y, at: t))
    }
}

/// Constant-velocity Kalman filter for a 2D pointer (white-acceleration model, the same gain on both
/// axes). Unlike a first-order low-pass it does not fall behind a hand that moves steadily, and it
/// carries a velocity, so the pointer can be read a little ahead of its newest sample: at the moment
/// the frame being drawn will be seen instead of the moment the camera saw the hand.
///
/// `acceleration` is how hard the model expects the hand to accelerate (units per second squared);
/// `noise` is the tracker's fast measurement noise (units, one standard deviation). Their ratio sets
/// the smoothing: a larger acceleration follows more closely and trembles more. Units are whatever the
/// samples are in; the engine works in image heights.
public struct PointerFilter: Sendable {
    public var acceleration: Double
    public var noise: Double
    public private(set) var position = SIMD2<Double>(0, 0)
    public private(set) var velocity = SIMD2<Double>(0, 0)
    /// Time of the newest sample, nil before the first.
    public private(set) var time: Double?
    // covariance of (position, velocity) for one axis
    private var p00 = 0.0, p01 = 0.0, p11 = 0.0

    public init(acceleration: Double, noise: Double) {
        self.acceleration = acceleration; self.noise = noise
    }

    public mutating func reset() { time = nil; velocity = SIMD2(0, 0) }

    /// Feeds one sample; returns the filtered position at that sample's time.
    /// A sample that is not later than the previous one is ignored (the previous estimate is returned).
    @discardableResult
    public mutating func update(_ z: SIMD2<Double>, at t: Double) -> SIMD2<Double> {
        // a sample that is not a number, or a time that is not one, is not a sample
        guard t.isFinite, z.x.isFinite, z.y.isFinite else { return position }
        // a measurement variance of zero would make the gain 0/0 on a still hand
        let r = max(noise * noise, 1e-18)
        guard let last = time else {
            position = z; velocity = SIMD2(0, 0); time = t
            p00 = r; p01 = 0; p11 = 1e6 * r
            return z
        }
        guard t > last else { return position }
        // After a long gap the old velocity says nothing: start again from this sample.
        let dt = t - last
        if dt > 0.25 { time = nil; return update(z, at: t) }
        let q = acceleration * acceleration
        // predict
        let a00 = p00 + dt * (2 * p01 + dt * p11) + q * dt * dt * dt * dt / 4
        let a01 = p01 + dt * p11 + q * dt * dt * dt / 2
        let a11 = p11 + q * dt * dt
        let predicted = position + velocity * dt
        // correct
        let s = a00 + r
        let k0 = a00 / s, k1 = a01 / s
        let innovation = z - predicted
        position = predicted + innovation * k0
        velocity += innovation * k1
        p00 = (1 - k0) * a00
        p01 = (1 - k0) * a01
        p11 = a11 - k1 * a01
        time = t
        return position
    }

    /// How much of the velocity to trust for looking ahead: none for a hand at rest, all of it once the
    /// speed is well above `fadeSpeed` (units per second). Keeps a still hand from being pushed around
    /// by the noise in its velocity.
    @inline(__always) public static func confidence(speed: Double, fadeSpeed: Double) -> Double {
        fadeSpeed <= 0 ? 1 : speed * speed / (speed * speed + fadeSpeed * fadeSpeed)
    }

    /// Displacement to add to a position of this pointer to read it `horizon` seconds after the newest sample.
    public func lead(_ horizon: Double, fadeSpeed: Double) -> SIMD2<Double> {
        let speed = (velocity * velocity).sum().squareRoot()
        return velocity * (max(horizon, 0) * Self.confidence(speed: speed, fadeSpeed: fadeSpeed))
    }
}

/// Precision gain for a pointer: how much of the filtered motion is passed on, by speed.
///
/// The pointer of a hand held in the air is never still: on the recorded takes it wanders slowly (1 to 4
/// times a second), and a filter can only remove that by lagging. How much of the wander is the hand and how
/// much the tracker has not been measured (ledger R-4). Deliberate motion is faster: on the takes the
/// filtered speed of a hand asked to rest stayed under about 100 pixels per second of a 1080-line image nine
/// times in ten, while the slowest drags ran above 400. So below `stillSpeed` the pointer is not moved at
/// all, above `movingSpeed` it follows one to one, and in between partly, like the acceleration curve of a
/// mouse. The offset this leaves between the hand and the pointer is taken up again while the hand is
/// moving (time constant `recover`); whether a person notices that has not been tried.
/// Units: whatever the positions are in, per second; the engine uses image heights.
public struct PrecisionGain: Sendable {
    public var stillSpeed: Double
    public var movingSpeed: Double
    public var recover: Double
    /// Time constant of the speed estimate the gain is read from, seconds.
    public var speedSmoothing = 0.06
    /// The gain applied at the newest sample, 0...1.
    public private(set) var gain = 1.0
    private var speed = 0.0
    private var shaped: SIMD2<Double>?
    private var last = SIMD2<Double>(0, 0)

    public init(stillSpeed: Double, movingSpeed: Double, recover: Double = 0.2) {
        self.stillSpeed = stillSpeed; self.movingSpeed = movingSpeed; self.recover = recover
    }

    public mutating func reset() { shaped = nil; speed = 0; gain = 1 }

    /// `position` and `velocity` are the filtered pointer and its velocity at a sample `dt` seconds
    /// after the previous one. Returns the pointer to show.
    public mutating func update(position: SIMD2<Double>, velocity: SIMD2<Double>, dt: Double) -> SIMD2<Double> {
        guard movingSpeed > stillSpeed, movingSpeed > 0 else { gain = 1; shaped = position; last = position; return position }
        // a repeated sample (no time has passed) changes nothing: the offset being held is kept
        if dt <= 0, let s = shaped { return s }
        guard var s = shaped, dt > 0, dt <= 0.25 else {
            shaped = position; last = position; speed = 0; gain = 0
            return position
        }
        speed += ((velocity * velocity).sum().squareRoot() - speed) * (1 - exp(-dt / max(speedSmoothing, 1e-6)))
        let u = min(max((speed - stillSpeed) / (movingSpeed - stillSpeed), 0), 1)
        gain = u * u * (3 - 2 * u)
        s += (position - last) * gain
        s += (position - s) * (gain * (1 - exp(-dt / max(recover, 1e-6))))
        shaped = s; last = position
        return s
    }
}
