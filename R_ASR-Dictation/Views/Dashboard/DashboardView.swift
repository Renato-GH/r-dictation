import SwiftUI

struct DashboardView: View {
    @EnvironmentObject var historyStore: TranscriptionHistoryStore
    @AppStorage("typingTimeMultiplier") private var typingTimeMultiplier: Double = 3
    @State private var heatmapSelectedYear: Int = Calendar.current.component(.year, from: Date())

    private var stats: KPIStats {
        KPIAggregator.stats(records: historyStore.records, typingTimeMultiplier: typingTimeMultiplier)
    }

    private var statItems: [(title: String, value: String)] {
        [
            (title: String(localized: "Words Today"), value: "\(stats.todayWords)"),
            (title: String(localized: "Words This Week"), value: "\(stats.weekWords)"),
            (title: String(localized: "Total Words"), value: "\(stats.totalWords)"),
            (title: "WPM", value: formatWPM(stats.wpm)),
            (title: String(localized: "Time Saved"), value: formatDuration(stats.timeSavedSeconds)),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            GroupBox {
                let items = statItems
                HStack(spacing: 0) {
                    ForEach(items.indices, id: \.self) { index in
                        if index > 0 {
                            Divider()
                                .padding(.vertical, 8)
                        }
                        statColumn(items[index])
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 4)
                    }
                }
                .padding(.vertical, 4)
            }

            GroupBox {
                let years = availableHeatmapYears()
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Activity")
                            .font(.headline)
                        Spacer()
                        Picker(selection: $heatmapSelectedYear) {
                            ForEach(years, id: \.self) { y in
                                Text(verbatim: "\(y)")
                                    .tag(y)
                            }
                        } label: {
                            Text(verbatim: "\(heatmapSelectedYear)")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .pickerStyle(.menu)
                    }
                    HeatmapView(records: historyStore.records, years: years, selectedYear: $heatmapSelectedYear)
                }
                .padding(.vertical, 4)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Statistics Settings")
                            .font(.headline)
                        Spacer()
                    }
                    LabeledContent("Typing Time Multiplier") {
                        HStack(spacing: 8) {
                            Slider(value: $typingTimeMultiplier, in: 1...6, step: 0.5)
                                .frame(width: 180)
                            Text(String(format: "%.1fx", typingTimeMultiplier))
                                .foregroundStyle(.secondary)
                                .frame(width: 52, alignment: .trailing)
                        }
                    }
                    Text("Time saved = dictation time × (typing time multiplier − 1)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            Spacer(minLength: 0)
        }
        .padding()
        .frame(minWidth: 560, minHeight: 560)
    }

    private func statColumn(_ item: (title: String, value: String)) -> some View {
        VStack(spacing: 2) {
            Text(item.value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .textSelection(.enabled)
            Text(item.title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func formatWPM(_ value: Double) -> String {
        if value <= 0 { return "0" }
        return String(Int(value.rounded()))
    }

    private func formatDuration(_ seconds: Double) -> String {
        let value = max(0, seconds)
        if value < 60 { return String(localized: "\(Int(value.rounded())) sec") }
        if value < 3600 {
            let minutes = Int((value / 60).rounded())
            return String(localized: "\(minutes) min")
        }
        let hours = Int(value / 3600)
        let minutes = Int((value.truncatingRemainder(dividingBy: 3600)) / 60)
        if minutes == 0 { return String(localized: "\(hours) hr") }
        return String(localized: "\(hours) hr \(minutes) min")
    }

    private func availableHeatmapYears() -> [Int] {
        let calendar = Calendar.current
        let nowYear = calendar.component(.year, from: Date())
        var years = Set<Int>()
        years.insert(nowYear)
        for record in historyStore.records where record.outcome == .success {
            years.insert(calendar.component(.year, from: record.endedAt))
        }
        return years.sorted(by: >)
    }
}
