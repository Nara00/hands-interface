import SwiftUI

/// Keep the live readout and the switches available while the guide is open.
struct SurfaceDeskPanel<Content: View>: View {
    let hub: SurfaceHub
    let editing: Bool
    @ViewBuilder let content: Content
    @AppStorage("surface.guide.dismissed") private var dismissed = false
    @State private var requested = false

    private func dismiss() {
        dismissed = true
        requested = false
    }

    var body: some View {
        @Bindable var model = hub.model
        // Leave the aiming picture clear until the phone finds a desk.
        let visible = SurfaceDeskGuide.isVisible(empty: editing && model.workspace.regions.isEmpty,
                                                 dismissed: dismissed, requested: requested)
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                SurfaceDeskStatus(hub: hub)
                Toggle(isOn: $model.isArmed) {
                    Text(model.isArmed ? "Desk is ON" : "Desk is OFF").bold()
                }
                .toggleStyle(RowSwitch())
                .frame(width: 176)
                .help("Turn the desk on to control this Mac. Turn it off to see gestures without moving the pointer or sending keys.")
                GuideButton(visible ? "Hide guide" : "How it works", symbol: visible ? "chevron.up" : "questionmark.circle") {
                    if visible { dismiss() } else { requested = true }
                }
                .help(visible ? "Close the guide and remember your choice." : "See how to use the trackpad, set your seat and add controls.")
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
            .background(Theme.panel)

            // The editor stays laid out behind the guide, including any selection being edited.
            content
                .disabled(visible)
                .accessibilityHidden(visible)
                .overlay {
                    if visible { SurfaceDeskGuide(trackpad: model.wholeDeskIsTrackpad, dismiss: dismiss) }
                }
        }
    }
}

struct SurfaceDeskGuide: View {
    let trackpad: Bool
    let dismiss: () -> Void

    static func isVisible(empty: Bool, dismissed: Bool, requested: Bool) -> Bool {
        requested || (empty && !dismissed)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Your desk is a trackpad").font(EditorStyle.title(28))
            row("hand.point.up.left", Theme.pinch, "Turn on the desk",
                "Switch Desk ON. Slide one finger to move the pointer. To click, lift your finger clearly, put it back on the same spot and pause briefly. Slide two fingers to scroll.")
            if !trackpad {
                Text("In Sensing, turn on “The bare desk is a trackpad” first.")
                    .font(EditorStyle.body(15, .semibold)).foregroundStyle(.orange)
            }
            row("chair", Theme.right, "Check your seat",
                "The bottom of the map is your side. The phone guesses from your hand. If movement feels backwards, choose your side of the phone in Sensing → I sit.")
            row("rectangle.dashed", Theme.accent, "Make a button",
                "Choose Button above the map. Drag on the map to draw a region. Under “What it does”, click Add and pick a gesture and an action.")
            row("ear", Theme.left, "Use knocks",
                "Knocks need the Mac’s microphone. Choose Listen for knocks above and allow microphone access.")
            GuideButton("Got it", symbol: "checkmark", action: dismiss)
                .help("Close this guide. You can reopen it with How it works.")
        }
        .padding(28)
        .frame(maxWidth: 620)
        .background(Theme.bg, in: RoundedRectangle(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Theme.stroke))
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.56))
    }

    private func row(_ symbol: String, _ tint: Color, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            EditorBadge(symbol: symbol, tint: tint, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(EditorStyle.title(18))
                Text(detail).font(EditorStyle.body(16)).foregroundStyle(.white.opacity(0.84))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct GuideButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    init(_ title: String, symbol: String, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(EditorStyle.body(16, .bold))
                .frame(minWidth: 154, minHeight: AirControls.minDiameter)
                .foregroundStyle(.black)
                .background(Theme.accent, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
    }
}
