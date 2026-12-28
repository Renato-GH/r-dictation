import Foundation

// MARK: - DeepSeek Text Enhancement Client

nonisolated struct DeepSeekTextEnhancementClient: TextEnhancementProvider {
    let apiKey: String
    let model: String
    let provider: APIProvider = .deepSeek
    var modelName: String { model }

    init(apiKey: String, model: String) {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        precondition(!trimmed.isEmpty, "API Key 不能为空")
        self.apiKey = trimmed
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Streaming Enhancement

    func streamEnhance(
        text: String,
        mode: TextEnhancementMode,
        instruction: String?,
        hotwords: [String],
        options: EnhancementStreamOptions
    ) -> AsyncThrowingStream<EnhancementStreamEvent, Error> {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else {
            return AsyncThrowingStream { $0.finish(throwing: DeepSeekClientError.emptyContent) }
        }

        let maxTokens: Int = {
            let val = UserDefaults.standard.integer(forKey: "textEnhancementMaxTokens")
            return val > 0 ? val : 2048
        }()
        let thinkingEnabled = UserDefaults.standard.bool(forKey: "deepSeekThinkingEnabled")
        let reasoningEffort = UserDefaults.standard.string(forKey: "deepSeekReasoningEffort") ?? "high"

        let userInstruction = instruction?.trimmingCharacters(in: .whitespacesAndNewlines)
        let instructionLine = (userInstruction?.isEmpty == false) ? PromptText.extraInstruction(userInstruction ?? "") : nil

        let systemContent = mode.systemPrompt(hotwords: hotwords)
        let userContent = [
            PromptText.original,
            trimmedText,
            instructionLine
        ].compactMap { $0 }.joined(separator: "\n")

        let timeout: TimeInterval = mode == .proofread ? 30 : 45

        let requestBody = DeepSeekStreamChatRequest(
            model: model.isEmpty ? DeepSeekChatModelCatalog.defaultModel : model,
            messages: [
                DeepSeekStreamChatMessage(role: "system", content: systemContent),
                DeepSeekStreamChatMessage(role: "user", content: userContent)
            ],
            max_tokens: maxTokens,
            temperature: mode == .proofread ? 0.3 : 0.5,
            stream: true,
            reasoning_effort: reasoningEffort,
            // 思考模式服务端默认开启，关闭时必须显式传 disabled（不传仍会思考）
            thinking: DeepSeekStreamThinking(type: thinkingEnabled ? "enabled" : "disabled")
        )

        var request = URLRequest(url: URL(string: "https://api.deepseek.com/chat/completions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(requestBody)

        return OpenAICompatibleSSEParser.streamChatCompletion(request: request, isDiffusing: false, requireCompletion: mode.isAutomatic)
    }
}

// MARK: - DeepSeek Client Error

private enum DeepSeekClientError: LocalizedError, Equatable {
    case emptyContent

    var errorDescription: String? {
        switch self {
        case .emptyContent:
            return String(localized: "The text can’t be empty")
        }
    }
}

// MARK: - DeepSeek Stream Chat Types

private struct DeepSeekStreamChatRequest: Encodable {
    let model: String
    let messages: [DeepSeekStreamChatMessage]
    let max_tokens: Int
    let temperature: Double
    let stream: Bool
    let reasoning_effort: String
    let thinking: DeepSeekStreamThinking
}

private struct DeepSeekStreamChatMessage: Encodable {
    let role: String
    let content: String
}

private struct DeepSeekStreamThinking: Encodable {
    let type: String
}
