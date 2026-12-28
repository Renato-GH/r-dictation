import Foundation

// MARK: - Dictation Status

enum DictationStatus: Equatable {
    case idle
    case ready
    case recording
    case uploading
    case recognizing
    case buffering
    case finishing
    case polishing
    case waitingDecision
    case done
    case failed

    var text: String {
        switch self {
        case .idle:
            String(localized: "Idle")
        case .ready:
            String(localized: "Ready")
        case .recording:
            String(localized: "Recording")
        case .uploading:
            String(localized: "Uploading")
        case .recognizing:
            String(localized: "Transcribing")
        case .buffering:
            String(localized: "Retrying")
        case .polishing:
            String(localized: "Polishing")
        case .finishing:
            String(localized: "Finishing")
        case .waitingDecision:
            String(localized: "Waiting for You")
        case .done:
            String(localized: "Done")
        case .failed:
            String(localized: "Failed")
        }
    }
}

// MARK: - Dictation Failure Decision

enum DictationFailureDecision: Sendable {
    case stop
    case continueSkipSegment
}

// MARK: - Dictation Failure Gate

actor DictationFailureGate {
    private var continuation: CheckedContinuation<DictationFailureDecision, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var generation = 0

    /// 等待用户决策，带有默认超时机制
    /// - Parameter timeout: 超时时间，默认 30 秒
    /// - Returns: 用户决策，超时后返回 .stop
    func wait(timeout: Duration = .seconds(30)) async -> DictationFailureDecision {
        // 上一次等待已被提前 resolve 时，其超时任务可能仍在睡眠；
        // 取消并递增代号，防止旧超时在新一次等待期间误触发 .stop
        timeoutTask?.cancel()
        generation += 1
        let waitGeneration = generation
        return await withCheckedContinuation { waitingContinuation in
            // 保存主 continuation
            self.continuation = waitingContinuation

            // 启动超时任务
            timeoutTask = Task {
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled else { return }
                self.fireTimeout(for: waitGeneration)
            }
        }
    }

    private func fireTimeout(for waitGeneration: Int) {
        // 只有当前代的等待才允许被超时收尾
        guard waitGeneration == generation, continuation != nil else { return }
        resolve(.stop)
    }

    func resolve(_ decision: DictationFailureDecision) {
        timeoutTask?.cancel()
        timeoutTask = nil
        continuation?.resume(returning: decision)
        continuation = nil
    }
}

// MARK: - Dictation Stop Signal

actor DictationStopSignal {
    private var stopRequested = false

    func requestStop() {
        stopRequested = true
    }

    func isStopRequested() -> Bool {
        stopRequested
    }
}

// MARK: - Segment URL Buffer

actor SegmentURLBuffer {
    private var items: [URL] = []
    private var waiters: [CheckedContinuation<URL?, Never>] = []
    private var finished = false
    private let maxBuffered: Int

    init(maxBuffered: Int) {
        self.maxBuffered = max(1, maxBuffered)
    }

    var count: Int {
        items.count
    }

    func push(_ url: URL) -> Bool {
        guard !finished, items.count < maxBuffered else { return false }

        if !waiters.isEmpty {
            waiters.removeFirst().resume(returning: url)
            return true
        }

        items.append(url)
        return true
    }

    func next() async -> URL? {
        if !items.isEmpty {
            return items.removeFirst()
        }
        if finished {
            return nil
        }
        return await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func finish() {
        guard !finished else { return }
        finished = true
        let pending = waiters
        waiters = []
        for waiter in pending {
            waiter.resume(returning: nil)
        }
    }
}

// MARK: - Merge Keeping Existing

func mergeKeepingExisting(existing: String, candidate: String) -> String {
    if candidate.isEmpty {
        return existing
    }
    if existing.isEmpty {
        return candidate
    }
    if candidate.hasPrefix(existing) {
        return candidate
    }
    if existing.hasPrefix(candidate) {
        return existing
    }
    if candidate.count >= existing.count, candidate.contains(existing) {
        return candidate
    }
    if existing.count >= candidate.count, existing.contains(candidate) {
        return existing
    }

    let existingChars = Array(existing)
    let candidateChars = Array(candidate)
    let maxOverlap = min(existingChars.count, candidateChars.count)

    guard maxOverlap > 0 else { return existing + candidate }

    var overlap = 0
    for length in stride(from: maxOverlap, through: 1, by: -1) {
        let existingSuffix = existingChars[(existingChars.count - length)..<existingChars.count]
        let candidatePrefix = candidateChars[0..<length]
        if existingSuffix.elementsEqual(candidatePrefix) {
            overlap = length
            break
        }
    }

    guard overlap > 0 else { return existing + candidate }

    if overlap >= candidateChars.count {
        return existing
    }
    let appendPart = String(candidateChars[overlap..<candidateChars.count])
    return existing + appendPart
}
