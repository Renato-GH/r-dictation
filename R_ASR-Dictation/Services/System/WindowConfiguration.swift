import AppKit
import SwiftUI

// MARK: - Window Accessor

struct WindowAccessor: NSViewRepresentable {
    let onResolve: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            onResolve(window)
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

// MARK: - Window Preferences

struct WindowPreferences {
    let alwaysOnTop: Bool

    @MainActor
    func apply(to window: NSWindow) {
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .visible
        window.styleMask.insert(.fullSizeContentView)
        window.isMovableByWindowBackground = false

        let (level, behavior): (NSWindow.Level, NSWindow.CollectionBehavior) = alwaysOnTop
            ? (.floating, [.canJoinAllSpaces, .fullScreenAuxiliary])
            : (.normal, [])
        window.level = level
        window.collectionBehavior = behavior
    }
}
