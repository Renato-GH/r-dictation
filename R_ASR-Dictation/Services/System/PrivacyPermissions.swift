import AppKit
import ApplicationServices
import AVFoundation
import Foundation

/// 应用用到的系统隐私权限。
///
/// 权限项的名称、路径文案、深链接统一在此维护，其他地方不要再手写
/// 「系统设置 → …」。macOS 27 的「隐私与安全」里，原「辅助功能」项已更名为
/// 「设备控制和数据访问」（取自系统 SecurityPrivacyExtension 的本地化资源）。
nonisolated enum PrivacyPane: String, CaseIterable, Identifiable, Sendable {
    case accessibility
    case microphone

    var id: String { rawValue }

    /// 用户在系统设置里看到的项目名
    var title: String {
        switch self {
        case .accessibility: String(localized: "Device Control and Data Access")
        case .microphone: String(localized: "Microphone")
        }
    }

    /// 完整的系统设置路径
    var settingsPath: String {
        String(localized: "System Settings → Privacy & Security → \(title)")
    }

    /// 应用为什么需要这项权限
    var purpose: String {
        switch self {
        case .accessibility: String(localized: "Typing into other apps and the global key")
        case .microphone: String(localized: "Recording for dictation")
        }
    }

    /// 授权失败时显示给用户的提示
    var deniedMessage: String {
        switch self {
        case .accessibility:
            String(localized: "Nothing was typed into the other app. Turn on this app in \(settingsPath), then try again. If it’s already in the list but still doesn’t work (reinstalling changes the signature, which voids the old permission), remove it with “−” and add it again.")
        case .microphone:
            String(localized: "No microphone permission. Allow this app in \(settingsPath).")
        }
    }

    private var settingsURL: URL? {
        let key = switch self {
        case .accessibility: "Privacy_Accessibility"
        case .microphone: "Privacy_Microphone"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(key)")
    }

    var isGranted: Bool {
        switch self {
        case .accessibility:
            AXIsProcessTrusted()
        case .microphone:
            AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        }
    }

    /// 直接跳转到系统设置里对应的权限页
    @MainActor
    func openSettings() {
        guard let settingsURL else { return }
        NSWorkspace.shared.open(settingsURL)
    }

    /// 引导用户授权：先把本应用登记进系统的权限列表（用户不必手动点「+」），
    /// 再直接跳转到对应的设置页；麦克风尚未询问过时改走系统弹窗
    @MainActor
    func requestAuthorization() {
        switch self {
        case .accessibility:
            // kAXTrustedCheckOptionPrompt 在 Swift 6 下是非并发安全的全局变量，
            // 直接使用其字符串值
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            openSettings()
        case .microphone:
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { _ in }
            } else {
                openSettings()
            }
        }
    }
}
