import ACSurface
import SwiftUI
import simd

/// The first index contact pins a preview. It never edits a layout on its own.
struct FingerPlacement {
    let kind: Region.Kind
    let circle: Bool
    let existing: Region?
    let area: DeskArea
    var needsLift: Bool
    var spot: EditorPoint?

    mutating func observe(_ touches: [SurfaceTouch]) {
        guard spot == nil else { return }
        let indices = touches.filter { $0.finger == .index && $0.isDown }
        if indices.isEmpty { needsLift = false }
        guard !needsLift, indices.count == 1, let tip = indices.first,
              tip.at.x >= area.lo.x, tip.at.x <= area.hi.x, tip.at.y >= area.lo.y, tip.at.y <= area.hi.y else { return }
        spot = tip.at
    }

    var shape: ACSurface.Shape? {
        guard let spot else { return nil }
        if let existing {
            return EditorGeometry.moved(existing.shape, by: spot - existing.shape.centre, snapping: false)
        }
        let map = EditorDeskMapper(lo: area.lo, hi: area.hi, size: CGSize(width: 500, height: 500))
        return EditorGeometry.placement(kind, from: spot, to: spot, in: map, circle: circle, snapping: false)
    }
}

extension SurfaceModel {
    func startPlacing(_ kind: Region.Kind, circle: Bool, existing: Region? = nil) {
        guard !workspace.isLocked, existing?.attachedTo == nil else { return }
        isArmed = false
        fingerPlacement = FingerPlacement(kind: kind, circle: circle, existing: existing, area: deskArea,
                                          needsLift: frame.touches.contains { $0.finger == .index && $0.isDown })
    }

    func confirmPlacement() -> String? {
        guard let pending = fingerPlacement, let shape = pending.shape, !workspace.isLocked, !isArmed,
              editorFootprint().contains(shape) else { return nil }
        defer { fingerPlacement = nil }
        if let existing = pending.existing {
            guard let i = workspace.regions.firstIndex(of: existing) else { return nil }
            workspace.regions[i].shape = shape
            return existing.id
        }
        let region = Region(name: editorFreshName(pending.kind), kind: pending.kind, shape: shape)
        workspace.regions.append(region)
        return region.id
    }
}

struct FingerPlacementPanel: View {
    let model: SurfaceModel
    let placement: FingerPlacement
    let selected: (String) -> Void

    var body: some View {
        let pinned = placement.spot != nil
        let fits = placement.shape.map { model.editorFootprint().contains($0) } ?? false
        VStack(alignment: .leading, spacing: 16) {
            Label(placement.existing?.name ?? placement.kind.editorTitle, systemImage: placement.kind.editorSymbol)
                .font(EditorStyle.title(20)).foregroundStyle(placement.kind.editorTint)
            Text(pinned ? (fits ? "Use this spot?" : "Too close to the edge") :
                    (placement.needsLift ? "Lift your index finger" : "Touch your desk"))
                .font(EditorStyle.title(22))
            Text(pinned ? (fits ? "The outline shows where the area will go. You can resize it afterwards." :
                    "Try a spot closer to the centre of the map.") :
                    "Tap the real desk with one index finger where you want the centre of this area.")
                .fixedSize(horizontal: false, vertical: true)
            if pinned {
                if fits {
                    Button("Place here") {
                        if let id = model.confirmPlacement() { selected(id) }
                    }.buttonStyle(.borderedProminent).controlSize(.large)
                }
                Button("Pick another spot") {
                    model.startPlacing(placement.kind, circle: placement.circle, existing: placement.existing)
                }
            }
            Button("Cancel") { model.fingerPlacement = nil }.keyboardShortcut(.cancelAction)
            Divider()
            Text("Mac actions stay off until you turn them back on.").foregroundStyle(.secondary)
        }
        .font(.system(size: 14)).padding(18).frame(maxWidth: .infinity, alignment: .leading)
    }
}
