import Foundation

struct ChatAnswerPayload {
    let answerText: String
    let rawResponsePreview: String
    let debugInfo: [String: String]
}

struct TranscriptionPayload {
    let text: String
}

struct TTSPayload {
    let fileName: String
    let audioData: Data
    let format: String
    let sampleRate: Int?
    let debugInfo: [String: String]
}

protocol StudyBackend {
    func buildQuestionRequestData(
        settings: AppSettings,
        model: QuestionModelChoice,
        prompt: PromptBundle,
        imageDataURL: String?,
        stream: Bool
    ) throws -> Data

    func answerQuestion(
        settings: AppSettings,
        model: QuestionModelChoice,
        prompt: PromptBundle,
        imageDataURL: String?
    ) async throws -> ChatAnswerPayload

    func answerQuestionStream(
        settings: AppSettings,
        model: QuestionModelChoice,
        prompt: PromptBundle,
        imageDataURL: String?,
        onTextDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> ChatAnswerPayload

    func transcribeSegment(
        settings: AppSettings,
        segmentFileURL: URL,
        language: String
    ) async throws -> TranscriptionPayload

    func synthesizeLatestAnswer(
        settings: AppSettings,
        questionID: String,
        text: String
    ) async throws -> TTSPayload
}

enum DashScopeHTTPError: Error, LocalizedError {
    case missingAPIKey
    case invalidResponse
    case server(String)
    case missingAudioPayload

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "DashScope API key is missing."
        case .invalidResponse:
            return "DashScope returned an unexpected response."
        case let .server(message):
            return message
        case .missingAudioPayload:
            return "DashScope TTS returned no audio payload."
        }
    }
}

struct MockStudyBackend: StudyBackend {
    func buildQuestionRequestData(
        settings: AppSettings,
        model: QuestionModelChoice,
        prompt: PromptBundle,
        imageDataURL: String?,
        stream: Bool = false
    ) throws -> Data {
        try DashScopePayloadBuilder.buildQuestionRequestData(
            baseURL: settings.baseURL,
            model: model.dashScopeModelName,
            prompt: prompt,
            imageDataURL: imageDataURL,
            stream: stream
        )
    }

    func answerQuestion(
        settings: AppSettings,
        model: QuestionModelChoice,
        prompt: PromptBundle,
        imageDataURL: String?
    ) async throws -> ChatAnswerPayload {
        let suffix = imageDataURL == nil ? "未附图" : "已附图"
        let answer = "这是 \(model.dashScopeModelName) 的模拟回答。\(suffix)。问题 ID 为 \(prompt.questionID)。"
        return ChatAnswerPayload(
            answerText: answer,
            rawResponsePreview: answer,
            debugInfo: [
                "source": "mock"
            ]
        )
    }

