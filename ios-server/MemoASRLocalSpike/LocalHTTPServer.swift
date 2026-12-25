import Foundation
import Network

struct ServerLogEntry: Identifiable, Sendable {
    let id = UUID()
    let timestamp: Date
    let method: String
    let path: String
    let status: Int
    let appState: String
    let elapsedMs: Int
    let summary: String
}

struct HealthResponse: Codable, Sendable {
    let ok: Bool
    let port: UInt16
    let uptimeSec: Int
    let heartbeatCount: Int
    let appState: String
    let bgLocationActive: Bool
    let locationAuth: String
    let modelState: String
    let activeEngine: String
    let engineStates: [String: String]
    let translationEngine: String
    let translationStates: [String: String]
    let llmModel: String
    let llmStates: [String: String]
    let availableMemoryMB: Int
    let thermalState: String
    let localIPs: [LocalAddressInfo]
    let hasRecordedSample: Bool
    let installedTranslationPacks: [String]
}

struct TranslateRequestBody: Decodable {
    let text: String
    let source: String?
    let target: String?
    let engine: String?
}

struct EngineSelectRequest: Decodable {
    let engine: String
    let load: Bool?
}

struct EngineSelectResponse: Codable, Sendable {
    let ok: Bool
    let activeEngine: String
    let engineStates: [String: String]
}

struct TranslationEngineSelectRequest: Decodable {
    let engine: String
    let load: Bool?
}

struct TranslationEngineSelectResponse: Codable, Sendable {
    let ok: Bool
    let activeTranslationEngine: String
    let translationStates: [String: String]
}

struct LLMChatRequestBody: Decodable {
    let messages: [LLMChatMessageDTO]?
    let prompt: String?
    let system: String?
    let maxTokens: Int?
    let reset: Bool?
    let model: String?
}

struct LLMModelActionRequest: Decodable {
    let model: String?
    let action: String?
    let load: Bool?
}

struct LLMModelActionResponse: Codable, Sendable {
    let ok: Bool
    let activeLLM: String
    let llmStates: [String: String]
}

struct LLMReplySuggestRequestBody: Decodable {
    let recentTurns: [ConversationTurn]?
    let lastUtterance: String?
    let translatedUtterance: String?
    let replyLanguage: String?
    let count: Int?
    let tone: String?
}

struct OpenAIChatRequest: Decodable {
    let model: String?
    let messages: [LLMChatMessageDTO]
    let max_tokens: Int?
}

struct OpenAIChatMessage: Codable, Sendable {
    let role: String
    let content: String
}

struct OpenAIChatChoice: Codable, Sendable {
    let index: Int
    let message: OpenAIChatMessage
    let finish_reason: String
}

struct OpenAIChatUsage: Codable, Sendable {
    let prompt_tokens: Int
    let completion_tokens: Int
    let total_tokens: Int
}

struct OpenAIChatResponse: Codable, Sendable {
    let id: String
    let object: String
    let created: Int
    let model: String
    let choices: [OpenAIChatChoice]
    let usage: OpenAIChatUsage
}

struct LanguageSyncRequest: Decodable {
    let lang: String?
    let target: String?
}

struct LanguageSyncResponse: Codable, Sendable {
    let ok: Bool
    let sourceLanguage: String
    let targetLanguage: String
}

struct LogItemDTO: Codable, Sendable {
    let timestamp: String
    let method: String
    let path: String
    let status: Int
    let appState: String
    let elapsedMs: Int
    let summary: String
}

struct LogsResponse: Codable, Sendable {
    let ok: Bool
    let activeEngine: String
    let appState: String
    let requestCount: Int
    let recentCaptions: [MemoASRActivityAttributes.CaptionItem]
    let logs: [LogItemDTO]
}

struct ErrorResponse: Codable, Sendable {
    let ok: Bool
    let error: String
}

struct SnapshotProvider: Sendable {
    let getSnapshot: @MainActor @Sendable () -> (
        uptimeSec: Int,
        heartbeatCount: Int,
        appState: String,
        bgLocationActive: Bool,
        locationAuth: String
    )
    let onLog: @MainActor @Sendable (ServerLogEntry) -> Void
    let onInferenceStart: @MainActor @Sendable (_ endpoint: String, _ language: String?) -> Void
    let onInferenceFinish: @MainActor @Sendable (_ result: ASRRunResult?, _ error: String?) -> Void
    let onRemotePhase: @MainActor @Sendable (_ phase: String, _ label: String) -> Void
    let onEngineSelect: @MainActor @Sendable (_ backend: ASRBackend, _ shouldLoad: Bool) -> Void
    let onTranslationEngineSelect: @MainActor @Sendable (_ backend: TranslationBackend, _ shouldLoad: Bool) -> Void
    let onLLMModelAction: @MainActor @Sendable (_ model: LocalLLMModel, _ action: String) -> Void
    let onLanguageSync: @MainActor @Sendable (_ source: String?, _ target: String?) -> Void
    let getLogs: @MainActor @Sendable () -> LogsResponse
}

