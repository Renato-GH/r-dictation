import Foundation

// MARK: - Inception Text Enhancement Client

nonisolated struct InceptionTextEnhancementClient: TextEnhancementProvider {
    let apiKey: String
    let model: String
    let provider: APIProvider = .inception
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
            return AsyncThrowingStream { $0.finish(throwing: InceptionClientError.emptyContent) }
        }

        let maxTokens: Int = {
            let val = UserDefaults.standard.integer(forKey: "textEnhancementMaxTokens")
            return val > 0 ? val : 2048
        }()
        let reasoningEffort = UserDefaults.standard.string(forKey: "inceptionReasoningEffort") ?? "medium"
        let isDiffusing = options.enableDiffusing

        let userInstruction = instruction?.trimmingCharacters(in: .whitespacesAndNewlines)
        let instructionLine = (userInstruction?.isEmpty == false) ? PromptText.extraInstruction(userInstruction ?? "") : nil

        let systemContent = mode.systemPrompt(hotwords: hotwords)
        let userContent = [
            PromptText.original,
            trimmedText,
            instructionLine
        ].compactMap { $0 }.joined(separator: "\n")

        let timeout: TimeInterval = mode == .proofread ? 30 : 45

        let requestBody = InceptionStreamChatRequest(
            model: model.isEmpty ? InceptionChatModelCatalog.defaultModel : model,
            messages: [
                InceptionStreamChatMessage(role: "system", content: systemContent),
                InceptionStreamChatMessage(role: "user", content: userContent)
            ],
            max_completion_tokens: maxTokens,
            temperature: 0.5,
            stream: true,
            reasoning_effort: reasoningEffort,
            diffusing: isDiffusing
        )

        var request = URLRequest(url: URL(string: "https://api.inceptionlabs.ai/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(requestBody)

        return OpenAICompatibleSSEParser.streamChatCompletion(request: request, isDiffusing: isDiffusing, requireCompletion: mode.isAutomatic)
    }
}

// MARK: - Inception Client Error

private enum InceptionClientError: LocalizedError, Equatable {
    case emptyContent

    var errorDescription: String? {
        switch self {
        case .emptyContent:
            return String(localized: "The text can’t be empty")
        }
    }
}

// MARK: - Inception Stream Chat Types

private struct InceptionStreamChatRequest: Encodable {
    let model: String
    let messages: [InceptionStreamChatMessage]
    let max_completion_tokens: Int
    let temperature: Double
    let stream: Bool
    let reasoning_effort: String
    let diffusing: Bool
}

private struct InceptionStreamChatMessage: Encodable {
    let role: String
    let content: String
}