    func answerQuestionStream(
        settings: AppSettings,
        model: QuestionModelChoice,
        prompt: PromptBundle,
        imageDataURL: String?,
        onTextDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> ChatAnswerPayload {
        let suffix = imageDataURL == nil ? "未附图" : "已附图"
        let chunks = [
            "这是 ",
            "\(model.dashScopeModelName) ",
            "的模拟流式回答。",
            "\(suffix)。",
            "问题 ID 为 \(prompt.questionID)。"
        ]
        for chunk in chunks {
            await onTextDelta(chunk)
        }
        let answer = chunks.joined()
        return ChatAnswerPayload(
            answerText: answer,
            rawResponsePreview: answer,
            debugInfo: [
                "source": "mock",
                "stream": "true",
                "chunkCount": "\(chunks.count)"
            ]
        )
    }

    func transcribeSegment(
        settings: AppSettings,
        segmentFileURL: URL,
        language: String
    ) async throws -> TranscriptionPayload {
        let name = segmentFileURL.lastPathComponent
        return TranscriptionPayload(text: "模拟 ASR 结果：\(name) 已按 180 秒分片处理。")
    }

    func synthesizeLatestAnswer(
        settings: AppSettings,
        questionID: String,
        text: String
    ) async throws -> TTSPayload {
        let fileName = "\(questionID)_latest_answer_mock.wav"
        let wavData = Self.makeSilentWAV(durationSeconds: 1, sampleRate: 24_000)
        return TTSPayload(
            fileName: fileName,
            audioData: wavData,
            format: "wav",
            sampleRate: 24_000,
            debugInfo: [
                "source": "mock",
                "format": "wav",
                "byteCount": "\(wavData.count)"
            ]
        )
    }

    private static func makeSilentWAV(durationSeconds: Int, sampleRate: Int) -> Data {
        let frameCount = durationSeconds * sampleRate
        let sampleData = Data(repeating: 0, count: frameCount * 2)
        let pcmSize = UInt32(sampleData.count)
        let sampleRateValue = UInt32(sampleRate)
        let byteRate = sampleRateValue * 2
        let blockAlign: UInt16 = 2
        let bitsPerSample: UInt16 = 16
        let riffSize = 36 + pcmSize

        var data = Data()
        data.append("RIFF".data(using: .ascii)!)
        data.append(contentsOf: withUnsafeBytes(of: riffSize.littleEndian, Array.init))
        data.append("WAVE".data(using: .ascii)!)
        data.append("fmt ".data(using: .ascii)!)
        data.append(contentsOf: withUnsafeBytes(of: UInt32(16).littleEndian, Array.init))
        data.append(contentsOf: withUnsafeBytes(of: UInt16(1).littleEndian, Array.init))
        data.append(contentsOf: withUnsafeBytes(of: UInt16(1).littleEndian, Array.init))
        data.append(contentsOf: withUnsafeBytes(of: sampleRateValue.littleEndian, Array.init))
        data.append(contentsOf: withUnsafeBytes(of: byteRate.littleEndian, Array.init))
        data.append(contentsOf: withUnsafeBytes(of: blockAlign.littleEndian, Array.init))
        data.append(contentsOf: withUnsafeBytes(of: bitsPerSample.littleEndian, Array.init))
        data.append("data".data(using: .ascii)!)
        data.append(contentsOf: withUnsafeBytes(of: pcmSize.littleEndian, Array.init))
        data.append(sampleData)
        return data
    }
}

struct DashScopeHTTPStudyBackend: StudyBackend {
    private let requestTimeoutInterval: TimeInterval = 180
    private let resourceTimeoutInterval: TimeInterval = 300

    func buildQuestionRequestData(
        settings: AppSettings,
        model: QuestionModelChoice,
        prompt: PromptBundle,
        imageDataURL: String?,
        stream: Bool = false
    ) throws -> Data {
        try DashScopePayloadBuilder.buildQuestionRequestData(
            baseURL: settings.baseURL,
            model: model.dashScopeModelName,
            prompt: prompt,
            imageDataURL: imageDataURL,
            stream: stream
        )
    }

    func answerQuestion(
        settings: AppSettings,
        model: QuestionModelChoice,
        prompt: PromptBundle,
        imageDataURL: String?
    ) async throws -> ChatAnswerPayload {
        let requestData = try buildQuestionRequestData(
            settings: settings,
            model: model,
            prompt: prompt,
            imageDataURL: imageDataURL,
            stream: false
        )
        let responseData = try await postJSON(
            url: compatibleChatURL(baseURL: settings.baseURL),
            apiKey: settings.apiKey,
            body: requestData,
            extraHeaders: [:]
        )
        let json = try parseJSONObject(responseData)
        guard let choices = json["choices"] as? [[String: Any]],
              let firstChoice = choices.first,
              let message = firstChoice["message"] as? [String: Any] else {
            throw DashScopeHTTPError.invalidResponse
        }
        let answerText = extractMessageText(message).trimmingCharacters(in: .whitespacesAndNewlines)
        return ChatAnswerPayload(
            answerText: answerText.isEmpty ? "[empty response]" : answerText,
            rawResponsePreview: String(decoding: responseData, as: UTF8.self),
            debugInfo: [
                "requestURL": compatibleChatURL(baseURL: settings.baseURL).absoluteString,
                "requestBodyBytes": "\(requestData.count)",
                "responseBytes": "\(responseData.count)",
                "requestTimeout": "\(Int(requestTimeoutInterval))",
                "resourceTimeout": "\(Int(resourceTimeoutInterval))"
            ]
        )
    }

