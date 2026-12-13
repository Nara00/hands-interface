import ACSurface
import SwiftUI

/// The panel uses points per millimetre and the total multiplier at speed. The recognizer
/// uses points per metre and only the boost above the base speed.
struct DeskTuning: Codable, Equatable {
    var gain = TrackpadRecognizer.Tuning().pointerGain / 1000
    var acceleration = 1 + TrackpadRecognizer.Tuning().accelMax
    private static let base = ContactEstimator.Tuning()
    var downMM = ((base.restHeight + base.downMargin) * 1000).rounded()
    var liftMM = ((base.restHeight + base.upMargin) * 1000).rounded()
    var seat = -1

    static let gains = 0.5...10.0
    static let multipliers = 1.0...9.0
    static let heights = -1.0...40.0
    static let seats = ["Behind", "Phone’s left", "Facing", "Phone’s right"]

    var valid: Bool {
        Self.gains.contains(gain) && Self.multipliers.contains(acceleration)
            && Self.heights.contains(downMM) && Self.heights.contains(liftMM) && liftMM >= downMM + 1
            && (-1...3).contains(seat)
    }

    var trackpad: TrackpadRecognizer.Tuning {
        var t = TrackpadRecognizer.Tuning()
        t.pointerGain = gain * 1000
        t.accelMax = acceleration - 1
        return t
    }

    var contact: ContactEstimator.Tuning {
        // The panel shows initial thresholds. Each finger keeps these margins as it learns.
        var t = Self.base
        t.downMargin = downMM / 1000 - t.restHeight
        t.upMargin = liftMM / 1000 - t.restHeight
        return t
    }
}

/// Count only what reached the posting boundary, including drags as moves and each press once.
/// The panel samples this on its own clock so the counts expire even if the phone goes quiet.
@MainActor final class DeskPostHistory {
    static let seconds = 5
    private var recent: [(time: Double, type: CGEventType)] = []

    func record(_ events: [CGEvent]) {
        let now = CACurrentMediaTime()
        while let first = recent.first, now - first.time >= Double(Self.seconds) { recent.removeFirst() }
        for event in events { recent.append((now, event.type)) }
    }

    func counts(now: Double = CACurrentMediaTime()) -> (moves: Int, clicks: Int, scrolls: Int) {
        var moves = 0, clicks = 0, scrolls = 0
        for event in recent where now - event.time < Double(Self.seconds) {
            switch event.type {
            case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged: moves += 1
            case .leftMouseDown, .rightMouseDown, .otherMouseDown: clicks += 1
            case .scrollWheel: scrolls += 1
            default: break
            }
        }
        return (moves, clicks, scrolls)
    }
}

struct DeskTuningButton: View {
    let hub: SurfaceHub
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            Label("Tune cursor", systemImage: "cursorarrow.motionlines").padding(.horizontal, 16)
        }
        .buttonStyle(DeskButtonStyle())
        .fixedSize()
        .help("Adjust pointer speed, touch heights and seat while trying the desk.")
        .sheet(isPresented: $showing) { DeskTuningView(hub: hub) }
    }
}

private struct DeskTuningView: View {
    @Bindable var hub: SurfaceHub
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Desk cursor").font(.system(size: 26, weight: .bold, design: .rounded))
                    if !hub.model.isArmed || hub.standIn {
                        Text("Preview only. Desk input is off.").foregroundStyle(.orange)
                    } else if !hub.dispatcher.effects.isTrusted() {
                        Text("Allow Accessibility to post pointer events.").foregroundStyle(.orange)
                    } else {
                        Text("Lift and touch again after each adjustment.").foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button { hub.tuning = DeskTuning() } label: {
                    Label("Back to defaults", systemImage: "arrow.counterclockwise").padding(.horizontal, 20)
                }
                .buttonStyle(DeskButtonStyle())
                Button { dismiss() } label: { Text("Done").frame(width: 104) }
                    .buttonStyle(DeskButtonStyle(selected: true))
            }
            DeskReadout(hub: hub)
            HStack(spacing: 16) {
                VStack(spacing: 10) {
                    adjustment("Pointer speed", "Points per millimetre", $hub.tuning.gain, DeskTuning.gains, step: 0.5,
                               value: String(format: "%.1f", hub.tuning.gain))
                    adjustment("Acceleration", "Maximum multiplier", $hub.tuning.acceleration, DeskTuning.multipliers,
                               value: hub.tuning.acceleration == 1 ? "Off" : String(format: "%.0f×", hub.tuning.acceleration))
                    Divider()
                    adjustment("Touch down", "Initially at or below", $hub.tuning.downMM, DeskTuning.heights.lowerBound...(hub.tuning.liftMM - 1),
                               value: "\(Int(hub.tuning.downMM)) mm")
                    adjustment("Lift", "Initially at or above", $hub.tuning.liftMM, (hub.tuning.downMM + 1)...DeskTuning.heights.upperBound,
                               value: "\(Int(hub.tuning.liftMM)) mm")
                }
                .padding(18)
                .frame(width: 452)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 18))
                DeskTestPad()
            }
            HStack(spacing: 10) {
                Text("I sit").font(.headline).padding(.trailing, 6)
                ForEach(-1..<4, id: \.self) { seat in
                    Button { hub.tuning.seat = seat } label: {
                        Text(seat == -1 ? "Auto" : DeskTuning.seats[seat]).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(DeskButtonStyle(selected: hub.tuning.seat == seat))
                    .accessibilityAddTraits(hub.tuning.seat == seat ? .isSelected : [])
                }
            }
        }
        .padding(24)
        .frame(width: 900)
        .background(Theme.backdrop)
        .preferredColorScheme(.dark)
    }

    private func adjustment(_ title: String, _ detail: String, _ setting: Binding<Double>,
                            _ range: ClosedRange<Double>, step: Double = 1, value: String) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 17, weight: .semibold))
                Text(detail).foregroundStyle(.secondary)
            }
            Spacer()
            Button { setting.wrappedValue = max(range.lowerBound, setting.wrappedValue - step) } label: { Image(systemName: "minus") }
                .disabled(setting.wrappedValue <= range.lowerBound)
                .accessibilityLabel("Decrease \(title)")
            Text(value).font(.system(size: 19, weight: .semibold, design: .rounded).monospacedDigit()).frame(width: 76)
            Button { setting.wrappedValue = min(range.upperBound, setting.wrappedValue + step) } label: { Image(systemName: "plus") }
                .disabled(setting.wrappedValue >= range.upperBound)
                .accessibilityLabel("Increase \(title)")
        }
        .buttonStyle(DeskButtonStyle())
    }
}

