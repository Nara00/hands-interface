// "When [trigger] → [action]": one mapping as a row, and opened, the whole of it: the trigger, what it does
// (or for a continuous trigger what it drives and how), when it applies, and for code, whether it may run.
import ACSurface
import AppKit
import SwiftUI

/// The kinds of `Action`, for the picker.
enum EditorActionKind: String, CaseIterable, Identifiable {
    case none, key, keys, type, click, launch, openURL, media, system, volume, brightness, workspace, canvas, sound, shortcut, appleScript, shell
    var id: String { rawValue }

    init(_ a: Action) {
        switch a {
        case .none: self = .none
        case .key: self = .key
        case .keys: self = .keys
        case .type: self = .type
        case .click: self = .click
        case .launch: self = .launch
        case .openURL: self = .openURL
        case .media: self = .media
        case .system: self = .system
        case .volume: self = .volume
        case .brightness: self = .brightness
        case .shortcut: self = .shortcut
        case .appleScript: self = .appleScript
        case .shell: self = .shell
        case .workspace: self = .workspace
        case .canvas: self = .canvas
        case .sound: self = .sound
        }
    }

    var title: String {
        switch self {
        case .none: return "Nothing"
        case .key: return "Press a key"
        case .keys: return "Press several keys"
        case .type: return "Type text"
        case .click: return "Click"
        case .launch: return "Open an app"
        case .openURL: return "Open a link"
        case .media: return "Music and video"
        case .system: return "System"
        case .volume: return "Volume step"
        case .brightness: return "Brightness step"
        case .workspace: return "Switch workspace"
        case .canvas: return "Canvas"
        case .sound: return "Play a sound"
        case .shortcut: return "Run a shortcut"
        case .appleScript: return "Run AppleScript"
        case .shell: return "Run a shell command"
        }
    }

    var symbol: String {
        switch self {
        case .none: return "circle.slash"
        case .key: return "command"
        case .keys: return "keyboard"
        case .type: return "character.cursor.ibeam"
        case .click: return "cursorarrow.click"
        case .launch: return "app"
        case .openURL: return "link"
        case .media: return "playpause"
        case .system: return "macwindow"
        case .volume: return "speaker.wave.2"
        case .brightness: return "sun.max"
        case .workspace: return "square.stack"
        case .canvas: return "paintbrush.pointed"
        case .sound: return "bell"
        case .shortcut: return "square.2.layers.3d"
        case .appleScript: return "applescript"
        case .shell: return "terminal"
        }
    }

    /// A new action of this kind with sensible values.
    func make(profiles: [String]) -> Action {
        switch self {
        case .none: return .none
        case .key: return .key(KeyStroke(key: 49))
        case .keys: return .keys([KeyStroke(key: 8, modifiers: [.command]), KeyStroke(key: 9, modifiers: [.command])])
        case .type: return .type("")
        case .click: return .click(.left, count: 1)
        case .launch: return .launch(bundleID: "com.apple.Music")
        case .openURL: return .openURL("https://")
        case .media: return .media(.playPause)
        case .system: return .system(.missionControl)
        case .volume: return .volume(.up(1))
        case .brightness: return .brightness(.up(1))
        case .workspace: return .workspace(profiles.first ?? "Desk")
        case .canvas: return .canvas(.tool("pen"))
        case .sound: return .sound("tick")
        case .shortcut: return .shortcut("")
        case .appleScript: return .appleScript("")
        case .shell: return .shell("")
        }
    }

    static let groups: [(String, [EditorActionKind])] = [
        ("Keyboard and mouse", [.key, .keys, .type, .click]),
        ("The Mac", [.media, .volume, .brightness, .system, .launch, .openURL]),
        ("Air Control", [.workspace, .canvas, .sound]),
        ("Runs code — needs your yes", [.shortcut, .appleScript, .shell]),
        ("", [.none]),
    ]
}

/// One mapping: a row that opens into its editor.
struct EditorMappingCard: View {
    @Bindable var model: SurfaceModel
    let mappingID: String
    let target: EditorTarget
    let tint: Color
    @Binding var expanded: String?
    let authorize: (Mapping) -> Bool

