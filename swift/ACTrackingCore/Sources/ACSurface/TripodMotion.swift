import simd

/// Phone poses are in one AR session's world, in metres. Compare to a fixed
/// reference so a slow pan counts too. Roll matters even looking straight down.
public struct TripodMotion: Sendable {
    public enum State { case steady, moving, settled }
    private var anchor: SurfaceView?
    private var candidate: SurfaceView?
    private var since = 0.0
    private var last = 0.0

    public init() {}

    public mutating func observe(_ pose: SurfaceView, time: Double) -> State {
        defer { last = time }
        func close(_ reference: SurfaceView, metres: Double, radians: Double) -> Bool {
            simd_distance(reference.position, pose.position) < metres &&
            simd_distance(reference.forward, pose.forward) < radians &&
            simd_distance(reference.worldFromCamera.columns.0, pose.worldFromCamera.columns.0) < radians
        }
        guard let anchor else { self.anchor = pose; return .steady }
        if candidate == nil && close(anchor, metres: 0.018, radians: 0.035) { return .steady }
        guard let candidate, time >= last, time - last < 0.3, close(candidate, metres: 0.005, radians: 0.012) else {
            self.candidate = pose
            since = time
            return .moving
        }
        guard time - since >= 0.65 else { return .moving }
        self.anchor = pose
        self.candidate = nil
        return .settled
    }
}
