import Foundation

// MARK: - ZAI Text Enhancement Client (typealias for existing client)

typealias ZAITextEnhancementClient = TextEnhancementClient

// MARK: - StepFun Text Enhancement Client

nonisolated struct StepFunTextEnhancementClient: TextEnhancementProvider {
    let apiKey: String
    let model: String
    let provider: APIProvider
    var modelName: String { model }

    init(apiKey: String, model: String) {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        precondition(!trimmed.isEmpty, "API Key 不能为空")
        self.apiKey = trimmed
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        self.provider = .stepFun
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
            return AsyncThrowingStream { $0.finish(throwing: ClientError.emptyContent) }
        }

        let maxTokens: Int = {
            let val = UserDefaults.standard.integer(forKey: "textEnhancementMaxTokens")
            return val > 0 ? val : 2048
        }()
        let reasoningEffort = UserDefaults.standard.string(forKey: "stepFunReasoningEffort") ?? "low"

        let userInstruction = instruction?.trimmingCharacters(in: .whitespacesAndNewlines)
        let instructionLine = (userInstruction?.isEmpty == false) ? PromptText.extraInstruction(userInstruction ?? "") : nil

        let systemContent = mode.systemPrompt(hotwords: hotwords)
        let userContent = [
            PromptText.original,
            trimmedText,
            instructionLine
        ].compactMap { $0 }.joined(separator: "\n")

        let timeout: TimeInterval = mode == .proofread ? 30 : 45

        let requestBody = StepFunStreamChatRequest(
            model: model.isEmpty ? StepFunChatModelCatalog.defaultModel : model,
            messages: [
                StepFunStreamChatMessage(role: "system", content: systemContent),
                StepFunStreamChatMessage(role: "user", content: userContent)
            ],
            max_tokens: maxTokens,
            temperature: mode == .proofread ? 0.2 : 0.6,
            stream: true,
            reasoning_effort: reasoningEffort
        )

        var request = URLRequest(url: URL(string: "https://api.stepfun.ai/step_plan/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(requestBody)

        return OpenAICompatibleSSEParser.streamChatCompletion(request: request, isDiffusing: false, requireCompletion: mode.isAutomatic)
    }
}

// MARK: - StepFun Client Error

private enum ClientError: LocalizedError, Equatable {
    case emptyContent

    var errorDescription: String? {
        switch self {
        case .emptyContent:
            return String(localized: "The text can’t be empty")
        }
    }
}

// MARK: - StepFun Stream Chat Types

private struct StepFunStreamChatRequest: Encodable {
    let model: String
    let messages: [StepFunStreamChatMessage]
    let max_tokens: Int
    let temperature: Double
    let stream: Bool
    let reasoning_effort: String
}

private struct StepFunStreamChatMessage: Encodable {
    let role: String
    let content: String
}
