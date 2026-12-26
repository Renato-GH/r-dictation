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
                Button("今日：\(stats.todayWords)字") {}
                    .disabled(true)
                Button("本周：\(stats.weekWords)字") {}
                    .disabled(true)
                Button("累计：\(stats.totalWords)字") {}
                    .disabled(true)
                Button("WPM：\(formatWPM(stats.wpm))") {}
                    .disabled(true)
            }

            Menu(String(localized: "menu.history")) {
                if historyStore.records.isEmpty {
                    Button("暂无记录") {}
                        .disabled(true)
                } else {
                    ForEach(historyStore.records.prefix(8)) { record in
                        Menu(recordTitle(record)) {
                            Button("复制") {
                                PasteService.copyToPasteboard(record.text)
                            }
                            if let raw = record.rawText {
                                Button("复制原话") { PasteService.copyToPasteboard(raw) }
                            }
                            Button("查看详情") { openWindow(value: record.id) }
                            Button("删除", role: .destructive) {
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
        if preview.isEmpty { return "(空)" }
        if preview.count <= 18 { return preview }
        return String(preview.prefix(18)) + "…"
    }

    private func formatWPM(_ value: Double) -> String {
        if value <= 0 { return "0" }
        return String(Int(value.rounded()))
    }
}
