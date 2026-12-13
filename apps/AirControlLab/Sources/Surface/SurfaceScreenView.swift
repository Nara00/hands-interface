import ACSurface
import SwiftUI

enum DeskPage: String, CaseIterable {
    case map = "Map", camera = "Camera", canvas = "Canvas"
}

struct SurfaceScreenView: View {
    @Environment(AppModel.self) private var model
    @State private var page = DeskPage.map
    @AppStorage("surface.numbers.shown") private var numbers = false
    @State private var guide = false

    var body: some View {
        let hub = model.surface
        VStack(spacing: 0) {
            SurfaceDeskPanel(hub: hub, page: $page, numbers: $numbers, guide: $guide,
                             phoneOn: model.sourceKind == .network, connect: { model.selectSource(.network) })
            if numbers, hub.status.receiving { SurfaceFingerNumbers(hub: hub) }
            // A briefly lost plane must not close the editor in the middle of an edit.
            switch page {
            case .map:
                WorkspaceEditorView(model: hub.model, hub: hub, authorize: { hub.model.authorize($0) })
            case .canvas:
                CanvasBoardView(model: hub.canvas)
            case .camera:
                SurfaceAimView(hub: hub) { page = .map }
            }
        }
        .background(Theme.bg)
    }
}

/// Mac actions have one switch shared by the map, camera and canvas.
struct SurfaceDeskPanel: View {
    @Bindable var hub: SurfaceHub
    @Binding var page: DeskPage
    @Binding var numbers: Bool
    @Binding var guide: Bool
    var phoneOn: Bool
    var connect: () -> Void
    @AppStorage("surface.unrecognised.shown") private var showUnrecognised = false
    @Environment(\.undoManager) private var undoManager
    @State private var tuning = false
    @State private var reviewing = false

    var body: some View {
        @Bindable var desk = hub.model
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if phoneOn {
                    SurfaceDeskStatus(hub: hub)
                } else {
                    Button(action: connect) {
                        Label("Use iPhone", systemImage: "iphone")
                    }.controlSize(.large)
                    .help("Switch the source to iPhone. You can set up areas offline, too.")
                }
                Spacer(minLength: 0)
                Picker("View", selection: $page) {
                    ForEach(DeskPage.allCases, id: \.self) { page in Text(page.rawValue).tag(page) }
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 226).controlSize(.large)
                Spacer(minLength: 0)
                Button {
                    if hub.microphone == nil { hub.listen() } else { hub.stopListening() }
                } label: {
                    Label(hub.microphone == nil ? "Knocks" : "Listening", systemImage: hub.microphone == nil ? "ear" : "ear.fill")
                        .foregroundStyle(hub.microphone == nil ? (needsEars ? EditorStyle.warning : Color.primary) : Theme.pinch)
                }
                .disabled(Dictation.isAutomatedRun)
                .help(hub.microphone == nil ? "Listen for knocks with the Mac microphone" : "Stop listening for knocks")
                settings
                Button { guide.toggle() } label: {
                    Label("Desk guide", systemImage: "questionmark.circle").labelStyle(.iconOnly)
                }
                .help("How to set up your desk")
                .popover(isPresented: $guide) {
                    SurfaceDeskGuide(trackpad: desk.wholeDeskIsTrackpad) { guide = false }
                }
                Divider().frame(height: 22)
                Toggle("Mac actions", isOn: $desk.isArmed)
                    .toggleStyle(.switch).tint(Theme.pinch)
                    .disabled(hub.standIn || Dictation.isAutomatedRun || desk.fingerPlacement != nil || hub.marking != nil)
                    .font(EditorStyle.body(14, .semibold))
                    .help("Off previews gestures in Activity. On allows this desk to control the Mac.")
            }
            .buttonStyle(.borderless).controlSize(.regular).font(.system(size: 14, weight: .medium))
            .lineLimit(1).padding(.horizontal, 18).frame(height: 56)
            if let marking = hub.marking {
                let start = hub.marked.isEmpty
                let text = marking == .direction
                    ? (start ? "1 of 2 · Touch the desk at the left end of an edge parallel to your keyboard."
                             : "2 of 2 · Lift, then touch at least 10 cm to the right along the same edge.")
                    : (start ? "Touch your first desk mark" : "Touch your second desk mark")
                notice(text, "Cancel") { hub.mark(nil) }
            }
            if !pending.isEmpty {
                notice("Review actions from this layout (\(pending.count) pending).", "Review actions") { reviewing = true }
                    .popover(isPresented: $reviewing) { review }
            }
            if desk.isArmed && !hub.standIn && !AXIsProcessTrusted() {
                notice("Allow Accessibility to move the pointer and send keys.", "Open Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            Divider()
        }
        .background(Theme.panel)
        .sheet(isPresented: $tuning) { DeskTuningView(hub: hub) }
    }

