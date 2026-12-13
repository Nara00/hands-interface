import AppKit
import SwiftUI

/// A window change hides the map. Keep the last step visible without taking
/// the keyboard away from the application that just received the shortcut.
@MainActor final class DeskActionHUD {
    private var panel: NSPanel?
    private var ticket = 0

    func show(_ text: String, symbol: String) {
        guard !Dictation.isAutomatedRun, let display = NSScreen.main else { return }
        let p = panel ?? NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: true)
        if panel == nil {
            p.level = .statusBar
            p.isOpaque = false
            p.backgroundColor = .clear
            p.ignoresMouseEvents = true
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]
            panel = p
        }
        let view = NSHostingView(rootView:
            HStack(spacing: 12) {
                Image(systemName: symbol).foregroundStyle(EditorStyle.thing)
                Text(text).lineLimit(1).truncationMode(.head).foregroundStyle(.white)
            }
            .font(EditorStyle.body(19, .bold))
            .padding(.horizontal, 22).frame(maxWidth: 460, minHeight: 52)
            .background(Color.black.opacity(0.86), in: Capsule())
        )
        p.contentView = view
        let bounds = display.visibleFrame, size = view.fittingSize
        p.setFrame(NSRect(x: bounds.midX - size.width / 2, y: bounds.minY + 54,
                          width: size.width, height: size.height), display: true)
        p.orderFrontRegardless()
        ticket += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self, ticket] in
            if self?.ticket == ticket { self?.panel?.orderOut(nil) }
        }
    }
}
