import ACSurface
import Foundation

/// A shortcut is a complete gesture and action. It uses the same placement
/// and permission checks as a custom area. Drag payloads contain only an ID.
enum QuickArea: String, CaseIterable, Identifiable {
    case play, volume, mute, desktop

    var id: String { rawValue }
    var kind: Region.Kind { self == .volume ? .slider : .button }
    var name: String {
        switch self {
        case .play: "Play/Pause"
        case .volume: "Volume"
        case .mute: "Mute"
        case .desktop: "Show desktop"
        }
    }
    var symbol: String {
        switch self {
        case .play: "playpause.fill"
        case .volume: "speaker.wave.2.fill"
        case .mute: "speaker.slash.fill"
        case .desktop: "desktopcomputer"
        }
    }

    func mapping(for id: String) -> Mapping {
        let tap = Trigger.tap(count: 1, fingers: 1)
        switch self {
        case .play: return Mapping(target: id, trigger: tap, action: .media(.playPause))
        case .volume: return Mapping(target: id, trigger: .slide, drives: .volume)
        case .mute: return Mapping(target: id, trigger: tap, action: .volume(.toggleMute))
        case .desktop: return Mapping(target: id, trigger: tap, action: .system(.showDesktop))
        }
    }

    var payload: String { "aircontrol.quick." + rawValue }
}

extension SurfaceModel {
    @discardableResult
    func editorPlace(_ kind: Region.Kind, shape: Shape, quick: QuickArea? = nil,
                     onto: String? = nil, undoManager: UndoManager? = nil) -> String? {
        guard !workspace.isLocked, quick == nil || quick?.kind == kind else { return nil }
        let before = workspace
        let region = Region(name: editorFreshName(kind, preferred: quick?.name), kind: kind, shape: shape)
        workspace.regions.append(region)
        if let onto { editorAttach(region: region.id, to: onto) }
        if let quick { workspace.mappings.append(quick.mapping(for: region.id)) }
        editorRemember(before, "Add Area", undoManager)
        return region.id
    }
}
