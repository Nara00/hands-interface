import ACSurface
import AppKit
import simd

/// A settled camera gets one adjustment. Undo and later manual edits must stick
/// until the phone moves again or a different layout opens.
@MainActor final class DeskAutoFit {
    struct Pose {
        let camera: SurfaceView
        let seat: Int
        let area: DeskArea
        let layout: String

        func close(to other: Pose) -> Bool {
            seat == other.seat && layout == other.layout &&
            simd_distance(camera.position, other.camera.position) < 0.02 &&
            simd_distance(camera.forward, other.camera.forward) < 0.04 &&
            simd_distance(camera.worldFromCamera.columns.0, other.camera.worldFromCamera.columns.0) < 0.04 &&
            simd_distance(area.lo, other.area.lo) < 0.035 && simd_distance(area.hi, other.area.hi) < 0.035
        }
    }

    private var anchor: Pose?
    private var since = 0.0
    private var handled = false
    private var last = -Double.infinity

    func reset() { anchor = nil }

    func ready(_ pose: Pose, time: Double, idle: Bool) -> Bool {
        defer { last = time }
        guard let anchor, anchor.close(to: pose) else {
            self.anchor = pose
            since = time
            handled = false
            return false
        }
        guard !handled else { return false }
        if !idle || time - last > 0.6 || time < last { since = time; return false }
        guard time - since >= 1.25 else { return false }
        handled = true
        return true
    }

    func update(_ hub: SurfaceHub, idle: Bool, undoManager: UndoManager?) {
        let model = hub.model
        guard hub.status.receiving, hub.status.tracking, hub.status.deskFound || hub.status.deskGuessed,
              let view = hub.lastView, hub.marking == nil else { reset(); return }
        let pose = Pose(camera: view, seat: hub.quarterTurns, area: model.deskArea, layout: model.workspace.name)
        let free = idle && !model.workspace.isLocked && !model.workspace.regions.isEmpty &&
            !model.workspace.regions.contains { $0.attachedTo != nil } &&
            !model.frame.touches.contains { $0.isDown }
        guard ready(pose, time: model.frame.time, idle: free) else { return }
        let footprint = model.editorFootprint()
        guard model.workspace.regions.contains(where: { !footprint.contains($0.shape) }) else { return }
        model.editorBringControls(undoManager: undoManager)
    }
}
