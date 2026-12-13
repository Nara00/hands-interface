// The Desk screen: Surface Mode's home. The editor (the desk from above, with what each part of it does) or the
// canvas, under a strip that says what the phone sees and holds the few switches of the sensing itself.
import ACSurface
import SwiftUI

struct SurfaceScreenView: View {
    @Environment(AppModel.self) private var model
    @State private var showCanvas = false
    /// Each fingertip as numbers under the strip: for whoever is measuring. Off unless asked for (the first
    /// person to try the desk found them in the way).
    @AppStorage("surface.numbers.shown") private var numbers = false
    /// The phone's own picture in place of the editor: what it is aimed by. Shown by itself while the phone has
    /// no desk.
    @AppStorage("surface.aim") private var aim = false

    var body: some View {
        let hub = model.surface
        let aiming = aim || (hub.status.receiving && !hub.status.deskFound && !hub.status.deskGuessed)
        VStack(spacing: 0) {
            SurfaceSensorStrip(hub: hub, showCanvas: $showCanvas, numbers: $numbers, aim: $aim, phoneOn: model.sourceKind == .network)
            if numbers, hub.status.receiving { SurfaceFingerNumbers(hub: hub) }
            SurfaceDeskPanel(hub: hub, editing: !showCanvas && !aiming) {
                if showCanvas {
                    CanvasBoardView(model: hub.canvas)
                } else if aiming {
                    SurfaceAimView(hub: hub, aim: $aim)
                } else {
                    WorkspaceEditorView(model: hub.model, authorize: { hub.model.authorize($0) })
                }
            }
        }
        .background(Theme.bg)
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

/// The phone's own picture, large, with what to do about it in a sentence: nobody can aim a camera whose
/// picture they do not see. No angle is asked for: the desk has to be in the picture, and the rest is worked out.
private struct SurfaceAimView: View {
    var hub: SurfaceHub
    @Binding var aim: Bool

    private var words: (head: String, advice: String) {
        let s = hub.status
        if s.deskFound || s.deskGuessed {
            let low = s.lookingDown < 30 ? " It looks only \(Int(s.lookingDown.rounded()))° below level: tilted further down it would see the desk better." : ""
            return ("The desk is found", String(format: "The phone is %.0f cm above it, looking %.0f° down. Aim it so that the part of the desk you will use is in this picture.", s.cameraHeight * 100, s.lookingDown) + low)
        }
        if s.lookingDown < 25 {
            return ("Tilt the phone down", "It looks only \(Int(s.lookingDown.rounded()))° below level and sees the room more than the desk. No exact angle is needed: the desk should fill most of this picture.")
        }
        return ("Looking for the desk", "The desk should fill most of this picture. Keep the phone still for a moment.")
    }

    var body: some View {
        VStack(spacing: 12) {
            Text(words.head).font(.system(size: 26, weight: .bold))
            Text(words.advice).font(.system(size: 15)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 760)
            if let picture = hub.phonePicture {
                Image(decorative: picture, scale: 1).resizable().aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .frame(maxWidth: 960)
            } else {
                Text("Waiting for the phone's picture…").foregroundStyle(.secondary).frame(maxHeight: .infinity)
            }
            if aim, hub.status.deskFound || hub.status.deskGuessed {
                Button("Done: back to the desk") { aim = false }.controlSize(.large).buttonStyle(.borderedProminent)
                    .help("Return to the desk map and its controls.")
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
    }
}

private struct SurfaceSensorStrip: View {
    @Bindable var hub: SurfaceHub
    @AppStorage("surface.unrecognised.shown") private var showUnrecognised = false
    @Binding var showCanvas: Bool
    @Binding var numbers: Bool
    @Binding var aim: Bool
    var phoneOn: Bool

    /// Something on the desk waits for a knock, and nobody is listening.
    private var needsEars: Bool {
        hub.model.workspace.mappings.contains { if case .knock = $0.trigger { return true }; return false }
    }

    private var sensor: String {
        let s = hub.status
        guard s.receiving else {
            return phoneOn ? "Aim the phone at the desk and run apps/ACProbe/surface.sh"
                           : "Choose iPhone in the sidebar, then run apps/ACProbe/surface.sh"
        }
        guard s.deskFound || s.deskGuessed else {
            return s.lookingDown < 25 ? "The phone looks only \(Int(s.lookingDown.rounded()))° down and sees the room more than the desk: tilt it down"
                                      : "The phone is looking for the desk: the desk should fill most of its picture"
        }
        if hub.marking != nil { return hub.marked.isEmpty ? "Touch the desk's first mark…" : "…and now the second" }
        var parts = [String(format: "%.0f cm up, looking %.0f° down", s.cameraHeight * 100, s.lookingDown),
                     s.hasDepth ? "depth sensor" : "no depth: taps and knocks only",
                     "\(s.packetsPerSecond) pictures a second"]
        if !s.tracking { parts.append("the phone has lost its place") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: hub.status.receiving ? "iphone.radiowaves.left.and.right" : "iphone.slash")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(hub.status.deskFound ? AnyShapeStyle(Theme.pinch) : AnyShapeStyle(.secondary))
            Text(sensor).font(.system(size: 13, weight: .medium).monospacedDigit()).foregroundStyle(.secondary).lineLimit(2)
                .help(sensor)
            Spacer(minLength: 8)
            if !showCanvas && !aim { BringControlsButton(hub: hub) }
            DeskTuningButton(hub: hub)
            if hub.model.isArmed, !AXIsProcessTrusted() {
                Button("Allow pointer control…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(url) }
                }
                .foregroundStyle(.orange)
                .help("Open Accessibility settings and allow Air Control Lab to move the Mac pointer.")
            }
            if !hub.model.unaccepted.isEmpty {
                Button("Accept this file's mappings (\(hub.model.unaccepted.count))") { hub.model.acceptLoaded() }
                    .help("This workspace came from a file this Mac has not seen. Until you accept it, its mappings are shown and not carried out. Mappings that run code still need their own yes.")
            }
            Menu {
                Picker("I sit", selection: $hub.tuning.seat) {
                    Text("Wherever my hand comes from").tag(-1).help("Let your hand tell the desk which way is forward.")
                    Text("Behind the phone").tag(0).help("You and the phone face the same way.")
                    Text("To its left").tag(1).help("You sit to the left of the phone.")
                    Text("Facing it").tag(2).help("You sit opposite the phone.")
                    Text("To its right").tag(3).help("You sit to the right of the phone.")
                }
                .help("Choose your side of the phone so the pointer moves the way your hand does.")
                Button("Lay the desk's frame under the phone again") { hub.reanchor() }
                    .help("Use the current phone position as the origin of the desk map.")
                Button("Set the desk's two marks (touch one, then the other)") { hub.mark(.setting) }
                    .help("Touch two fixed spots far apart so you can line up the map again later.")
                Button("The phone was moved: find the desk again by its marks") { hub.mark(.finding) }
                    .disabled(hub.model.workspace.marks?.count != 2)
                    .help("Touch the same two marks in the original order to realign your controls.")
                Button("My hand is flat on the desk: learn where fingers rest") { hub.learnRest() }
                    .help("Rest your fingers flat in view of the phone before choosing this.")
                Button("The desk is empty now: learn it again") { hub.relearnDesk() }
                    .help("Clear the desk and keep hands out of view for a second.")
                Divider()
                Toggle("The bare desk is a trackpad", isOn: Binding(get: { hub.model.wholeDeskIsTrackpad }, set: { hub.model.wholeDeskIsTrackpad = $0 }))
                    .help("Move, click and scroll anywhere outside the controls you drew.")
                Toggle("Show each fingertip's numbers", isOn: $numbers)
                    .help("Show finger positions in centimetres and heights above the desk in millimetres.")
                Toggle("Show unrecognised things", isOn: $showUnrecognised)
                    .help("Outline objects on the map even before you name them.")
                Toggle("Show what the phone sees, to aim it", isOn: $aim)
                    .help("Switch between the phone’s picture and the desk map.")
                Toggle("Zoom and rotate as a trackpad sends them (undocumented events)", isOn: Binding(
                    get: { DeskGestures.allowUndocumentedEvents }, set: { DeskGestures.allowUndocumentedEvents = $0 }))
                    .help("Try experimental macOS trackpad gestures for zoom and rotation.")
            } label: {
                Label("Sensing", systemImage: "slider.horizontal.3")
            }
            .fixedSize()
            .help("Set where you sit, adjust touch detection or aim the phone.")
            Button {
                if hub.microphone == nil { hub.listen() } else { hub.stopListening() }
            } label: {
                Label(hub.microphone == nil ? "Listen for knocks" : "Listening", systemImage: hub.microphone == nil ? "ear" : "ear.fill")
            }
            .tint(hub.microphone == nil && needsEars ? .orange : nil)
            .help(hub.microphone == nil ? "Use this Mac’s microphone for taps and knocks. No sound is saved or sent." : "Stop listening for taps and knocks.")
            Picker("", selection: $showCanvas) {
                Text("Desk").tag(false).help("See the desk map and edit its controls.")
                Text("Canvas").tag(true).help("See and edit the drawing made on a canvas region.")
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .help("Switch between the desk map and the drawing canvas.")
        }
        .controlSize(.large)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Theme.panel)
    }
}