    private var needsEars: Bool {
        hub.model.workspace.mappings.contains { if case .knock = $0.trigger { return true }; return false }
    }

    private func notice(_ message: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        HStack {
            Text(message).font(.callout).foregroundStyle(EditorStyle.warning)
            Spacer()
            Button(title, action: action)
        }
        .padding(.horizontal, 18).padding(.vertical, 6).background(EditorStyle.warning.opacity(0.06))
    }

    private var pending: [Mapping] {
        let model = hub.model
        guard !model.unaccepted.isEmpty else { return [] }
        return model.workspace.mappings.filter { model.unaccepted.contains(SurfaceTrust.mark($0)) }
    }

    private var review: some View {
        let model = hub.model
        return VStack(alignment: .leading, spacing: 12) {
            Text("Review imported actions").font(EditorStyle.title(19))
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(pending) { mapping in
                        Text(model.editorName(target: mapping.target)).font(.headline)
                        Text(mapping.title).foregroundStyle(.secondary)
                        if mapping.action.needsAuthorization {
                            Label("Requires separate approval in the editor", systemImage: "lock").foregroundStyle(EditorStyle.warning)
                        }
                        Divider()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 250)
            HStack {
                Button("Close") { reviewing = false }
                Spacer()
                Button("Accept actions without code") { model.acceptLoaded(); reviewing = false }
                    .disabled(!pending.contains { !$0.action.needsAuthorization })
            }
        }.padding(18).frame(width: 390)
    }

    private var settings: some View {
        Menu {
            Button("Tune cursor and touch…") { tuning = true }
            Picker("My seat", selection: $hub.tuning.seat) {
                Text("Automatic").tag(-1)
                Text("Behind the phone").tag(0)
                Text("Left of the phone").tag(1)
                Text("Facing the phone").tag(2)
                Text("Right of the phone").tag(3)
            }
            Button("Move areas closer to me") { hub.model.editorBringControls(undoManager: undoManager) }
                .disabled(hub.model.workspace.isLocked || hub.model.workspace.regions.isEmpty || !hub.status.receiving)
            Divider()
            Menu("Calibrate desk") {
                Button("Learn resting finger heights") { hub.learnRest() }
                Button("Learn the empty desk again") { hub.relearnDesk() }
                Button("Reset origin under phone") { hub.reanchor() }
                Button("Set two reference marks") { hub.mark(.setting) }.disabled(hub.model.workspace.isLocked)
                Button("Realign using saved marks") { hub.mark(.finding) }.disabled(hub.model.workspace.marks?.count != 2)
            }
            Toggle("Show finger measurements", isOn: $numbers)
            Toggle("Outline unassigned objects", isOn: $showUnrecognised)
            Toggle("Cups with a spoon are dials for app windows", isOn: Binding(get: { hub.model.cupDials.isOn }, set: { hub.model.cupDials.isOn = $0 }))
                .help("Three cups in a row, a spoon on each lid: turn one and let go. First cup Chrome, second iTerm, third Cursor. The first turn brings the app forward; after that, right is its next window and left the one before.")
            Toggle("Experimental zoom and rotation", isOn: Binding(
                get: { DeskGestures.allowUndocumentedEvents }, set: { DeskGestures.allowUndocumentedEvents = $0 }))
        } label: {
            Label("Desk settings", systemImage: "slider.horizontal.3").labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Cursor, touch, seat and calibration")
    }
}

/// Each fingertip as numbers: where it is on the desk, how high, and whether it counts as touching. What the
/// first sessions with a phone have to find out (is a finger where the desk says, does the depth tell a touch
/// from a hover) is read off these.
private struct SurfaceFingerNumbers: View {
    var hub: SurfaceHub
    private static let names = ["thumb ", "index ", "middle", "ring  ", "little"]

