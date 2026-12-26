import Combine
import Foundation
import os.log

// MARK: - Hotwords Store

@MainActor
final class HotwordsStore: ObservableObject {
    struct State: Codable {
        var isEnabled: Bool
        var selectedSetName: String
        var sets: [String: [String]]
    }

    private static let log = OSLog(subsystem: "com.glm.realtime-dictation", category: "HotwordsStore")

    @Published var isEnabled: Bool {
        didSet { persist() }
    }

    @Published var selectedSetName: String {
        didSet { persist() }
    }

    @Published private(set) var sets: [String: [String]] {
        didSet { persist() }
    }

    /// 持久化失败时的错误信息，用于 UI 显示
    @Published private(set) var persistenceError: String?

    init() {
        if let loaded = Self.loadState() {
            (isEnabled, selectedSetName, sets) = (loaded.isEnabled, loaded.selectedSetName, loaded.sets)
        } else {
            (isEnabled, selectedSetName, sets) = (false, "默认", ["默认": []])
        }
        ensureValidSelection()
    }

    private func ensureValidSelection() {
        guard sets[selectedSetName] == nil else { return }
        selectedSetName = allSetNames.first ?? "默认"
        if sets.isEmpty {
            sets = ["默认": []]
        }
    }

    var allSetNames: [String] {
        sets.keys.sorted()
    }

    func selectedWords() -> [String] {
        sets[selectedSetName] ?? []
    }

    func updateSelectedWords(fromMultilineText text: String) {
        let words = normalizeWords(text.split(whereSeparator: \.isNewline).map(String.init))
        sets[selectedSetName] = words
    }

    func createSet(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if sets[trimmed] == nil {
            sets[trimmed] = []
        }
        selectedSetName = trimmed
    }

    func deleteSelectedSet() {
        guard sets.count > 1 else {
            sets[selectedSetName] = []
            return
        }

        sets.removeValue(forKey: selectedSetName)
        if let first = allSetNames.first {
            selectedSetName = first
        }
    }

    func renameSelectedSet(to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard trimmed != selectedSetName else { return }
        guard sets[trimmed] == nil else { return } // 名称已存在

        let words = sets[selectedSetName] ?? []
        sets.removeValue(forKey: selectedSetName)
        sets[trimmed] = words
        selectedSetName = trimmed
    }

    private func normalizeWords(_ words: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        result.reserveCapacity(min(words.count, 100))

        for raw in words {
            let word = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty, !seen.contains(word), result.count < 100 else { continue }
            seen.insert(word)
            result.append(word)
        }

        return result
    }

    private func persist() {
        let state = State(isEnabled: isEnabled, selectedSetName: selectedSetName, sets: sets)
        Self.saveState(state) { [weak self] error in
            guard let self else { return }
            Task { @MainActor in
                self.persistenceError = error
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if self.persistenceError == error {
                    self.persistenceError = nil
                }
            }
        }
    }

    private static func loadState() -> State? {
        do {
            let url = try persistenceURL()
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode(State.self, from: data)
        } catch {
            os_log("Failed to load hotwords: %{public}@", log: log, type: .error, error.localizedDescription)
            return nil
        }
    }

    private static func saveState(_ state: State, completion: @escaping (String?) -> Void) {
        do {
            let url = try persistenceURL()
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(state)
            try data.write(to: url, options: [.atomic])
            completion(nil)
        } catch {
            let errorMessage = "热词保存失败: \(error.localizedDescription)"
            os_log("Failed to save hotwords: %{public}@", log: log, type: .error, error.localizedDescription)
            completion(errorMessage)
        }
    }

    private static func persistenceURL() throws -> URL {
        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return appSupport
            .appendingPathComponent("R-ASR-Dictation", isDirectory: true)
            .appendingPathComponent("hotwords.json", isDirectory: false)
    }
}
