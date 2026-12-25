import Foundation
import Translation
import NaturalLanguage

enum TranslationBackend: String, Codable, Sendable, CaseIterable, Identifiable {
    case apple
    case plamo3 = "plamo3"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .apple: return "Apple 번역"
        case .plamo3: return "PLaMo 3 0.8B"
        }
    }

    var shortSubtitle: String {
        switch self {
        case .apple: return "iOS 26 오프라인 번역 · 초고속 · RAM +0MB"
        case .plamo3: return "CoreML INT4/INT8 · CPU/AMX (~618MB, 53개 언어 · 백그라운드 안전)"
        }
    }

    static func parse(_ raw: String?) -> TranslationBackend? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty, raw != "auto", raw != "default" else {
            return nil
        }
        switch raw {
        case "apple", "appletranslation": return .apple
        case "plamo", "plamo3", "plamo-3", "plamo3-0.8b", "plamo-3-translate-0.8b":
            return .plamo3
        default: return nil
        }
    }
}

enum TranslationModelState: Sendable, Equatable {
    case idle
    case loading(progress: Double, status: String)
    case ready
    case failed(String)

    var summary: String {
        switch self {
        case .idle: return "idle"
        case .loading(let progress, let status):
            return String(format: "loading (%.0f%%): %@", progress * 100, status)
        case .ready: return "ready"
        case .failed(let message): return "failed: \(message)"
        }
    }
}

struct TranslationRunResult: Codable, Sendable {
    let ok: Bool
    let engine: String
    let sourceText: String
    let translatedText: String
    let sourceLanguage: String
    let targetLanguage: String
    let elapsedMs: Int
    let appState: String
    let availableMemoryMB: Int
    let error: String?
}

struct LanguagePackStatus: Identifiable, Codable, Sendable {
    var id: String { "\(source)->\(target)" }
    let label: String
    let source: String
    let target: String
    let status: String // "installed" | "supported" | "unsupported"
}

enum AppleTranslationError: LocalizedError {
    case unsupportedOS
    case packNotInstalled(source: String, target: String)
    case emptyText
    case plamoNotLoaded
    case plamoAlreadyLoading

    var errorDescription: String? {
        switch self {
        case .unsupportedOS:
            return "백그라운드 오프라인 번역(TranslationSession)은 iOS 26.0 이상이 필요합니다."
        case .packNotInstalled(let source, let target):
            return "언어팩(\(source) -> \(target))이 설치되지 않았습니다. 앱 UI에서 언어팩을 먼저 다운로드하세요."
        case .emptyText:
            return "번역할 텍스트가 비어 있습니다."
        case .plamoNotLoaded:
            return "PLaMo 3 0.8B 모델이 아직 로드되지 않았습니다. 앱에서 먼저 준비하세요."
        case .plamoAlreadyLoading:
            return "PLaMo 3 0.8B 모델을 이미 로드 중입니다."
        }
    }
}

