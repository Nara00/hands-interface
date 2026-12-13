import ACSurface
import SwiftUI

struct WorkspaceBar: View {
    @Bindable var model: SurfaceModel
    var reset: () -> Void
    @State private var saved: Date?
    @State private var pending = ""
    @State private var confirming = false
    @State private var renaming = false
    @State private var conflict: String?

    var body: some View {
        HStack(spacing: 14) {
            Menu {
                Button("Rename…") { renaming = true }
                Button("New layout") { replace("") }
                Button("Duplicate") {
                    model.workspace.name = freshName(model.workspace.name + " copy")
                    reset()
                }
                Divider()
                Section("Open layout") {
                    if model.profiles.isEmpty { Text("No saved layouts") }
                    ForEach(model.profiles, id: \.self) { name in Button(name) { replace(name) } }
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "square.stack").foregroundStyle(Theme.accent)
                    Text(model.workspace.name.isEmpty ? "Untitled" : model.workspace.name)
                        .font(EditorStyle.title(18)).lineLimit(1)
                    if model.hasUnsavedLayout {
                        Circle().fill(EditorStyle.warning).frame(width: 7, height: 7).help("Unsaved changes")
                    }
                    Image(systemName: "chevron.down").font(.caption.bold()).foregroundStyle(.secondary)
                }
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .help("Open, rename, duplicate or create a layout")
            .popover(isPresented: $renaming) {
                HStack {
                    TextField("Layout name", text: $model.workspace.name).onSubmit { renaming = false }
                    Button("Done") { renaming = false }
                }.frame(width: 270).padding(16)
            }
            Button {
                guard save() else { return }
                let stamp = Date()
                saved = stamp
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { if saved == stamp { saved = nil } }
            } label: {
                Label(saved == nil ? "Save" : "Saved", systemImage: saved == nil ? "square.and.arrow.down" : "checkmark")
            }
            .help("Save this layout on this Mac")
            .disabled(model.workspace.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .keyboardShortcut("s", modifiers: .command)
            Button { model.workspace.isLocked.toggle() } label: {
                // A locked layout refuses every click on the map: say so in words, where the way out is.
                if model.workspace.isLocked {
                    Label("Locked · Unlock to edit", systemImage: "lock.fill").foregroundStyle(EditorStyle.warning)
                } else {
                    Label("Lock layout", systemImage: "lock.open").labelStyle(.iconOnly).foregroundStyle(Color.secondary)
                }
            }.help(model.workspace.isLocked ? "Areas cannot be drawn, moved or changed while the layout is locked. Click to unlock."
                                            : "Lock area positions and actions")
            Spacer(minLength: 0)
            Toggle("Trackpad outside areas", isOn: $model.wholeDeskIsTrackpad)
                .toggleStyle(.switch).controlSize(.small)
                .help("Use the desk outside your areas as a trackpad")
        }
        .buttonStyle(.borderless)
        .font(EditorStyle.body(14, .semibold))
        .padding(.horizontal, 18).frame(height: 62)
        .onChange(of: model.workspace) { saved = nil }
        .alert("Save this layout first?", isPresented: $confirming) {
            Button("Save") { if save() { open(pending) } }
            Button("Discard changes", role: .destructive) { open(pending) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Layout name already in use", isPresented: Binding(
            get: { conflict != nil }, set: { if !$0 { conflict = nil } }
        )) {
            Button("Rename…") { renaming = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Choose a different name to keep both layouts. “\(conflict ?? "")” is unchanged.")
        }
    }

    private func save() -> Bool {
        guard model.save() else {
            conflict = model.conflictingLayout
            if conflict == nil && model.workspace.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                renaming = true
            }
            return false
        }
        return true
    }

    private func replace(_ name: String) {
        if model.hasUnsavedLayout {
            pending = name
            confirming = true
        } else { open(name) }
    }

    private func open(_ name: String) {
        if name.isEmpty {
            model.startLayout(named: freshName("Desk"))
        } else if !model.load(name) {
            model.note(.refused, "Could not open layout", name)
            return
        }
        reset()
    }

    private func freshName(_ base: String) -> String {
        let used = Set(model.profiles + [model.workspace.name])
        if !used.contains(base) { return base }
        var n = 2
        while used.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }
}

struct DeskActivityBar: View {
    let model: SurfaceModel
    @State private var history = false

    var body: some View {
        HStack(spacing: 12) {
            Button { history = true } label: {
                Label("Activity", systemImage: "clock.arrow.circlepath")
            }
            .buttonStyle(.borderless).font(EditorStyle.body(14, .semibold))
            .help("Review recent gestures, actions and notices")
            .popover(isPresented: $history) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Recent activity").font(EditorStyle.title(18))
                        if model.log.isEmpty { Text("No gestures yet").foregroundStyle(.secondary) }
                        ForEach(model.log.reversed()) { line in
                            row(line).lineLimit(3)
                            Divider()
                        }
                    }.padding(16)
                }.frame(width: 430, height: 310)
            }
            Divider().frame(height: 16)
            if let line = model.log.last {
                row(line).lineLimit(1)
            } else {
                Text(Self.waiting(armed: model.isArmed)).lineLimit(1).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 13)).padding(.horizontal, 18).frame(height: 45)
        .background(.white.opacity(0.025))
        .overlay(alignment: .top) { Divider() }
    }

    /// What the bar says before any gesture: where to look to see a rule working, and whether it will be sent.
    static func waiting(armed: Bool) -> String {
        armed ? "Touch an area on your desk: the gesture and what it did show here."
              : "Touch an area on your desk: what it would do shows here. Mac actions are off, so nothing is sent."
    }

    /// The hub marks an action it recognised but did not send with "shown only": say what that means.
    static func plain(_ detail: String) -> String {
        detail == "shown only" ? "recognised, not sent · turn on Mac actions to run it" : detail
    }

    private func row(_ line: SurfaceLogLine) -> some View {
        HStack(spacing: 6) {
            Image(systemName: line.kind == .refused ? "exclamationmark.triangle" : line.kind == .action ? "bolt.fill" : "circle.fill")
                .foregroundStyle(line.kind == .refused ? EditorStyle.warning : Theme.accent)
                .font(.system(size: line.kind == .event || line.kind == .note ? 6 : 12))
            Text(line.text).fontWeight(.medium)
            if !line.detail.isEmpty { Text(Self.plain(line.detail)).foregroundStyle(.secondary) }
        }
    }
}
