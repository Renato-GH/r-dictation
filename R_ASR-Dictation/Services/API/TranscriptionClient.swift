import Foundation

// MARK: - Transcription Client

nonisolated struct TranscriptionClient: TranscriptionProvider {
    private enum ClientError: LocalizedError {
        case emptyAPIKey
        var errorDescription: String? {
            switch self {
            case .emptyAPIKey:
                return String(localized: "The API key can’t be empty")
            }
        }
    }

    let apiKey: String
    let provider: APIProvider
    var modelName: String { Self.dictationModelName }
    static let dictationModelName = "glm-asr-2512"

    // 兼容层：保留静态方法签名，内部委托给共享实现
    static func updateSimulation(_ newValue: Simulation) async {
        await sharedUpdateSimulation(newValue)
    }

    static func isRetryableError(_ error: Error) -> Bool {
        sharedIsRetryableError(error)
    }

    static func retryDelayNanoseconds(attempt: Int) -> UInt64 {
        sharedRetryDelayNanoseconds(attempt: attempt)
    }

    init(apiKey: String) {
        // 验证并清理 API Key
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            // 使用 fatalError 是因为 API Key 是必需的，空值表示配置错误
            fatalError(ClientError.emptyAPIKey.errorDescription ?? "API Key 不能为空")
        }
        self.apiKey = trimmed
        self.provider = .zai
    }

    struct Simulation: Sendable {
        var isEnabled: Bool
        var failureProbability: Double
    }

    func streamTranscriptionEvents(fileURL: URL, requestID: String, prompt: String? = nil, hotwords: [String]? = nil, useStream: Bool = true) -> AsyncThrowingStream<TranscriptionStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await sharedMaybeSimulateFailure()
                    let (fileData, fileName, mimeType) = try loadFileData(fileURL: fileURL)
                    var request = URLRequest(url: URL(string: "https://api.z.ai/api/paas/v4/audio/transcriptions")!)
                    request.httpMethod = "POST"
                    // 显式空闲超时：不设走默认 60s，SSE 无数据期间转写循环会 hang
                    request.timeoutInterval = 30
                    request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

                    let boundary = "Boundary-\(UUID().uuidString)"
                    request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

                    if useStream {
                        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    } else {
                        request.setValue("application/json", forHTTPHeaderField: "Accept")
                    }

                    var bodyBuilder = MultipartFormDataBody(boundary: boundary)
                        .addingField(name: "model", value: Self.dictationModelName)
                        .addingField(name: "stream", value: useStream ? "true" : "false")
                        .addingField(name: "request_id", value: requestID)

                    if let prompt, !prompt.isEmpty {
                        bodyBuilder = bodyBuilder.addingField(name: "prompt", value: prompt)
                    }
                    if let hotwords, !hotwords.isEmpty {
                        let encoded = try encodeJSONArray(hotwords)
                        bodyBuilder = bodyBuilder.addingField(name: "hotwords", value: encoded)
                    }

                    let body = bodyBuilder
                        .addingFileField(name: "file", fileName: fileName, mimeType: mimeType, fileData: fileData)
                        .finalized()

                    request.httpBody = body

                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw URLError(.badServerResponse)
                    }

                    if !(200...299).contains(http.statusCode) {
                        let raw = try await bytesToString(bytes)
                        throw TranscriptionError.httpStatus(code: http.statusCode, body: raw)
                    }

                    if useStream {
                        let parser = EventStreamParser()
                        for try await line in bytes.lines {
                            if Task.isCancelled { break }
                            try await sharedMaybeSimulateFailure()
                            for event in try parser.process(line: line) {
                                continuation.yield(event)
                            }
                        }
                        try parser.finalize()
                    } else {
                        // Batch mode: read full body and parse JSON (官方文档：stream=false时一次性返回全部内容)
                        let rawBody = try await bytesToString(bytes)
                        // 解析失败会抛 malformedResponseBody：静默降级为空文本
                        // 会让任务「成功完成」却没有任何结果
                        let text = try extractTextFromJSONResponse(rawBody)
                        if let text, !text.isEmpty {
                            continuation.yield(.complete(text))
                        }
                        continuation.yield(.done)
                    }

                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}

nonisolated struct TextEnhancementClient: TextEnhancementProvider {
    private enum ClientError: LocalizedError, Equatable {
        case emptyContent
        var errorDescription: String? {
            switch self {
            case .emptyContent:
                return String(localized: "The text can’t be empty")
            }
        }
    }

    let apiKey: String
    let model: String
    var modelName: String { model }
    let provider: APIProvider

    init(apiKey: String, model: String) {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            fatalError("API Key 不能为空")
        }
        self.apiKey = trimmed
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        self.provider = .zai
    }

    /// GLM-5.3 系列特判的公共解析（streamEnhance 使用）：
    /// 模型 ID、思考是否锁定、推理档位（读取侧白名单校验，
    /// 非法值兜底 max，防 defaults write 类外部污染直接上送 API）
    private var glmChatParams: (modelID: String, alwaysThinking: Bool, reasoningEffort: String?) {
        let modelID = model.isEmpty ? TextEnhancementModelCatalog.defaultModel : model
        let alwaysThinking = TextEnhancementModelCatalog.thinkingAlwaysOn(modelID)
        guard alwaysThinking else { return (modelID, false, nil) }
        let raw = UserDefaults.standard.string(forKey: "zaiReasoningEffort") ?? "max"
        let effort = ["low", "high", "max"].contains(raw) ? raw : "max"
        return (modelID, true, effort)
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
        let thinkingEnabled = UserDefaults.standard.bool(forKey: "zaiThinkingEnabled")
        let (modelID, alwaysThinking, reasoningEffort) = glmChatParams

        let userInstruction = instruction?.trimmingCharacters(in: .whitespacesAndNewlines)
        let instructionLine = (userInstruction?.isEmpty == false) ? PromptText.extraInstruction(userInstruction ?? "") : nil

        let systemContent = mode.systemPrompt(hotwords: hotwords)
        let userContent = [
            PromptText.original,
            trimmedText,
            instructionLine
        ].compactMap { $0 }.joined(separator: "\n")

        let timeout: TimeInterval = mode == .proofread ? 30 : 45

        let requestBody = ZAIStreamChatRequest(
            model: modelID,
            messages: [
                ZAIStreamChatMessage(role: "system", content: systemContent),
                ZAIStreamChatMessage(role: "user", content: userContent)
            ],
            max_tokens: maxTokens,
            temperature: alwaysThinking ? 1.0 : (mode == .proofread ? 0.2 : 0.6),
            stream: true,
            thinking: ZAIStreamThinking(type: (alwaysThinking || thinkingEnabled) ? "enabled" : "disabled"),
            reasoning_effort: reasoningEffort
        )

        var request = URLRequest(url: URL(string: "https://api.z.ai/api/paas/v4/chat/completions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(requestBody)

        return OpenAICompatibleSSEParser.streamChatCompletion(request: request, isDiffusing: false, requireCompletion: mode.isAutomatic)
    }
}

// MARK: - ZAI Stream Chat Types

private struct ZAIStreamChatRequest: Encodable {
    let model: String
    let messages: [ZAIStreamChatMessage]
    let max_tokens: Int
    let temperature: Double
    let stream: Bool
    let thinking: ZAIStreamThinking?
    /// 仅 GLM-5.3 系列（思考不可禁用）使用：low/high/max
    let reasoning_effort: String?
}

private struct ZAIStreamChatMessage: Encodable {
    let role: String
    let content: String
}

private struct ZAIStreamThinking: Encodable {
    let type: String
}