    func answerQuestionStream(
        settings: AppSettings,
        model: QuestionModelChoice,
        prompt: PromptBundle,
        imageDataURL: String?,
        onTextDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> ChatAnswerPayload {
        let requestData = try buildQuestionRequestData(
            settings: settings,
            model: model,
            prompt: prompt,
            imageDataURL: imageDataURL,
            stream: true
        )
        let streamed = try await postJSONStream(
            url: compatibleChatURL(baseURL: settings.baseURL),
            apiKey: settings.apiKey,
            body: requestData,
            onTextDelta: onTextDelta
        )
        return ChatAnswerPayload(
            answerText: streamed.answerText.isEmpty ? "[empty response]" : streamed.answerText,
            rawResponsePreview: streamed.rawResponsePreview,
            debugInfo: [
                "requestURL": compatibleChatURL(baseURL: settings.baseURL).absoluteString,
                "requestBodyBytes": "\(requestData.count)",
                "requestTimeout": "\(Int(requestTimeoutInterval))",
                "resourceTimeout": "\(Int(resourceTimeoutInterval))",
                "stream": "true",
                "chunkCount": "\(streamed.chunkCount)",
                "responseTextBytes": "\(streamed.rawResponsePreview.lengthOfBytes(using: .utf8))"
            ].merging(streamed.debugInfo) { current, _ in current }
        )
    }

    func transcribeSegment(
        settings: AppSettings,
        segmentFileURL: URL,
        language: String
    ) async throws -> TranscriptionPayload {
        let audioDataURL = try fileToDataURL(segmentFileURL, fallbackMime: "audio/mpeg")
        let requestData = try DashScopePayloadBuilder.buildASRRequestData(
            model: settings.asrModel,
            audioDataURL: audioDataURL,
            language: language
        )
        let responseData = try await postJSON(
            url: compatibleChatURL(baseURL: settings.baseURL),
            apiKey: settings.apiKey,
            body: requestData,
            extraHeaders: [:]
        )
        let json = try parseJSONObject(responseData)
        guard let choices = json["choices"] as? [[String: Any]],
              let firstChoice = choices.first,
              let message = firstChoice["message"] as? [String: Any] else {
            throw DashScopeHTTPError.invalidResponse
        }
        let text = extractMessageText(message).trimmingCharacters(in: .whitespacesAndNewlines)
        return TranscriptionPayload(text: text)
    }

    func synthesizeLatestAnswer(
        settings: AppSettings,
        questionID: String,
        text: String
    ) async throws -> TTSPayload {
        let requestData = try DashScopePayloadBuilder.buildTTSRequestData(settings: settings, text: text)
        let responseData = try await postJSON(
            url: URL(string: "https://dashscope.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation")!,
            apiKey: settings.apiKey,
            body: requestData,
            extraHeaders: [:]
        )
        let json = try parseJSONObject(responseData)
        guard let output = json["output"] as? [String: Any],
              let audio = output["audio"] as? [String: Any] else {
            throw DashScopeHTTPError.invalidResponse
        }

        let formatHint = (audio["format"] as? String)?.lowercased()

        if let audioURLString = audio["url"] as? String,
           let audioURL = URL(string: audioURLString) {
            let secureAudioURL = upgradeToHTTPSIfNeeded(audioURL)
            let (data, response) = try await URLSession.shared.data(from: secureAudioURL)
            guard let httpResponse = response as? HTTPURLResponse, (200..<300).contains(httpResponse.statusCode) else {
                throw DashScopeHTTPError.missingAudioPayload
            }
            let mimeType = httpResponse.mimeType?.lowercased()
            let mimeExt = fileExtension(forMimeType: mimeType)
            let ext = secureAudioURL.pathExtension.isEmpty ? (mimeExt ?? formatHint ?? "wav") : secureAudioURL.pathExtension.lowercased()
            let format = detectAudioFormat(data: data, fallback: ext)
            let fileName = "\(questionID)_latest_answer.\(format)"
            let sampleRate = format == "pcm" ? 24_000 : nil
            return TTSPayload(
                fileName: fileName,
                audioData: data,
                format: format,
                sampleRate: sampleRate,
                debugInfo: [
                    "source": "audio.url",
                    "audioURL": audioURLString,
                    "downloadURL": secureAudioURL.absoluteString,
                    "mimeType": mimeType ?? "",
                    "formatHint": formatHint ?? "",
                    "detectedFormat": format,
                    "byteCount": "\(data.count)"
                ]
            )
        }

        if let dataString = audio["data"] as? String,
           let audioData = Data(base64Encoded: dataString) {
            let fallback = formatHint ?? "pcm"
            let format = detectAudioFormat(data: audioData, fallback: fallback)
            let fileName = "\(questionID)_latest_answer.\(format == "pcm" ? "wav" : format)"
            let sampleRate = format == "pcm" ? 24_000 : nil
            return TTSPayload(
                fileName: fileName,
                audioData: audioData,
                format: format,
                sampleRate: sampleRate,
                debugInfo: [
                    "source": "audio.data",
                    "formatHint": formatHint ?? "",
                    "detectedFormat": format,
                    "byteCount": "\(audioData.count)"
                ]
            )
        }

        throw DashScopeHTTPError.missingAudioPayload
    }

    private func compatibleChatURL(baseURL: String) -> URL {
        let normalized = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        return URL(string: normalized + "/chat/completions")!
    }

    private func postJSON(
        url: URL,
        apiKey: String,
        body: Data,
        extraHeaders: [String: String]
    ) async throws -> Data {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DashScopeHTTPError.missingAPIKey
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        for (key, value) in extraHeaders {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = requestTimeoutInterval
        configuration.timeoutIntervalForResource = resourceTimeoutInterval
        let session = URLSession(configuration: configuration)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            let nsError = error as NSError
            throw DashScopeHTTPError.server(
                "Transport error for \(url.absoluteString). bodyBytes=\(body.count), requestTimeout=\(Int(requestTimeoutInterval)), resourceTimeout=\(Int(resourceTimeoutInterval)), domain=\(nsError.domain), code=\(nsError.code), description=\(error.localizedDescription)"
            )
        }
        guard let httpResponse = response as? HTTPURLResponse else {
            throw DashScopeHTTPError.invalidResponse
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            let preview = String(decoding: data, as: UTF8.self)
            throw DashScopeHTTPError.server("HTTP \(httpResponse.statusCode): \(preview)")
        }
        return data
    }

    private func postJSONStream(
        url: URL,
        apiKey: String,
        body: Data,
        onTextDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> (answerText: String, rawResponsePreview: String, chunkCount: Int, debugInfo: [String: String]) {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DashScopeHTTPError.missingAPIKey
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = requestTimeoutInterval
        configuration.timeoutIntervalForResource = resourceTimeoutInterval
        let session = URLSession(configuration: configuration)

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            let nsError = error as NSError
            throw DashScopeHTTPError.server(
                "Transport error for \(url.absoluteString). bodyBytes=\(body.count), requestTimeout=\(Int(requestTimeoutInterval)), resourceTimeout=\(Int(resourceTimeoutInterval)), domain=\(nsError.domain), code=\(nsError.code), description=\(error.localizedDescription)"
            )
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw DashScopeHTTPError.invalidResponse
        }

        guard (200..<300).contains(httpResponse.statusCode) else {
            var responseText = ""
            for try await line in bytes.lines {
                responseText.append(line)
                responseText.append("\n")
            }
            throw DashScopeHTTPError.server("HTTP \(httpResponse.statusCode): \(responseText)")
        }

        var rawParts: [String] = []
        var visibleEmitted = ""
        var usageInfo: [String: String] = [:]
        var chunkCount = 0

        for try await line in bytes.lines {
            if line.isEmpty || line.hasPrefix(":") {
                continue
            }

            if line.hasPrefix("data:") {
                let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                let consumed = try await consumeSSEData(
                    payload,
                    rawParts: &rawParts,
                    visibleEmitted: &visibleEmitted,
                    usageInfo: &usageInfo,
                    chunkCount: &chunkCount,
                    onTextDelta: onTextDelta
                )
                if consumed {
                    break
                }
            }
        }

        let rawText = rawParts.joined()
        let finalText = stripThinkTags(from: rawText).trimmingCharacters(in: .whitespacesAndNewlines)
        return (
            answerText: finalText.isEmpty ? visibleEmitted.trimmingCharacters(in: .whitespacesAndNewlines) : finalText,
            rawResponsePreview: rawText,
            chunkCount: chunkCount,
            debugInfo: usageInfo
        )
    }

    private func consumeSSEData(
        _ payload: String,
        rawParts: inout [String],
        visibleEmitted: inout String,
        usageInfo: inout [String: String],
        chunkCount: inout Int,
        onTextDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> Bool {
        if payload == "[DONE]" {
            return true
        }
        guard let data = payload.data(using: .utf8) else {
            return false
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }

        if let usage = json["usage"] as? [String: Any] {
            for (key, value) in usage {
                usageInfo["usage.\(key)"] = String(describing: value)
            }
        }

        guard let choices = json["choices"] as? [[String: Any]],
              let firstChoice = choices.first,
              let delta = firstChoice["delta"] as? [String: Any] else {
            return false
        }

        let piece = extractDeltaText(delta)
        guard !piece.isEmpty else {
            return false
        }

        chunkCount += 1
        rawParts.append(piece)
        let rawTextSoFar = rawParts.joined()
        let visibleNow = visibleText(from: rawTextSoFar)
        if visibleNow.count > visibleEmitted.count {
            let deltaText = String(visibleNow.dropFirst(visibleEmitted.count))
            if !deltaText.isEmpty {
                await onTextDelta(deltaText)
            }
            visibleEmitted = visibleNow
        }
        return false
    }

    private func parseJSONObject(_ data: Data) throws -> [String: Any] {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DashScopeHTTPError.invalidResponse
        }
        return json
    }

    private func extractMessageText(_ message: [String: Any]) -> String {
        if let content = message["content"] as? String {
            return content
        }
        if let content = message["content"] as? [[String: Any]] {
            let texts = content.compactMap { item -> String? in
                if let text = item["text"] as? String {
                    return text
                }
                return nil
            }
            return texts.joined(separator: "\n")
        }
        return ""
    }

    private func extractDeltaText(_ delta: [String: Any]) -> String {
        if let content = delta["content"] as? String {
            return content
        }
        if let content = delta["content"] as? [[String: Any]] {
            return content.compactMap { item in
                item["text"] as? String
            }.joined(separator: "\n")
        }
        return ""
    }

    private func visibleText(from rawText: String) -> String {
        let cleaned = rawText.replacingOccurrences(
            of: "<think>.*?</think>",
            with: "",
            options: .regularExpression
        )
        if let openRange = cleaned.range(of: "<think>") {
            return String(cleaned[..<openRange.lowerBound])
        }
        return cleaned
    }

    private func stripThinkTags(from rawText: String) -> String {
        rawText.replacingOccurrences(
            of: "<think>.*?</think>",
            with: "",
            options: .regularExpression
        )
    }

    private func fileToDataURL(_ url: URL, fallbackMime: String) throws -> String {
        let data = try Data(contentsOf: url)
        let base64 = data.base64EncodedString()
        let mime = mimeType(for: url.pathExtension.lowercased()) ?? fallbackMime
        return "data:\(mime);base64,\(base64)"
    }

    private func mimeType(for extensionName: String) -> String? {
        switch extensionName {
        case "mp3":
            return "audio/mpeg"
        case "m4a":
            return "audio/mp4"
        case "wav":
            return "audio/wav"
        case "png":
            return "image/png"
        case "jpg", "jpeg":
            return "image/jpeg"
        default:
            return nil
        }
    }

    private func detectAudioFormat(data: Data, fallback: String) -> String {
        if data.starts(with: Data("RIFF".utf8)) {
            return "wav"
        }
        if data.starts(with: Data("ID3".utf8)) {
            return "mp3"
        }
        if let first = data.first, first == 0xFF, data.count > 1 {
            return "mp3"
        }
        return fallback.lowercased()
    }

    private func upgradeToHTTPSIfNeeded(_ url: URL) -> URL {
        guard url.scheme?.lowercased() == "http",
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        components.scheme = "https"
        return components.url ?? url
    }

    private func fileExtension(forMimeType mimeType: String?) -> String? {
        switch mimeType {
        case "audio/wav", "audio/x-wav", "audio/wave":
            return "wav"
        case "audio/mpeg", "audio/mp3":
            return "mp3"
        case "audio/ogg", "application/ogg":
            return "ogg"
        default:
            return nil
        }
    }
}

enum DashScopePayloadBuilder {
    static func buildQuestionRequestData(
        baseURL: String,
        model: String,
        prompt: PromptBundle,
        imageDataURL: String?,
        stream: Bool = false
    ) throws -> Data {
        var messages: [[String: Any]] = [
            ["role": "system", "content": prompt.systemPrompt],
            [
                "role": "user",
                "content": [[
                    "type": "text",
                    "text": prompt.stableContext,
                    "cache_control": ["type": "ephemeral"]
                ]]
            ]
        ]

        if let imageDataURL, !imageDataURL.isEmpty {
            messages.append([
                "role": "user",
                "content": [
                    ["type": "text", "text": prompt.userQuestionPrompt],
                    ["type": "image_url", "image_url": ["url": imageDataURL]]
                ]
            ])
        } else {
            messages.append([
                "role": "user",
                "content": prompt.userQuestionPrompt
            ])
        }

        var payload: [String: Any] = [
            "model": model,
            "messages": messages,
            "max_tokens": 1800,
            "temperature": 0.3,
            "stream": stream
        ]
        if stream {
            payload["stream_options"] = ["include_usage": true]
        }
        return try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted])
    }

    static func buildASRRequestData(model: String, audioDataURL: String, language: String) throws -> Data {
        let payload: [String: Any] = [
            "model": model,
            "messages": [[
                "role": "user",
                "content": [[
                    "type": "input_audio",
                    "input_audio": ["data": audioDataURL]
                ]]
            ]],
            "stream": false,
            "extra_body": ["asr_options": ["language": language, "enable_itn": true]]
        ]
        return try JSONSerialization.data(withJSONObject: payload, options: [])
    }

    static func buildTTSRequestData(settings: AppSettings, text: String) throws -> Data {
        let payload: [String: Any] = [
            "model": settings.ttsModel,
            "input": [
                "text": text,
                "voice": settings.ttsVoice,
                "language_type": settings.ttsLanguageType
            ]
        ]
        return try JSONSerialization.data(withJSONObject: payload, options: [])
    }
}
