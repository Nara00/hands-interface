import AppKit
import SwiftUI

@main
struct AirControlLabApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model: AppModel

    init() {
        let options = LaunchOptions.current
        if let sheet = ProcessInfo.processInfo.environment["AIRCONTROL_HUD_SHEET"], !sheet.isEmpty {
            // off screen: every state of the desk HUD drawn into one PNG for a person to look at
            exit(DeskHUD.renderSheet(to: sheet) ? 0 : 1)
        }
        if let rec = options.selftest {
            // headless: run the recording through engine and demo logic, print JSON, exit
            let code = SelfTest.run(rec)
            exit(code)
        }
        _model = State(initialValue: AppModel(options: options))
    }

    var body: some Scene {
        WindowGroup("Air Control Lab") {
            ContentView()
                .environment(model)
                .frame(minWidth: 1100, minHeight: 700)
                .onAppear { Automation.schedule(model: model) }
        }
        .defaultSize(width: 1440, height: 900)
        .windowToolbarStyle(.unified)
        .commands {
            CommandMenu("Screen") {
                ForEach(Array(Screen.allCases.enumerated()), id: \.element) { i, s in
                    // ⌘1 … ⌘9 for the first nine (a tenth has no single key)
                    if i < 9 {
                        Button(s.title) { model.screen = s }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
                    } else {
                        Button(s.title) { model.screen = s }
                    }
                }
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        NSApp.appearance = NSAppearance(named: .darkAqua)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
