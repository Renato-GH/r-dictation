import Combine
import Foundation
import os.log
import SwiftUI
import Carbon

// MARK: - Notifications

extension Notification.Name {
    static let smartOptionKeyStart = Notification.Name("smartOptionKeyStart")
    static let smartOptionKeyStop = Notification.Name("smartOptionKeyStop")
}

// MARK: - Settings Tab

enum SettingsTab: String {
    case general
    case dictation
    case account
    case advanced
}

// MARK: - Dictation Diagnostic Entry

struct DictationDiagnosticEntry: Codable, Identifiable {
    let id: String
    let kind: String
    let segmentIndex: Int?
    let requestID: String
    let fileName: String?
    let fileSizeBytes: Int?
    let attempt: Int
    let startTime: String
    let firstDeltaTime: String?
    let endTime: String?
    let outcome: String
    let error: String?
}

// MARK: - Diagnostics Store

@MainActor
final class DiagnosticsStore: ObservableObject {
    @Published private(set) var entries: [DictationDiagnosticEntry] = []

    func clear() {
        entries.removeAll()
    }

    func append(_ entry: DictationDiagnosticEntry) {
        entries.append(entry)
    }
}

// MARK: - Hotkey String

func hotkeyString(keyCode: UInt32, modifiers: UInt32) -> String {
    var parts: [String] = []

    // Carbon modifiers
    let cmdKey = 0x0100
    let shiftKey = 0x0200
    let optionKey = 0x0800
    let controlKey = 0x1000

    if (modifiers & UInt32(cmdKey)) != 0 {
        parts.append("⌘")
    }
    if (modifiers & UInt32(optionKey)) != 0 {
        parts.append("⌥")
    }
    if (modifiers & UInt32(shiftKey)) != 0 {
        parts.append("⇧")
    }
    if (modifiers & UInt32(controlKey)) != 0 {
        parts.append("⌃")
    }

    let keyString: String
    switch Int(keyCode) {
    case Int(kVK_Space):
        keyString = "Space"
    case Int(kVK_Return):
        keyString = "Return"
    case Int(kVK_Escape):
        keyString = "Esc"
    case Int(kVK_ANSI_A)...Int(kVK_ANSI_Z):
        // 安全解包：如果计算结果超出有效 Unicode 范围，返回 "?"
        let baseValue = Int(UnicodeScalar("A").value)
        let offset = Int(keyCode) - Int(kVK_ANSI_A)
        guard let scalar = UnicodeScalar(baseValue + offset) else {
            keyString = "?"
            break
        }
        keyString = String(scalar)
    default:
        keyString = "?"
    }

    parts.append(keyString)
    return parts.joined(separator: "")
}

// MARK: - Font Point Size Parser

func parseFontPointSize(from raw: String) -> Int? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let value = Int(trimmed) else { return nil }
    return min(max(value, 8), 72)
}

// MARK: - ISO Date String

private let isoFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds, .withTimeZone]
    return formatter
}()

func isoString(_ date: Date) -> String {
    isoFormatter.string(from: date)
}

// MARK: - Security-Scoped File Access

extension URL {
    /// 在安全作用域内执行 body：文件选择面板 / 拖拽给的 URL 在沙盒下需显式开启访问。
    /// 非作用域 URL（如应用临时目录里的录音段）开启会返回 false，body 照常执行
    nonisolated func withSecurityScopedAccess<T>(_ body: () throws -> T) rethrows -> T {
        let hasAccess = startAccessingSecurityScopedResource()
        defer {
            if hasAccess { stopAccessingSecurityScopedResource() }
        }
        return try body()
    }
}