    @State private var asking: Mapping?

    private var mapping: Mapping? { model.workspace.mappings.first { $0.id == mappingID } }
    private var locked: Bool { model.workspace.isLocked }
    private var isOpen: Bool { expanded == mappingID }

    private func update(_ f: (inout Mapping) -> Void) {
        guard !locked, let i = model.workspace.mappings.firstIndex(where: { $0.id == mappingID }) else { return }
        var updated = model.workspace.mappings[i]
        f(&updated)
        // A change to the gesture or conditions needs fresh consent just like a change to the code.
        if updated.isAuthorized && !model.mayRun(updated).ok { updated.isAuthorized = false }
        model.workspace.mappings[i] = updated
    }

    private func setAction(_ a: Action) { update { $0 = EditorRules.setting(a, on: $0) } }

    var body: some View {
        if let m = mapping {
            VStack(alignment: .leading, spacing: 0) {
                header(m)
                if isOpen {
                    Rectangle().fill(EditorStyle.hairline).frame(height: 1)
                    editor(m).padding(14)
                        .disabled(locked)
                        .opacity(locked ? 0.6 : 1)
                }
            }
            .editorCard(highlighted: isOpen, tint: tint)
            .sheet(item: $asking) { asked in
                AllowSheet(mapping: asked, where: model.editorName(target: asked.target)) { yes in
                    if yes, mapping == asked, !locked {
                        let answer = authorize(asked)
                        update { $0 = EditorRules.authorising($0, asked: asked, answer: answer) }
                    }
                    asking = nil
                }
            }
        }
    }

    // MARK: the row

