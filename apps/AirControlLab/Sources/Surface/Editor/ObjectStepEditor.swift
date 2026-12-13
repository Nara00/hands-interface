import ACSurface
import SwiftUI

extension ObjectSteps {
    var title: String {
        switch output {
        case .apps: return "Switch apps"
        case .windows: return "App windows"
        case .numbers(let n): return "⌘1 – ⌘\(n)"
        case .shortcuts(let a, let b): return "\(a.title) / \(b.title)"
        }
    }

    func feedback(forward: Bool, number: Int?) -> String {
        let direction = forward ? "Next" : "Previous"
        switch output {
        case .apps: return direction + " app"
        case .windows: return direction + " window"
        default: return stroke(forward: forward, number: number)?.title ?? title
        }
    }
}

struct ObjectStepEditor: View {
    let control: ObjectSteps
    let trigger: Trigger
    let tint: Color
    let set: (ObjectSteps) -> Void
    private var turn: Bool { trigger == .turn }
    private func update(_ body: (inout ObjectSteps) -> Void) {
        var next = control
        body(&next)
        set(next)
    }

    var body: some View {
        Menu(control.title) {
            Button("Switch apps") { update { $0.output = .apps } }
            Button("Windows of this app") { update { $0.output = .windows } }
            Button("Command + number") { update { $0.output = .numbers(count: 5) } }
            Button("Custom shortcuts") {
                update { $0.output = .shortcuts(forward: KeyStroke(key: 124), back: KeyStroke(key: 123)) }
            }
        }
        .controlSize(.large)
        if case .numbers(let n) = control.output {
            Stepper("Last shortcut    ⌘\(n)", value: Binding(get: { n }, set: { next in
                update { $0.output = .numbers(count: next) }
            }), in: 2...9)
        }
        if case .shortcuts(let f, let b) = control.output {
            Text("Forward")
            EditorKeyRecorder(stroke: f, tint: tint) { key in update { $0.output = .shortcuts(forward: key, back: b) } }
            Text("Back")
            EditorKeyRecorder(stroke: b, tint: tint) { key in update { $0.output = .shortcuts(forward: f, back: key) } }
        }
        EditorNumberRow(label: "One step", value: control.interval, range: turn ? 10...70 : 2...15,
                        format: "%.0f", unit: turn ? "°" : " cm", tint: tint) { n in update { $0.interval = n.rounded() } }
        Toggle("Reverse direction", isOn: Binding(get: { control.reversed }, set: { v in update { $0.reversed = v } }))
        Text(turn ? "Turn, then lift your hand to reveal the object." : "Slide left or right, then lift your hand.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
