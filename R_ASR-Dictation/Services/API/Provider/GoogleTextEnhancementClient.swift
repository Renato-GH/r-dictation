import Foundation

nonisolated struct GoogleTextEnhancementClient: TextEnhancementProvider {
    static let defaultModel = "gemini-4-hydrogen"
    static let effortPreference = "googleReasoningEffort"
    static let efforts: [ChatReasoningEffort] = [.low, .medium, .high, .xhigh]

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
                UserDefaults.standard.string(forKey: Self.effortPreference), allowed: Self.efforts
            ),
            text: text, mode: mode, instruction: instruction, hotwords: hotwords
        )
    }
}
