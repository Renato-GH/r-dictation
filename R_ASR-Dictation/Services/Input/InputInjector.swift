import AppKit
import Foundation
import Carbon

enum InsertionMode: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case app
    case external
    
    var id: String { rawValue }
    
    var title: String {
        switch self {
        case .app: return "应用内"
        case .external: return "外部光标"
        }
    }
}

final class InputInjector {
    /// 注入文本到外部应用。返回 false 表示辅助功能（macOS 27 设置里叫「设备控制和数据访问」）未授权（CGEvent 被
    /// 系统静默丢弃），调用方应向用户明确提示，而不是表现为「没反应」；
    /// 此时也不覆盖剪贴板
    static func inject(_ text: String) -> Bool {
        guard AXIsProcessTrusted() else { return false }

        // 1. 将文本复制到剪贴板
        PasteService.copyToPasteboard(text)

        // 2. 模拟 Cmd + V
        simulatePasteCommand()
        return true
    }
    
    private static let activationTimeout: Duration = .milliseconds(300)
    private static let activationPollInterval: Duration = .milliseconds(15)

    /// Chat 收尾时用户可能已切回主窗口点「停止」。目标成为前台应用后才允许占用剪贴板。
    static func injectBufferedText(_ text: String, target: ExternalPasteTarget) async throws {
        guard AXIsProcessTrusted() else { throw BufferedPasteError.permission }
        guard let app = target.currentApplication, !app.isTerminated else { throw BufferedPasteError.noTarget }
        let workspace = NSWorkspace.shared
        if workspace.frontmostApplication != app {
            NSApp.yieldActivation(to: app)
            guard app.activate() else { throw BufferedPasteError.activationFailed }
            let clock = ContinuousClock()
            let deadline = clock.now + activationTimeout
            while workspace.frontmostApplication != app {
                guard !app.isTerminated else { throw BufferedPasteError.noTarget }
                let now = clock.now
                guard now < deadline else { throw BufferedPasteError.activationFailed }
                try await clock.sleep(until: min(deadline, now + activationPollInterval))
            }
        }
        guard AXIsProcessTrusted() else { throw BufferedPasteError.permission }
        guard let events = pasteEvents() else { throw BufferedPasteError.eventCreation }
        guard !app.isTerminated, workspace.frontmostApplication == app else { throw BufferedPasteError.activationFailed }
        PasteService.copyToPasteboard(text)
        simulatePasteCommand(events)
    }

    enum BufferedPasteError: LocalizedError {
        case permission, noTarget, activationFailed, eventCreation

        var errorDescription: String? {
            switch self {
            case .permission: PrivacyPane.accessibility.deniedMessage
            case .noTarget: "未找到本次听写的外部应用。"
            case .activationFailed: "目标应用未切到前台，无法粘贴。"
            case .eventCreation: "无法发送粘贴按键。"
            }
        }
    }

    private static func simulatePasteCommand(_ events: [CGEvent] = pasteEvents() ?? []) {
        for event in events { event.post(tap: .cghidEventTap) }
    }

    private static func pasteEvents() -> [CGEvent]? {
        let source = CGEventSource(stateID: .hidSystemState)
        let command = CGKeyCode(kVK_Command)
        let v = CGKeyCode(kVK_ANSI_V)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: command, keyDown: true),
              let vDown = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: true),
              let vUp = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: false),
              let up = CGEvent(keyboardEventSource: source, virtualKey: command, keyDown: false) else { return nil }
        down.flags = .maskCommand
        vDown.flags = .maskCommand
        vUp.flags = .maskCommand
        up.flags = []
        return [down, vDown, vUp, up]
    }
}

@MainActor
final class ExternalPasteTarget: NSObject {
    private var lastExternalApplication: NSRunningApplication?

    var currentApplication: NSRunningApplication? {
        let front = NSWorkspace.shared.frontmostApplication
        return front == .current ? lastExternalApplication : front ?? lastExternalApplication
    }

    override init() {
        super.init()
        lastExternalApplication = currentApplication
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(activated(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    @objc private func activated(_ note: Notification) {
        if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app != .current {
            lastExternalApplication = app
        }
    }
}
