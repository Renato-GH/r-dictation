import Foundation

nonisolated struct OpenAITextEnhancementClient: TextEnhancementProvider {
    static let defaultModel = "gpt-6-luna"
    static let effortPreference = "openAIReasoningEffort"
    static let efforts: [ChatReasoningEffort] = [.none, .low, .medium, .high, .xhigh, .max]

    let apiKey: String
    let model: String
    let provider: APIProvider = .openAI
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
            url: URL(string: "https://api.openai.com/v1/chat/completions")!,
            apiKey: apiKey, model: model, tokenField: "max_completion_tokens",
            reasoningEffort: ChatReasoningEffort.resolve(
                UserDefaults.standard.string(forKey: Self.effortPreference), allowed: Self.efforts
            ),
            text: text, mode: mode, instruction: instruction, hotwords: hotwords
        )
    }
}