    private func header(_ m: Mapping) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { expanded = isOpen ? nil : mappingID }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Label(m.trigger.title, systemImage: m.trigger.editorSymbol)
                        .font(EditorStyle.body(13, .semibold)).foregroundStyle(tint)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold)).foregroundStyle(EditorStyle.dim)
                        .rotationEffect(.degrees(isOpen ? 180 : 0))
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "arrow.turn.down.right").font(.system(size: 12, weight: .bold)).foregroundStyle(EditorStyle.dim)
                    Text(m.drives?.title ?? m.action.title).font(EditorStyle.body(16, .bold)).foregroundStyle(.white)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                if m.action.needsAuthorization { EditorAuthBadge(isAuthorized: m.isAuthorized) }
                if model.workspace.mappings.prefix(while: { $0.id != m.id }).contains(where: {
                    $0.target == m.target && $0.trigger == m.trigger && $0.conditions == m.conditions
                }) {
                    Label("An earlier action uses this gesture. Change the gesture or add a condition.", systemImage: "exclamationmark.triangle")
                        .font(EditorStyle.body(12)).foregroundStyle(EditorStyle.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let c = conditionText(m.conditions) {
                    Label(c, systemImage: "line.3.horizontal.decrease.circle").font(EditorStyle.body(12, .semibold)).foregroundStyle(EditorStyle.dim)
                        .lineLimit(2)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isOpen ? "Hide the details of this action." : "See the gesture, action and conditions for this control.")
    }

    private func conditionText(_ c: Condition) -> String? {
        var parts: [String] = []
        if let a = c.app { parts.append("only in \(EditorApps.name(a))") }
        if let t = c.present { parts.append("only while \(model.editorName(target: t)) is on the desk") }
        if let t = c.absent { parts.append("only while \(model.editorName(target: t)) is away") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: the editor

    @ViewBuilder private func editor(_ m: Mapping) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                EditorSectionLabel("Gesture")
                triggerMenu(m)
            }
            if EditorRules.isContinuous(m.trigger) {
                EditorDriveEditor(mapping: m, tint: tint) { new in update { $0.drives = new.drives; $0.curve = new.curve } }
                if case .objectSteps(let steps)? = m.drives, steps.output == .windows {
                    // One object per app: the same binding as setup by touch, reached with a click.
                    let bound = model.editorBoundApp(m)
                    VStack(alignment: .leading, spacing: 8) {
                        EditorSectionLabel("Whose windows")
                        EditorAppPicker(bundleID: bound, none: "The app in front", tint: tint) { id in
                            model.editorBindWindows(mappingID, to: id, appName: id.map(EditorApps.name))
                        }
                        .disabled(locked)
                        Text(bound.map { "With another app in front, the first step brings \(EditorApps.name($0)) forward. After that each step is its next window." }
                             ?? "Each step goes to the next window of whatever app is in front. Choose an app to make this a dial for that app only.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    EditorSectionLabel("Action")
                    actionMenu(m)
                    EditorActionEditor(action: m.action, profiles: model.profiles, tint: tint, set: setAction)
                    if m.action.needsAuthorization {
                        AuthBlock(mapping: m) { asking = m }
                    }
                }
            }
            conditions(m)
            HStack {
                Spacer()
                EditorPill(title: "Remove action", symbol: "trash", tint: EditorStyle.danger) {
                    model.workspace.mappings.removeAll { $0.id == mappingID }
                    expanded = nil
                }
                .help("Remove this gesture and its action. Keep the area.")
                EditorPill(title: "Done", tint: tint, filled: true) { expanded = nil }
            }
        }
    }

    private func triggerMenu(_ m: Mapping) -> some View {
        var offered = EditorRules.triggers(for: target)
        if !offered.contains(m.trigger) { offered.insert(m.trigger, at: 0) }
        return EditorPillMenu(title: m.trigger.title, symbol: m.trigger.editorSymbol, tint: tint, size: 15) {
            ForEach(offered, id: \.self) { t in
                Button { update { $0 = EditorRules.setting(t, on: $0) } } label: { Label(t.title, systemImage: t.editorSymbol) }
                    .help("Use \(t.title) to trigger this action.")
            }
        }
        .help("Choose the gesture or event that starts the action.")
    }

    private func actionMenu(_ m: Mapping) -> some View {
        let kind = EditorActionKind(m.action)
        return EditorPillMenu(title: kind.title, symbol: kind.symbol, tint: .white, size: 15) {
            ForEach(EditorActionKind.groups.indices, id: \.self) { gi in
                let group = EditorActionKind.groups[gi]
                Section(group.0) {
                    ForEach(group.1) { k in
                        Button { if k != kind { setAction(k.make(profiles: model.profiles)) } } label: { Label(k.title, systemImage: k.symbol) }
                            .help("Choose “\(k.title)” for this gesture.")
                    }
                }
            }
        }
        .help("Choose what happens when the gesture is detected.")
    }

    @ViewBuilder private func conditions(_ m: Mapping) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 8) {
                Text("Active app").font(EditorStyle.body(13, .semibold)).foregroundStyle(EditorStyle.dim)
                EditorAppPicker(bundleID: m.conditions.app, none: "Any app") { id in update { $0.conditions.app = id } }
                if !model.workspace.things.isEmpty || m.conditions.present != nil || m.conditions.absent != nil {
                    thingCondition("On the desk", m.conditions.present) { id in update { $0.conditions.present = id } }
                    thingCondition("Off the desk", m.conditions.absent) { id in update { $0.conditions.absent = id } }
                }
            }.padding(.top, 6)
        } label: {
            Text("Conditions").font(EditorStyle.body(13, .semibold))
        }
    }

    private func thingCondition(_ label: String, _ current: String?, set: @escaping (String?) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(EditorStyle.body(13, .semibold)).foregroundStyle(EditorStyle.dim)
            Menu {
                Button("No condition") { set(nil) }
                    .help("Remove this condition.")
                if !model.workspace.things.isEmpty { Divider() }
                ForEach(model.workspace.things) { t in
                    Button(t.name) { set(t.id) }.help("Require “\(label.lowercased())” for \(t.name).")
                }
            } label: {
                Text(current.map { model.editorName(target: $0) } ?? "No condition").lineLimit(1)
            }
            .help("Choose which object must be \(label.lowercased()) for this action to work.")
        }
    }
}

