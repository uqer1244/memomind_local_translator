import Foundation
import Translation
import NaturalLanguage

struct TranslationRunResult: Codable, Sendable {
    let ok: Bool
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

    var errorDescription: String? {
        switch self {
        case .unsupportedOS:
            return "백그라운드 오프라인 번역(TranslationSession)은 iOS 26.0 이상이 필요합니다."
        case .packNotInstalled(let source, let target):
            return "언어팩(\(source) -> \(target))이 설치되지 않았습니다. 앱 UI에서 언어팩을 먼저 다운로드하세요."
        case .emptyText:
            return "번역할 텍스트가 비어 있습니다."
        }
    }
}

actor AppleTranslationService {
    private var cachedSessions: [String: Any] = [:]
    private var lastActivityByPair: [String: CFAbsoluteTime] = [:]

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

    func translate(
        text: String,
        source: String?,
        target: String,
        appState: String
    ) async throws -> TranslationRunResult {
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

    /// Pay the pair's cold-start cost before the first live caption needs it.
    /// On device the first translate after an idle period takes 2-3s, which is
    /// longer than the whole commit pipeline, so streaming sessions warm up front.
    /// Pass `minIdleSec` during periodic keep-warm ticks to avoid contending with active traffic.
    func warm(source: String?, target: String, appState: String, minIdleSec: Double = 0) async {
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
