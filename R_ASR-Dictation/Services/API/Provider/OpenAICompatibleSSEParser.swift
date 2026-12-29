import Foundation

nonisolated enum ChatReasoningEffort: String, CaseIterable, Sendable {
    case none, minimal, low, medium, high, xhigh, max

    static func resolve(_ rawValue: String?, allowed: [Self]) -> Self {
        guard let rawValue, let effort = Self(rawValue: rawValue), allowed.contains(effort) else {
            return .low
        }
        return effort
    }
}

nonisolated func openAICompatibleTextEnhancement(
    url: URL, apiKey: String, model: String, tokenField: String, reasoningEffort: ChatReasoningEffort,
    text: String, mode: TextEnhancementMode, instruction: String?, hotwords: [String]
) -> AsyncThrowingStream<EnhancementStreamEvent, Error> {
    let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedText.isEmpty else {
        return AsyncThrowingStream { $0.finish(throwing: EnhancementStreamError.emptyInput) }
    }

    let systemContent = mode.systemPrompt(hotwords: hotwords)
    let userInstruction = instruction?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let instructionLine = userInstruction.isEmpty ? nil : PromptText.extraInstruction(userInstruction)
    let userContent = [PromptText.original, trimmedText, instructionLine].compactMap { $0 }.joined(separator: "\n")

    let maxTokens = UserDefaults.standard.integer(forKey: "textEnhancementMaxTokens")
    let body: [String: Any] = [
        "model": model,
        "messages": [
            ["role": "system", "content": systemContent],
            ["role": "user", "content": userContent]
        ],
        tokenField: maxTokens > 0 ? maxTokens : 2048,
        "reasoning_effort": reasoningEffort.rawValue,
        "stream": true
    ]

    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.timeoutInterval = mode == .proofread ? 30 : 45
    request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    do {
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
    } catch {
        return AsyncThrowingStream { $0.finish(throwing: error) }
    }
    return OpenAICompatibleSSEParser.streamChatCompletion(request: request, isDiffusing: false, requireCompletion: mode.isAutomatic)
}

// MARK: - SSE Parse Result

/// SSE chunk 解析结果
enum SSEParseResult: Sendable {
    /// delta.content 增量文本
    case contentDelta(String)
    /// delta.content 完整文本快照（Inception diffusing 模式）
    case contentSnapshot(String)
    /// 流结束标记 ([DONE])
    case streamDone
}

// MARK: - Enhancement Stream Error

enum EnhancementStreamError: LocalizedError {
    case emptyInput
    case truncated
    case emptyContent(finishReason: String?)

    var errorDescription: String? {
        switch self {
        case .emptyInput:
            return String(localized: "The text can’t be empty")
        case .truncated:
            return String(localized: "The output hit the token limit, so the result is incomplete. Raise “Max Output Tokens” in Settings > Account, then regenerate.")
        case .emptyContent(let finishReason):
            if finishReason == "length" {
                return String(localized: "Reasoning used up all output tokens and no text was returned. Raise “Max Output Tokens” or lower the reasoning effort, then try again.")
            }
            return String(localized: "The model returned no text. Try again.")
        }
    }
}

// MARK: - OpenAI Compatible SSE Parser

