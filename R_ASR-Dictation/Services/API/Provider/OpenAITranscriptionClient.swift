import Foundation

nonisolated struct OpenAITranscriptionClient: TranscriptionProvider {
    static let modelID = "gpt-transcribe"

    let apiKey: String
    let provider: APIProvider = .openAI
    var modelName: String { Self.modelID }

    init(apiKey: String) {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        precondition(!trimmed.isEmpty, "API Key 不能为空")
        self.apiKey = trimmed
    }

    func streamTranscriptionEvents(
        fileURL: URL, requestID: String, prompt: String?, hotwords: [String]?, useStream: Bool
    ) -> AsyncThrowingStream<TranscriptionStreamEvent, Error> {
        if useStream {
            return fileTranscriptionEvents(useStream: true) {
                try makeRequest(fileURL: fileURL, prompt: prompt, hotwords: hotwords, useStream: true)
            } parseText: { body in
                try extractTextFromJSONResponse(body) ?? ""
            } readStream: { bytes, continuation in
                let parser = EventStreamParser()
                for try await line in bytes.lines {
                    try Task.checkCancellation()
                    let events = try parser.process(line: line)
                    for event in events { continuation.yield(event) }
                    if events.contains(.done) { return }
                }
                try parser.finalize()
                throw TranscriptionError.malformedResponseBody(String(localized: "The OpenAI transcription stream ended without transcript.text.done"))
            }
        }

        return streamNonStreaming(fileURL: fileURL, prompt: prompt, hotwords: hotwords)
    }

    private func streamNonStreaming(
        fileURL: URL,
        prompt: String?,
        hotwords: [String]?
    ) -> AsyncThrowingStream<TranscriptionStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await sharedMaybeSimulateFailure()
                    let fileSize = try fileByteSize(for: fileURL)
                    if fileSize > Self.inMemoryUploadThresholdBytes {
                        try await performLargeFileNonStreaming(
                            fileURL: fileURL,
                            prompt: prompt,
                            hotwords: hotwords,
                            continuation: continuation
                        )
                    } else {
                        try await performInMemoryNonStreaming(
                            fileURL: fileURL,
                            prompt: prompt,
                            hotwords: hotwords,
                            continuation: continuation
                        )
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static let inMemoryUploadThresholdBytes: Int64 = 5_000_000

    private func performInMemoryNonStreaming(
        fileURL: URL,
        prompt: String?,
        hotwords: [String]?,
        continuation: AsyncThrowingStream<TranscriptionStreamEvent, Error>.Continuation
    ) async throws {
        let request = try makeRequest(fileURL: fileURL, prompt: prompt, hotwords: hotwords, useStream: false)
        let (data, response) = try await URLSession.shared.data(for: request)
        try handleNonStreamingResponse(data: data, response: response, continuation: continuation)
    }

    private func performLargeFileNonStreaming(
        fileURL: URL,
        prompt: String?,
        hotwords: [String]?,
        continuation: AsyncThrowingStream<TranscriptionStreamEvent, Error>.Continuation
    ) async throws {
        let boundary = UUID().uuidString
        let fields = makeFields(prompt: prompt, hotwords: hotwords, useStream: false)
        let body = try writeMultipartFormFile(
            boundary: boundary,
            fields: fields,
            fileFieldName: "file",
            fileURL: fileURL
        )
        defer { try? FileManager.default.removeItem(at: body.bodyFileURL) }

        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/audio/transcriptions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = dynamicTranscriptionTimeout(forFileURL: fileURL)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue(String(body.contentLength), forHTTPHeaderField: "Content-Length")

        let (data, response) = try await URLSession.shared.upload(for: request, fromFile: body.bodyFileURL)
        try handleNonStreamingResponse(data: data, response: response, continuation: continuation)
    }

    private func handleNonStreamingResponse(
        data: Data,
        response: URLResponse,
        continuation: AsyncThrowingStream<TranscriptionStreamEvent, Error>.Continuation
    ) throws {
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard (200...299).contains(http.statusCode) else {
            throw TranscriptionError.httpStatus(code: http.statusCode, body: String(decoding: data, as: UTF8.self))
        }

        let text = try extractTextFromJSONResponse(String(decoding: data, as: UTF8.self)) ?? ""
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            continuation.yield(.complete(text))
        }
        continuation.yield(.done)
    }

    private func makeFields(prompt: String?, hotwords: [String]?, useStream: Bool) -> [MultipartFormField] {
        var fields: [MultipartFormField] = [
            MultipartFormField(name: "model", value: Self.modelID),
            MultipartFormField(name: "response_format", value: "json"),
            MultipartFormField(name: "stream", value: useStream ? "true" : "false")
        ]
        if let prompt, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fields.append(MultipartFormField(name: "prompt", value: prompt))
        }
        let forbidden = CharacterSet(charactersIn: "<>\r\n")
        for word in hotwords ?? [] {
            let keyword = word.components(separatedBy: forbidden).joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !keyword.isEmpty {
                fields.append(MultipartFormField(name: "keywords[]", value: keyword))
            }
        }
        return fields
    }

    private func makeRequest(fileURL: URL, prompt: String?, hotwords: [String]?, useStream: Bool) throws -> URLRequest {
        let (fileData, fileName, mimeType) = try loadFileData(fileURL: fileURL)
        var form = MultipartFormDataBody(boundary: UUID().uuidString)
        for field in makeFields(prompt: prompt, hotwords: hotwords, useStream: useStream) {
            form = form.addingField(name: field.name, value: field.value)
        }
        form = form.addingFileField(name: "file", fileName: fileName, mimeType: mimeType, fileData: fileData)

        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/audio/transcriptions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = dynamicTranscriptionTimeout(forFileURL: fileURL)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(form.boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = form.finalized()
        return request
    }
}
