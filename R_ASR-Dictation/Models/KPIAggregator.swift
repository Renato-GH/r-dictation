import Foundation

struct KPIStats: Hashable, Sendable {
    var todayWords: Int
    var weekWords: Int
    var totalWords: Int
    var wpm: Double
    var timeSavedSeconds: Double
}

enum KPIAggregator {
    static func stats(records: [TranscriptionRecord], typingTimeMultiplier: Double, now: Date = Date(), calendar: Calendar = .current) -> KPIStats {
        let todayStart = calendar.startOfDay(for: now)
        let weekStart = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? todayStart

        var todayWords = 0
        var weekWords = 0
        var totalWords = 0

        var totalMicWords = 0
        var totalMicMinutes = 0.0
        var totalMicSeconds = 0.0

        for record in records where record.outcome == .success {
            totalWords += record.wordCount

            if record.endedAt >= todayStart { todayWords += record.wordCount }
            if record.endedAt >= weekStart { weekWords += record.wordCount }

            if record.source == .microphone {
                totalMicWords += record.wordCount
                totalMicSeconds += max(0, record.durationSeconds)
                totalMicMinutes += max(0, record.durationSeconds) / 60.0
            }
        }

        let wpm = totalMicMinutes > 0 ? (Double(totalMicWords) / totalMicMinutes) : 0
        let multiplier = max(1, typingTimeMultiplier)
        let timeSavedSeconds = totalMicSeconds * (multiplier - 1)

        return KPIStats(
            todayWords: todayWords,
            weekWords: weekWords,
            totalWords: totalWords,
            wpm: wpm,
            timeSavedSeconds: timeSavedSeconds
        )
    }

    static func dailyWordCounts(records: [TranscriptionRecord], days: Int = 365, now: Date = Date(), calendar: Calendar = .current) -> [Date: Int] {
        let todayStart = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -max(0, days - 1), to: todayStart) ?? todayStart

        var counts: [Date: Int] = [:]
        for record in records where record.outcome == .success {
            let day = calendar.startOfDay(for: record.endedAt)
            guard day >= start && day <= todayStart else { continue }
            counts[day, default: 0] += record.wordCount
        }

        var cursor = start
        while cursor <= todayStart {
            counts[cursor, default: 0] += 0
            cursor = calendar.date(byAdding: .day, value: 1, to: cursor) ?? todayStart.addingTimeInterval(24 * 60 * 60)
        }

        return counts
    }
}