/// 解析 OpenAI 兼容格式的 SSE 流（Chat Completions 流式响应）
nonisolated final class OpenAICompatibleSSEParser {
    private struct StreamChunk: Decodable {
        struct Delta: Decodable {
            let content: String?
            let reasoning_content: String?
        }
        struct Choice: Decodable {
            // delta 可选：结束块可能只带 finish_reason
            let delta: Delta?
            let finish_reason: String?
        }
        struct StreamError: Decodable {
            let message: String?
            let code: String?
        }
        // choices 可选：usage 统计块、保活块等合法 JSON 不含 choices，
        // 不应因缺字段解码失败而中止整条流
        let choices: [Choice]?
        let error: StreamError?
    }

    private let decoder = JSONDecoder()

    // 是否处于 Inception diffusing 模式
    // diffusing 模式下 delta.content 是完整累积文本（覆盖式），否则是增量
    var isDiffusingMode: Bool = false

    // SSE 容错状态：单个坏行跳过；整条流零事件且存在坏行时由 finalize 兜底报错
    private var decodedAnyLine = false
    private var undecodablePayloadPreview: String?

    /// 最后一次出现的 finish_reason（常与最后一段正文在同一块里）
    private(set) var finishReason: String?

    /// 结构化解析单行 SSE 数据
    func processStructured(line: String) throws -> SSEParseResult? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("data:") else {
            // SSE 注释行/字段行不计坏行；空行是分隔符。
            // 整条流只有非 data 行（如 HTML 错误页）时由 finalize 兜底报错
            if !trimmed.isEmpty, undecodablePayloadPreview == nil {
                undecodablePayloadPreview = String(trimmed.prefix(120))
            }
            return nil
        }

        let payload = trimmed.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { return .streamDone }

        let data = Data(payload.utf8)
        let chunk: StreamChunk
        do {
            chunk = try decoder.decode(StreamChunk.self, from: data)
        } catch {
            // 非 JSON 的 data: 行（网关注入错误页、保活报文等）跳过而非中止
            if undecodablePayloadPreview == nil {
                undecodablePayloadPreview = String(payload.prefix(120))
            }
            return nil
        }
        decodedAnyLine = true

        // 流中错误对象（配额/限流等服务端错误以 JSON 块下发）：显式抛出，
        // 不能静默跳过——否则表现为「生成完成但结果为空」
        if let streamError = chunk.error {
            throw TranscriptionError.malformedResponseBody(
                String(localized: "error.code: \(streamError.code ?? "-"), error.message: \(streamError.message ?? "-")")
            )
        }

        for choice in chunk.choices ?? [] {
            if let reason = choice.finish_reason {
                finishReason = reason
            }
            if let content = choice.delta?.content, !content.isEmpty {
                return isDiffusingMode ? .contentSnapshot(content) : .contentDelta(content)
            }
            // 过滤 reasoning_content（Z.AI / DeepSeek），不作为正文返回
        }

        return nil
    }

    /// 流结束后调用：整条流一行都没解码成功且存在坏行时显式报错
    func finalize() throws {
        defer { undecodablePayloadPreview = nil }
        if !decodedAnyLine, let preview = undecodablePayloadPreview {
            throw TranscriptionError.malformedResponseBody(preview)
        }
    }

    // MARK: - Streaming Helper

    /// 通用的 SSE 流式 Chat Completion 辅助方法
    /// 各客户端只需构建好 URLRequest，调用此方法即可获得标准化的增强事件流
    ///
    /// - Parameters:
    ///   - request: 已配置好的 URLRequest（需包含 stream: true）
    ///   - isDiffusing: 是否启用 Inception diffusing 模式
    /// - Returns: 增强事件流
    static func streamChatCompletion(
        request: URLRequest,
        isDiffusing: Bool, requireCompletion: Bool = false
    ) -> AsyncThrowingStream<EnhancementStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw URLError(.badServerResponse)
                    }

                    if !(200...299).contains(http.statusCode) {
                        let raw = try await bytesToString(bytes)
                        throw TranscriptionError.httpStatus(code: http.statusCode, body: raw)
                    }

                    let parser = OpenAICompatibleSSEParser()
                    parser.isDiffusingMode = isDiffusing

                    var accumulated = ""
                    var receivedDone = false

                    for try await line in bytes.lines {
                        if Task.isCancelled { break }

                        guard let result = try parser.processStructured(line: line) else { continue }

                        switch result {
                        case .contentDelta(let text):
                            accumulated += text
                            continuation.yield(.delta(text))
                        case .contentSnapshot(let text):
                            accumulated = text
                            continuation.yield(.snapshot(text))
                        case .streamDone:
                            receivedDone = true
                        }
                    }

                    try parser.finalize()
                    if Task.isCancelled {
                        continuation.finish()
                        return
                    }
                    // 推理占满输出额度时正文为空：不能当作「成功但空结果」
                    guard !accumulated.isEmpty else {
                        throw EnhancementStreamError.emptyContent(finishReason: parser.finishReason)
                    }
                    if requireCompletion {
                        guard receivedDone || parser.finishReason != nil,
                              parser.finishReason == nil || ["stop", "length"].contains(parser.finishReason) else {
                            throw TranscriptionError.malformedResponseBody(String(localized: "The polishing stream didn’t finish normally"))
                        }
                    }
                    continuation.yield(.done(accumulated))
                    // 被 max_tokens 截断：保留已生成文本供查看，同时报错提示，避免不完整结果被直接采纳
                    if parser.finishReason == "length" {
                        throw EnhancementStreamError.truncated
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
