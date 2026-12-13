import SwiftUI

/// Where the app starts: every screen as a large button a hand can press (`AppModel.launcher`), so a session
/// needs no mouse. The way back here from any screen is the palm-up menu's "Home".
struct HomeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        DemoContainer {
            Theme.backdrop
        } chrome: {
            ZStack {
                VStack {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Air Control").font(.system(size: 26, weight: .bold, design: .rounded))
                            Text(model.sourceKind == .replay
                                 ? "Point and pinch to open a demo. Use live hands to control the Mac."
                                 : model.pointerControl
                                    ? "Controlling your Mac. Turn a palm up and pinch Back to app, or press Esc."
                                    : "Point and pinch to open a demo. Turn a palm up and pinch Control Mac to use any app.")
                                .font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    Spacer()
                }
                .padding(20)
                .allowsHitTesting(false)
                AirBar(controls: model.launcher)
            }
        }
    }
}

/// The app's switches as large buttons (`AppModel.switches`): the toolbar's panels hold the same ones in rows
/// made for a mouse. With "Pinch clicks" on, the screen gets no hands and the pinch is a real click: the buttons
/// take that click too, so what a hand switched on a hand can switch off.
struct ControlsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        DemoContainer {
            Theme.backdrop
        } chrome: {
            ZStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Controls").font(.system(size: 26, weight: .bold, design: .rounded))
                    Text("Point at one to read what it does, pinch to switch it · top row: what your hand does on this Mac · bottom row: behaviours to compare by feel")
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                    Spacer()
                    Text("Hand on the Mac: \(model.pointerStatus)" + (model.sourceKind == .replay ? " (needs a live source, not Replay)" : ""))
                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                        .foregroundStyle(model.pointerControl ? AnyShapeStyle(Theme.pinch) : AnyShapeStyle(.secondary))
                    SwitchCaption(pointedAt: model.switches.pointedAt.flatMap(AppSwitch.init(rawValue:)),
                                  needsLive: model.sourceKind == .replay)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(20)
                .allowsHitTesting(false)
                AirBar(controls: model.switches)
            }
        }
    }
}

/// What the switch being pointed at does, in type large enough to read from where the hands are. The same
/// place and height whether a switch is pointed at or not, so nothing moves when the pointer does.
private struct SwitchCaption: View {
    let pointedAt: AppSwitch?
    /// The hands come from a recording: the switches of the real desktop cannot be turned on.
    let needsLive: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let s = pointedAt {
                Label(s.title, systemImage: s.symbol).font(.system(size: 21, weight: .bold, design: .rounded))
                Text(s.detail + (needsLive && [.pointer, .handPoints, .scroll, .clicks, .pulls, .dictate].contains(s)
                                 ? " Needs live hands (the iPhone or the Mac camera), not Replay." : ""))
                    .font(.system(size: 16, weight: .medium)).foregroundStyle(.white.opacity(0.82))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Point at a switch to read what it does.").font(.system(size: 16, weight: .medium)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: 620, minHeight: 92, alignment: .topLeading)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}
