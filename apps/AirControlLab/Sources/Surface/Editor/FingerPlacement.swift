import ACSurface
import SwiftUI
import simd

/// A centre touch or two opposite corners pin a preview. Nothing is committed
/// until the person confirms it, and both contacts belong to the editor.
struct FingerPlacement: Equatable {
    let kind: Region.Kind
    let circle: Bool
    let existing: Region?
    let area: DeskArea
    let quick: QuickArea?
    let twoCorners: Bool
    var needsLift: Bool
    var anchor: EditorPoint?
    var spot: EditorPoint?
    var warning: String?

    var instruction: String {
        if spot != nil { return "Check the outline on the map" }
        if needsLift { return "Lift your index finger" }
        if twoCorners { return anchor == nil ? "1 of 2 · Touch one corner" : "2 of 2 · Touch the opposite corner" }
        return "Touch the centre of your area"
    }

    mutating func observe(_ touches: [SurfaceTouch]) {
        guard spot == nil else { return }
        let indices = touches.filter { $0.finger == .index && $0.isDown }
        if indices.isEmpty { needsLift = false; return }
        guard !needsLift else { return }
        needsLift = true
        guard indices.count == 1, let tip = indices.first else {
            warning = "Use one index finger at a time."
            return
        }
        guard contains(tip.at) else {
            warning = "Touch inside the visible part of the map."
            return
        }
        warning = nil
        if twoCorners {
            guard let anchor else { self.anchor = tip.at; return }
            guard simd_reduce_min(simd_abs(anchor - tip.at)) >= EditorGeometry.minSize else {
                warning = "Try farther away, at least 2 cm across and 2 cm up or down."
                return
            }
        }
        spot = tip.at
    }

    private func contains(_ p: EditorPoint) -> Bool {
        p.x >= area.lo.x && p.x <= area.hi.x && p.y >= area.lo.y && p.y <= area.hi.y
    }

    func preview(_ touches: [SurfaceTouch]) -> ACSurface.Shape? {
        if let shape { return shape }
        guard let anchor, !needsLift,
              let point = touches.first(where: { $0.finger == .index && contains($0.at) })?.at else { return nil }
        return EditorGeometry.drawn(from: anchor, to: point, circle: false, snapping: false)
    }

    var shape: ACSurface.Shape? {
        guard let spot else { return nil }
        if let anchor { return EditorGeometry.drawn(from: anchor, to: spot, circle: false, snapping: false) }
        if let existing { return EditorGeometry.moved(existing.shape, by: spot - existing.shape.centre, snapping: false) }
        let map = EditorDeskMapper(lo: area.lo, hi: area.hi, size: CGSize(width: 500, height: 500))
        return EditorGeometry.placement(kind, from: spot, to: spot, in: map, circle: circle, snapping: false)
    }
}

extension SurfaceModel {
    func startPlacing(_ kind: Region.Kind, circle: Bool, existing: Region? = nil,
                      quick: QuickArea? = nil, twoCorners: Bool = false) {
        guard !workspace.isLocked, existing?.attachedTo == nil else { return }
        isArmed = false
        fingerPlacement = FingerPlacement(kind: kind, circle: circle, existing: existing, area: deskArea,
                                          quick: quick, twoCorners: twoCorners && !circle && existing == nil,
                                          needsLift: frame.touches.contains { $0.finger == .index && $0.isDown })
    }

    func confirmPlacement(undoManager: UndoManager? = nil) -> String? {
        guard let pending = fingerPlacement, let shape = pending.shape, !workspace.isLocked, !isArmed,
              editorFootprint().contains(shape) else { return nil }
        defer { fingerPlacement = nil }
        if let existing = pending.existing {
            guard let i = workspace.regions.firstIndex(of: existing) else { return nil }
            let before = workspace
            workspace.regions[i].shape = shape
            editorRemember(before, "Move Area", undoManager)
            return existing.id
        }
        return editorPlace(pending.kind, shape: shape, quick: pending.quick, undoManager: undoManager)
    }
}

struct FingerPlacementPanel: View {
    let model: SurfaceModel
    let placement: FingerPlacement
    let selected: (String) -> Void
    @Environment(\.undoManager) private var undoManager

    private func restart(twoCorners: Bool) {
        model.startPlacing(placement.kind, circle: placement.circle, existing: placement.existing,
                           quick: placement.quick, twoCorners: twoCorners)
    }

    private var advice: String {
        if placement.twoCorners {
            return placement.anchor == nil ? "Touch any corner of the area you want to create." :
                "Lift, then touch the diagonally opposite corner. The dashed outline follows your index finger."
        }
        return "Tap the real desk with one index finger where you want the centre of this area."
    }

    var body: some View {
        let pinned = placement.spot != nil
        let fits = placement.shape.map { model.editorFootprint().contains($0) } ?? false
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Label(placement.existing?.name ?? placement.quick?.name ?? placement.kind.editorTitle,
                      systemImage: placement.quick?.symbol ?? placement.kind.editorSymbol)
                    .font(EditorStyle.title(20)).foregroundStyle(placement.kind.editorTint)
                if !placement.circle && placement.existing == nil {
                    Picker("Placement", selection: Binding(get: { placement.twoCorners }, set: { restart(twoCorners: $0) })) {
                        Text("One tap").tag(false)
                        Text("Two corners").tag(true)
                    }.labelsHidden().pickerStyle(.segmented)
                }
                if pinned {
                    Text(fits ? "Use this area?" : "Too close to the edge").font(EditorStyle.title(22))
                    if fits, let shape = placement.shape {
                        Label(EditorGeometry.sizeText(shape), systemImage: "ruler").monospacedDigit()
                        Button("Place here") {
                            if let id = model.confirmPlacement(undoManager: undoManager) { selected(id) }
                        }.buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
                    } else {
                        Text("Try a spot closer to the centre of the map.")
                    }
                } else {
                    Text(placement.instruction).font(EditorStyle.title(19))
                    Text(advice)
                    if let warning = placement.warning {
                        Label(warning, systemImage: "arrow.counterclockwise").foregroundStyle(EditorStyle.warning)
                    }
                }
                if pinned || placement.anchor != nil {
                    Button("Start over") { restart(twoCorners: placement.twoCorners) }
                }
                Button("Cancel") { model.fingerPlacement = nil }.keyboardShortcut(.cancelAction)
                Divider()
                Label("Mac actions stay off until you turn them back on.", systemImage: "pause.circle")
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 14)).padding(18).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