/// "NOT ALLOWED TO RUN" until the person says yes.
struct EditorAuthBadge: View {
    let isAuthorized: Bool
    var body: some View {
        Label(isAuthorized ? "Allowed to run on this Mac" : "NOT ALLOWED TO RUN", systemImage: isAuthorized ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
            .font(.system(size: 12, weight: .heavy, design: .rounded))
            .foregroundStyle(isAuthorized ? EditorStyle.ok : EditorStyle.danger)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background((isAuthorized ? EditorStyle.ok : EditorStyle.danger).opacity(0.14), in: Capsule())
    }
}

extension Mapping {
    var editorPermissionText: String {
        switch action {
        case .openURL(let content), .type(let content): return content
        default: return EditorRules.code(action) ?? ""
        }
    }
}

/// The state of a code action, and the one way to allow it.
private struct AuthBlock: View {
    let mapping: Mapping
    let ask: () -> Void

    var body: some View {
        let code = mapping.editorPermissionText
        VStack(alignment: .leading, spacing: 8) {
            EditorAuthBadge(isAuthorized: mapping.isAuthorized)
            Text(mapping.isAuthorized
                 ? "Changing the action, gesture or conditions requires new permission."
                 : "Review this action and allow it on this Mac before it can run.")
                .font(EditorStyle.body(12)).foregroundStyle(EditorStyle.dim).fixedSize(horizontal: false, vertical: true)
            if !mapping.isAuthorized {
                EditorPill(title: "Allow this to run…", symbol: "lock.open", tint: EditorStyle.warning, filled: true, action: ask)
                    .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .opacity(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.4 : 1)
                    .help("Read exactly what will run before allowing this one action on this Mac.")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((mapping.isAuthorized ? EditorStyle.ok : EditorStyle.danger).opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// The confirmation: exactly the text that will run, whole.
private struct AllowSheet: View {
    let mapping: Mapping
    let `where`: String
    let done: (Bool) -> Void

    var body: some View {
        let code = mapping.editorPermissionText
        let what: String = {
            switch mapping.action {
            case .shortcut: return "this shortcut"
            case .appleScript: return "this AppleScript"
            case .openURL: return "this link"
            case .type: return "this text"
            default: return "this shell command"
            }
        }()
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.shield.fill").font(.system(size: 28)).foregroundStyle(EditorStyle.warning)
                Text("Allow this to run?").font(EditorStyle.title(22))
            }
            Text("\(mapping.trigger.title) on \(`where`) will use \(what).").font(EditorStyle.body(15))
            ScrollView {
                Text(code).font(.system(size: 14, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading).padding(12)
            }
            .frame(minHeight: 80, maxHeight: 260)
            .background(Color.black.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(EditorStyle.hairline))
            Text("While desk actions are on, each matching gesture can run this with your permissions.")
                .font(EditorStyle.body(13)).foregroundStyle(EditorStyle.dim)
            HStack {
                Spacer()
                Button("Cancel") { done(false) }.keyboardShortcut(.cancelAction)
                    .help("Close without granting permission.")
                Button("Allow this to run") { done(true) }
                    .help("Allow this exact action for this gesture on this Mac. Changes require permission again.")
            }
            .controlSize(.large)
        }
        .padding(22)
        .frame(width: 520)
    }
}

/// What a one-off action does, by kind.
struct EditorActionEditor: View {
    let action: Action
    let profiles: [String]
    let tint: Color
    let set: (Action) -> Void

    var body: some View {
        switch action {
        case .none:
            EmptyView()
        case .key(let k):
            EditorKeyRecorder(stroke: k, tint: tint) { set(.key($0)) }
        case .keys(let ks):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(ks.enumerated()), id: \.offset) { i, k in
                    HStack(spacing: 6) {
                        Text("\(i + 1)").font(EditorStyle.body(13, .bold)).foregroundStyle(EditorStyle.dim).frame(width: 16)
                        EditorKeyRecorder(stroke: k, tint: tint) { new in var a = ks; a[i] = new; set(.keys(a)) }
                        Button { var a = ks; a.remove(at: i); set(.keys(a)) } label: {
                            Image(systemName: "minus.circle.fill").font(.system(size: 18)).foregroundStyle(EditorStyle.dim)
                        }.buttonStyle(.plain)
                        .help("Remove key \(i + 1) from the sequence.")
                    }
                }
                EditorPill(title: "Add a key", symbol: "plus", tint: tint) { set(.keys(ks + [KeyStroke(key: 49)])) }
                    .help("Append a key to the sequence, then click it to record a different key.")
            }
        case .type(let s):
            TextBinding(value: s, placeholder: "Text to type") { set(.type($0)) }
                .help("Enter the text to type into the active app.")
        case .click(let b, let n):
            VStack(spacing: 6) {
                EditorChoices(items: [Action.MouseButton.left, .right, .middle], selected: b, tint: tint,
                            label: { $0 == .left ? "Left" : $0 == .right ? "Right" : "Middle" }) { set(.click($0, count: n)) }
                EditorChoices(items: [1, 2, 3], selected: n, tint: tint, label: { "\($0)×" }) { set(.click(b, count: $0)) }
            }
        case .launch(let id):
            EditorAppPicker(bundleID: id, tint: tint) { if let id = $0 { set(.launch(bundleID: id)) } }
        case .openURL(let s):
            TextBinding(value: s, placeholder: "https://…") { set(.openURL($0)) }
                .help("Enter the link to open. Links outside the web need your permission.")
        case .media(let m):
            Picker("Playback", selection: Binding(get: { m }, set: { set(.media($0)) })) {
                ForEach(Action.Media.allCases, id: \.self) { Text($0.title) }
            }
            .labelsHidden()
        case .system(let s):
            EditorPillMenu(title: s.title, symbol: "macwindow", tint: tint) {
                ForEach(Action.SystemAction.allCases, id: \.self) { a in
                    Button(a.title) { set(.system(a)) }.help("Use \(a.title) for this gesture.")
                }
            }
            .help("Choose the macOS command this gesture should perform.")
        case .volume(let st):
            StepEditor(step: st, allowsMute: true, tint: tint) { set(.volume($0)) }
        case .brightness(let st):
            StepEditor(step: st, allowsMute: false, tint: tint) { set(.brightness($0)) }
        case .workspace(let name):
            if profiles.isEmpty {
                Text("Save another workspace first: the saved ones are listed here.").font(EditorStyle.body(13)).foregroundStyle(EditorStyle.dim)
            } else {
                EditorPillMenu(title: name, symbol: "square.stack", tint: tint) {
                    ForEach(profiles, id: \.self) { p in
                        Button(p) { set(.workspace(p)) }.help("Switch to \(p) when triggered.")
                    }
                }
                .help("Choose a saved workspace to switch to when this gesture happens.")
            }
        case .canvas(let c):
            CanvasActionEditor(action: c, tint: tint) { set(.canvas($0)) }
        case .sound(let n):
            EditorChoices(items: SoundEffect.allCases.map { "\($0)" }, selected: n, tint: tint, label: { $0 }) { set(.sound($0)) }
        case .shortcut(let s):
            TextBinding(value: s, placeholder: "The shortcut's name, as in Shortcuts", mono: true) { set(.shortcut($0)) }
                .help("Enter the exact name from Shortcuts, then review it before granting permission.")
        case .appleScript(let s):
            CodeBinding(value: s) { set(.appleScript($0)) }
                .help("Enter AppleScript for this gesture. Editing it requires fresh permission.")
        case .shell(let s):
            CodeBinding(value: s) { set(.shell($0)) }
                .help("Enter a shell command for this gesture. Editing it requires fresh permission.")
        }
    }
}

/// A one-line field over a value held elsewhere: every keystroke goes through `set`.
private struct TextBinding: View {
    let value: String
    let placeholder: String
    var mono = false
    let set: (String) -> Void
    var body: some View {
        EditorField(placeholder: placeholder, text: Binding(get: { value }, set: set), mono: mono)
    }
}

/// Code: several lines, monospaced. Every change goes through `set` (and so takes any authorisation away).
private struct CodeBinding: View {
    let value: String
    let set: (String) -> Void
    var body: some View {
        TextEditor(text: Binding(get: { value }, set: set))
            .font(.system(size: 13, design: .monospaced))
            .scrollContentBackground(.hidden)
            .padding(6)
            .frame(minHeight: 70, maxHeight: 140)
            .background(EditorStyle.field, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(EditorStyle.hairline))
    }
}

private struct StepEditor: View {
    let step: Action.Step
    let allowsMute: Bool
    let tint: Color
    let set: (Action.Step) -> Void

    private enum Way: Hashable { case up, down, mute }

    var body: some View {
        let way: Way, n: Int
        switch step {
        case .up(let k): way = .up; n = k
        case .down(let k): way = .down; n = k
        case .toggleMute: way = .mute; n = 1
        }
        return VStack(alignment: .leading, spacing: 6) {
            EditorChoices(items: allowsMute ? [Way.up, .down, .mute] : [Way.up, .down], selected: way, tint: tint,
                        label: { $0 == .up ? "Up" : $0 == .down ? "Down" : "Mute on/off" }) { w in
                switch w { case .up: set(.up(n)); case .down: set(.down(n)); case .mute: set(.toggleMute) }
            }
            if way != .mute {
                HStack(spacing: 8) {
                    Text("Steps").font(EditorStyle.body(13, .semibold)).foregroundStyle(EditorStyle.dim)
                    EditorPill(title: "−", tint: tint) { let k = max(1, n - 1); set(way == .up ? .up(k) : .down(k)) }
                        .help("Decrease the change per gesture by one step.")
                    Text("\(n)").font(EditorStyle.body(17, .bold)).frame(minWidth: 24)
                    EditorPill(title: "+", tint: tint) { let k = min(16, n + 1); set(way == .up ? .up(k) : .down(k)) }
                        .help("Increase the change per gesture by one step.")
                }
            }
        }
    }
}

private struct CanvasActionEditor: View {
    let action: Action.CanvasAction
    let tint: Color
    let set: (Action.CanvasAction) -> Void

    private enum Kind: String, CaseIterable { case tool = "Tool", colour = "Colour", pick = "Pick colour", undo = "Undo", redo = "Redo", clear = "Clear" }

    var body: some View {
        let kind: Kind = {
            switch action {
            case .tool: return .tool
            case .colour: return .colour
            case .pickColour: return .pick
            case .undo: return .undo
            case .redo: return .redo
            case .clear: return .clear
            }
        }()
        VStack(alignment: .leading, spacing: 8) {
            EditorChoices(items: Array(Kind.allCases.prefix(3)), selected: kind, tint: tint, label: \.rawValue) { pick($0) }
            EditorChoices(items: Array(Kind.allCases.suffix(3)), selected: kind, tint: tint, label: \.rawValue) { pick($0) }
            switch action {
            case .tool(let t):
                EditorChoices(items: ["pen", "marker", "eraser", "line"], selected: t, tint: tint, label: { $0.capitalized }) { set(.tool($0)) }
            case .colour(let r, let g, let b):
                HStack(spacing: 10) {
                    ColorPicker("", selection: Binding(get: { Color(red: r, green: g, blue: b) }, set: { c in
                        let n = NSColor(c).usingColorSpace(.sRGB) ?? .white
                        set(.colour(red: Double(n.redComponent), green: Double(n.greenComponent), blue: Double(n.blueComponent)))
                    }), supportsOpacity: false)
                    .labelsHidden()
                    .help("Choose the drawing colour to apply to the canvas.")
                    Text(action.title.replacingOccurrences(of: "Canvas colour ", with: "")).font(.system(size: 14, weight: .semibold, design: .monospaced))
                }
            default:
                EmptyView()
            }
        }
    }

    private func pick(_ k: Kind) {
        switch k {
        case .tool: set(.tool("pen"))
        case .colour: set(.colour(red: 1, green: 0.42, blue: 0.66))
        case .pick: set(.pickColour)
        case .undo: set(.undo)
        case .redo: set(.redo)
        case .clear: set(.clear)
        }
    }
}

/// What a continuous trigger drives, and the curve from the gesture to the setting.
struct EditorDriveEditor: View {
    let mapping: Mapping
    let tint: Color
    /// The mapping with its new `drives` and `curve`.
    let set: (Mapping) -> Void

    var body: some View {
        let offered = EditorRules.drives(for: mapping.trigger)
        let current = mapping.drives
        VStack(alignment: .leading, spacing: 10) {
            EditorSectionLabel("Adjust")
            EditorPillMenu(title: current?.title ?? "Choose", symbol: "dial.medium", tint: .white, size: 15) {
                ForEach(offered) { k in
                    Button(k.title) { var m = mapping; m.drives = k.make(for: mapping.trigger); set(m) }
                        .help("Adjust \(k.title) as the gesture moves.")
                }
            }
            .help("Choose what changes as you move your finger or the object.")
            if case .objectSteps(let control) = current {
                ObjectStepEditor(control: control, trigger: mapping.trigger, tint: tint) { value in
                    var m = mapping
                    m.drives = .objectSteps(value)
                    set(m)
                }
            } else {
                if case .keys(let f, let b, let per) = current {
                    HStack(spacing: 6) {
                        Text("Forward").font(EditorStyle.body(13, .semibold)).foregroundStyle(EditorStyle.dim).frame(width: 64, alignment: .leading)
                        EditorKeyRecorder(stroke: f, tint: tint) { var m = mapping; m.drives = .keys(forward: $0, back: b, per: per); set(m) }
                    }
                    HStack(spacing: 6) {
                        Text("Back").font(EditorStyle.body(13, .semibold)).foregroundStyle(EditorStyle.dim).frame(width: 64, alignment: .leading)
                        EditorKeyRecorder(stroke: b, tint: tint) { var m = mapping; m.drives = .keys(forward: f, back: $0, per: per); set(m) }
                    }
                    EditorNumberRow(label: "One press per", value: per, range: perRange, format: perFormat, unit: perUnit, tint: tint) { v in
                        var m = mapping; m.drives = .keys(forward: f, back: b, per: max(v, perRange.lowerBound)); set(m)
                    }
                    .help("Set how much movement sends one key press.")
                }
                EditorSectionLabel("Feel")
                EditorNumberRow(label: "Gain", value: mapping.curve.gain, range: gainRange, format: gainRange.upperBound > 100 ? "%.0f" : "%.2f", tint: tint) { v in
                    var m = mapping; m.curve.gain = v; set(m)
                }
                .help("Raise the gain to make the same movement change the setting more.")
                EditorNumberRow(label: "Dead zone", value: mapping.curve.deadZone, range: 0...deadMax, format: "%.3f", tint: tint) { v in
                    var m = mapping; m.curve.deadZone = v; set(m)
                }
                .help("Ignore small movements up to this amount.")
                EditorNumberRow(label: "Step", value: mapping.curve.step, range: 0...0.25, format: "%.2f", tint: tint) { v in
                    var m = mapping; m.curve.step = v < 0.005 ? 0 : v; set(m)
                }
                .help("Choose the size of each step. Set it to zero for smooth changes.")
                Text(mapping.curve.step == 0 ? "Moves smoothly." : "Moves in steps, with a tick each.")
                    .font(EditorStyle.body(12)).foregroundStyle(EditorStyle.dim)
            }
        }
    }

    private var turning: Bool { mapping.trigger == .turn || mapping.trigger == .rotate }
    private var gainRange: ClosedRange<Double> {
        switch mapping.drives {
        case .pointer?, .scroll?: return 0...8000
        default: return turning ? 0...1 : 0...4
        }
    }
    private var deadMax: Double { turning ? 0.5 : 0.05 }
    private var perRange: ClosedRange<Double> { turning ? 0.05...1.5 : (mapping.trigger == .pinch ? 0.02...0.5 : 0.005...0.1) }
    private var perFormat: String { turning ? "%.2f" : "%.3f" }
    private var perUnit: String { turning ? " rad" : (mapping.trigger == .pinch ? "" : " m") }
}
