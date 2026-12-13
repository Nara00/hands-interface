// The workspace editor: where a person sets up the desk with the mouse. The desk from above takes most of the
// window; what is selected is set up in the column on the right; the workspace's name, files and lock are
// along the top; along the bottom, the switch that decides whether actions are carried out and the last lines
// of what the desk did.
//
// The editor only edits `model.workspace` (and `model.isArmed` by its switch). It never carries out an action,
// posts an event, runs the code it shows, or opens the camera or the microphone. Code runs only through a
// mapping the person allowed with "Allow this to run", which asks `authorize`.
import ACSurface
import SwiftUI

struct WorkspaceEditorView: View {
    @Bindable var model: SurfaceModel
    /// Asked when the person allows a mapping that runs code (after being shown exactly what it runs): the
    /// mapping's `isAuthorized` becomes what this returns.
    var authorize: (Mapping) -> Bool

    @State private var selection: EditorSelection?
    @State private var tool: Region.Kind = .trackpad
    @State private var circle = false

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceBar(model: model, selection: $selection)
            Rectangle().fill(EditorStyle.hairline).frame(height: 1)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    ZStack(alignment: .top) {
                        EditorDesk(model: model, selection: $selection, tool: tool, circle: circle)
                            .padding(.top, 50)
                        ToolPalette(tool: $tool, circle: $circle, locked: model.workspace.isLocked)
                            .padding(.top, 10)
                    }
                    LiveStrip(model: model)
                }
                Rectangle().fill(EditorStyle.hairline).frame(width: 1)
                EditorInspector(model: model, selection: $selection, authorize: authorize)
                    .frame(width: 384)
                    .background(Color.black.opacity(0.22))
            }
        }
        .background(Theme.backdrop.ignoresSafeArea())
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        // The window's 700 pt minimum includes the rows outside the editor. Let the map take what is left.
        .frame(minWidth: 1100)
        .onAppear { model.refreshProfiles() }
    }
}

/// The kinds of region to draw, as big buttons in their colours, and rectangle or circle.
private struct ToolPalette: View {
    @Binding var tool: Region.Kind
    @Binding var circle: Bool
    let locked: Bool

