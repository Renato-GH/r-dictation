import Foundation

// MARK: - StepFun Transcription Client

nonisolated struct StepFunTranscriptionClient: TranscriptionProvider {
    let apiKey: String
    let asrModel: String
    let provider: APIProvider

    var modelName: String { asrModel }

    init(apiKey: String, model: String) {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        precondition(!trimmed.isEmpty, "API Key 不能为空")
        self.apiKey = trimmed
        self.asrModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        self.provider = .stepFun
    }

    func streamTranscriptionEvents(
        fileURL: URL,
        requestID: String,
        prompt: String?,
        hotwords: [String]?,
        useStream: Bool
    ) -> AsyncThrowingStream<TranscriptionStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await sharedMaybeSimulateFailure()

                    // StepFun 特有：读取文件 → base64 编码
                    // 与 loadFileData 一致：文件导入器给的 URL 在沙盒下需显式开启安全作用域
                    let fileData = try fileURL.withSecurityScopedAccess { try Data(contentsOf: fileURL) }
                    let base64Audio = fileData.base64EncodedString()

                    // 按实际容器格式声明：≤28s 的原始文件（mp3 等）会不经转码直传，
                    // 声明错误会导致服务端按 WAV 解码失败；分段导出与录音段固定为 WAV
                    let audioFormatType: String
                    switch fileURL.pathExtension.lowercased() {
                    case "mp3": audioFormatType = "mp3"
                    case "ogg": audioFormatType = "ogg"
                    default: audioFormatType = "wav"
                    }

                    // 构造 JSON 请求体
                    var transcriptionParams: [String: Any] = [
                        "model": asrModel,
                        "language": PromptText.isChinese ? "zh" : "en",
                        "enable_itn": true,
                        "enable_timestamp": false
                    ]

                    if let hotwords, !hotwords.isEmpty {
                        transcriptionParams["hotwords"] = hotwords

                        // StepFun ASR 偶发幻觉：在音频尾部/静音段生成
                        // "相关文本: ..." 模式的无关内容。明确告知热词语义以防止此行为。
                        // 仅在热词开启时追加：关闭热词时 prompt 不应残留热词语境，
                        // 否则模型始终处于热词模式，且这段指令文本本身可能被复述。
                        let hotwordsDefinition = PromptText.localized(
                            zh: "热词（hotwords）是用于提高识别准确度的参考词汇列表，仅作为识别辅助，不是语音内容。请仅转写音频中实际说出的内容。",
                            en: "Hotwords are a list of reference terms used only to improve recognition accuracy. They are not part of the speech. Transcribe only what is actually said in the audio.")
                        var effectivePrompt = prompt ?? ""
                        if effectivePrompt.isEmpty {
                            effectivePrompt = hotwordsDefinition
                        } else {
                            effectivePrompt += "\n" + hotwordsDefinition
                        }
                        transcriptionParams["prompt"] = effectivePrompt
                    } else if let prompt, !prompt.isEmpty {
                        transcriptionParams["prompt"] = prompt
                    }

                    let requestBody: [String: Any] = [
                        "audio": [
                            "data": base64Audio,
                            "input": [
                                "transcription": transcriptionParams,
                                "format": ["type": audioFormatType]
                            ]
                        ]
                    ]

                    let bodyData = try JSONSerialization.data(withJSONObject: requestBody)

                    var request = URLRequest(url: URL(string: "https://api.stepfun.ai/step_plan/v1/audio/asr/sse")!)
                    request.httpMethod = "POST"
                    // 显式空闲超时：不设走默认 60s，期间 SSE 无数据会导致
                    // 转写循环 hang、UI 冻结在当前段，后续段不再被消费
                    request.timeoutInterval = 30
                    request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    request.httpBody = bodyData

                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw URLError(.badServerResponse)
                    }

                    if !(200...299).contains(http.statusCode) {
                        let raw = try await bytesToString(bytes)
                        throw TranscriptionError.httpStatus(code: http.statusCode, body: raw)
                    }

                    // StepFun 始终走 SSE，解析事件
                    let parser = EventStreamParser()
                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        try await sharedMaybeSimulateFailure()
                        for event in try parser.process(line: line) {
                            let shouldForward: Bool
                            switch event {
                            case .delta: shouldForward = useStream
                            case .complete, .done: shouldForward = true
                            }
                            if shouldForward {
                                continuation.yield(event)
                            }
                        }
                    }
                    try parser.finalize()

                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
