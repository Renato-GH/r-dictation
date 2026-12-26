import Foundation

struct TranscriptionRecord: Identifiable, Codable, Hashable, Sendable {
    enum Source: String, Codable, Hashable, Sendable {
        case microphone
        case file
    }

    enum Outcome: String, Codable, Hashable, Sendable {
        case success
        case failed
        case cancelled
    }

    var id: String
    var source: Source
    var insertionMode: InsertionMode
    var startedAt: Date
    var endedAt: Date
    var durationSeconds: Double
    var wordCount: Int
    var text: String
    var rawText: String? = nil
    var outcome: Outcome
    var error: String?
    var fileName: String?
    var fileSizeBytes: Int?

    var createdAt: Date { endedAt }
}