actor AppleTranslationService {
    private var cachedSessions: [String: Any] = [:]
    private var lastActivityByPair: [String: CFAbsoluteTime] = [:]
    private var activeBackend: TranslationBackend = .apple
    private var plamoRunner: PLaMo3TranslateCoreMLRunner?
    private var plamoState: TranslationModelState = .idle

    private static let monitoredPairs: [(label: String, source: String, target: String)] = [
        ("EN ↔ KO", "en", "ko"),
        ("JA ↔ KO", "ja", "ko"),
        ("ZH ↔ KO", "zh-Hans", "ko"),
        ("ES ↔ KO", "es", "ko"),
        ("FR ↔ KO", "fr", "ko"),
        ("DE ↔ KO", "de", "ko"),
        ("IT ↔ KO", "it", "ko"),
        ("PT ↔ KO", "pt", "ko"),
        ("RU ↔ KO", "ru", "ko"),
        ("AR ↔ KO", "ar", "ko"),
    ]

    static func normalizeLanguageIdentifier(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        let lower = trimmed.replacingOccurrences(of: "_", with: "-").lowercased()
        switch lower {
        case "auto", "off", "none":
            return nil
        case "korean", "ko", "ko-kr":
            return "ko"
        case "english", "en", "en-us", "en-gb":
            return "en"
        case "japanese", "ja", "ja-jp":
            return "ja"
        case "chinese", "zh", "zh-cn", "zh-hans", "zh-hans-cn":
            return "zh-Hans"
        case "zh-tw", "zh-hk", "zh-hant", "zh-hant-tw":
            return "zh-Hant"
        case "spanish", "es", "es-es":
            return "es"
        case "french", "fr", "fr-fr":
            return "fr"
        case "german", "de", "de-de":
            return "de"
        case "italian", "it", "it-it":
            return "it"
        case "portuguese", "pt", "pt-br", "pt-pt":
            return "pt"
        case "russian", "ru", "ru-ru":
            return "ru"
        case "arabic", "ar", "ar-sa":
            return "ar"
        case "hindi", "hi":
            return "hi"
        case "vietnamese", "vi":
            return "vi"
        case "thai", "th":
            return "th"
        case "indonesian", "id":
            return "id"
        case "turkish", "tr":
            return "tr"
        case "dutch", "nl":
            return "nl"
        case "polish", "pl":
            return "pl"
        default:
            return trimmed
        }
    }

    static func detectLanguageIdentifier(for text: String) -> String? {
        guard let dominant = NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue else {
            return nil
        }
        return normalizeLanguageIdentifier(dominant)
    }

    func checkPackStatuses() async -> [LanguagePackStatus] {
        let availability = LanguageAvailability()
        var results: [LanguagePackStatus] = []
        results.reserveCapacity(Self.monitoredPairs.count)

        for pair in Self.monitoredPairs {
            let status = await availability.status(
                from: Locale.Language(identifier: pair.source),
                to: Locale.Language(identifier: pair.target)
            )
            let statusString: String
            switch status {
            case .installed: statusString = "installed"
            case .supported: statusString = "supported"
            case .unsupported: statusString = "unsupported"
            @unknown default: statusString = "unsupported"
            }
            results.append(LanguagePackStatus(
                label: pair.label,
                source: pair.source,
                target: pair.target,
                status: statusString
            ))
        }
        return results
    }

    func installedPackIds() async -> [String] {
        await checkPackStatuses()
            .filter { $0.status == "installed" }
            .map(\.id)
    }

    func currentBackend() -> TranslationBackend {
        activeBackend
    }

    func selectBackend(_ backend: TranslationBackend) {
        activeBackend = backend
    }

    func state(for backend: TranslationBackend) -> TranslationModelState {
        switch backend {
        case .apple:
            return .ready
        case .plamo3:
            return plamoState
        }
    }

    func allStateSummaries() -> [String: String] {
        [
            TranslationBackend.apple.rawValue: TranslationModelState.ready.summary,
            TranslationBackend.plamo3.rawValue: plamoState.summary,
        ]
    }

    func prefersFinalOnlyStreaming() -> Bool {
        activeBackend == .plamo3
    }

    func loadPlamo3(
        progressHandler: @escaping @Sendable (Double, String) -> Void
    ) async throws {
        if case .loading = plamoState {
            throw AppleTranslationError.plamoAlreadyLoading
        }
        plamoState = .loading(progress: 0, status: "로딩 시작...")
        do {
            let runner = try await PLaMo3TranslateCoreMLRunner.load { [weak self] pct, msg in
                progressHandler(pct, msg)
                Task {
                    await self?.updatePlamoLoadingState(progress: pct, status: msg)
                }
            }
            plamoRunner = runner
            plamoState = .ready
        } catch {
            plamoState = .failed(error.localizedDescription)
            throw error
        }
    }

    private func updatePlamoLoadingState(progress: Double, status: String) {
        if case .loading = plamoState {
            plamoState = .loading(progress: progress, status: status)
        }
    }

    func unloadPlamo3() {
        plamoRunner = nil
        plamoState = .idle
    }

    func clearPlamo3Cache() throws {
        plamoRunner = nil
        plamoState = .idle
        try PLaMo3TranslateCoreMLRunner.clearCache()
    }

    func translate(
        text: String,
        source: String?,
        target: String,
        appState: String,
        backend: TranslationBackend? = nil
    ) async throws -> TranslationRunResult {
        let effectiveBackend = backend ?? activeBackend
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AppleTranslationError.emptyText
        }

        let targetId = Self.normalizeLanguageIdentifier(target) ?? "ko"
        let sourceId = Self.normalizeLanguageIdentifier(source)
            ?? Self.detectLanguageIdentifier(for: trimmed)
            ?? "en"

        // Same base language shortcut (e.g. ko -> ko)
        let sourceBase = sourceId.split(separator: "-").first.map(String.init) ?? sourceId
        let targetBase = targetId.split(separator: "-").first.map(String.init) ?? targetId
        if sourceId.lowercased() == targetId.lowercased() ||
            (sourceBase.lowercased() == targetBase.lowercased() && sourceBase.lowercased() != "zh") {
            return TranslationRunResult(
                ok: true,
                engine: effectiveBackend.rawValue,
                sourceText: trimmed,
                translatedText: trimmed,
                sourceLanguage: sourceId,
                targetLanguage: targetId,
                elapsedMs: 0,
                appState: appState,
                availableMemoryMB: NetworkUtils.availableMemoryMB(),
                error: nil
            )
        }

        if effectiveBackend == .plamo3 {
            guard let runner = plamoRunner else {
                throw AppleTranslationError.plamoNotLoaded
            }
            let start = CFAbsoluteTimeGetCurrent()
            let translated = try runner.translate(
                text: trimmed,
                sourceCode: sourceId,
                targetCode: targetId
            )
            let elapsedMs = Int(((CFAbsoluteTimeGetCurrent() - start) * 1000.0).rounded())
            return TranslationRunResult(
                ok: true,
                engine: TranslationBackend.plamo3.rawValue,
                sourceText: trimmed,
                translatedText: translated,
                sourceLanguage: sourceId,
                targetLanguage: targetId,
                elapsedMs: elapsedMs,
                appState: appState,
                availableMemoryMB: NetworkUtils.availableMemoryMB(),
                error: nil
            )
        }

        guard #available(iOS 26.0, macOS 26.0, *) else {
            throw AppleTranslationError.unsupportedOS
        }

        let cacheKey = "\(sourceId)->\(targetId)"
        let start = CFAbsoluteTimeGetCurrent()

        func getOrCreateSession() -> TranslationSession {
            if let existing = cachedSessions[cacheKey] as? TranslationSession {
                return existing
            }
            let created = TranslationSession(
                installedSource: Locale.Language(identifier: sourceId),
                target: Locale.Language(identifier: targetId)
            )
            cachedSessions[cacheKey] = created
            return created
        }

        do {
            let session = getOrCreateSession()
            let response = try await session.translate(trimmed)
            lastActivityByPair[cacheKey] = CFAbsoluteTimeGetCurrent()
            let elapsedMs = Int(((CFAbsoluteTimeGetCurrent() - start) * 1000.0).rounded())
            return TranslationRunResult(
                ok: true,
                engine: TranslationBackend.apple.rawValue,
                sourceText: trimmed,
                translatedText: response.targetText,
                sourceLanguage: sourceId,
                targetLanguage: targetId,
                elapsedMs: elapsedMs,
                appState: appState,
                availableMemoryMB: NetworkUtils.availableMemoryMB(),
                error: nil
            )
        } catch TranslationError.notInstalled {
            cachedSessions.removeValue(forKey: cacheKey)
            throw AppleTranslationError.packNotInstalled(source: sourceId, target: targetId)
        } catch {
            // Cached session may have been invalidated by the system; evict and retry once.
            cachedSessions.removeValue(forKey: cacheKey)
            let freshSession = TranslationSession(
                installedSource: Locale.Language(identifier: sourceId),
                target: Locale.Language(identifier: targetId)
            )
            cachedSessions[cacheKey] = freshSession
            do {
                let response = try await freshSession.translate(trimmed)
                lastActivityByPair[cacheKey] = CFAbsoluteTimeGetCurrent()
                let elapsedMs = Int(((CFAbsoluteTimeGetCurrent() - start) * 1000.0).rounded())
                return TranslationRunResult(
                    ok: true,
                    engine: TranslationBackend.apple.rawValue,
                    sourceText: trimmed,
                    translatedText: response.targetText,
                    sourceLanguage: sourceId,
                    targetLanguage: targetId,
                    elapsedMs: elapsedMs,
                    appState: appState,
                    availableMemoryMB: NetworkUtils.availableMemoryMB(),
                    error: nil
                )
            } catch TranslationError.notInstalled {
                cachedSessions.removeValue(forKey: cacheKey)
                throw AppleTranslationError.packNotInstalled(source: sourceId, target: targetId)
            } catch {
                cachedSessions.removeValue(forKey: cacheKey)
                throw error
            }
        }
    }

    /// Batch translate multiple phrases in a single TranslationSession XPC call.
    func translateBatch(
        texts: [String],
        source: String?,
        target: String,
        appState: String,
        backend: TranslationBackend? = nil
    ) async throws -> [String] {
        guard !texts.isEmpty else { return [] }
        let trimmedItems = texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard trimmedItems.contains(where: { !$0.isEmpty }) else { return trimmedItems }

        let effectiveBackend = backend ?? activeBackend
        let targetId = Self.normalizeLanguageIdentifier(target) ?? "ko"
        let firstNonEmpty = trimmedItems.first(where: { !$0.isEmpty }) ?? ""
        let sourceId = Self.normalizeLanguageIdentifier(source)
            ?? Self.detectLanguageIdentifier(for: firstNonEmpty)
            ?? "en"

        let sourceBase = sourceId.split(separator: "-").first.map(String.init) ?? sourceId
        let targetBase = targetId.split(separator: "-").first.map(String.init) ?? targetId
        if sourceId.lowercased() == targetId.lowercased() ||
            (sourceBase.lowercased() == targetBase.lowercased() && sourceBase.lowercased() != "zh") {
            return trimmedItems
        }

        if effectiveBackend == .plamo3 {
            guard let runner = plamoRunner else {
                throw AppleTranslationError.plamoNotLoaded
            }
            var outputs = Array(repeating: "", count: trimmedItems.count)
            for (idx, item) in trimmedItems.enumerated() where !item.isEmpty {
                outputs[idx] = try runner.translate(
                    text: item,
                    sourceCode: sourceId,
                    targetCode: targetId
                )
            }
            return outputs
        }

        guard #available(iOS 26.0, macOS 26.0, *) else {
            throw AppleTranslationError.unsupportedOS
        }

        let cacheKey = "\(sourceId)->\(targetId)"
        let requests: [TranslationSession.Request] = trimmedItems.enumerated().compactMap { idx, item in
            guard !item.isEmpty else { return nil }
            return TranslationSession.Request(sourceText: item, clientIdentifier: String(idx))
        }

        func run(on session: TranslationSession) async throws -> [String] {
            let responses = try await session.translations(from: requests)
            var outputs = Array(repeating: "", count: trimmedItems.count)
            var mappedAny = false
            for resp in responses {
                if let cid = resp.clientIdentifier, let idx = Int(cid), idx >= 0 && idx < outputs.count {
                    outputs[idx] = resp.targetText
                    mappedAny = true
                }
            }
            if !mappedAny {
                var rIdx = 0
                for idx in 0..<trimmedItems.count where !trimmedItems[idx].isEmpty {
                    if rIdx < responses.count {
                        outputs[idx] = responses[rIdx].targetText
                        rIdx += 1
                    }
                }
            }
            return outputs
        }

        func getOrCreateSession() -> TranslationSession {
            if let existing = cachedSessions[cacheKey] as? TranslationSession {
                return existing
            }
            let created = TranslationSession(
                installedSource: Locale.Language(identifier: sourceId),
                target: Locale.Language(identifier: targetId)
            )
            cachedSessions[cacheKey] = created
            return created
        }

        do {
            let session = getOrCreateSession()
            let outputs = try await run(on: session)
            lastActivityByPair[cacheKey] = CFAbsoluteTimeGetCurrent()
            return outputs
        } catch TranslationError.notInstalled {
            cachedSessions.removeValue(forKey: cacheKey)
            throw AppleTranslationError.packNotInstalled(source: sourceId, target: targetId)
        } catch {
            cachedSessions.removeValue(forKey: cacheKey)
            let freshSession = TranslationSession(
                installedSource: Locale.Language(identifier: sourceId),
                target: Locale.Language(identifier: targetId)
            )
            cachedSessions[cacheKey] = freshSession
            do {
                let outputs = try await run(on: freshSession)
                lastActivityByPair[cacheKey] = CFAbsoluteTimeGetCurrent()
                return outputs
            } catch TranslationError.notInstalled {
                cachedSessions.removeValue(forKey: cacheKey)
                throw AppleTranslationError.packNotInstalled(source: sourceId, target: targetId)
            } catch {
                cachedSessions.removeValue(forKey: cacheKey)
                throw error
            }
        }
    }

    /// Pay the pair's cold-start cost before the first live caption needs it.
    /// On device the first translate after an idle period takes 2-3s, which is
    /// longer than the whole commit pipeline, so streaming sessions warm up front.
    /// Pass `minIdleSec` during periodic keep-warm ticks to avoid contending with active traffic.
    func warm(source: String?, target: String, appState: String, minIdleSec: Double = 0) async {
        guard activeBackend == .apple else { return }

        let targetId = Self.normalizeLanguageIdentifier(target) ?? "ko"
        let sourceId = Self.normalizeLanguageIdentifier(source) ?? "en"

        let sourceBase = sourceId.split(separator: "-").first.map(String.init) ?? sourceId
        let targetBase = targetId.split(separator: "-").first.map(String.init) ?? targetId
        if sourceId.lowercased() == targetId.lowercased() ||
            (sourceBase.lowercased() == targetBase.lowercased() && sourceBase.lowercased() != "zh") {
            return
        }

        let cacheKey = "\(sourceId)->\(targetId)"
        if minIdleSec > 0, let last = lastActivityByPair[cacheKey], (CFAbsoluteTimeGetCurrent() - last) < minIdleSec {
            return
        }

        _ = try? await translate(
            text: Self.warmupText,
            source: sourceId,
            target: targetId,
            appState: appState
        )
    }

    private static let warmupText = "ok"
}
