@preconcurrency import AVFoundation
import Foundation
import os.log

nonisolated struct GoogleTranscriptionClient: TranscriptionProvider {
    static let modelID = "gemini-transcribe-1"
    static let filesAPIThresholdBytes: Int64 = 15_000_000
    private static let vocabularyLimit = 1_000
    private static let logger = Logger(subsystem: "io.github.renato-gh.R-ASR-Dictation", category: "GoogleTranscriptionClient")

    enum Mode: String, Sendable {
        case verbatim
        case smart
    }

    let apiKey: String
    let mode: Mode
    let provider: APIProvider = .google
    var modelName: String { Self.modelID }

    init(apiKey: String, mode: Mode = .verbatim) {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        precondition(!trimmed.isEmpty, "API Key 不能为空")
        self.apiKey = trimmed
        self.mode = mode
    }

    private struct Content: Decodable {
        let type: String
        let text: String?
    }

    private struct Step: Decodable {
        let type: String
        let content: [Content]?

        func texts(body: String) throws -> [String] {
            guard type == "model_output" else { return [] }
            return try (content ?? []).filter { $0.type == "text" }.map {
                guard let text = $0.text else { throw TranscriptionError.malformedResponseBody(body) }
                return text
            }
        }
    }

    private struct Response: Decodable {
        let status: String?
        /// 没识别出语音时 Google 会省略该字段
        let steps: [Step]?
    }

    /// 只供空结果日志使用，与 Response 分开解码：用量字段变化不应影响转写
    private struct UsageResponse: Decodable {
        struct Usage: Decodable {
            let total_input_tokens: Int?
            let total_output_tokens: Int?
        }

        let usage: Usage?
    }

    private struct Event: Decodable {
        struct Interaction: Decodable {
            let status: String?
        }

        let event_type: String?
        let step: Step?
        let delta: Content?
        let status: String?
        let interaction: Interaction?
    }

    private struct FileResource: Decodable, Sendable {
        let name: String?
        let uri: String?
        let mimeType: String?
        let state: String?
    }

    private struct UploadResponse: Decodable, Sendable {
        let file: FileResource?
        let name: String?
        let uri: String?
        let mimeType: String?
        let state: String?

        func resource() -> FileResource {
            FileResource(
                name: file?.name ?? name,
                uri: file?.uri ?? uri,
                mimeType: file?.mimeType ?? mimeType,
                state: file?.state ?? state
            )
        }
    }

    func streamTranscriptionEvents(
        fileURL: URL, requestID: String, prompt: String?, hotwords: [String]?, useStream: Bool
    ) -> AsyncThrowingStream<TranscriptionStreamEvent, Error> {
        streamTranscriptionEvents(fileURL: fileURL, requestID: requestID, prompt: prompt, hotwords: hotwords,
                                  useStream: useStream, useNativeCleanMode: mode == .smart)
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
                var remoteNameForCleanup: String?
                defer {
                    if let remoteName = remoteNameForCleanup {
                        let key = apiKey
                        Task.detached(priority: .utility) {
                            await Self.deleteRemoteFile(name: remoteName, apiKey: key)
                        }
                    }
                }

                do {
                    try await sharedMaybeSimulateFailure()
                    let fileSize = try fileByteSize(for: fileURL)
                    let request: URLRequest
                    if fileSize > Self.filesAPIThresholdBytes {
                        let mimeType = try validatedMIMEType(for: fileURL)
                        var uploaded = try await uploadFile(fileURL: fileURL, fileSize: fileSize, mimeType: mimeType)
                        guard let remoteName = uploaded.name, Self.isValidRemoteFileName(remoteName) else {
                            throw TranscriptionError.malformedResponseBody(String(localized: "Google Files API returned an invalid file name"))
                        }
                        remoteNameForCleanup = remoteName
                        uploaded = try await Self.waitUntilActive(uploaded, apiKey: apiKey)
                        guard let uri = uploaded.uri, !uri.isEmpty else {
                            throw TranscriptionError.malformedResponseBody(String(localized: "The Google Files API response has no uri"))
                        }

                        let input: [[String: Any]] = [[
                            "type": "audio",
                            "uri": uri,
                            "mime_type": uploaded.mimeType ?? mimeType
                        ]]
                        request = try makeInteractionRequest(
                            input: input,
                            hotwords: hotwords,
                            useStream: useStream,
                            useNativeCleanMode: useNativeCleanMode,
                            timeout: dynamicTranscriptionTimeout(forFileURL: fileURL, minimum: 120, maximum: 600)
                        )
                    } else {
                        request = try makeInlineRequest(
                            fileURL: fileURL,
                            hotwords: hotwords,
                            useStream: useStream,
                            useNativeCleanMode: useNativeCleanMode
                        )
                    }

                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw URLError(.badServerResponse)
                    }
                    guard (200...299).contains(http.statusCode) else {
                        throw TranscriptionError.httpStatus(
                            code: http.statusCode,
                            body: try await bytesToString(bytes)
                        )
                    }

                    if useStream {
                        try await Self.readStream(bytes, continuation)
                    } else {
                        let body = try await bytesToString(bytes)
                        let text = try Self.parseText(body)
                        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Self.logEmptyResult(body: body, fileURL: fileURL)
                        } else {
                            continuation.yield(.complete(text))
                        }
                        continuation.yield(.done)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func makeInlineRequest(
        fileURL: URL,
        hotwords: [String]?,
        useStream: Bool,
        useNativeCleanMode: Bool
    ) throws -> URLRequest {
        let (fileData, _, mimeType) = try loadFileData(fileURL: fileURL)
        let input: [[String: Any]] = [[
            "type": "audio",
            "data": fileData.base64EncodedString(),
            "mime_type": mimeType
        ]]
        return try makeInteractionRequest(
            input: input,
            hotwords: hotwords,
            useStream: useStream,
            useNativeCleanMode: useNativeCleanMode,
            timeout: dynamicTranscriptionTimeout(forFileURL: fileURL)
        )
    }

    private func validatedMIMEType(for fileURL: URL) throws -> String {
        let ext = fileURL.pathExtension.lowercased()
        guard let mimeType = ASRAudioFilePolicy.mimeType(forExtension: ext) else {
            throw TranscriptionError.unsupportedFileExtension(fileURL.pathExtension.isEmpty ? nil : fileURL.pathExtension)
        }
        return mimeType
    }

    private func uploadFile(fileURL: URL, fileSize: Int64, mimeType: String) async throws -> FileResource {
        let displayName = fileURL.lastPathComponent.isEmpty ? "audio.\(fileURL.pathExtension.lowercased())" : fileURL.lastPathComponent
        let startBody: [String: Any] = ["file": ["display_name": displayName]]

        var startRequest = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/upload/v1beta/files")!)
        startRequest.httpMethod = "POST"
        startRequest.timeoutInterval = 60
        startRequest.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        startRequest.setValue("resumable", forHTTPHeaderField: "X-Goog-Upload-Protocol")
        startRequest.setValue("start", forHTTPHeaderField: "X-Goog-Upload-Command")
        startRequest.setValue(String(fileSize), forHTTPHeaderField: "X-Goog-Upload-Header-Content-Length")
        startRequest.setValue(mimeType, forHTTPHeaderField: "X-Goog-Upload-Header-Content-Type")
        startRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        startRequest.httpBody = try JSONSerialization.data(withJSONObject: startBody)

        let (startData, startResponse) = try await URLSession.shared.data(for: startRequest)
        guard let startHTTP = startResponse as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard (200...299).contains(startHTTP.statusCode) else {
            throw TranscriptionError.httpStatus(
                code: startHTTP.statusCode,
                body: String(decoding: startData, as: UTF8.self)
            )
        }
        guard let uploadURLString = startHTTP.value(forHTTPHeaderField: "x-goog-upload-url"),
              let uploadURL = URL(string: uploadURLString),
              uploadURL.scheme?.lowercased() == "https",
              let uploadHost = uploadURL.host?.lowercased(),
              uploadHost == "generativelanguage.googleapis.com" || uploadHost.hasSuffix(".googleapis.com") else {
            throw TranscriptionError.malformedResponseBody(String(localized: "Google Files API didn’t return a valid x-goog-upload-url"))
        }

        var uploadRequest = URLRequest(url: uploadURL)
        uploadRequest.httpMethod = "POST"
        uploadRequest.timeoutInterval = dynamicTranscriptionTimeout(forFileURL: fileURL, minimum: 120, maximum: 600)
        uploadRequest.setValue(String(fileSize), forHTTPHeaderField: "Content-Length")
        uploadRequest.setValue(mimeType, forHTTPHeaderField: "Content-Type")
        uploadRequest.setValue("0", forHTTPHeaderField: "X-Goog-Upload-Offset")
        uploadRequest.setValue("upload, finalize", forHTTPHeaderField: "X-Goog-Upload-Command")

        let accessed = fileURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                fileURL.stopAccessingSecurityScopedResource()
            }
        }

        let (uploadData, uploadResponse) = try await URLSession.shared.upload(for: uploadRequest, fromFile: fileURL)
        guard let uploadHTTP = uploadResponse as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard (200...299).contains(uploadHTTP.statusCode) else {
            throw TranscriptionError.httpStatus(
                code: uploadHTTP.statusCode,
                body: String(decoding: uploadData, as: UTF8.self)
            )
        }

        let decoded: UploadResponse
        do {
            decoded = try JSONDecoder().decode(UploadResponse.self, from: uploadData)
        } catch {
            throw TranscriptionError.malformedResponseBody(String(decoding: uploadData, as: UTF8.self))
        }
        let resource = decoded.resource()
        guard let name = resource.name, Self.isValidRemoteFileName(name) else {
            throw TranscriptionError.malformedResponseBody(String(localized: "Google Files API returned an invalid file name"))
        }
        return resource
    }

    private static func waitUntilActive(_ initial: FileResource, apiKey: String) async throws -> FileResource {
        guard let initialName = initial.name, isValidRemoteFileName(initialName) else {
            throw TranscriptionError.malformedResponseBody(String(localized: "Google Files API returned an invalid file name"))
        }
        var current = initial
        let deadline = Date().addingTimeInterval(120)

        while true {
            try Task.checkCancellation()
            switch current.state?.uppercased() {
            case nil, "ACTIVE":
                return current
            case "FAILED":
                throw TranscriptionError.malformedResponseBody(String(localized: "Google Files API couldn’t process the audio"))
            case "PROCESSING":
                break
            default:
                throw TranscriptionError.malformedResponseBody(String(localized: "Google Files API returned an unknown state: \(current.state ?? "nil")"))
            }

            if Date() >= deadline {
                throw TranscriptionError.malformedResponseBody(String(localized: "Google Files API timed out processing the audio"))
            }
            try await Task.sleep(nanoseconds: 1_500_000_000)
            try Task.checkCancellation()

            var request = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/\(initialName)")!)
            request.httpMethod = "GET"
            request.timeoutInterval = 30
            request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw URLError(.badServerResponse)
            }
            guard (200...299).contains(http.statusCode) else {
                throw TranscriptionError.httpStatus(
                    code: http.statusCode,
                    body: String(decoding: data, as: UTF8.self)
                )
            }
            let decoded: UploadResponse
            do {
                decoded = try JSONDecoder().decode(UploadResponse.self, from: data)
            } catch {
                throw TranscriptionError.malformedResponseBody(String(decoding: data, as: UTF8.self))
            }
            let polled = decoded.resource()
            guard polled.name == nil || polled.name == initialName else {
                throw TranscriptionError.malformedResponseBody(String(localized: "Google Files API returned a different file name while polling"))
            }
            let polledURI = polled.uri.flatMap { $0.isEmpty ? nil : $0 }
            current = FileResource(
                name: initialName,
                uri: polledURI ?? current.uri,
                mimeType: polled.mimeType ?? current.mimeType,
                state: polled.state ?? current.state
            )
        }
    }

    private static func deleteRemoteFile(name: String, apiKey: String) async {
        guard isValidRemoteFileName(name) else { return }
        var request = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/\(name)")!)
        request.httpMethod = "DELETE"
        request.timeoutInterval = 15
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        _ = try? await URLSession.shared.data(for: request)
    }

    private static func isValidRemoteFileName(_ name: String) -> Bool {
        guard name.hasPrefix("files/") else { return false }
        let suffix = name.dropFirst("files/".count)
        guard !suffix.isEmpty, !suffix.contains(".."), !suffix.contains("/"),
              suffix != ".", !suffix.hasPrefix("."), !suffix.hasSuffix(".") else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_~."))
        return suffix.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private func makeInteractionRequest(
        input: [[String: Any]],
        hotwords: [String]?,
        useStream: Bool,
        useNativeCleanMode: Bool,
        timeout: TimeInterval
    ) throws -> URLRequest {
        let vocabulary = Array((hotwords ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .prefix(Self.vocabularyLimit))
        var config: [String: Any] = [
            "mode": useNativeCleanMode ? Mode.smart.rawValue as Any : ["type": Mode.verbatim.rawValue]
        ]
        if !vocabulary.isEmpty {
            config["custom_vocabulary"] = vocabulary
        }
        let body: [String: Any] = [
            "model": Self.modelID,
            "input": input,
            "store": false,
            "stream": useStream,
            "generation_config": ["transcription_config": config]
        ]

        var request = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/interactions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private static func parseText(_ body: String) throws -> String {
        guard let result = try? JSONDecoder().decode(Response.self, from: Data(body.utf8)),
              result.status == nil || result.status == "completed" else {
            throw TranscriptionError.malformedResponseBody(body)
        }
        guard let steps = result.steps else {
            // 明确 completed 才当作「这段没有语音」，状态不明时仍报错
            guard result.status == "completed" else {
                throw TranscriptionError.malformedResponseBody(body)
            }
            return ""
        }
        return try steps.flatMap { try $0.texts(body: body) }.joined()
    }

    /// 空结果不再提示用户，留一条日志供排查漏识别：段长较长却没有输出时值得怀疑
    private static func logEmptyResult(body: String, fileURL: URL) {
        let usage = (try? JSONDecoder().decode(UsageResponse.self, from: Data(body.utf8)))?.usage
        let inputTokens = usage?.total_input_tokens.map(String.init) ?? "unknown"
        let outputTokens = usage?.total_output_tokens.map(String.init) ?? "unknown"
        let duration = audioDuration(of: fileURL).map { String(format: "%.1f", $0) } ?? "unknown"
        logger.notice("Empty transcription result: segment length (s) \(duration, privacy: .public), input tokens \(inputTokens, privacy: .public), output tokens \(outputTokens, privacy: .public)")
    }

    private static func audioDuration(of fileURL: URL) -> TimeInterval? {
        fileURL.withSecurityScopedAccess {
            guard let audioFile = try? AVAudioFile(forReading: fileURL) else { return nil }
            let sampleRate = audioFile.processingFormat.sampleRate
            guard sampleRate > 0 else { return nil }
            return Double(audioFile.length) / sampleRate
        }
    }

    private static func readStream(
        _ bytes: URLSession.AsyncBytes,
        _ continuation: AsyncThrowingStream<TranscriptionStreamEvent, Error>.Continuation
    ) async throws {
        let decoder = JSONDecoder()
        var eventName: String?
        for try await line in bytes.lines {
            try Task.checkCancellation()
            if line.hasPrefix("event:") {
                eventName = line.dropFirst("event:".count).trimmingCharacters(in: .whitespaces)
                continue
            }
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
            guard let event = try? decoder.decode(Event.self, from: Data(payload.utf8)),
                  let kind = event.event_type ?? eventName else {
                throw TranscriptionError.malformedResponseBody(payload)
            }
            eventName = nil
            switch kind {
            case "step.start":
                guard let step = event.step else { throw TranscriptionError.malformedResponseBody(payload) }
                for text in try step.texts(body: payload) where !text.isEmpty {
                    continuation.yield(.delta(text))
                }
            case "step.delta":
                guard let delta = event.delta else { throw TranscriptionError.malformedResponseBody(payload) }
                if delta.type == "text" {
                    guard let text = delta.text else { throw TranscriptionError.malformedResponseBody(payload) }
                    if !text.isEmpty { continuation.yield(.delta(text)) }
                }
            case "interaction.completed":
                if let status = event.interaction?.status ?? event.status, status != "completed" {
                    throw TranscriptionError.malformedResponseBody(payload)
                }
                continuation.yield(.done)
                return
            case "interaction.status_update":
                if let status = event.interaction?.status ?? event.status,
                   ["failed", "cancelled", "incomplete"].contains(status) {
                    throw TranscriptionError.malformedResponseBody(payload)
                }
            case "error", "interaction.failed", "interaction.cancelled":
                throw TranscriptionError.malformedResponseBody(payload)
            default:
                break
            }
        }
        throw TranscriptionError.malformedResponseBody(String(localized: "The Google transcription stream ended without interaction.completed"))
    }
}
