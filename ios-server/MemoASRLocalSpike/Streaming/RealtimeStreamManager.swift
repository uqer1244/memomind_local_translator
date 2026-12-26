import Foundation
import AVFoundation
import Accelerate

actor RealtimeStreamManager {
    private final class SessionState {
        let id: String
        let backend: ASRBackend
        let lang: String?
        let target: String?
        let profile: StreamProfile
        let interimEnabled: Bool
        let decoder = PersistentAudioDecoder()
        var segmenter: AdaptiveSpeechSegmenter
        var pendingEvents: [StreamCaptionEvent] = []
        var segmentRevisions: [Int: Int] = [:]
        var pendingFinalSegmentIds: Set<Int> = []
        var finalizedSegmentIds: Set<Int> = []
        var interimInFlight: Bool = false
        var finalTask: Task<Void, Never>?
        var pendingFinalCount: Int = 0
        var cancelled: Bool = false
        var lastTouch: Date = Date()

        // Apple SpeechAnalyzer continuous live streaming state
        var appleLiveSession: AnyObject? = nil
        var liveNormalizedLang: String = "en"
        var liveCommittedUnits: Int = 0
        var liveNextSegmentId: Int = 1
        var liveCurrentInterimSegId: Int = 1
        var liveLastVolatileTail: String = ""
        var livePendingInterimText: String? = nil
        var liveInterimTranslating: Bool = false
        var liveInterimDebounceTask: Task<Void, Never>? = nil
        var liveFinalTask: Task<Void, Never>? = nil
        var liveAppState: String = "active"
        var liveLastRms: Double = 0
        var liveTotalAudioSec: Double = 0
        var liveTranslationCache: [(key: String, target: String, outcome: LiveTranslationOutcome)] = []
        var liveInFlightKey: String = ""
        var liveInFlightTarget: String? = nil
        var liveInFlightTask: Task<LiveTranslationOutcome, Never>? = nil
        var liveCommittedTailAnchor: [String] = []
        var livePendingFinals: [(segmentId: Int, text: String)] = []
        var liveFinalBatchRunning: Bool = false
        var liveLatestFullUnits: [String] = []
        var liveLastTranscriptToken: UInt64 = 0
        var livePauseCommitTask: Task<Void, Never>? = nil
        var liveWarmSource: String? = nil

        init(id: String, backend: ASRBackend, lang: String?, target: String?, profile: StreamProfile, interimEnabled: Bool) {
            self.id = id
            self.backend = backend
            self.lang = lang
            self.target = target
            self.profile = profile
            self.interimEnabled = interimEnabled
            self.segmenter = AdaptiveSpeechSegmenter(profile: profile, interimEnabled: interimEnabled)
        }
    }

    private static let sessionTTLSec: TimeInterval = 120

    private let asrEngine: ASREngine
    private let translationService: AppleTranslationService
    private let onFinalCaption: (@MainActor @Sendable (ASRRunResult) -> Void)?
    private let onInterimCaption: (@MainActor @Sendable (
        _ source: String,
        _ translated: String,
        _ sourceLang: String?,
        _ targetLang: String?,
        _ elapsedMs: Int
    ) -> Void)?
    private let onStreamActiveChange: (@MainActor @Sendable (Bool) -> Void)?

    private var sessions: [String: SessionState] = [:]

    init(
        asrEngine: ASREngine,
        translationService: AppleTranslationService,
        onFinalCaption: (@MainActor @Sendable (ASRRunResult) -> Void)? = nil,
        onInterimCaption: (@MainActor @Sendable (
            _ source: String,
            _ translated: String,
            _ sourceLang: String?,
            _ targetLang: String?,
            _ elapsedMs: Int
        ) -> Void)? = nil,
        onStreamActiveChange: (@MainActor @Sendable (Bool) -> Void)? = nil
    ) {
        self.asrEngine = asrEngine
        self.translationService = translationService
        self.onFinalCaption = onFinalCaption
        self.onInterimCaption = onInterimCaption
        self.onStreamActiveChange = onStreamActiveChange
    }

    func startSession(
        lang: String?,
        target: String?,
        profile: StreamProfile,
        interimEnabled: Bool,
        backend: ASRBackend? = nil,
        appleMode: AppleLiveMode = .dictation
    ) async throws -> StreamStartResponse {
        pruneExpiredSessions()
        let selectedBackend = await {
            if let backend { return backend }
            return await asrEngine.currentBackend()
        }()
        let modelState = await asrEngine.state(for: selectedBackend)
        guard case .ready = modelState else {
            throw RealtimeStreamError.modelNotLoaded
        }

        let normalizedLang = (lang?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty || $0.lowercased() == "auto" ? nil : $0
        }
        let normalizedTarget = target.flatMap { AppleTranslationService.normalizeLanguageIdentifier($0) }

        let sessionId = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        var effectiveInterim = interimEnabled
        let session = SessionState(
            id: sessionId,
            backend: selectedBackend,
            lang: normalizedLang,
            target: normalizedTarget,
            profile: profile,
            interimEnabled: effectiveInterim
        )

        if selectedBackend == .apple {
            if #available(iOS 26.0, *) {
                let live = try await asrEngine.createAppleLiveStream(
                    language: normalizedLang,
                    mode: appleMode,
                    onTranscript: { [weak self] text, isFinal in
                        guard let self else { return }
                        Task {
                            await self.handleLiveTranscript(sessionId: sessionId, text: text, isFinal: isFinal)
                        }
                    }
                )
                try await live.start()
                session.appleLiveSession = live
                session.liveNormalizedLang = live.normalizedLang
                effectiveInterim = interimEnabled
            }
        }

        session.liveWarmSource = normalizedLang ?? (selectedBackend == .apple ? session.liveNormalizedLang : nil)
        sessions[sessionId] = session

        // Warm the translation pair now so the first caption does not wait 2-3s
        // for a cold TranslationSession, then keep it warm only while idle: the
        // framework drops an idle session after ~45s and re-creating it costs 2-3s.
        if let warmTarget = normalizedTarget {
            let initialWarmSource = session.liveWarmSource
            let warmAppState = session.liveAppState
            let service = translationService
            Task.detached { [weak self] in
                if let initialWarmSource {
                    await service.warm(source: initialWarmSource, target: warmTarget, appState: warmAppState, minIdleSec: 0)
                }
                while true {
                    try? await Task.sleep(nanoseconds: LiveClauseCommitter.liveKeepWarmNs)
                    guard let self, await self.isSessionAlive(sessionId) else { return }
                    if let warmSource = await self.currentWarmSource(sessionId: sessionId) {
                        await service.warm(source: warmSource, target: warmTarget, appState: warmAppState, minIdleSec: 20.0)
                    }
                }
            }
        }

        if let cb = onStreamActiveChange {
            Task { @MainActor in cb(true) }
        }

        return StreamStartResponse(
            ok: true,
            sessionId: sessionId,
            profile: profile.rawValue,
            interimEnabled: effectiveInterim,
            engine: selectedBackend.rawValue,
            appleMode: selectedBackend == .apple ? appleMode.rawValue : nil
        )
    }

    func ingestChunk(sessionId: String, data: Data, appState: String) throws -> StreamChunkResponse {
        guard let session = sessions[sessionId], !session.cancelled else {
            throw RealtimeStreamError.sessionNotFound(sessionId)
        }
        session.lastTouch = Date()
        session.liveAppState = appState

        let samples = try session.decoder.decodeChunk(data)

        if #available(iOS 26.0, *),
           let live = session.appleLiveSession as? any AppleLiveStreaming {
            var rmsValue: Float = 0
            if !samples.isEmpty {
                vDSP_rmsqv(samples, 1, &rmsValue, vDSP_Length(samples.count))
                live.feed(samples: samples)
            }
            session.liveLastRms = Double(rmsValue)
            session.liveTotalAudioSec += Double(samples.count) / 16000.0
            let events = drainEvents(session: session)
            return StreamChunkResponse(
                ok: true,
                sessionId: sessionId,
                vadState: rmsValue >= 0.012 ? "speaking" : "silence",
                rms: (session.liveLastRms * 10000).rounded() / 10000,
                segmentId: session.liveCurrentInterimSegId,
                speechMs: Int(session.liveTotalAudioSec * 1000),
                queueDepth: session.pendingFinalCount + (session.liveInterimTranslating ? 1 : 0),
                events: events
            )
        }

        let step = session.segmenter.push(samples: samples)

        for seg in step.finalSegments {
            enqueueFinal(session: session, payload: seg, appState: appState)
        }

        // Only run interim snapshots when idle to prevent queue buildup and never block final segments.
        if let latestInterim = step.interimSnapshots.last,
           !session.interimInFlight && session.pendingFinalCount == 0 {
            enqueueInterim(session: session, payload: latestInterim, appState: appState)
        }

        let events = drainEvents(session: session)
        return StreamChunkResponse(
            ok: true,
            sessionId: sessionId,
            vadState: session.segmenter.isSpeaking ? "speaking" : "silence",
            rms: (session.segmenter.lastRms * 10000).rounded() / 10000,
            segmentId: session.segmenter.currentSegmentId,
            speechMs: session.segmenter.currentSpeechMs,
            queueDepth: session.pendingFinalCount + (session.interimInFlight ? 1 : 0),
            events: events
        )
    }

    func stopSession(sessionId: String, appState: String) async throws -> StreamStopResponse {
        guard let session = sessions[sessionId] else {
            throw RealtimeStreamError.sessionNotFound(sessionId)
        }
        session.lastTouch = Date()
        session.liveAppState = appState

        if #available(iOS 26.0, *),
           let live = session.appleLiveSession as? any AppleLiveStreaming {
            session.livePauseCommitTask?.cancel()
            session.livePauseCommitTask = nil
            await live.finish()
            session.appleLiveSession = nil
            await session.liveFinalTask?.value
            let events = drainEvents(session: session)
            sessions.removeValue(forKey: sessionId)
            if sessions.isEmpty, let cb = onStreamActiveChange {
                Task { @MainActor in cb(false) }
            }
            return StreamStopResponse(ok: true, sessionId: sessionId, events: events)
        }

        if let tail = session.segmenter.flush() {
            enqueueFinal(session: session, payload: tail, appState: appState)
        }

        let lastTask = session.finalTask
        await lastTask?.value

        let events = drainEvents(session: session)
        sessions.removeValue(forKey: sessionId)

        if sessions.isEmpty, let cb = onStreamActiveChange {
            Task { @MainActor in cb(false) }
        }

        return StreamStopResponse(ok: true, sessionId: sessionId, events: events)
    }

    func cancelSession(sessionId: String) -> Bool {
        guard let session = sessions.removeValue(forKey: sessionId) else {
            return false
        }
        session.cancelled = true
        session.livePauseCommitTask?.cancel()
        session.livePauseCommitTask = nil
        session.liveInterimDebounceTask?.cancel()
        session.liveInterimDebounceTask = nil
        session.pendingEvents.removeAll()
        if #available(iOS 26.0, *),
           let live = session.appleLiveSession as? any AppleLiveStreaming {
            session.appleLiveSession = nil
            Task { await live.cancel() }
        }
        if sessions.isEmpty, let cb = onStreamActiveChange {
            Task { @MainActor in cb(false) }
        }
        return true
    }

    // MARK: - Apple SpeechAnalyzer Continuous Live Streaming

    private struct LiveTranslationOutcome: Sendable {
        let translatedText: String?
        let targetLanguage: String?
        let translateMs: Int?
        let translationError: String?
        let availableMemoryMB: Int
    }


    private func handleLiveTranscript(sessionId: String, text: String, isFinal: Bool) {
        guard let session = sessions[sessionId], !session.cancelled else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let isCJKNoSpace = LiveClauseCommitter.isCJKNoSpaceLanguage(session.liveNormalizedLang)
        let units = LiveClauseCommitter.splitLiveUnits(trimmed, isCJKNoSpace: isCJKNoSpace)
        session.liveLastTranscriptToken &+= 1
        session.liveLatestFullUnits = units
        session.livePauseCommitTask?.cancel()
        session.livePauseCommitTask = nil

        var startIdx = LiveClauseCommitter.resolveCommittedStartIndex(
            units: units,
            committedCount: session.liveCommittedUnits,
            anchor: session.liveCommittedTailAnchor,
            isCJKNoSpace: isCJKNoSpace
        )
        // A segment never starts with punctuation, but after a final resets the
        // committed state the previous sentence's closing mark leaks into the head
        // of the next segment and shows up as ".내일은" in the translation.
        while startIdx < units.count, LiveClauseCommitter.isPunctuationOnlyUnit(units[startIdx]) {
            startIdx += 1
        }
        var remaining = Array(units[startIdx...])

        if isFinal {
            session.liveInterimDebounceTask?.cancel()
            session.liveInterimDebounceTask = nil
            session.livePendingInterimText = nil
            session.liveLastVolatileTail = ""
            if !remaining.isEmpty {
                let finalText = LiveClauseCommitter.joinLiveUnits(remaining, isCJKNoSpace: isCJKNoSpace)
                let segId = session.liveCurrentInterimSegId
                session.liveNextSegmentId += 1
                session.liveCurrentInterimSegId = session.liveNextSegmentId
                enqueueLiveFinal(session: session, segmentId: segId, text: finalText)
            }
            session.liveCommittedUnits = 0
            session.liveCommittedTailAnchor.removeAll(keepingCapacity: true)
            session.liveLatestFullUnits.removeAll(keepingCapacity: true)
            return
        }

        // Volatile word-by-word update: sentence/clause-first commit tuned by StreamProfile.
        let tuning = LiveClauseCommitter.LiveCommitTuning.forProfile(session.profile)
        var commitCount = 0
        if !isCJKNoSpace {
            let guardCount = tuning.guardWords
            let safeEnd = max(0, remaining.count - guardCount)
            var lastTerminalPunctIdx: Int? = nil
            var lastSoftPunctIdx: Int? = nil
            for idx in 0..<remaining.count {
                guard let lastCh = remaining[idx].last else { continue }
                if LiveClauseCommitter.liveTerminalPunctSet.contains(lastCh) {
                    lastTerminalPunctIdx = idx
                } else if LiveClauseCommitter.liveSoftPunctSet.contains(lastCh) {
                    lastSoftPunctIdx = idx
                }
            }
            if let idx = lastTerminalPunctIdx,
               let lastCh = remaining[idx].last,
               idx >= tuning.terminalPunctMinIndex || (idx == 0 && (lastCh == "?" || lastCh == "!")) {
                commitCount = idx + 1
            } else if let idx = lastSoftPunctIdx, idx >= tuning.softPunctMinIndex {
                commitCount = idx + 1
            } else if remaining.count >= tuning.boundaryMinUnits && safeEnd > tuning.boundaryScanStart {
                let isKo = session.liveNormalizedLang.lowercased().hasPrefix("ko")
                var bestBoundary: Int? = nil
                for idx in tuning.boundaryScanStart..<safeEnd {
                    let stem = remaining[idx].trimmingCharacters(in: .punctuationCharacters).lowercased()
                    if isKo {
                        if stem.count >= 2 && LiveClauseCommitter.koBoundarySuffixes.contains(where: { stem.hasSuffix($0) }) {
                            bestBoundary = idx + 1
                        }
                    } else {
                        if LiveClauseCommitter.liveEnglishBoundaryWords.contains(stem) {
                            bestBoundary = idx
                        }
                    }
                }
                if let boundaryIdx = bestBoundary {
                    commitCount = boundaryIdx
                } else if remaining.count >= tuning.fallbackMinUnits {
                    commitCount = remaining.count - guardCount
                }
            } else if remaining.count >= tuning.fallbackMinUnits {
                commitCount = remaining.count - guardCount
            }
        } else {
            let guardCount = tuning.guardCJKChars
            let safeEnd = max(0, remaining.count - guardCount)
            var lastTerminalPunctIdx: Int? = nil
            var lastSoftPunctIdx: Int? = nil
            for idx in 0..<remaining.count {
                guard let lastCh = remaining[idx].last else { continue }
                if LiveClauseCommitter.liveTerminalPunctSet.contains(lastCh) {
                    lastTerminalPunctIdx = idx
                } else if LiveClauseCommitter.liveSoftPunctSet.contains(lastCh) {
                    lastSoftPunctIdx = idx
                }
            }
            if let idx = lastTerminalPunctIdx, idx >= tuning.cjkTerminalPunctMinIndex {
                commitCount = idx + 1
            } else if let idx = lastSoftPunctIdx, idx >= tuning.cjkSoftPunctMinIndex {
                commitCount = idx + 1
            } else if remaining.count >= tuning.cjkBoundaryMinUnits && safeEnd > tuning.cjkScanStart {
                let isJa = session.liveNormalizedLang.lowercased().hasPrefix("ja")
                var bestBoundary: Int? = nil
                if isJa {
                    for idx in tuning.cjkScanStart..<safeEnd where idx >= 1 {
                        let pair = remaining[idx - 1] + remaining[idx]
                        if LiveClauseCommitter.jaClauseEndings2.contains(pair) {
                            bestBoundary = idx + 1
                        }
                    }
                    if bestBoundary == nil {
                        for idx in tuning.cjkScanStart..<safeEnd {
                            if LiveClauseCommitter.jaTeLinkers.contains(remaining[idx]),
                               idx + 1 < remaining.count,
                               !LiveClauseCommitter.jaContinuationNext.contains(remaining[idx + 1]) {
                                bestBoundary = idx + 1
                            }
                        }
                    }
                } else {
                    for idx in tuning.cjkScanStart..<safeEnd {
                        if LiveClauseCommitter.zhCutAfter.contains(remaining[idx]) {
                            bestBoundary = idx + 1
                        } else if LiveClauseCommitter.zhCutBefore.contains(remaining[idx]) {
                            bestBoundary = idx
                        }
                    }
                }
                if let boundaryIdx = bestBoundary {
                    commitCount = boundaryIdx
                } else if remaining.count >= tuning.cjkFallbackMinUnits {
                    commitCount = remaining.count - guardCount
                }
            } else if remaining.count >= tuning.cjkFallbackMinUnits {
                commitCount = remaining.count - guardCount
            }
        }

        if commitCount > 0 {
            let committedSlice = Array(remaining[0..<commitCount])
            let commitText = LiveClauseCommitter.joinLiveUnits(committedSlice, isCJKNoSpace: isCJKNoSpace)
            session.liveCommittedUnits = startIdx + commitCount
            session.liveCommittedTailAnchor.append(contentsOf: committedSlice.map(LiveClauseCommitter.normalizeAnchorUnit))
            if session.liveCommittedTailAnchor.count > 4 {
                session.liveCommittedTailAnchor = Array(session.liveCommittedTailAnchor.suffix(4))
            }
            let segId = session.liveCurrentInterimSegId
            session.liveNextSegmentId += 1
            session.liveCurrentInterimSegId = session.liveNextSegmentId
            enqueueLiveFinal(session: session, segmentId: segId, text: commitText)
            remaining = Array(remaining[commitCount...])
            if remaining.isEmpty {
                session.liveInterimDebounceTask?.cancel()
                session.liveInterimDebounceTask = nil
                session.livePendingInterimText = nil
            }
        }

        if !remaining.isEmpty {
            let token = session.liveLastTranscriptToken
            let sid = session.id
            let pauseNs = UInt64(tuning.pauseCommitMs) * 1_000_000
            session.livePauseCommitTask = Task {
                try? await Task.sleep(nanoseconds: pauseNs)
                guard !Task.isCancelled else { return }
                await self.commitPausedTail(sessionId: sid, expectedToken: token)
            }
        }

        if session.interimEnabled {
            let tailText = LiveClauseCommitter.joinLiveUnits(remaining, isCJKNoSpace: isCJKNoSpace)
            let allowInterim = session.target == nil
                || LiveClauseCommitter.shouldTranslateInterim(tailText, lang: session.liveNormalizedLang, isCJKNoSpace: isCJKNoSpace)
            if allowInterim && !tailText.isEmpty && tailText != session.liveLastVolatileTail {
                session.liveLastVolatileTail = tailText
                session.livePendingInterimText = tailText
                if session.target == nil {
                    // Raw STT mode (no translation): emit immediately for accurate latency measurement.
                    kickLiveInterimTranslator(session: session)
                } else {
                    // Coalesce rapid 1ms volatile bursts so Apple Translation only runs on the latest phrase.
                    session.liveInterimDebounceTask?.cancel()
                    let sid = session.id
                    session.liveInterimDebounceTask = Task {
                        try? await Task.sleep(nanoseconds: LiveClauseCommitter.liveInterimDebounceNs)
                        guard !Task.isCancelled else { return }
                        await self.flushDebouncedInterim(sessionId: sid)
                    }
                }
            }
        }
    }

    private func commitPausedTail(sessionId: String, expectedToken: UInt64) {
        guard let session = sessions[sessionId],
              !session.cancelled,
              session.liveLastTranscriptToken == expectedToken else {
            return
        }
        session.livePauseCommitTask = nil
        let units = session.liveLatestFullUnits
        guard !units.isEmpty else { return }

        let isCJKNoSpace = LiveClauseCommitter.isCJKNoSpaceLanguage(session.liveNormalizedLang)
        var startIdx = LiveClauseCommitter.resolveCommittedStartIndex(
            units: units,
            committedCount: session.liveCommittedUnits,
            anchor: session.liveCommittedTailAnchor,
            isCJKNoSpace: isCJKNoSpace
        )
        while startIdx < units.count, LiveClauseCommitter.isPunctuationOnlyUnit(units[startIdx]) {
            startIdx += 1
        }
        let remaining = Array(units[startIdx...])
        guard !remaining.isEmpty else { return }

        let commitText = LiveClauseCommitter.joinLiveUnits(remaining, isCJKNoSpace: isCJKNoSpace)
        guard LiveClauseCommitter.hasTranslatableContent(commitText) else { return }

        session.liveCommittedUnits = startIdx + remaining.count
        session.liveCommittedTailAnchor.append(contentsOf: remaining.map(LiveClauseCommitter.normalizeAnchorUnit))
        if session.liveCommittedTailAnchor.count > 4 {
            session.liveCommittedTailAnchor = Array(session.liveCommittedTailAnchor.suffix(4))
        }
        session.liveInterimDebounceTask?.cancel()
        session.liveInterimDebounceTask = nil
        session.livePendingInterimText = nil
        session.liveLastVolatileTail = ""

        let segId = session.liveCurrentInterimSegId
        session.liveNextSegmentId += 1
        session.liveCurrentInterimSegId = session.liveNextSegmentId
        enqueueLiveFinal(session: session, segmentId: segId, text: commitText)
    }

    private func lookupLiveCache(session: SessionState, key: String, target: String) -> LiveTranslationOutcome? {
        guard let idx = session.liveTranslationCache.firstIndex(where: { $0.key == key && $0.target == target }) else {
            return nil
        }
        let entry = session.liveTranslationCache.remove(at: idx)
        session.liveTranslationCache.append(entry)
        return entry.outcome
    }

    private func storeLiveCache(session: SessionState, key: String, target: String, outcome: LiveTranslationOutcome) {
        if let idx = session.liveTranslationCache.firstIndex(where: { $0.key == key && $0.target == target }) {
            session.liveTranslationCache.remove(at: idx)
        }
        session.liveTranslationCache.append((key: key, target: target, outcome: outcome))
        if session.liveTranslationCache.count > LiveClauseCommitter.liveCacheMaxEntries {
            session.liveTranslationCache.removeFirst(session.liveTranslationCache.count - LiveClauseCommitter.liveCacheMaxEntries)
        }
    }

    private func flushDebouncedInterim(sessionId: String) {
        guard let session = sessions[sessionId], !session.cancelled else { return }
        session.liveInterimDebounceTask = nil
        kickLiveInterimTranslator(session: session)
    }

    private func kickLiveInterimTranslator(session: SessionState) {
        guard !session.liveInterimTranslating,
              session.pendingFinalCount == 0,
              !session.liveFinalBatchRunning else {
            return
        }
        guard let nextText = session.livePendingInterimText, !nextText.isEmpty else { return }
        session.livePendingInterimText = nil
        session.liveInterimTranslating = true

        let sessionId = session.id
        let segId = session.liveCurrentInterimSegId
        let sourceLang = session.liveNormalizedLang
        let target = session.target
        let appState = session.liveAppState
        let cacheKey = LiveClauseCommitter.liveCacheKey(nextText)

        let translationTask = Task<LiveTranslationOutcome, Never> {
            if let target {
                if await self.translationService.prefersFinalOnlyStreaming() {
                    return LiveTranslationOutcome(
                        translatedText: nil,
                        targetLanguage: target,
                        translateMs: nil,
                        translationError: nil,
                        availableMemoryMB: NetworkUtils.availableMemoryMB()
                    )
                }
                do {
                    let tr = try await self.translationService.translate(
                        text: nextText,
                        source: sourceLang,
                        target: target,
                        appState: appState
                    )
                    return LiveTranslationOutcome(
                        translatedText: tr.translatedText,
                        targetLanguage: tr.targetLanguage,
                        translateMs: tr.elapsedMs,
                        translationError: nil,
                        availableMemoryMB: tr.availableMemoryMB
                    )
                } catch {
                    return LiveTranslationOutcome(
                        translatedText: nil,
                        targetLanguage: target,
                        translateMs: nil,
                        translationError: error.localizedDescription,
                        availableMemoryMB: NetworkUtils.availableMemoryMB()
                    )
                }
            }
            return LiveTranslationOutcome(
                translatedText: nil,
                targetLanguage: nil,
                translateMs: nil,
                translationError: nil,
                availableMemoryMB: NetworkUtils.availableMemoryMB()
            )
        }

        session.liveInFlightKey = cacheKey
        session.liveInFlightTarget = target
        session.liveInFlightTask = translationTask

        Task {
            let outcome = await translationTask.value
            self.finishLiveInterim(
                sessionId: sessionId,
                segmentId: segId,
                sourceText: nextText,
                cacheKey: cacheKey,
                sourceLang: sourceLang,
                targetLang: target,
                outcome: outcome
            )
        }
    }

    private func finishLiveInterim(
        sessionId: String,
        segmentId: Int,
        sourceText: String,
        cacheKey: String,
        sourceLang: String,
        targetLang: String?,
        outcome: LiveTranslationOutcome
    ) {
        guard let session = sessions[sessionId] else { return }
        session.liveInterimTranslating = false
        if session.liveInFlightKey == cacheKey {
            session.liveInFlightKey = ""
            session.liveInFlightTarget = nil
            session.liveInFlightTask = nil
        }
        if outcome.translationError == nil,
           let targetLang,
           let translated = outcome.translatedText,
           !translated.isEmpty {
            storeLiveCache(session: session, key: cacheKey, target: targetLang, outcome: outcome)
        }
        if !session.cancelled && !session.finalizedSegmentIds.contains(segmentId) {
            let nextRev = (session.segmentRevisions[segmentId] ?? 0) + 1
            session.segmentRevisions[segmentId] = nextRev
            session.pendingEvents.append(StreamCaptionEvent(
                kind: "interim",
                engine: "apple",
                segmentId: segmentId,
                revision: nextRev,
                text: sourceText,
                translatedText: outcome.translatedText,
                language: sourceLang,
                targetLanguage: outcome.targetLanguage ?? targetLang,
                asrMs: 0,
                translateMs: outcome.translateMs,
                elapsedMs: outcome.translateMs ?? 0,
                audioSec: 0,
                rtfx: 0,
                translationError: outcome.translationError
            ))
            if let cb = onInterimCaption {
                let tr = outcome.translatedText ?? ""
                let tgt = outcome.targetLanguage ?? targetLang
                let ms = outcome.translateMs ?? 0
                Task { @MainActor in
                    cb(sourceText, tr, sourceLang, tgt, ms)
                }
            }
        }
        if !session.cancelled && session.livePendingInterimText != nil {
            kickLiveInterimTranslator(session: session)
        }
    }

    private func enqueueLiveFinal(session: SessionState, segmentId: Int, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        session.pendingFinalSegmentIds.insert(segmentId)
        session.pendingFinalCount += 1

        guard LiveClauseCommitter.hasTranslatableContent(trimmed) else {
            finishFinal(sessionId: session.id, segmentId: segmentId, result: nil)
            return
        }

        session.livePendingFinals.append((segmentId: segmentId, text: trimmed))

        // One drain loop per session. While it runs, later finals only queue up and
        // are translated together in the next batch instead of waiting behind each other.
        guard !session.liveFinalBatchRunning else { return }
        session.liveFinalBatchRunning = true

        let previous = session.liveFinalTask
        let sessionId = session.id
        let task = Task {
            await previous?.value
            await self.drainLiveFinals(sessionId: sessionId)
        }
        session.liveFinalTask = task
    }

    private func drainLiveFinals(sessionId: String) async {
        while let session = sessions[sessionId], !session.cancelled {
            let batch = session.livePendingFinals
            guard !batch.isEmpty else { break }
            session.livePendingFinals.removeAll(keepingCapacity: true)

            let outcomes = await translateLiveBatch(session: session, texts: batch.map(\.text))
            for (item, outcome) in zip(batch, outcomes) {
                let result = makeLiveFinalResult(
                    text: item.text,
                    sourceLang: session.liveNormalizedLang,
                    appState: session.liveAppState,
                    outcome: outcome
                )
                finishFinal(sessionId: sessionId, segmentId: item.segmentId, result: result)
            }
        }
        if let session = sessions[sessionId] {
            session.liveFinalBatchRunning = false
            if !session.cancelled && session.livePendingInterimText != nil && !session.liveInterimTranslating {
                kickLiveInterimTranslator(session: session)
            }
        }
    }

    private func translateLiveBatch(session: SessionState, texts: [String]) async -> [LiveTranslationOutcome] {
        let sourceLang = session.liveNormalizedLang
        let target = session.target
        let appState = session.liveAppState

        guard let target else {
            return texts.map { _ in
                LiveTranslationOutcome(
                    translatedText: nil,
                    targetLanguage: nil,
                    translateMs: nil,
                    translationError: nil,
                    availableMemoryMB: NetworkUtils.availableMemoryMB()
                )
            }
        }

        if texts.count == 1 {
            let outcome = await translateLiveSingle(
                session: session,
                text: texts[0],
                source: sourceLang,
                target: target,
                appState: appState
            )
            return [outcome]
        }

        // Fragments that piled up while a request was in flight go out as one
        // newline-joined call: one round trip instead of N, and each fragment keeps
        // the context of its neighbours, which short fragments lose on their own.
        do {
            let tr = try await translationService.translate(
                text: texts.joined(separator: "\n"),
                source: sourceLang,
                target: target,
                appState: appState
            )
            let parts = tr.translatedText
                .split(separator: "\n", omittingEmptySubsequences: true)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }

            if parts.count == texts.count {
                return parts.map { part in
                    LiveTranslationOutcome(
                        translatedText: part,
                        targetLanguage: tr.targetLanguage,
                        translateMs: tr.elapsedMs,
                        translationError: nil,
                        availableMemoryMB: tr.availableMemoryMB
                    )
                }
            }
        } catch {
            // Line structure lost or the batch call failed: translate one by one.
        }

        var outcomes: [LiveTranslationOutcome] = []
        outcomes.reserveCapacity(texts.count)
        for text in texts {
            let outcome = await translateLiveSingle(
                session: session,
                text: text,
                source: sourceLang,
                target: target,
                appState: appState
            )
            outcomes.append(outcome)
        }
        return outcomes
    }

    private func translateLiveSingle(
        session: SessionState,
        text: String,
        source: String,
        target: String,
        appState: String
    ) async -> LiveTranslationOutcome {
        let cacheKey = LiveClauseCommitter.liveCacheKey(text)

        if let hit = lookupLiveCache(session: session, key: cacheKey, target: target) {
            return LiveTranslationOutcome(
                translatedText: hit.translatedText,
                targetLanguage: hit.targetLanguage ?? target,
                translateMs: 0,
                translationError: hit.translationError,
                availableMemoryMB: hit.availableMemoryMB
            )
        }

        if cacheKey == session.liveInFlightKey,
           target == session.liveInFlightTarget,
           let sharedTask = session.liveInFlightTask {
            let hit = await sharedTask.value
            if hit.translationError == nil, let textHit = hit.translatedText, !textHit.isEmpty {
                return LiveTranslationOutcome(
                    translatedText: textHit,
                    targetLanguage: hit.targetLanguage ?? target,
                    translateMs: 0,
                    translationError: nil,
                    availableMemoryMB: hit.availableMemoryMB
                )
            }
        }

        do {
            let tr = try await translationService.translate(
                text: text,
                source: source,
                target: target,
                appState: appState
            )
            return LiveTranslationOutcome(
                translatedText: tr.translatedText,
                targetLanguage: tr.targetLanguage,
                translateMs: tr.elapsedMs,
                translationError: nil,
                availableMemoryMB: tr.availableMemoryMB
            )
        } catch {
            return LiveTranslationOutcome(
                translatedText: nil,
                targetLanguage: target,
                translateMs: nil,
                translationError: error.localizedDescription,
                availableMemoryMB: NetworkUtils.availableMemoryMB()
            )
        }
    }

    private func makeLiveFinalResult(
        text: String,
        sourceLang: String,
        appState: String,
        outcome: LiveTranslationOutcome
    ) -> ASRRunResult {
        ASRRunResult(
            ok: true,
            engine: "apple",
            text: text,
            elapsedMs: outcome.translateMs ?? 0,
            asrMs: 0,
            translateMs: outcome.translateMs,
            translatedText: outcome.translatedText,
            targetLanguage: outcome.targetLanguage,
            translationError: outcome.translationError,
            audioSec: 0,
            rtfx: 0,
            language: sourceLang,
            appState: appState,
            availableMemoryMB: outcome.availableMemoryMB,
            thermalState: NetworkUtils.thermalStateName(),
            source: "stream_live_final",
            error: nil
        )
    }

    private func isSessionAlive(_ sessionId: String) -> Bool {
        guard let session = sessions[sessionId] else { return false }
        return !session.cancelled
    }

    private func currentWarmSource(sessionId: String) -> String? {
        guard let session = sessions[sessionId], !session.cancelled else { return nil }
        return session.liveWarmSource
    }

    private func pruneExpiredSessions() {
        let now = Date()
        let expired = sessions.filter { now.timeIntervalSince($0.value.lastTouch) > Self.sessionTTLSec }.map(\.key)
        for key in expired {
            sessions[key]?.livePauseCommitTask?.cancel()
            sessions[key]?.livePauseCommitTask = nil
            sessions[key]?.cancelled = true
            sessions.removeValue(forKey: key)
        }
    }

    private func shouldContinueInterim(sessionId: String, segmentId: Int) -> Bool {
        guard let session = sessions[sessionId] else { return false }
        return !session.cancelled
            && !session.pendingFinalSegmentIds.contains(segmentId)
            && !session.finalizedSegmentIds.contains(segmentId)
    }

    private func enqueueInterim(
        session: SessionState,
        payload: AdaptiveSpeechSegmenter.SegmentPayload,
        appState: String
    ) {
        session.interimInFlight = true
        let sessionId = session.id
        let backend = session.backend
        let lang = session.lang
        let target = session.target

        Task {
            let result = await self.runInterimPipeline(
                sessionId: sessionId,
                segmentId: payload.segmentId,
                backend: backend,
                samples: payload.samples,
                lang: lang,
                target: target,
                appState: appState
            )
            self.finishInterim(sessionId: sessionId, segmentId: payload.segmentId, result: result)
        }
    }

    private func finishInterim(sessionId: String, segmentId: Int, result: ASRRunResult?) {
        guard let session = sessions[sessionId] else { return }
        session.interimInFlight = false
        guard !session.cancelled,
              !session.pendingFinalSegmentIds.contains(segmentId),
              !session.finalizedSegmentIds.contains(segmentId),
              let result else {
            return
        }
        let trimmed = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let detected = result.language, !detected.isEmpty {
            session.liveWarmSource = detected
        }

        let nextRev = (session.segmentRevisions[segmentId] ?? 0) + 1
        session.segmentRevisions[segmentId] = nextRev

        session.pendingEvents.append(StreamCaptionEvent(
            kind: "interim",
            engine: result.engine,
            segmentId: segmentId,
            revision: nextRev,
            text: result.text,
            translatedText: result.translatedText,
            language: result.language,
            targetLanguage: result.targetLanguage,
            asrMs: result.asrMs,
            translateMs: result.translateMs,
            elapsedMs: result.elapsedMs,
            audioSec: result.audioSec,
            rtfx: result.rtfx,
            translationError: result.translationError
        ))
        if let cb = onInterimCaption {
            let src = result.text
            let tr = result.translatedText ?? ""
            let srcLang = result.language
            let tgtLang = result.targetLanguage
            let ms = result.elapsedMs
            Task { @MainActor in
                cb(src, tr, srcLang, tgtLang, ms)
            }
        }
    }

    private func enqueueFinal(
        session: SessionState,
        payload: AdaptiveSpeechSegmenter.SegmentPayload,
        appState: String
    ) {
        session.pendingFinalSegmentIds.insert(payload.segmentId)
        session.pendingFinalCount += 1
        let previous = session.finalTask
        let sessionId = session.id
        let backend = session.backend
        let lang = session.lang
        let target = session.target

        let task = Task {
            await previous?.value
            let result = await self.runPipeline(
                backend: backend,
                samples: payload.samples,
                lang: lang,
                target: target,
                appState: appState,
                source: "stream_final"
            )
            self.finishFinal(sessionId: sessionId, segmentId: payload.segmentId, result: result)
        }
        session.finalTask = task
    }

    private func finishFinal(sessionId: String, segmentId: Int, result: ASRRunResult?) {
        guard let session = sessions[sessionId] else { return }
        session.pendingFinalCount = max(0, session.pendingFinalCount - 1)
        session.finalizedSegmentIds.insert(segmentId)
        guard !session.cancelled, let result else { return }

        let trimmed = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let detected = result.language, !detected.isEmpty {
            session.liveWarmSource = detected
        }

        let nextRev = (session.segmentRevisions[segmentId] ?? 0) + 1
        session.segmentRevisions[segmentId] = nextRev

        session.pendingEvents.append(StreamCaptionEvent(
            kind: "final",
            engine: result.engine,
            segmentId: segmentId,
            revision: nextRev,
            text: result.text,
            translatedText: result.translatedText,
            language: result.language,
            targetLanguage: result.targetLanguage,
            asrMs: result.asrMs,
            translateMs: result.translateMs,
            elapsedMs: result.elapsedMs,
            audioSec: result.audioSec,
            rtfx: result.rtfx,
            translationError: result.translationError
        ))

        if let cb = onFinalCaption {
            Task { @MainActor in cb(result) }
        }
    }

    private func drainEvents(session: SessionState) -> [StreamCaptionEvent] {
        guard !session.pendingEvents.isEmpty else { return [] }
        let out = session.pendingEvents
        session.pendingEvents.removeAll(keepingCapacity: true)
        return out
    }

    private func runInterimPipeline(
        sessionId: String,
        segmentId: Int,
        backend: ASRBackend,
        samples: [Float],
        lang: String?,
        target: String?,
        appState: String
    ) async -> ASRRunResult? {
        guard shouldContinueInterim(sessionId: sessionId, segmentId: segmentId) else {
            return nil
        }
        do {
            var result = try await asrEngine.transcribeSamples(
                samples,
                language: lang,
                backend: backend,
                appState: appState,
                source: "stream_interim"
            )
            // Skip Apple Translation if FINAL has already been queued for this segment.
            guard shouldContinueInterim(sessionId: sessionId, segmentId: segmentId) else {
                return nil
            }
            if let target {
                do {
                    let tr = try await translationService.translate(
                        text: result.text,
                        source: result.language,
                        target: target,
                        appState: appState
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
                        targetLanguage: target,
                        translateMs: nil,
                        translationError: error.localizedDescription
                    )
                }
            }
            return result
        } catch {
            print("[RealtimeStream] pipeline error (stream_interim): \(error.localizedDescription)")
            return nil
        }
    }

    private func runPipeline(
        backend: ASRBackend,
        samples: [Float],
        lang: String?,
        target: String?,
        appState: String,
        source: String
    ) async -> ASRRunResult? {
        do {
            var result = try await asrEngine.transcribeSamples(
                samples,
                language: lang,
                backend: backend,
                appState: appState,
                source: source
            )
            if let target {
                do {
                    let tr = try await translationService.translate(
                        text: result.text,
                        source: result.language,
                        target: target,
                        appState: appState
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
                        targetLanguage: target,
                        translateMs: nil,
                        translationError: error.localizedDescription
                    )
                }
            }
            return result
        } catch {
            print("[RealtimeStream] pipeline error (\(source)): \(error.localizedDescription)")
            return nil
        }
    }
}
