import Foundation

nonisolated struct GoogleTextEnhancementClient: TextEnhancementProvider {
    static let defaultModel = "gemini-helium"
    static let effortPreference = "googleReasoningEffort"

    /// `minimal` 只有 gemini-helium 支持，其他 Gemini 4 模型返回 HTTP 400，
    /// 「手动输入」的其他 Google 模型不能带上它
    static func efforts(for model: String) -> [ChatReasoningEffort] {
        let common: [ChatReasoningEffort] = [.low, .medium, .high, .xhigh]
        return model.lowercased() == defaultModel ? [.minimal] + common : common
    }

    let apiKey: String
    let model: String
    let provider: APIProvider = .google
    var modelName: String { model }

    init(apiKey: String, model: String) {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        precondition(!trimmed.isEmpty, "API Key 不能为空")
        self.apiKey = trimmed
        self.model = model
    }

    func streamEnhance(
        text: String, mode: TextEnhancementMode, instruction: String?,
        hotwords: [String], options: EnhancementStreamOptions
    ) -> AsyncThrowingStream<EnhancementStreamEvent, Error> {
        openAICompatibleTextEnhancement(
            url: URL(string: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions")!,
            apiKey: apiKey, model: model, tokenField: "max_tokens",
            reasoningEffort: ChatReasoningEffort.resolve(
                UserDefaults.standard.string(forKey: Self.effortPreference), allowed: Self.efforts(for: model)
            ),
            text: text, mode: mode, instruction: instruction, hotwords: hotwords
        )
    }
}
