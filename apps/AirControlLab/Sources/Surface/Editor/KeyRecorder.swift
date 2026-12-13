// Pickers that read the Mac without changing it: a key recorder (click, then press the keys: they are caught
// by this window and go nowhere else), the running applications, and an open panel on /Applications.
import ACSurface
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Click it, press a key with its modifiers, and it holds that key. Escape alone cancels.
struct EditorKeyRecorder: View {
    let stroke: KeyStroke?
    var tint: Color = .white
    var placeholder = "Click, then press the keys"
    let record: (KeyStroke) -> Void

    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        Button {
            recording ? stop() : start()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: recording ? "record.circle" : "keyboard")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(recording ? EditorStyle.danger : tint.opacity(0.8))
                    .symbolEffect(.pulse, isActive: recording)
                if recording {
                    Text("Press the keys…").font(EditorStyle.body(15, .semibold)).foregroundStyle(.white)
                } else if let stroke {
                    Text(stroke.title).font(.system(size: 19, weight: .bold, design: .rounded)).foregroundStyle(.white)
                } else {
                    Text(placeholder).font(EditorStyle.body(14)).foregroundStyle(EditorStyle.dim)
                }
                Spacer(minLength: 0)
                if !recording { Text("record").font(EditorStyle.caption).foregroundStyle(EditorStyle.dim) }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(EditorStyle.field, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(recording ? EditorStyle.danger : EditorStyle.hairline, lineWidth: recording ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onDisappear(perform: stop)
        .help(recording ? "Press the key combination to keep, or Escape to cancel." : "Click here, then press the keys this action should send.")
    }

    private func start() {
        stop()
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            let f = e.modifierFlags
            if e.keyCode == 53, f.intersection([.command, .option, .control, .shift]).isEmpty { stop(); return nil }
            record(EditorKeys.stroke(key: e.keyCode, command: f.contains(.command), option: f.contains(.option), control: f.contains(.control),
                                     shift: f.contains(.shift), function: f.contains(.function)))
            stop()
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
    }
}

/// An application the person can choose: its name, bundle identifier and icon.
struct EditorApp: Identifiable, Hashable {
    let id: String
    let name: String
    let icon: NSImage?

    /// The applications running now with a window in the Dock.
    static func running() -> [EditorApp] {
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { a -> EditorApp? in
                guard let id = a.bundleIdentifier, !seen.contains(id) else { return nil }
                seen.insert(id)
                return EditorApp(id: id, name: a.localizedName ?? id, icon: a.icon)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func icon(_ bundleID: String) -> NSImage? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map { NSWorkspace.shared.icon(forFile: $0.path) }
    }

    /// An open panel on /Applications; the chosen application's bundle identifier. Only ever from a button.
    @MainActor static func choose() -> String? {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Choose"
        panel.message = "Choose an application"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return Bundle(url: url)?.bundleIdentifier
    }
}

/// A pill that picks an application: the running ones, or one chosen from /Applications.
struct EditorAppPicker: View {
    let bundleID: String?
    var none: String? = nil
    var tint: Color = .white
    let pick: (String?) -> Void

    var body: some View {
        Menu {
            if let none {
                Button(none) { pick(nil) }.help("Let the gesture work in any app.")
                Divider()
            }
            Section("Running now") {
                ForEach(EditorApp.running()) { a in
                    Button { pick(a.id) } label: {
                        if let i = a.icon { Image(nsImage: resized(i)) }
                        Text(a.name)
                    }
                    .help(none == nil ? "Choose \(a.name) to open." : "Require \(a.name) to be in front.")
                }
            }
            Divider()
            Button("Choose from Applications…") { if let id = EditorApp.choose() { pick(id) } }
                .help("Browse for an app that isn’t running.")
        } label: {
            HStack(spacing: 8) {
                if let bundleID, let icon = EditorApp.icon(bundleID) {
                    Image(nsImage: icon).resizable().frame(width: 22, height: 22)
                } else {
                    Image(systemName: "app.dashed").font(.system(size: 15, weight: .semibold))
                }
                Text(bundleID.map(EditorApps.name) ?? (none ?? "Choose an app")).font(EditorStyle.body(15, .semibold)).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .bold)).opacity(0.6)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .foregroundStyle(tint)
            .background(tint.opacity(0.1), in: Capsule())
            .overlay(Capsule().strokeBorder(tint.opacity(0.3)))
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(none == nil ? "Choose the app to open when the gesture happens." : "Limit this action to times when a particular app is in front.")
    }

    private func resized(_ i: NSImage) -> NSImage {
        let r = NSImage(size: NSSize(width: 16, height: 16))
        r.lockFocus(); i.draw(in: NSRect(x: 0, y: 0, width: 16, height: 16)); r.unlockFocus()
        return r
    }
}
