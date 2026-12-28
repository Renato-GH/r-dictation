import SwiftUI

/// 日期文字跟随界面语言（系统语言没有对应翻译时，界面和日期都用英文），日月顺序跟随地区
private let heatmapLocale: Locale = {
    var components = Locale.Components(locale: .current)
    components.languageComponents = Locale.Language.Components(
        identifier: Bundle.main.preferredLocalizations.first ?? "en"
    )
    return Locale(components: components)
}()

struct HeatmapView: View {
    let records: [TranscriptionRecord]
    let years: [Int]
    @Binding var selectedYear: Int

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 1
        calendar.locale = heatmapLocale
        return calendar
    }

    var body: some View {
        let year = years.contains(selectedYear) ? selectedYear : (years.first ?? selectedYear)
        let dailyCounts = dailyCounts(for: year)
        let grid = HeatmapYearGrid(dailyCounts: dailyCounts, year: year, calendar: calendar)

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Words in \(String(year)): \(String(grid.totalContributions))")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                HeatmapLegend(maxValue: grid.maxValue)
            }

            HStack(alignment: .top, spacing: 10) {
                HeatmapWeekdayAxis(firstWeekday: calendar.firstWeekday)
                    .padding(.top, LayoutConstants.heatmapMonthAxisHeight + 6 + 4)

                ScrollView(.horizontal) {
                    VStack(alignment: .leading, spacing: 6) {
                        HeatmapMonthAxis(weeks: grid.weeks, calendar: calendar, yearStart: grid.yearStart, yearEnd: grid.yearEnd)
                        HStack(alignment: .top, spacing: LayoutConstants.heatmapWeekSpacing) {
                            ForEach(grid.weeks.indices, id: \.self) { weekIndex in
                                VStack(spacing: LayoutConstants.heatmapDaySpacing) {
                                    ForEach(grid.weeks[weekIndex], id: \.self) { day in
                                        HeatmapCell(
                                            day: day,
                                            value: grid.value(for: day),
                                            maxValue: grid.maxValue,
                                            isInYear: grid.isInYear(day)
                                        )
                                    }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }
}

private struct HeatmapMonthAxis: View {
    let weeks: [[Date]]
    let calendar: Calendar
    let yearStart: Date
    let yearEnd: Date

    var body: some View {
        ZStack(alignment: .leading) {
            ForEach(monthMarkers.indices, id: \.self) { i in
                let marker = monthMarkers[i]
                Text(marker.label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .offset(x: marker.x)
            }
        }
        .frame(width: axisWidth, alignment: .leading)
        .frame(height: LayoutConstants.heatmapMonthAxisHeight, alignment: .top)
    }

    private var axisWidth: CGFloat {
        let columns = weeks.count
        if columns <= 0 { return 0 }
        return (CGFloat(columns) * LayoutConstants.heatmapCellSize) + (CGFloat(max(0, columns - 1)) * LayoutConstants.heatmapWeekSpacing)
    }

    private var monthMarkers: [(x: CGFloat, label: String)] {
        guard !weeks.isEmpty else { return [] }

        let columnWidth = LayoutConstants.heatmapCellSize + LayoutConstants.heatmapWeekSpacing
        var markers: [(CGFloat, String)] = []

        for index in weeks.indices {
            guard let firstInWeek = weeks[index].first(where: { $0 >= yearStart && $0 <= yearEnd }) else { continue }
            let month = calendar.component(.month, from: firstInWeek)
            if index == 0 {
                markers.append((CGFloat(index) * columnWidth, calendar.shortStandaloneMonthSymbols[month - 1]))
                continue
            }
            guard let prevFirstInWeek = weeks[index - 1].first(where: { $0 >= yearStart && $0 <= yearEnd }) else { continue }
            let prevMonth = calendar.component(.month, from: prevFirstInWeek)
            if month != prevMonth {
                markers.append((CGFloat(index) * columnWidth, calendar.shortStandaloneMonthSymbols[month - 1]))
            }
        }

        return markers
    }
}

private struct HeatmapCell: View {
    let day: Date
    let value: Int
    let maxValue: Int
    let isInYear: Bool

    /// 热力图约 370 格/帧，DateFormatter 创建成本高，必须缓存复用
    private static let tooltipDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = heatmapLocale
        formatter.setLocalizedDateFormatFromTemplate("yMMMd")
        return formatter
    }()

    var body: some View {
        RoundedRectangle(cornerRadius: LayoutConstants.heatmapCellCornerRadius, style: .continuous)
            .fill(color)
            .frame(width: LayoutConstants.heatmapCellSize, height: LayoutConstants.heatmapCellSize)
            .opacity(isInYear ? 1 : 0)
            .help(tooltipText)
    }

    private var color: Color {
        guard isInYear else { return .clear }
        guard value > 0 else {
            return Color.secondary.opacity(0.12)
        }
        let maxValue = max(1, maxValue)
        let normalized = log(Double(value) + 1) / log(Double(maxValue) + 1)
        if normalized < 0.25 { return LayoutConstants.heatmapActiveGreen.opacity(0.35) }
        if normalized < 0.5 { return LayoutConstants.heatmapActiveGreen.opacity(0.55) }
        if normalized < 0.75 { return LayoutConstants.heatmapActiveGreen.opacity(0.75) }
        return LayoutConstants.heatmapActiveGreen.opacity(0.95)
    }

    private var tooltipText: String {
        guard isInYear else { return "" }
        return String(localized: "Words on \(Self.tooltipDateFormatter.string(from: day)): \(String(value))")
    }
}

private struct HeatmapLegend: View {
    let maxValue: Int

    var body: some View {
        HStack(spacing: 6) {
            Text("Less")
                .font(.caption2)
                .foregroundStyle(.secondary)
            ForEach(0..<5, id: \.self) { i in
                RoundedRectangle(cornerRadius: LayoutConstants.heatmapCellCornerRadius, style: .continuous)
                    .fill(color(for: i))
                    .frame(width: LayoutConstants.heatmapCellSize, height: LayoutConstants.heatmapCellSize)
            }
            Text("More")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func color(for index: Int) -> Color {
        if index == 0 { return Color.secondary.opacity(0.12) }
        if index == 1 { return LayoutConstants.heatmapActiveGreen.opacity(0.35) }
        if index == 2 { return LayoutConstants.heatmapActiveGreen.opacity(0.55) }
        if index == 3 { return LayoutConstants.heatmapActiveGreen.opacity(0.75) }
        return LayoutConstants.heatmapActiveGreen.opacity(0.95)
    }
}

private struct HeatmapWeekdayAxis: View {
    let firstWeekday: Int

    var body: some View {
        let labels = weekdayLabels
        VStack(alignment: .leading, spacing: LayoutConstants.heatmapDaySpacing) {
            ForEach(0..<7, id: \.self) { row in
                Text(labels[row])
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(width: 28, alignment: .leading)
                    .frame(height: LayoutConstants.heatmapCellSize, alignment: .center)
            }
        }
    }

    private var weekdayLabels: [String] {
        let firstRowIsMonday = firstWeekday == 2
        if firstRowIsMonday {
            return ["", String(localized: "Tue"), "", String(localized: "Thu"), "", String(localized: "Sat"), ""]
        }
        return ["", String(localized: "Mon"), "", String(localized: "Wed"), "", String(localized: "Fri"), ""]
    }
}

private struct HeatmapYearGrid {
    let weeks: [[Date]]
    let maxValue: Int
    let totalContributions: Int
    let yearStart: Date
    let yearEnd: Date
    private let dailyCounts: [Date: Int]
    private let calendar: Calendar

    init(dailyCounts: [Date: Int], year: Int, calendar: Calendar) {
        self.dailyCounts = dailyCounts
        self.calendar = calendar

        yearStart = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? calendar.startOfDay(for: Date())
        let nextYearStart = calendar.date(from: DateComponents(year: year + 1, month: 1, day: 1)) ?? calendar.date(byAdding: .year, value: 1, to: yearStart) ?? yearStart
        yearEnd = calendar.date(byAdding: .day, value: -1, to: nextYearStart) ?? yearStart

        let startWeekday = calendar.component(.weekday, from: yearStart)
        let weekStartDelta = (startWeekday - calendar.firstWeekday + 7) % 7
        let gridStart = calendar.date(byAdding: .day, value: -weekStartDelta, to: yearStart) ?? yearStart

        let endWeekday = calendar.component(.weekday, from: yearEnd)
        let weekEndDelta = (calendar.firstWeekday + 6 - endWeekday + 7) % 7
        let gridEnd = calendar.date(byAdding: .day, value: weekEndDelta, to: yearEnd) ?? yearEnd

        var allDays: [Date] = []
        var cursor = gridStart
        while cursor <= gridEnd {
            allDays.append(cursor)
            cursor = calendar.date(byAdding: .day, value: 1, to: cursor) ?? cursor.addingTimeInterval(24 * 60 * 60)
        }

        var weeks: [[Date]] = []
        var index = 0
        while index < allDays.count {
            let slice = Array(allDays[index..<min(index + 7, allDays.count)])
            weeks.append(slice)
            index += 7
        }

        self.weeks = weeks
        self.maxValue = dailyCounts.values.max() ?? 0
        self.totalContributions = dailyCounts.values.reduce(0, +)
    }

    func value(for day: Date) -> Int {
        dailyCounts[calendar.startOfDay(for: day)] ?? 0
    }

    func isInYear(_ day: Date) -> Bool {
        day >= yearStart && day <= yearEnd
    }
}

private extension HeatmapView {
    func dailyCounts(for year: Int) -> [Date: Int] {
        var counts: [Date: Int] = [:]
        for record in records where record.outcome == .success {
            guard calendar.component(.year, from: record.endedAt) == year else { continue }
            let day = calendar.startOfDay(for: record.endedAt)
            counts[day, default: 0] += record.wordCount
        }
        return counts
    }
}
