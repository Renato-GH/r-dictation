import Foundation

nonisolated enum DictationStyleMode: String, CaseIterable, Sendable {
    case verbatim, polished
    var title: String { self == .verbatim ? String(localized: "Verbatim") : String(localized: "Polished") }
}

nonisolated enum PolishedStrategy: String, CaseIterable, Sendable {
    case auto, alwaysChat
    var title: String { self == .auto ? String(localized: "Prefer Built-in") : String(localized: "Text Model Only") }
}

nonisolated enum PolishedPreset: String, CaseIterable, Sendable {
    case general, devPrompt, notes

    var title: String {
        switch self {
        case .general: String(localized: "General Clean-up")
        case .devPrompt: String(localized: "Developer Instructions")
        case .notes: String(localized: "Notes")
        }
    }

    var instruction: String {
        switch self {
        case .general: PromptText.localized(
            zh: "去掉语气词、口头禅，采用说话人最后纠正的说法，使用自然标点并合理分段。",
            en: "Remove filler words and verbal habits, keep the speaker’s final correction, and use natural punctuation and sensible paragraphs.")
        case .devPrompt: PromptText.localized(
            zh: "保留代码标识符、路径、命令与技术术语原文，将要求整理为清晰的步骤或需求要点，保留约束和先后顺序。",
            en: "Keep code identifiers, paths, commands and technical terms exactly as they are. Turn the request into clear steps or requirements, keeping constraints and order.")
        case .notes: PromptText.localized(
            zh: "去掉口语冗余，按主题整理成简洁的段落或要点列表，保留重要细节。",
            en: "Remove spoken redundancy and organize the text by topic into concise paragraphs or bullet points, keeping important details.")
        }
    }
}

nonisolated enum DictationRoute: Equatable, Sendable {
    case verbatim, native, chat(PolishedPreset)

    static func resolve(mode: DictationStyleMode, preset: PolishedPreset, strategy: PolishedStrategy, model: String) -> Self {
        guard mode == .polished else { return .verbatim }
        if strategy == .auto, preset == .general,
           model == GoogleTranscriptionClient.modelID || model == MicrosoftTranscriptionClient.modelID {
            return .native
        }
        return .chat(preset)
    }

    static func configured(for model: String, defaults: UserDefaults = .standard) -> Self {
        resolve(mode: DictationStyleMode(rawValue: defaults.string(forKey: "dictationStyleMode") ?? "") ?? .verbatim,
                preset: PolishedPreset(rawValue: defaults.string(forKey: "polishedPreset") ?? "") ?? .general,
                strategy: PolishedStrategy(rawValue: defaults.string(forKey: "polishedStrategy") ?? "") ?? .auto,
                model: model)
    }

    var chatPreset: PolishedPreset? {
        if case .chat(let preset) = self { return preset }
        return nil
    }
}

@MainActor
final class ActiveSession {
    let id = UUID().uuidString
    let startedAt = Date()
    let insertionMode: InsertionMode
    let route: DictationRoute
    /// 应用内「即用」（含原生精简）的固定写入位置；「原话」为 nil，跟随光标
    let editorRange: SessionEditorRange?
    let externalTarget: ExternalPasteTarget?
    var rawSessionText = ""
    /// 主窗口在最后一段期间关闭或重开时，用上一次实际显示的文档和区间校验临时文本。
    var displayedHypothesis: (document: String, range: NSRange)?
    var provisionalText = ""
    var polishedText: String?
    var outputText: String { polishedText ?? rawSessionText }

    func displayText(_ segment: String) -> String {
        route == .native ? segment : segment.replacingOccurrences(of: "\n", with: "")
    }

    init(insertionMode: InsertionMode, route: DictationRoute) {
        self.insertionMode = insertionMode
        self.route = route
        externalTarget = insertionMode == .external && route.chatPreset != nil ? ExternalPasteTarget() : nil
        editorRange = insertionMode == .app && route != .verbatim ? SessionEditorRange() : nil
    }
}

struct LastPolishedSession {
    let rawText: String
    let polishedText: String
    let timestamp: Date
    let editorRange: SessionEditorRange
}