    var body: some View {
        HStack(spacing: 6) {
            if locked {
                Label("Locked: unlock to draw", systemImage: "lock.fill").font(EditorStyle.body(15, .semibold)).foregroundStyle(EditorStyle.warning)
                    .padding(.horizontal, 10)
            } else {
                Text("DRAW").font(EditorStyle.caption).tracking(1.6).foregroundStyle(EditorStyle.dim).padding(.horizontal, 6)
                ForEach(Region.Kind.allCases, id: \.self) { k in
                    let on = k == tool
                    Button { tool = k } label: {
                        HStack(spacing: 6) {
                            Image(systemName: k.editorSymbol).font(.system(size: 14, weight: .semibold))
                            Text(k.editorTitle).font(EditorStyle.body(15, .bold))
                        }
                        .padding(.horizontal, 11).padding(.vertical, 8)
                        .foregroundStyle(on ? Color.black.opacity(0.85) : k.editorTint)
                        .background(on ? k.editorTint : k.editorTint.opacity(0.1), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(k.editorBlurb)
                }
                Rectangle().fill(EditorStyle.hairline).frame(width: 1, height: 26).padding(.horizontal, 4)
                ForEach([false, true], id: \.self) { c in
                    Button { circle = c } label: {
                        Image(systemName: c ? "circle" : "rectangle")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 34, height: 32)
                            .foregroundStyle(circle == c ? Color.black.opacity(0.85) : .white.opacity(0.8))
                            .background(circle == c ? Color.white.opacity(0.9) : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(c ? "Draw circles (or hold ⇧)" : "Draw rectangles")
                }
            }
        }
        .padding(6)
        .background(.ultraThinMaterial.opacity(0.9), in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.stroke))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
    }
}

/// The workspace: its name, its files, and its lock.
private struct WorkspaceBar: View {
    @Bindable var model: SurfaceModel
    @Binding var selection: EditorSelection?
    @State private var saved: Date?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "rectangle.on.rectangle.angled").font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 0) {
                Text("WORKSPACE").font(EditorStyle.caption).tracking(1.4).foregroundStyle(EditorStyle.dim)
                TextField("Name", text: $model.workspace.name)
                    .textFieldStyle(.plain)
                    .font(EditorStyle.title(22))
                    .frame(maxWidth: 280)
                    .help("Name the workspace. Save uses this name for its file on this Mac.")
            }
            Spacer(minLength: 8)
            EditorPill(title: savedRecently ? "Saved" : "Save", symbol: savedRecently ? "checkmark" : "square.and.arrow.down", tint: Theme.accent, filled: true, size: 15) {
                if model.save() { saved = Date() }
            }
            .help("Save these controls and actions on this Mac, replacing any workspace with the same name.")
            EditorPillMenu(title: "Open", symbol: "folder", tint: .white, size: 15) {
                if model.profiles.isEmpty { Text("No saved workspaces yet") }
                ForEach(model.profiles, id: \.self) { p in
                    Button(p) { if model.load(p) { selection = nil } }
                        .help("Open \(p) in place of the current workspace.")
                }
            }
            .help("Open a saved workspace. Save any changes here first.")
            EditorPill(title: "New", symbol: "plus", tint: .white, size: 15) {
                model.workspace = Workspace(name: freshName("Desk"))
                selection = nil
            }
            .help("Start with an empty desk. Save any changes here first.")
            EditorPill(title: "Duplicate", symbol: "plus.square.on.square", tint: .white, size: 15) {
                var w = model.workspace
                w.name = freshName(w.name + " copy")
                model.workspace = w
            }
            .help("Edit a copy under a new name. Choose Save to keep it.")
            lockButton
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
        .background(Color.black.opacity(0.25))
        .task(id: saved) {
            guard saved != nil else { return }
            try? await Task.sleep(for: .seconds(1.6))
            saved = nil
        }
    }

    private var savedRecently: Bool { saved != nil }

    private var lockButton: some View {
        let on = model.workspace.isLocked
        return Button { model.workspace.isLocked.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: on ? "lock.fill" : "lock.open").font(.system(size: 15, weight: .bold))
                Text(on ? "Locked" : "Unlocked").font(EditorStyle.body(15, .bold))
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .foregroundStyle(on ? Color.black.opacity(0.85) : EditorStyle.warning)
            .background(on ? EditorStyle.warning : EditorStyle.warning.opacity(0.1), in: Capsule())
            .overlay(Capsule().strokeBorder(EditorStyle.warning.opacity(on ? 0 : 0.35)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(on ? "Nothing can be drawn, adopted or re-mapped. Click to unlock." : "Lock: nothing can be drawn, adopted or re-mapped.")
    }

    private func freshName(_ base: String) -> String {
        let used = Set(model.profiles + [model.workspace.name])
        if !used.contains(base) { return base }
        var n = 2
        while used.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }
}

/// The switch that decides whether actions are carried out, and the last of what the desk did.
private struct LiveStrip: View {
    @Bindable var model: SurfaceModel

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            armSwitch
            VStack(alignment: .leading, spacing: 3) {
                let lines = Array(model.log.suffix(4))
                if lines.isEmpty {
                    Text("What the desk does appears here.").font(EditorStyle.body(15)).foregroundStyle(EditorStyle.dim)
                }
                ForEach(lines) { line in logRow(line) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .animation(.snappy(duration: 0.2), value: model.log.last?.id)
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .frame(height: 116)
        .background(Color.black.opacity(0.3))
        .overlay(alignment: .top) { Rectangle().fill(EditorStyle.hairline).frame(height: 1) }
    }

    private var armSwitch: some View {
        let armed = model.isArmed
        let hot = EditorStyle.danger
        return VStack(alignment: .leading, spacing: 6) {
            Text("ACTIONS").font(EditorStyle.caption).tracking(1.8).foregroundStyle(EditorStyle.dim)
            HStack(spacing: 0) {
                segment("Only shown", symbol: "eye", on: !armed, tint: .white) { model.isArmed = false }
                    .help("Turn the desk off to see gestures without moving the Mac pointer or sending keys.")
                segment("Carried out", symbol: "bolt.fill", on: armed, tint: hot) { model.isArmed = true }
                    .help("Turn the desk on to control the Mac with gestures and allowed actions.")
            }
            .padding(4)
            .background(Color.white.opacity(0.07), in: Capsule())
            .overlay(Capsule().strokeBorder(armed ? hot.opacity(0.8) : EditorStyle.hairline, lineWidth: armed ? 2 : 1))
            .shadow(color: armed ? hot.opacity(0.45) : .clear, radius: 14)
            .animation(.snappy(duration: 0.2), value: armed)
        }
    }

    private func segment(_ title: String, symbol: String, on: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 16, weight: .bold))
                Text(title).font(EditorStyle.body(18, .heavy))
            }
            .padding(.horizontal, 16).frame(height: 44)
            .foregroundStyle(on ? (tint == .white ? Color.black.opacity(0.85) : .white) : .white.opacity(0.55))
            .background(on ? tint.opacity(tint == .white ? 0.9 : 1) : .clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func logRow(_ line: SurfaceLogLine) -> some View {
        let refused = line.kind == .refused
        let colour: Color = refused ? EditorStyle.warning : (line.kind == .note ? EditorStyle.dim : .white)
        let symbol: String = {
            switch line.kind {
            case .event: return "circle.fill"
            case .action: return "bolt.fill"
            case .refused: return "exclamationmark.triangle.fill"
            case .note: return "info.circle"
            }
        }()
        return HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: line.kind == .event ? 7 : 12, weight: .bold)).frame(width: 16)
                .foregroundStyle(refused ? EditorStyle.warning : (line.kind == .action ? (model.isArmed ? EditorStyle.danger : Theme.accent) : EditorStyle.dim))
            Text(line.text).font(EditorStyle.body(16, .semibold)).foregroundStyle(colour).lineLimit(1)
            if !line.detail.isEmpty {
                Text(refused ? "refused: \(line.detail)" : line.detail).font(EditorStyle.body(15)).foregroundStyle(colour.opacity(0.75)).lineLimit(1)
            }
            Spacer(minLength: 0)
            Text(ago(line.time)).font(EditorStyle.body(12)).monospacedDigit().foregroundStyle(EditorStyle.dim)
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func ago(_ t: Double) -> String {
        let d = model.frame.time - t
        return d < 1 ? "now" : d < 60 ? String(format: "%.0f s ago", d) : String(format: "%.0f min ago", d / 60)
    }
}