    var body: some View {
        let touches = hub.model.frame.touches
        let t = hub.contactTuning
        VStack(alignment: .leading, spacing: 3) {
            if touches.isEmpty { Text("no hand in view").foregroundStyle(.secondary) }
            ForEach(Array(Set(touches.map(\.hand))).sorted(), id: \.self) { hand in
                HStack(spacing: 18) {
                    ForEach(touches.filter { $0.hand == hand }.sorted { $0.finger.rawValue < $1.finger.rawValue }) { touch in
                        Text(Self.line(touch)).foregroundStyle(touch.isDown ? AnyShapeStyle(Theme.pinch) : AnyShapeStyle(.secondary))
                    }
                }
            }
            Text(String(format: "● touching  ○ not · x, y in cm from the point under the phone · height above the desk in mm (– when the depth gave none) · touching below %.0f mm, lifted above %.0f mm, each finger from its own rest after “my hand is flat”",
                        (t.restHeight + t.downMargin) * 1000, (t.restHeight + t.upMargin) * 1000))
                .font(.system(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1)
        }
        .font(.system(size: 12, weight: .medium, design: .monospaced))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Theme.panel.opacity(0.6))
    }

    static func line(_ t: SurfaceTouch) -> String {
        let height = t.height.map { String(format: "%3.0f mm", $0 * 1000) } ?? "  – mm"
        return String(format: "%@ %@ %6.1f %6.1f  %@", t.isDown ? "●" : "○", names[min(max(t.finger.rawValue, 0), 4)], t.at.x * 100, t.at.y * 100, height)
    }
}

struct DeskDirectionMenu: View {
    let hub: SurfaceHub

    var body: some View {
        Menu {
            Text(hub.orientationLabel)
            Button("Align with two touches") { hub.mark(.direction) }
            Button("Flip 180°") { hub.flipDesk() }
            Button("Detect again") { hub.detectDirection() }
        } label: {
            Label("Align desk", systemImage: "rotate.right")
        }
        .fixedSize()
        .disabled(hub.marking != nil || hub.model.fingerPlacement != nil || !hub.status.tracking)
        .help("Your side belongs at the bottom. Align with the keyboard, flip the view or detect your side again.")
    }
}

/// Use the same desk projection as the editable map. The original picture
/// remains useful for aiming the phone and diagnosing a missing plane.
private struct SurfaceAimView: View {
    var hub: SurfaceHub
    let done: () -> Void
    @State private var raw = false

    private var words: (head: String, advice: String) {
        let s = hub.status
        guard s.receiving else { return ("Waiting for iPhone", "Choose iPhone as the source, then aim the rear camera at your desk and start Desk.") }
        if s.deskFound || s.deskGuessed {
            let low = s.lookingDown < 30 ? " Tilt the phone a little further down for better coverage." : ""
            return ("Desk detected", String(format: "The phone is %.0f cm above it, looking %.0f° down. Keep your work area in front of the rear camera.", s.cameraHeight * 100, s.lookingDown) + low)
        }
        if s.lookingDown < 25 {
            return ("Tilt the phone down", "It looks only \(Int(s.lookingDown.rounded()))° below level and sees the room more than the desk. Aim the rear camera at your work area.")
        }
        return ("Looking for the desk", "Point the rear camera at the desk. Keep the phone still for a moment.")
    }

    var body: some View {
        VStack(spacing: 12) {
            Text(words.head).font(.system(size: 26, weight: .bold))
            Text(words.advice).font(.system(size: 15)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 760)
            if hub.status.receiving, let picture = hub.phonePicture {
                HStack(spacing: 16) {
                    if hub.model.deskImage != nil {
                        Picker("Viewpoint", selection: $raw) {
                            Text("Your view").tag(false)
                            Text("Phone view").tag(true)
                        }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 245)
                    }
                    DeskDirectionMenu(hub: hub)
                }
                Image(decorative: raw ? picture : (hub.model.deskImage ?? picture), scale: 1)
                    .resizable().aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .frame(maxWidth: 960)
                if !raw && hub.model.deskImage != nil {
                    Label("Your side", systemImage: "arrow.down").font(.headline)
                }
            } else {
                ContentUnavailableView(hub.status.receiving ? "No camera preview" : "No camera signal", systemImage: "video.slash", description: Text(hub.status.receiving ? "The iPhone is sending tracking data only. To position an area, go to Map, select an area and choose Move to my fingertip." : "Start Desk on the iPhone. You can also edit the map offline."))
            }
            Group {
                Button("Back to map", action: done).controlSize(.large).buttonStyle(.borderedProminent)
                    .help("Return to the desk map and its controls.")
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
    }
}
