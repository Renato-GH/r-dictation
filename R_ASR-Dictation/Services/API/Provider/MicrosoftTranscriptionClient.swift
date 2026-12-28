import Foundation

enum MicrosoftSpeechConfiguration {
    static let endpointAccount = "AZURE_FOUNDRY_ENDPOINT"
    private static let regionVariable = "AZURE_FOUNDRY_REGION"
    private static let defaultRegion = "swedencentral"

    static var defaultEndpoint: String { regionalEndpoint(defaultRegion) }

    enum ConfigurationError: LocalizedError {
        case invalidEndpoint

        var errorDescription: String? {
            String(localized: "The Microsoft endpoint isn’t valid. In Settings > Account, enter the HTTPS root address of your Azure Speech resource.")
        }
    }

    static func resolveTranscriptionURL() throws -> URL {
        let configuredEndpoint = APIKeyResolver.resolve(account: endpointAccount, environmentVariable: endpointAccount)
        let region = (ProcessInfo.processInfo.environment[regionVariable] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let fallback = region.isEmpty ? defaultEndpoint : regionalEndpoint(region)
        return try transcriptionURL(for: configuredEndpoint?.key ?? fallback)
    }

    static func transcriptionURL(for endpoint: String) throws -> URL {
        guard var components = URLComponents(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme == "https",
              let host = components.host?.lowercased(),
              host.hasSuffix(".cognitiveservices.azure.com") || host.hasSuffix(".api.cognitive.microsoft.com"),
              components.user == nil, components.password == nil, components.port == nil,
              components.query == nil, components.fragment == nil,
              components.percentEncodedPath.isEmpty || components.percentEncodedPath == "/"
        else {
            throw ConfigurationError.invalidEndpoint
        }
        components.path = "/speechtotext/transcriptions:transcribe"
        components.queryItems = [URLQueryItem(name: "api-version", value: "2025-10-15")]
        guard let url = components.url else { throw ConfigurationError.invalidEndpoint }
        return url
    }

    private static func regionalEndpoint(_ region: String) -> String {
        "https://\(region).api.cognitive.microsoft.com"
    }
}

nonisolated struct MicrosoftTranscriptionClient: TranscriptionProvider {
    static let modelID = "MAI-Transcribe-2.5"

    enum Style: String, Sendable {
        case verbatim
        case clean
    }

    let apiKey: String
    let endpoint: URL
    let style: Style
    let provider: APIProvider = .microsoft
    var modelName: String { Self.modelID }

    init(apiKey: String, endpoint: URL, style: Style = .verbatim) {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        precondition(!trimmed.isEmpty, "API Key 不能为空")
        self.apiKey = trimmed
        self.endpoint = endpoint
        self.style = style
    }

    private struct Response: Decodable {
        struct Phrase: Decodable {
            let text: String
        }

        private enum CodingKeys: String, CodingKey {
            case combinedPhrases, phrases, durationMilliseconds, error
        }

        let transcriptPhrases: [Phrase]

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let combined = try values.decodeIfPresent([Phrase].self, forKey: .combinedPhrases)
            let phrases = try values.decodeIfPresent([Phrase].self, forKey: .phrases)
            let duration = try values.decodeIfPresent(Int.self, forKey: .durationMilliseconds)
            guard !values.contains(.error), combined != nil || phrases != nil || duration != nil else {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: values.codingPath,
                    debugDescription: "Expected an Azure Speech transcription result"
                ))
            }
            transcriptPhrases = combined ?? phrases ?? []
        }
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    func streamTranscriptionEvents(
        fileURL: URL,
        requestID: String,
        prompt: String?,
        hotwords: [String]?,
        useStream: Bool
    ) -> AsyncThrowingStream<TranscriptionStreamEvent, Error> {
        streamTranscriptionEvents(fileURL: fileURL, requestID: requestID, prompt: prompt, hotwords: hotwords,
                                  useStream: useStream, useNativeCleanMode: style == .clean)
    }

    func streamTranscriptionEvents(
        fileURL: URL,
        requestID: String,
        prompt: String?,
        hotwords: [String]?,
        useStream: Bool, useNativeCleanMode: Bool
    ) -> AsyncThrowingStream<TranscriptionStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await sharedMaybeSimulateFailure()
                    let fileSize = try fileByteSize(for: fileURL)
                    let boundary = UUID().uuidString
                    let fields = try makeFields(hotwords: hotwords, useNativeCleanMode: useNativeCleanMode)
                    var request = makeRequest(fileURL: fileURL, boundary: boundary)

                    let networkResult: (data: Data, response: URLResponse)
                    if fileSize <= Self.inMemoryUploadThresholdBytes {
                        let (fileData, fileName, mimeType) = try loadFileData(fileURL: fileURL)
                        var form = MultipartFormDataBody(boundary: boundary)
                        for field in fields {
                            form = form.addingField(name: field.name, value: field.value)
                        }
                        form = form.addingFileField(
                            name: "audio",
                            fileName: fileName,
                            mimeType: mimeType,
                            fileData: fileData
                        )
                        request.httpBody = form.finalized()
                        // 区域和资源端点直接响应，避免重定向时转发订阅 Key。
                        networkResult = try await URLSession.shared.data(for: request, delegate: NoRedirect())
                    } else {
                        let body = try writeMultipartFormFile(
                            boundary: boundary,
                            fields: fields,
                            fileFieldName: "audio",
                            fileURL: fileURL
                        )
                        defer { try? FileManager.default.removeItem(at: body.bodyFileURL) }
                        request.setValue(String(body.contentLength), forHTTPHeaderField: "Content-Length")
                        networkResult = try await URLSession.shared.upload(
                            for: request,
                            fromFile: body.bodyFileURL,
                            delegate: NoRedirect()
                        )
                    }

                    let data = networkResult.data
                    let response = networkResult.response
                    guard let http = response as? HTTPURLResponse else {
                        throw URLError(.badServerResponse)
                    }
                    guard (200...299).contains(http.statusCode) else {
                        throw TranscriptionError.httpStatus(code: http.statusCode, body: String(decoding: data, as: UTF8.self))
                    }
                    guard let result = try? JSONDecoder().decode(Response.self, from: data) else {
                        throw TranscriptionError.malformedResponseBody(String(decoding: data, as: UTF8.self))
                    }

                    let text = result.transcriptPhrases
                        .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                        .joined(separator: " ")
                    if !text.isEmpty {
                        continuation.yield(.complete(text))
                    }
                    continuation.yield(.done)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static let inMemoryUploadThresholdBytes: Int64 = 5_000_000

    private func makeFields(hotwords: [String]?, useNativeCleanMode: Bool) throws -> [MultipartFormField] {
        var definition: [String: Any] = [
            "enhancedMode": [
                "enabled": true,
                "model": Self.modelID,
                "modelOptions": ["transcribeStyle": useNativeCleanMode ? Style.clean.rawValue : Style.verbatim.rawValue]
            ]
        ]
        if let hotwords, !hotwords.isEmpty {
            definition["phraseList"] = ["phrases": hotwords]
        }
        let definitionData = try JSONSerialization.data(withJSONObject: definition)
        return [MultipartFormField(
            name: "definition",
            value: String(decoding: definitionData, as: UTF8.self)
        )]
    }

    private func makeRequest(fileURL: URL, boundary: String) -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = dynamicTranscriptionTimeout(forFileURL: fileURL)
        request.setValue(apiKey, forHTTPHeaderField: "Ocp-Apim-Subscription-Key")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        return request
    }
}