final class LocalHTTPServer: @unchecked Sendable {
    static let defaultPort: UInt16 = 18649
    private static let maxBodyBytes = 20 * 1024 * 1024 // 20 MB

    private let port: UInt16
    private let asrEngine: ASREngine
    private let translationService: AppleTranslationService
    private let localLLMService: LocalLLMService
    private let streamManager: RealtimeStreamManager
    private let snapshotProvider: SnapshotProvider
    private let queue = DispatchQueue(label: "com.memolocal.httpserver")
    private var listener: NWListener?
    private let onStateChange: @MainActor @Sendable (Bool, String?) -> Void

    init(
        port: UInt16 = defaultPort,
        asrEngine: ASREngine,
        translationService: AppleTranslationService,
        localLLMService: LocalLLMService,
        streamManager: RealtimeStreamManager,
        snapshotProvider: SnapshotProvider,
        onStateChange: @escaping @MainActor @Sendable (Bool, String?) -> Void
    ) {
        self.port = port
        self.asrEngine = asrEngine
        self.translationService = translationService
        self.localLLMService = localLLMService
        self.streamManager = streamManager
        self.snapshotProvider = snapshotProvider
        self.onStateChange = onStateChange
    }

    func start() {
        queue.async { [weak self] in
            guard let self, self.listener == nil else { return }
            guard let nwPort = NWEndpoint.Port(rawValue: self.port) else {
                Task { @MainActor in
                    self.onStateChange(false, "잘못된 포트 번호")
                }
                return
            }

            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true

            do {
                let listener = try NWListener(using: params, on: nwPort)
                listener.stateUpdateHandler = { [weak self] newState in
                    guard let self else { return }
                    switch newState {
                    case .ready:
                        Task { @MainActor in self.onStateChange(true, nil) }
                    case .failed(let error):
                        self.listener?.cancel()
                        self.listener = nil
                        Task { @MainActor in self.onStateChange(false, error.localizedDescription) }
                    case .cancelled:
                        Task { @MainActor in self.onStateChange(false, nil) }
                    default:
                        break
                    }
                }
                listener.newConnectionHandler = { [weak self] connection in
                    self?.handleConnection(connection)
                }
                self.listener = listener
                listener.start(queue: self.queue)
            } catch {
                Task { @MainActor in
                    self.onStateChange(false, error.localizedDescription)
                }
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.listener?.cancel()
            self.listener = nil
            Task { @MainActor in
                self.onStateChange(false, nil)
            }
        }
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveRequest(on: connection, buffer: Data())
    }

    private func receiveRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] content, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }

            if let error {
                print("[HTTPServer] receive error: \(error)")
                connection.cancel()
                return
            }

            var data = buffer
            if let content, !content.isEmpty {
                data.append(content)
            }

            if data.count > Self.maxBodyBytes + 65536 {
                self.sendJSON(
                    status: 413,
                    statusText: "Payload Too Large",
                    payload: ErrorResponse(ok: false, error: "payload_too_large"),
                    on: connection
                )
                return
            }

            if let parsed = Self.parseHTTPRequest(from: data) {
                switch parsed {
                case .complete(let request):
                    Task {
                        await self.route(request: request, on: connection)
                    }
                case .incomplete:
                    if isComplete {
                        self.sendJSON(
                            status: 400,
                            statusText: "Bad Request",
                            payload: ErrorResponse(ok: false, error: "incomplete_request"),
                            on: connection
                        )
                    } else {
                        self.receiveRequest(on: connection, buffer: data)
                    }
                case .malformed(let reason):
                    self.sendJSON(
                        status: 400,
                        statusText: "Bad Request",
                        payload: ErrorResponse(ok: false, error: reason),
                        on: connection
                    )
                }
            }
        }
    }

    private enum ParseResult {
        case complete(ParsedRequest)
        case incomplete
        case malformed(String)
    }

    private struct ParsedRequest {
        let method: String
        let path: String
        let query: [String: String]
        let body: Data
    }

    private static let headerTerminator = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n

    private static func parseHTTPRequest(from data: Data) -> ParseResult? {
        guard let separatorRange = data.range(of: headerTerminator) else {
            return .incomplete
        }

        let headerData = data.subdata(in: data.startIndex..<separatorRange.lowerBound)
        guard let headerString = String(data: headerData, encoding: .utf8) else {
            return .malformed("invalid_header_encoding")
        }

        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            return .malformed("missing_request_line")
        }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            return .malformed("invalid_request_line")
        }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])

        var contentLength = 0
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if key == "content-length" {
                guard let len = Int(value), len >= 0, len <= maxBodyBytes else {
                    return .malformed("invalid_content_length")
                }
                contentLength = len
            }
        }

        let bodyStart = separatorRange.upperBound
        let availableBodyBytes = data.count - bodyStart
        if availableBodyBytes < contentLength {
            return .incomplete
        }

        let body = contentLength > 0
            ? data.subdata(in: bodyStart..<(bodyStart + contentLength))
            : Data()

        let components = URLComponents(string: "http://localhost" + rawTarget)
        let path = components?.path ?? rawTarget
        var query: [String: String] = [:]
        for item in components?.queryItems ?? [] {
            if let value = item.value {
                query[item.name] = value
            }
        }

        return .complete(ParsedRequest(method: method, path: path, query: query, body: body))
    }

    private func route(request: ParsedRequest, on connection: NWConnection) async {
        let reqStart = CFAbsoluteTimeGetCurrent()
        let snap = await snapshotProvider.getSnapshot()

        if request.method == "OPTIONS" {
            sendRaw(status: 204, statusText: "No Content", contentType: "text/plain", body: Data(), on: connection)
            return
        }

        switch (request.method, request.path) {
        case ("GET", "/health"):
            let modelState = await asrEngine.currentState()
            let activeEngine = await asrEngine.currentBackend()
            let engineStates = await asrEngine.allStateSummaries()
            let translationEngine = await translationService.currentBackend()
            let translationStates = await translationService.allStateSummaries()
            let llmModel = await localLLMService.currentModel()
            let llmStates = await localLLMService.allStateSummaries()
            let hasSample = await asrEngine.hasRecordedSample()
            let installedPacks = await translationService.installedPackIds()
            let response = HealthResponse(
                ok: true,
                port: port,
                uptimeSec: snap.uptimeSec,
                heartbeatCount: snap.heartbeatCount,
                appState: snap.appState,
                bgLocationActive: snap.bgLocationActive,
                locationAuth: snap.locationAuth,
                modelState: modelState.summary,
                activeEngine: activeEngine.rawValue,
                engineStates: engineStates,
                translationEngine: translationEngine.rawValue,
                translationStates: translationStates,
                llmModel: llmModel.rawValue,
                llmStates: llmStates,
                availableMemoryMB: NetworkUtils.availableMemoryMB(),
                thermalState: NetworkUtils.thermalStateName(),
                localIPs: NetworkUtils.localIPv4Addresses(),
                hasRecordedSample: hasSample,
                installedTranslationPacks: installedPacks
            )
            let elapsed = Int(((CFAbsoluteTimeGetCurrent() - reqStart) * 1000).rounded())
            sendJSON(status: 200, statusText: "OK", payload: response, on: connection)
            await snapshotProvider.onLog(ServerLogEntry(
                timestamp: Date(),
                method: request.method,
                path: request.path,
                status: 200,
                appState: snap.appState,
                elapsedMs: elapsed,
                summary: "hb=\(snap.heartbeatCount) mem=\(response.availableMemoryMB)MB packs=\(installedPacks.count)"
            ))

        case ("POST", "/status"):
            let rawPhase = (request.query["phase"] ?? "ready").lowercased()
            let phase: String
            let defaultLabel: String
            switch rawPhase {
            case "recording":
                phase = "recording"
                defaultLabel = "녹음중"
            case "processing", "transcribing":
                phase = "processing"
                defaultLabel = "처리중"
            case "loading":
                phase = "loading"
                defaultLabel = "로딩중"
            case "error":
                phase = "error"
                defaultLabel = "오류"
            default:
                phase = "ready"
                defaultLabel = "대기중"
            }
            let label = (request.query["label"]?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
                $0.isEmpty ? nil : $0
            } ?? defaultLabel
            await snapshotProvider.onRemotePhase(phase, label)
            sendJSON(status: 200, statusText: "OK", payload: ["ok": true], on: connection)

        case ("POST", "/translate"):
            let bodyText: String
            let sourceParam: String?
            let targetParam: String
            let engineParam: String?

            if let jsonReq = try? JSONDecoder().decode(TranslateRequestBody.self, from: request.body) {
                bodyText = jsonReq.text
                sourceParam = jsonReq.source ?? request.query["source"]
                targetParam = jsonReq.target ?? request.query["target"] ?? "ko"
                engineParam = jsonReq.engine ?? request.query["engine"]
            } else {
                bodyText = String(data: request.body, encoding: .utf8) ?? ""
                sourceParam = request.query["source"]
                targetParam = request.query["target"] ?? "ko"
                engineParam = request.query["engine"]
            }

            if bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sendJSON(status: 400, statusText: "Bad Request",
                         payload: ErrorResponse(ok: false, error: "empty_text"), on: connection)
                return
            }

            let requestedBackend = TranslationBackend.parse(engineParam)

            do {
                let result = try await translationService.translate(
                    text: bodyText,
                    source: sourceParam,
                    target: targetParam,
                    appState: snap.appState,
                    backend: requestedBackend
                )
                sendJSON(status: 200, statusText: "OK", payload: result, on: connection)
                await snapshotProvider.onLog(ServerLogEntry(
                    timestamp: Date(),
                    method: request.method,
                    path: request.path,
                    status: 200,
                    appState: snap.appState,
                    elapsedMs: result.elapsedMs,
                    summary: "[\(result.engine)] \(result.sourceLanguage)->\(result.targetLanguage) \"\(result.translatedText.prefix(40))\""
                ))
            } catch AppleTranslationError.plamoNotLoaded {
                let msg = "translation_model_not_loaded"
                sendJSON(status: 503, statusText: "Service Unavailable",
                         payload: ErrorResponse(ok: false, error: msg), on: connection)
                await snapshotProvider.onLog(ServerLogEntry(
                    timestamp: Date(), method: request.method, path: request.path,
                    status: 503, appState: snap.appState, elapsedMs: 0, summary: msg
                ))
            } catch AppleTranslationError.packNotInstalled(let src, let dst) {
                let msg = "pack_not_installed: \(src)->\(dst)"
                sendJSON(status: 503, statusText: "Service Unavailable",
                         payload: ErrorResponse(ok: false, error: msg), on: connection)
                await snapshotProvider.onLog(ServerLogEntry(
                    timestamp: Date(), method: request.method, path: request.path,
                    status: 503, appState: snap.appState, elapsedMs: 0, summary: msg
                ))
            } catch {
                sendJSON(status: 500, statusText: "Internal Server Error",
                         payload: ErrorResponse(ok: false, error: error.localizedDescription), on: connection)
                await snapshotProvider.onLog(ServerLogEntry(
                    timestamp: Date(), method: request.method, path: request.path,
                    status: 500, appState: snap.appState, elapsedMs: 0, summary: error.localizedDescription
                ))
            }

        case ("POST", "/translation-engine"):
            let jsonReq = try? JSONDecoder().decode(TranslationEngineSelectRequest.self, from: request.body)
            let rawEngine = jsonReq?.engine ?? request.query["engine"]
            guard let backend = TranslationBackend.parse(rawEngine) else {
                sendJSON(status: 400, statusText: "Bad Request",
                         payload: ErrorResponse(ok: false, error: "invalid_translation_engine"), on: connection)
                return
            }
            let loadFlag = request.query["load"]?.lowercased()
            let shouldLoad = jsonReq?.load ?? (loadFlag == "1" || loadFlag == "true")
            await translationService.selectBackend(backend)
            await snapshotProvider.onTranslationEngineSelect(backend, shouldLoad)
            let states = await translationService.allStateSummaries()
            sendJSON(
                status: 200,
                statusText: "OK",
                payload: TranslationEngineSelectResponse(
                    ok: true,
                    activeTranslationEngine: backend.rawValue,
                    translationStates: states
                ),
                on: connection
            )

        case ("GET", "/llm/status"):
            let active = await localLLMService.currentModel()
            let states = await localLLMService.allStateSummaries()
            let cached = await localLLMService.cachedModelIds()
            let ctx = await localLLMService.loadedContextLength()
            sendJSON(
                status: 200,
                statusText: "OK",
                payload: LLMStatusResponse(
                    ok: true,
                    activeLLM: active.rawValue,
                    llmStates: states,
                    cachedModels: cached,
                    contextLength: ctx,
                    availableMemoryMB: NetworkUtils.availableMemoryMB(),
                    thermalState: NetworkUtils.thermalStateName()
                ),
                on: connection
            )

        case ("POST", "/llm/model"):
            let jsonReq = try? JSONDecoder().decode(LLMModelActionRequest.self, from: request.body)
            let rawModel = jsonReq?.model ?? request.query["model"]
            let currentModel = await localLLMService.currentModel()
            let targetModel: LocalLLMModel
            if let rawModel, !rawModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let parsed = LocalLLMModel.parse(rawModel) else {
                    sendJSON(status: 400, statusText: "Bad Request",
                             payload: ErrorResponse(ok: false, error: "invalid_llm_model"), on: connection)
                    return
                }
                targetModel = parsed
            } else {
                targetModel = currentModel
            }

            let rawAction = (jsonReq?.action ?? request.query["action"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let loadFlag = request.query["load"]?.lowercased()
            let shouldLoad = jsonReq?.load ?? (loadFlag == "1" || loadFlag == "true")
            let action: String
            if rawAction == "unload" {
                action = "unload"
                await localLLMService.unloadModel(targetModel)
            } else if rawAction == "load" || shouldLoad {
                action = "load"
                await localLLMService.selectModel(targetModel)
            } else {
                action = "select"
                await localLLMService.selectModel(targetModel)
            }

            await snapshotProvider.onLLMModelAction(targetModel, action)
            let states = await localLLMService.allStateSummaries()
            sendJSON(
                status: 200,
                statusText: "OK",
                payload: LLMModelActionResponse(
                    ok: true,
                    activeLLM: targetModel.rawValue,
                    llmStates: states
                ),
                on: connection
            )

        case ("POST", "/llm/chat"):
            let jsonReq = try? JSONDecoder().decode(LLMChatRequestBody.self, from: request.body)
            let fallbackPrompt = jsonReq == nil ? String(data: request.body, encoding: .utf8) : nil
            let rawModel = jsonReq?.model ?? request.query["model"]
            let modelOverride: LocalLLMModel?
            if let rawModel, !rawModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let parsed = LocalLLMModel.parse(rawModel) else {
                    sendJSON(status: 400, statusText: "Bad Request",
                             payload: ErrorResponse(ok: false, error: "invalid_llm_model"), on: connection)
                    return
                }
                modelOverride = parsed
            } else {
                modelOverride = nil
            }

            do {
                let result = try await localLLMService.chat(
                    messages: jsonReq?.messages,
                    prompt: jsonReq?.prompt ?? fallbackPrompt,
                    system: jsonReq?.system ?? request.query["system"],
                    maxTokens: jsonReq?.maxTokens,
                    reset: jsonReq?.reset ?? true,
                    appState: snap.appState,
                    modelOverride: modelOverride
                )
                sendJSON(status: 200, statusText: "OK", payload: result, on: connection)
                await snapshotProvider.onLog(ServerLogEntry(
                    timestamp: Date(),
                    method: request.method,
                    path: request.path,
                    status: 200,
                    appState: snap.appState,
                    elapsedMs: result.elapsedMs,
                    summary: "[\(result.model)] \(result.generatedTokens)tok \"\(result.reply.prefix(40))\""
                ))
            } catch LocalLLMError.emptyPrompt {
                sendJSON(status: 400, statusText: "Bad Request",
                         payload: ErrorResponse(ok: false, error: "empty_prompt"), on: connection)
            } catch LocalLLMError.modelNotLoaded {
                sendJSON(status: 503, statusText: "Service Unavailable",
                         payload: ErrorResponse(ok: false, error: "llm_model_not_loaded"), on: connection)
                await snapshotProvider.onLog(ServerLogEntry(
                    timestamp: Date(), method: request.method, path: request.path,
                    status: 503, appState: snap.appState, elapsedMs: 0, summary: "llm_model_not_loaded"
                ))
            } catch {
                sendJSON(status: 500, statusText: "Internal Server Error",
                         payload: ErrorResponse(ok: false, error: error.localizedDescription), on: connection)
                await snapshotProvider.onLog(ServerLogEntry(
                    timestamp: Date(), method: request.method, path: request.path,
                    status: 500, appState: snap.appState, elapsedMs: 0, summary: error.localizedDescription
                ))
            }

        case ("POST", "/llm/reply-suggest"):
            guard let jsonReq = try? JSONDecoder().decode(LLMReplySuggestRequestBody.self, from: request.body) else {
                sendJSON(status: 400, statusText: "Bad Request",
                         payload: ErrorResponse(ok: false, error: "invalid_request_body"), on: connection)
                return
            }

            let replyLang = jsonReq.replyLanguage ?? request.query["replyLanguage"] ?? "en"
            var turns = jsonReq.recentTurns ?? []
            if turns.isEmpty, let last = jsonReq.lastUtterance?.trimmingCharacters(in: .whitespacesAndNewlines), !last.isEmpty {
                turns = [ConversationTurn(
                    speaker: "other",
                    text: last,
                    translated: jsonReq.translatedUtterance ?? "",
                    language: replyLang
                )]
            }

            do {
                let translator = self.translationService
                let currentAppState = snap.appState
                let result = try await localLLMService.suggestReplies(
                    recentTurns: turns,
                    replyLanguage: replyLang,
                    count: jsonReq.count ?? 2,
                    tone: jsonReq.tone ?? "polite",
                    appState: currentAppState,
                    translateBatchToKorean: { texts, sourceCode in
                        try? await translator.translateBatch(
                            texts: texts,
                            source: sourceCode,
                            target: "ko",
                            appState: currentAppState
                        )
                    }
                )
                sendJSON(status: 200, statusText: "OK", payload: result, on: connection)
                await snapshotProvider.onLog(ServerLogEntry(
                    timestamp: Date(),
                    method: request.method,
                    path: request.path,
                    status: 200,
                    appState: snap.appState,
                    elapsedMs: result.elapsedMs,
                    summary: "[\(result.model)] \(result.suggestions.count) replies (\(result.replyLanguage))"
                ))
            } catch LocalLLMError.emptyPrompt {
                sendJSON(status: 400, statusText: "Bad Request",
                         payload: ErrorResponse(ok: false, error: "empty_prompt"), on: connection)
            } catch LocalLLMError.modelNotLoaded {
                sendJSON(status: 503, statusText: "Service Unavailable",
                         payload: ErrorResponse(ok: false, error: "llm_model_not_loaded"), on: connection)
            } catch {
                sendJSON(status: 500, statusText: "Internal Server Error",
                         payload: ErrorResponse(ok: false, error: error.localizedDescription), on: connection)
            }

        case ("POST", "/v1/chat/completions"):
            guard let jsonReq = try? JSONDecoder().decode(OpenAIChatRequest.self, from: request.body) else {
                sendJSON(status: 400, statusText: "Bad Request",
                         payload: ErrorResponse(ok: false, error: "invalid_request_body"), on: connection)
                return
            }
            let modelOverride = LocalLLMModel.parse(jsonReq.model)
            do {
                let result = try await localLLMService.chat(
                    messages: jsonReq.messages,
                    prompt: nil,
                    system: nil,
                    maxTokens: jsonReq.max_tokens,
                    reset: true,
                    appState: snap.appState,
                    modelOverride: modelOverride
                )
                let response = OpenAIChatResponse(
                    id: "chatcmpl-\(UUID().uuidString.prefix(12))",
                    object: "chat.completion",
                    created: Int(Date().timeIntervalSince1970),
                    model: result.model,
                    choices: [
                        OpenAIChatChoice(
                            index: 0,
                            message: OpenAIChatMessage(role: "assistant", content: result.reply),
                            finish_reason: "stop"
                        )
                    ],
                    usage: OpenAIChatUsage(
                        prompt_tokens: result.promptTokens,
                        completion_tokens: result.generatedTokens,
                        total_tokens: result.promptTokens + result.generatedTokens
                    )
                )
                sendJSON(status: 200, statusText: "OK", payload: response, on: connection)
                await snapshotProvider.onLog(ServerLogEntry(
                    timestamp: Date(),
                    method: request.method,
                    path: request.path,
                    status: 200,
                    appState: snap.appState,
                    elapsedMs: result.elapsedMs,
                    summary: "[\(result.model)] \(result.generatedTokens)tok \"\(result.reply.prefix(40))\""
                ))
            } catch LocalLLMError.emptyPrompt {
                sendJSON(status: 400, statusText: "Bad Request",
                         payload: ErrorResponse(ok: false, error: "empty_prompt"), on: connection)
            } catch LocalLLMError.modelNotLoaded {
                sendJSON(status: 503, statusText: "Service Unavailable",
                         payload: ErrorResponse(ok: false, error: "llm_model_not_loaded"), on: connection)
            } catch {
                sendJSON(status: 500, statusText: "Internal Server Error",
                         payload: ErrorResponse(ok: false, error: error.localizedDescription), on: connection)
            }

        case ("POST", "/engine"):
            let jsonReq = try? JSONDecoder().decode(EngineSelectRequest.self, from: request.body)
            let rawEngine = jsonReq?.engine ?? request.query["engine"]
            guard let backend = ASRBackend.parse(rawEngine) else {
                sendJSON(status: 400, statusText: "Bad Request",
                         payload: ErrorResponse(ok: false, error: "invalid_engine"), on: connection)
                return
            }
            let loadFlag = request.query["load"]?.lowercased()
            let shouldLoad = jsonReq?.load ?? (loadFlag == "1" || loadFlag == "true")
            await asrEngine.selectBackend(backend)
            await snapshotProvider.onEngineSelect(backend, shouldLoad)
            let states = await asrEngine.allStateSummaries()
            sendJSON(status: 200, statusText: "OK",
                     payload: EngineSelectResponse(ok: true, activeEngine: backend.rawValue, engineStates: states),
                     on: connection)

        case ("POST", "/language"):
            let jsonReq = try? JSONDecoder().decode(LanguageSyncRequest.self, from: request.body)
            let lang = jsonReq?.lang ?? request.query["lang"]
            let target = jsonReq?.target ?? request.query["target"]
            await snapshotProvider.onLanguageSync(lang, target)
            sendJSON(status: 200, statusText: "OK",
                     payload: LanguageSyncResponse(
                        ok: true,
                        sourceLanguage: lang ?? "Auto",
                        targetLanguage: target ?? "Off"
                     ),
                     on: connection)
            await snapshotProvider.onLog(ServerLogEntry(
                timestamp: Date(),
                method: request.method,
                path: request.path,
                status: 200,
                appState: snap.appState,
                elapsedMs: Int(((CFAbsoluteTimeGetCurrent() - reqStart) * 1000).rounded()),
                summary: "\(lang ?? "Auto") -> \(target ?? "Off")"
            ))

        case ("POST", "/benchmark"):
            let lang = request.query["lang"]
            let target = request.query["target"]
            let backend = ASRBackend.parse(request.query["engine"])
            await snapshotProvider.onInferenceStart(request.path, lang)
            do {
                var result = try await asrEngine.runBenchmark(language: lang, backend: backend, appState: snap.appState)
                if let target, let normalizedTarget = AppleTranslationService.normalizeLanguageIdentifier(target) {
                    do {
                        let tr = try await translationService.translate(
                            text: result.text,
                            source: result.language,
                            target: normalizedTarget,
                            appState: snap.appState
                        )
                        result = result.withTranslation(
                            translatedText: tr.translatedText,
                            targetLanguage: tr.targetLanguage,
                            translateMs: tr.elapsedMs,
                            translationError: nil,
                            availableMemoryMB: tr.availableMemoryMB
                        )
                    } catch {
                        result = result.withTranslation(
                            translatedText: nil,
                            targetLanguage: normalizedTarget,
                            translateMs: nil,
                            translationError: error.localizedDescription
                        )
                    }
                }
                sendJSON(status: 200, statusText: "OK", payload: result, on: connection)
                await snapshotProvider.onInferenceFinish(result, nil)
                let preview = result.translatedText ?? result.text
                await snapshotProvider.onLog(ServerLogEntry(
                    timestamp: Date(),
                    method: request.method,
                    path: request.path,
                    status: 200,
                    appState: snap.appState,
                    elapsedMs: result.elapsedMs,
                    summary: "[\(result.source)] \(result.rtfx)x \"\(preview.prefix(40))\""
                ))
            } catch ASREngineError.modelNotLoaded {
                let err = ErrorResponse(ok: false, error: "model_not_loaded")
                sendJSON(status: 503, statusText: "Service Unavailable", payload: err, on: connection)
                await snapshotProvider.onInferenceFinish(nil, "model_not_loaded")
                await snapshotProvider.onLog(ServerLogEntry(
                    timestamp: Date(), method: request.method, path: request.path,
                    status: 503, appState: snap.appState, elapsedMs: 0, summary: "model_not_loaded"
                ))
            } catch {
                let err = ErrorResponse(ok: false, error: error.localizedDescription)
                sendJSON(status: 500, statusText: "Internal Server Error", payload: err, on: connection)
                await snapshotProvider.onInferenceFinish(nil, error.localizedDescription)
                await snapshotProvider.onLog(ServerLogEntry(
                    timestamp: Date(), method: request.method, path: request.path,
                    status: 500, appState: snap.appState, elapsedMs: 0, summary: error.localizedDescription
                ))
            }

        case ("POST", "/transcribe"):
            if request.body.isEmpty {
                let err = ErrorResponse(ok: false, error: "empty_audio_body")
                sendJSON(status: 400, statusText: "Bad Request", payload: err, on: connection)
                return
            }
            let lang = request.query["lang"]
            let target = request.query["target"]
            let backend = ASRBackend.parse(request.query["engine"])
            await snapshotProvider.onLanguageSync(lang, target)
            await snapshotProvider.onInferenceStart(request.path, lang)
            do {
                var result = try await asrEngine.transcribeAudioData(request.body, language: lang, backend: backend, appState: snap.appState)
                if let target, let normalizedTarget = AppleTranslationService.normalizeLanguageIdentifier(target) {
                    do {
                        let tr = try await translationService.translate(
                            text: result.text,
                            source: result.language,
                            target: normalizedTarget,
                            appState: snap.appState
                        )
                        result = result.withTranslation(
                            translatedText: tr.translatedText,
                            targetLanguage: tr.targetLanguage,
                            translateMs: tr.elapsedMs,
                            translationError: nil,
                            availableMemoryMB: tr.availableMemoryMB
                        )
                    } catch {
                        result = result.withTranslation(
                            translatedText: nil,
                            targetLanguage: normalizedTarget,
                            translateMs: nil,
                            translationError: error.localizedDescription
                        )
                    }
                }
                sendJSON(status: 200, statusText: "OK", payload: result, on: connection)
                await snapshotProvider.onInferenceFinish(result, nil)
                let preview = result.translatedText ?? result.text
                await snapshotProvider.onLog(ServerLogEntry(
                    timestamp: Date(),
                    method: request.method,
                    path: request.path,
                    status: 200,
                    appState: snap.appState,
                    elapsedMs: result.elapsedMs,
                    summary: "\(result.audioSec)s \(result.rtfx)x \"\(preview.prefix(40))\""
                ))
            } catch ASREngineError.modelNotLoaded {
                let err = ErrorResponse(ok: false, error: "model_not_loaded")
                sendJSON(status: 503, statusText: "Service Unavailable", payload: err, on: connection)
                await snapshotProvider.onInferenceFinish(nil, "model_not_loaded")
            } catch ASREngineError.invalidAudioData(let reason) {
                let err = ErrorResponse(ok: false, error: reason)
                sendJSON(status: 400, statusText: "Bad Request", payload: err, on: connection)
                await snapshotProvider.onInferenceFinish(nil, reason)
            } catch {
                let err = ErrorResponse(ok: false, error: error.localizedDescription)
                sendJSON(status: 500, statusText: "Internal Server Error", payload: err, on: connection)
                await snapshotProvider.onInferenceFinish(nil, error.localizedDescription)
            }

        case ("POST", "/stream/start"):
            let req = try? JSONDecoder().decode(StreamStartRequest.self, from: request.body)
            let lang = req?.lang ?? request.query["lang"]
            let target = req?.target ?? request.query["target"]
            let profile = StreamProfile.parse(req?.profile ?? request.query["profile"])
            let interimRaw = request.query["interim"]?.lowercased()
            let interimEnabled = req?.interimEnabled ?? (interimRaw != "0" && interimRaw != "false")
            let backend = ASRBackend.parse(req?.engine ?? request.query["engine"])
            let appleMode = AppleLiveMode.parse(req?.appleMode ?? request.query["appleMode"])
            do {
                let res = try await streamManager.startSession(
                    lang: lang,
                    target: target,
                    profile: profile,
                    interimEnabled: interimEnabled,
                    backend: backend,
                    appleMode: appleMode
                )
                await snapshotProvider.onLanguageSync(lang, target)
                sendJSON(status: 200, statusText: "OK", payload: res, on: connection)
                await snapshotProvider.onLog(ServerLogEntry(
                    timestamp: Date(),
                    method: request.method,
                    path: request.path,
                    status: 200,
                    appState: snap.appState,
                    elapsedMs: Int(((CFAbsoluteTimeGetCurrent() - reqStart) * 1000).rounded()),
                    summary: "engine=\(res.engine) session=\(res.sessionId.prefix(8)) profile=\(res.profile)"
                ))
            } catch RealtimeStreamError.modelNotLoaded {
                sendJSON(status: 503, statusText: "Service Unavailable",
                         payload: ErrorResponse(ok: false, error: "model_not_loaded"), on: connection)
            } catch {
                sendJSON(status: 500, statusText: "Internal Server Error",
                         payload: ErrorResponse(ok: false, error: error.localizedDescription), on: connection)
            }

        case ("POST", "/stream/chunk"):
            guard let sessionId = request.query["sessionId"], !sessionId.isEmpty else {
                sendJSON(status: 400, statusText: "Bad Request",
                         payload: ErrorResponse(ok: false, error: "missing_session_id"), on: connection)
                return
            }
            do {
                let res = try await streamManager.ingestChunk(
                    sessionId: sessionId,
                    data: request.body,
                    appState: snap.appState
                )
                sendJSON(status: 200, statusText: "OK", payload: res, on: connection)
            } catch RealtimeStreamError.sessionNotFound {
                sendJSON(status: 404, statusText: "Not Found",
                         payload: ErrorResponse(ok: false, error: "session_not_found"), on: connection)
            } catch ASREngineError.invalidAudioData(let reason) {
                sendJSON(status: 400, statusText: "Bad Request",
                         payload: ErrorResponse(ok: false, error: reason), on: connection)
            } catch {
                sendJSON(status: 500, statusText: "Internal Server Error",
                         payload: ErrorResponse(ok: false, error: error.localizedDescription), on: connection)
            }

        case ("POST", "/stream/stop"):
            guard let sessionId = request.query["sessionId"], !sessionId.isEmpty else {
                sendJSON(status: 400, statusText: "Bad Request",
                         payload: ErrorResponse(ok: false, error: "missing_session_id"), on: connection)
                return
            }
            do {
                let res = try await streamManager.stopSession(sessionId: sessionId, appState: snap.appState)
                sendJSON(status: 200, statusText: "OK", payload: res, on: connection)
                await snapshotProvider.onLog(ServerLogEntry(
                    timestamp: Date(),
                    method: request.method,
                    path: request.path,
                    status: 200,
                    appState: snap.appState,
                    elapsedMs: Int(((CFAbsoluteTimeGetCurrent() - reqStart) * 1000).rounded()),
                    summary: "stop session=\(sessionId.prefix(8)) finals=\(res.events.count)"
                ))
            } catch RealtimeStreamError.sessionNotFound {
                sendJSON(status: 404, statusText: "Not Found",
                         payload: ErrorResponse(ok: false, error: "session_not_found"), on: connection)
            } catch {
                sendJSON(status: 500, statusText: "Internal Server Error",
                         payload: ErrorResponse(ok: false, error: error.localizedDescription), on: connection)
            }

        case ("POST", "/stream/cancel"):
            guard let sessionId = request.query["sessionId"], !sessionId.isEmpty else {
                sendJSON(status: 400, statusText: "Bad Request",
                         payload: ErrorResponse(ok: false, error: "missing_session_id"), on: connection)
                return
            }
            _ = await streamManager.cancelSession(sessionId: sessionId)
            sendJSON(status: 200, statusText: "OK", payload: ["ok": true], on: connection)

        case ("GET", "/logs"):
            let logsPayload = await snapshotProvider.getLogs()
            sendJSON(status: 200, statusText: "OK", payload: logsPayload, on: connection)

        default:
            let err = ErrorResponse(ok: false, error: "not_found")
            sendJSON(status: 404, statusText: "Not Found", payload: err, on: connection)
        }
    }

    private func sendJSON<T: Encodable>(status: Int, statusText: String, payload: T, on connection: NWConnection) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let body = (try? encoder.encode(payload)) ?? Data("{\"ok\":false,\"error\":\"encode_failed\"}".utf8)
        sendRaw(status: status, statusText: statusText, contentType: "application/json; charset=utf-8", body: body, on: connection)
    }

    private func sendRaw(status: Int, statusText: String, contentType: String, body: Data, on connection: NWConnection) {
        var header = "HTTP/1.1 \(status) \(statusText)\r\n"
        header += "Content-Type: \(contentType)\r\n"
        header += "Content-Length: \(body.count)\r\n"
        header += "Access-Control-Allow-Origin: *\r\n"
        header += "Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n"
        header += "Access-Control-Allow-Headers: Content-Type\r\n"
        header += "Connection: close\r\n\r\n"

        var packet = Data(header.utf8)
        packet.append(body)

        connection.send(content: packet, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
