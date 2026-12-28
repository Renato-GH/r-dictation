import AppKit
import SwiftUI

struct MenuBarContentView: View {
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject var dictation: DictationController
    @EnvironmentObject var historyStore: TranscriptionHistoryStore
    @AppStorage("typingTimeMultiplier") private var typingTimeMultiplier: Double = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(dictation.status.text)
                    .font(.headline)
                Spacer()
            }

            HStack(spacing: 8) {
                Button(dictation.isMicrophoneActive ? String(localized: "menu.stop") : String(localized: "menu.start")) {
                    if dictation.isMicrophoneActive {
                        dictation.stopMicrophoneDictation()
                    } else {
                        dictation.startMicrophoneDictation()
                    }
                }
                .buttonStyle(.bordered)
                .disabled(dictation.isFileTranscriptionActive)

                Button(String(localized: "menu.openWindow")) {
                    openWindow(id: "main")
                }
                .buttonStyle(.bordered)
            }

            HStack(spacing: 8) {
                Button(String(localized: "dashboard.title")) {
                    openWindow(id: "dashboard")
                }
                .buttonStyle(.bordered)

                Button(String(localized: "menu.openSettings")) {
                    openSettings()
                }
                .buttonStyle(.bordered)
            }

            Divider()

            if let error = dictation.errorMessage { Text(error) }

            Menu(String(localized: "menu.quickStats")) {
                let stats = KPIAggregator.stats(records: historyStore.records, typingTimeMultiplier: typingTimeMultiplier)
                Button("Today: \(stats.todayWords) words") {}
                    .disabled(true)
                Button("This week: \(stats.weekWords) words") {}
                    .disabled(true)
                Button("Total: \(stats.totalWords) words") {}
                    .disabled(true)
                Button("WPM: \(formatWPM(stats.wpm))") {}
                    .disabled(true)
            }

            Menu(String(localized: "menu.history")) {
                if historyStore.records.isEmpty {
                    Button("No Records") {}
                        .disabled(true)
                } else {
                    ForEach(historyStore.records.prefix(8)) { record in
                        Menu(recordTitle(record)) {
                            Button("Copy") {
                                PasteService.copyToPasteboard(record.text)
                            }
                            if let raw = record.rawText {
                                Button("Copy Verbatim") { PasteService.copyToPasteboard(raw) }
                            }
                            Button("View Details") { openWindow(value: record.id) }
                            Button("Delete", role: .destructive) {
                                historyStore.delete(recordID: record.id)
                            }
                        }
                    }
                }
            }

            Divider()

            // 主窗口关闭后菜单栏是唯一入口，须能从这里退出（Dock 图标与应用菜单随窗口不可见）
            Button(String(localized: "menu.quit")) {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
        .padding(12)
        .frame(width: 320)
    }

    private func recordTitle(_ record: TranscriptionRecord) -> String {
        let preview = record.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if preview.isEmpty { return String(localized: "(Empty)") }
        if preview.count <= 18 { return preview }
        return String(preview.prefix(18)) + "…"
    }

    private func formatWPM(_ value: Double) -> String {
        if value <= 0 { return "0" }
        return String(Int(value.rounded()))
    }
}