/// Frame changes only redraw the readout, leaving the targets and the scroll position alone.
private struct DeskReadout: View {
    let hub: SurfaceHub

    var body: some View {
        let hasDesk = hub.status.receiving && (hub.status.deskFound || hub.status.deskGuessed)
        let tip = hasDesk || hub.standIn ? hub.model.frame.touches.first { $0.finger == .index } : nil
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Index fingertip").foregroundStyle(.secondary)
                HStack {
                    Text(tip?.height.map { String(format: "%.1f mm", $0 * 1000) } ?? "— mm")
                    if let tip {
                        Text(tip.isDown ? "Touching" : "Hovering").foregroundStyle(tip.isDown ? Theme.pinch : Theme.right)
                    } else {
                        Text("No finger").foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 21, weight: .semibold, design: .rounded).monospacedDigit())
            }
            .frame(width: 238, alignment: .leading)
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text(hub.seatIsAutomatic ? "Seat · Auto" : "Seat · Manual").foregroundStyle(.secondary)
                Text(DeskTuning.seats[hub.quarterTurns]).font(.system(size: 21, weight: .semibold, design: .rounded))
            }
            .frame(width: 146, alignment: .leading)
            Divider()
            TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                let counts = hub.posts.counts()
                VStack(alignment: .leading, spacing: 6) {
                    Text("Posted in the last \(DeskPostHistory.seconds) seconds").foregroundStyle(.secondary)
                    HStack(spacing: 18) {
                        Text("\(counts.moves) moves")
                        Text("\(counts.clicks) clicks")
                        Text("\(counts.scrolls) scrolls")
                    }
                    .font(.system(size: 17, weight: .semibold, design: .rounded).monospacedDigit())
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .lineLimit(1)
        .frame(height: 52)
        .padding(16)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 18))
    }
}

private struct DeskTestPad: View {
    @State private var hits = [0, 0, 0]
    @State private var last: Int?

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Test pad").font(.headline)
                Spacer()
                Text("Hits \(hits.reduce(0, +))").monospacedDigit().foregroundStyle(.secondary)
            }
            HStack(spacing: 32) {
                ForEach(0..<3) { i in
                    Button {
                        hits[i] += 1
                        last = i
                    } label: {
                        VStack(spacing: 2) {
                            Text(["A", "B", "C"][i]).font(.title2.bold())
                            Text("\(hits[i])").monospacedDigit()
                        }
                        .frame(width: AirControls.diameter, height: AirControls.diameter)
                    }
                    .buttonStyle(DeskButtonStyle(selected: last == i))
                }
            }
            Label("Scroll with two fingers", systemImage: "arrow.up.arrow.down")
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(1...24, id: \.self) { row in
                        HStack {
                            Text("Row \(row)").monospacedDigit()
                            Spacer()
                            Capsule().fill(Theme.right.opacity(0.6)).frame(width: CGFloat(row) * 7, height: 4)
                        }
                        .padding(.horizontal, 16).frame(height: 35)
                        .background(row.isMultiple(of: 2) ? Theme.panel : Color.clear)
                    }
                }
            }
            .frame(height: 115)
            .background(.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 10))
        }
        .padding(18)
        .frame(maxWidth: .infinity)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 18))
    }
}

private struct DeskButtonStyle: ButtonStyle {
    var selected = false
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold, design: .rounded))
            .frame(minWidth: AirControls.minDiameter, minHeight: AirControls.minDiameter)
            .background(selected ? Theme.accent.opacity(0.42) : Theme.stroke, in: Capsule())
            .background(.white.opacity(configuration.isPressed ? 0.32 : (hovering ? 0.12 : 0)), in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? Theme.accent : Theme.stroke, lineWidth: selected ? 2 : 1))
            .contentShape(Capsule())
            .onHover { hovering = $0 }
            .opacity(enabled ? 1 : 0.35)
    }
}
