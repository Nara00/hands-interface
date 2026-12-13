import SwiftUI

/// The map stays available while a person learns. Help opens only on request.
struct SurfaceDeskGuide: View {
    let trackpad: Bool
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Set up your desk").font(EditorStyle.title(22))
                Spacer()
                Button("Done", action: dismiss).keyboardShortcut(.defaultAction)
            }
            row("iphone", Theme.accent, "Connect the iPhone",
                "Choose iPhone in the sidebar. Prop it upright, tilt the rear camera toward the desk and start Desk. Check the angle in Camera.")
            row("rotate.right", Theme.accent, "Face the Mac",
                "Point your fingers toward the Mac. The bottom of the map is your side. If the angle looks wrong, choose Align desk and touch two points along the keyboard edge, left to right.")
            row("rectangle.dashed", Theme.right, "Place an area",
                "Draw on empty space and choose an action. Or select an action first, then Place with my finger. Tap once for the centre or mark two opposite corners. Use ⌘Z to undo.")
            row("hand.tap", Theme.left, "Choose an action",
                "Select a button, choose what a tap does and try it with Mac actions off. Check Activity for the result. Turn Mac actions on when you’re ready.")
            row("hand.point.up.left", Theme.pinch, "Use the trackpad",
                (trackpad ? "The space outside areas works as a trackpad." : "Enable Trackpad outside areas above the map to use the space outside your areas.") +
                " Slide one finger to move and two to scroll. Lift and touch down briefly to click.")
            row("ear", EditorStyle.thing, "Use knocks",
                "Choose Knocks and allow the Mac microphone. Assign a knock gesture to a button. You can stop listening at any time.")
        }
        .padding(22)
        .frame(width: 430)
    }

    private func row(_ symbol: String, _ tint: Color, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            EditorBadge(symbol: symbol, tint: tint, size: 34)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(EditorStyle.title(15))
                Text(detail).font(.system(size: 13)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
