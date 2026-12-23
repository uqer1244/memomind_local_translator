import Foundation
import Speech
import AVFoundation

enum AppleSpeechError: LocalizedError {
    case unsupportedOS
    case unavailable
    case noSupportedLocale(String)
    case audioConversionFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedOS:
            return "Apple SpeechAnalyzer 온디바이스 STT는 iOS 26.0 이상이 필요합니다."
        case .unavailable:
            return "이 기기에서 Apple SpeechTranscriber를 사용할 수 없습니다."
        case .noSupportedLocale(let localeId):
            return "지원하지 않는 언어 로케일입니다: \(localeId)"
        case .audioConversionFailed(let reason):
            return "오디오 버퍼 변환 실패: \(reason)"
        }
    }
}

/// On-device Apple SpeechAnalyzer + SpeechTranscriber runner (iOS 26+).
/// Runs out-of-process in the OS speech daemon with minimal app memory footprint.
actor AppleSpeechRunner {
    private var preparedLocaleIds: [String] = []
    private var cachedLocales: [String: Locale] = [:]
    private var cachedFormats: [String: AVAudioFormat] = [:]
    private var verifiedInstalled: Set<String> = []

    static let defaultLocales = ["en-US", "ja-JP", "ko-KR", "zh-CN"]

    func installedLocalesSummary() -> [String] {
        preparedLocaleIds
    }

    func prepare(
        defaultLocales: [String] = AppleSpeechRunner.defaultLocales,
        progress: @escaping @Sendable (Double, String) -> Void
    ) async throws {
        guard #available(iOS 26.0, *) else {
            throw AppleSpeechError.unsupportedOS
        }
        guard SpeechTranscriber.isAvailable else {
            throw AppleSpeechError.unavailable
        }

        progress(0.15, "설치된 Apple STT 언어 확인 중...")
        let installed = await SpeechTranscriber.installedLocales
        var readyIds: [String] = []
        for locale in installed {
            let normId = locale.identifier.replacingOccurrences(of: "_", with: "-")
            cachedLocales[normId] = locale
            verifiedInstalled.insert(locale.identifier)
            readyIds.append(normId)
        }

        // Fast path: if at least one locale is already installed on-device, become ready immediately
        // instead of blocking on downloading every default locale upfront.
        if !readyIds.isEmpty {
            preparedLocaleIds = readyIds
            progress(1.0, "준비 완료 (\(readyIds.prefix(4).joined(separator: ", ")))")
            return
        }

        // Otherwise install the primary locale first (en-US) so startup finishes quickly.
        let total = Double(max(defaultLocales.count, 1))
        for (idx, rawId) in defaultLocales.enumerated() {
            progress(Double(idx) / total * 0.9, "Apple STT 언어 확인 중: \(rawId)")
            let reqLocale = Locale(identifier: rawId)
            guard let resolved = await SpeechTranscriber.supportedLocale(equivalentTo: reqLocale) else {
                continue
            }
            let module = SpeechTranscriber(locale: resolved, preset: .transcription)
            let status = await AssetInventory.status(forModules: [module])
            switch status {
            case .installed:
                cachedLocales[rawId] = resolved
                verifiedInstalled.insert(resolved.identifier)
                readyIds.append(resolved.identifier)
            case .supported:
                do {
                    _ = try await AssetInventory.reserve(locale: resolved)
                    progress(Double(idx) / total * 0.9, "Apple STT 자산 다운로드 중: \(resolved.identifier)")
                    if let installReq = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
                        try await installReq.downloadAndInstall()
                    }
                    cachedLocales[rawId] = resolved
                    verifiedInstalled.insert(resolved.identifier)
                    readyIds.append(resolved.identifier)
                } catch {
                    print("[AppleSpeech] asset install failed for \(resolved.identifier): \(error.localizedDescription)")
                }
            case .downloading:
                readyIds.append(resolved.identifier)
            case .unsupported:
                continue
            @unknown default:
                continue
            }
            if !readyIds.isEmpty { break }
        }

        guard !readyIds.isEmpty else {
            throw AppleSpeechError.noSupportedLocale(defaultLocales.joined(separator: ", "))
        }
        preparedLocaleIds = readyIds
        progress(1.0, "준비 완료 (\(readyIds.joined(separator: ", ")))")
    }

    func transcribe(audio: [Float], language: String?) async throws -> (text: String, detectedLanguage: String?) {
        guard #available(iOS 26.0, *) else {
            throw AppleSpeechError.unsupportedOS
        }
        guard SpeechTranscriber.isAvailable else {
            throw AppleSpeechError.unavailable
        }
        guard !audio.isEmpty else {
            return ("", Self.normalizedLanguage(from: language))
        }

        let targetLocaleId = Self.bcp47Locale(for: language)
        let resolved: Locale
        if let cached = cachedLocales[targetLocaleId] {
            resolved = cached
        } else {
            guard let found = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: targetLocaleId)) else {
                throw AppleSpeechError.noSupportedLocale(targetLocaleId)
            }
            cachedLocales[targetLocaleId] = found
            resolved = found
        }

        let transcriber = SpeechTranscriber(locale: resolved, preset: .transcription)
        if !verifiedInstalled.contains(resolved.identifier) {
            let status = await AssetInventory.status(forModules: [transcriber])
            if status == .installed {
                verifiedInstalled.insert(resolved.identifier)
            } else if status == .supported {
                _ = try? await AssetInventory.reserve(locale: resolved)
                if let installReq = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                    try await installReq.downloadAndInstall()
                }
                verifiedInstalled.insert(resolved.identifier)
            }
        }

        guard let inputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16000,
            channels: 1,
            interleaved: false
        ) else {
            throw AppleSpeechError.audioConversionFailed("입력 포맷 생성 실패")
        }

        let bestFormat: AVAudioFormat
        if let cachedFmt = cachedFormats[resolved.identifier] {
            bestFormat = cachedFmt
        } else {
            let fmt = await SpeechAnalyzer.bestAvailableAudioFormat(
                compatibleWith: [transcriber],
                considering: inputFormat
            ) ?? inputFormat
            cachedFormats[resolved.identifier] = fmt
            bestFormat = fmt
        }

        let buffer = try Self.makePCMBuffer(from: audio, inputFormat: inputFormat, targetFormat: bestFormat)
        let stream = AsyncStream<AnalyzerInput> { continuation in
            continuation.yield(AnalyzerInput(buffer: buffer))
            continuation.finish()
        }

        // Release speech daemon resources promptly after transcription to reduce
        // background contention with the Apple Translation daemon.
        let options = SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .whileInUse)
        let analyzer = SpeechAnalyzer(modules: [transcriber], options: options)

        let collector = Task { () throws -> String in
            var finals: [String] = []
            var latestVolatile = ""
            for try await result in transcriber.results {
                let piece = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                if piece.isEmpty { continue }
                if result.isFinal {
                    finals.append(piece)
                    latestVolatile = ""
                } else {
                    latestVolatile = piece
                }
            }
            if !finals.isEmpty {
                return finals.joined(separator: " ")
            }
            return latestVolatile
        }

        do {
            _ = try await analyzer.analyzeSequence(stream)
            try await analyzer.finalizeAndFinishThroughEndOfInput()
        } catch {
            collector.cancel()
            throw error
        }

        let transcript = try await collector.value
        let normalizedLang = AppleTranslationService.normalizeLanguageIdentifier(resolved.identifier)
            ?? Self.normalizedLanguage(from: language)
        return (transcript, normalizedLang)
    }

    @available(iOS 26.0, *)
    func createLiveStreamSession(
        language: String?,
        mode: AppleLiveMode = .speech,
        onTranscript: @escaping @Sendable (_ text: String, _ isFinal: Bool) -> Void
    ) async throws -> any AppleLiveStreaming {
        guard let inputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16000,
            channels: 1,
            interleaved: false
        ) else {
            throw AppleSpeechError.audioConversionFailed("입력 포맷 생성 실패")
        }

        let targetLocaleId = Self.bcp47Locale(for: language)

        if mode == .sf {
            let normalizedLang = AppleTranslationService.normalizeLanguageIdentifier(targetLocaleId)
                ?? Self.normalizedLanguage(from: language)
                ?? "en"
            return SFLiveStreamSession(
                locale: Locale(identifier: targetLocaleId),
                normalizedLang: normalizedLang,
                inputFormat: inputFormat,
                onTranscript: onTranscript
            )
        }

        if mode == .dictation {
            guard let resolved = await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: targetLocaleId)) else {
                throw AppleSpeechError.noSupportedLocale(targetLocaleId)
            }
            let dictation = DictationTranscriber(
                locale: resolved,
                contentHints: [],
                transcriptionOptions: [.punctuation],
                reportingOptions: [.volatileResults, .frequentFinalization],
                attributeOptions: []
            )
            let status = await AssetInventory.status(forModules: [dictation])
            if status == .supported {
                _ = try? await AssetInventory.reserve(locale: resolved)
                if let installReq = try await AssetInventory.assetInstallationRequest(supporting: [dictation]) {
                    try await installReq.downloadAndInstall()
                }
            }
            let bestFormat = await SpeechAnalyzer.bestAvailableAudioFormat(
                compatibleWith: [dictation],
                considering: inputFormat
            ) ?? inputFormat
            let normalizedLang = AppleTranslationService.normalizeLanguageIdentifier(resolved.identifier)
                ?? Self.normalizedLanguage(from: language)
                ?? "en"
            return AppleLiveStreamSession(
                locale: resolved,
                normalizedLang: normalizedLang,
                mode: .dictation,
                inputFormat: inputFormat,
                targetFormat: bestFormat,
                onTranscript: onTranscript
            )
        }

        guard SpeechTranscriber.isAvailable else {
            throw AppleSpeechError.unavailable
        }

        let resolved: Locale
        if let cached = cachedLocales[targetLocaleId] {
            resolved = cached
        } else {
            guard let found = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: targetLocaleId)) else {
                throw AppleSpeechError.noSupportedLocale(targetLocaleId)
            }
            cachedLocales[targetLocaleId] = found
            resolved = found
        }

        let checkTranscriber = SpeechTranscriber(locale: resolved, preset: .transcription)
        if !verifiedInstalled.contains(resolved.identifier) {
            let status = await AssetInventory.status(forModules: [checkTranscriber])
            if status == .installed {
                verifiedInstalled.insert(resolved.identifier)
            } else if status == .supported {
                _ = try? await AssetInventory.reserve(locale: resolved)
                if let installReq = try await AssetInventory.assetInstallationRequest(supporting: [checkTranscriber]) {
                    try await installReq.downloadAndInstall()
                }
                verifiedInstalled.insert(resolved.identifier)
            }
        }

        let bestFormat: AVAudioFormat
        if let cachedFmt = cachedFormats[resolved.identifier] {
            bestFormat = cachedFmt
        } else {
            let fmt = await SpeechAnalyzer.bestAvailableAudioFormat(
                compatibleWith: [checkTranscriber],
                considering: inputFormat
            ) ?? inputFormat
            cachedFormats[resolved.identifier] = fmt
            bestFormat = fmt
        }

        let normalizedLang = AppleTranslationService.normalizeLanguageIdentifier(resolved.identifier)
            ?? Self.normalizedLanguage(from: language)
            ?? "en"

        return AppleLiveStreamSession(
            locale: resolved,
            normalizedLang: normalizedLang,
            mode: .speech,
            inputFormat: inputFormat,
            targetFormat: bestFormat,
            onTranscript: onTranscript
        )
    }

    private static func makePCMBuffer(
        from samples: [Float],
        inputFormat: AVAudioFormat,
        targetFormat: AVAudioFormat
    ) throws -> AVAudioPCMBuffer {
        let frameCount = AVAudioFrameCount(samples.count)
        guard let srcBuffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: frameCount) else {
            throw AppleSpeechError.audioConversionFailed("소스 PCM 버퍼 생성 실패")
        }
        srcBuffer.frameLength = frameCount
        if let ch = srcBuffer.floatChannelData?[0] {
            samples.withUnsafeBufferPointer { raw in
                guard let base = raw.baseAddress else { return }
                memcpy(ch, base, samples.count * MemoryLayout<Float>.stride)
            }
        }

        if targetFormat.sampleRate == inputFormat.sampleRate &&
            targetFormat.channelCount == inputFormat.channelCount &&
            targetFormat.commonFormat == inputFormat.commonFormat {
            return srcBuffer
        }

        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw AppleSpeechError.audioConversionFailed("AVAudioConverter 생성 실패")
        }
        let ratio = targetFormat.sampleRate / inputFormat.sampleRate
        let outCap = AVAudioFrameCount((Double(frameCount) * ratio).rounded(.up)) + 512
        guard let dstBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCap) else {
            throw AppleSpeechError.audioConversionFailed("출력 PCM 버퍼 생성 실패")
        }

        var provided = false
        var convError: NSError?
        _ = converter.convert(to: dstBuffer, error: &convError) { _, outStatus in
            if provided {
                outStatus.pointee = .endOfStream
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return srcBuffer
        }
        if let convError {
            throw AppleSpeechError.audioConversionFailed(convError.localizedDescription)
        }
        return dstBuffer
    }

    private static func bcp47Locale(for raw: String?) -> String {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty, raw != "auto" else {
            return "en-US"
        }
        switch raw {
        case "korean", "ko", "ko-kr": return "ko-KR"
        case "english", "en", "en-us", "en-gb": return "en-US"
        case "japanese", "ja", "ja-jp": return "ja-JP"
        case "chinese", "zh", "zh-cn", "zh-hans": return "zh-CN"
        case "zh-tw", "zh-hk", "zh-hant": return "zh-TW"
        case "spanish", "es", "es-es": return "es-ES"
        case "french", "fr", "fr-fr": return "fr-FR"
        case "german", "de", "de-de": return "de-DE"
        case "italian", "it", "it-it": return "it-IT"
        case "portuguese", "pt", "pt-br": return "pt-BR"
        case "russian", "ru", "ru-ru": return "ru-RU"
        case "arabic", "ar": return "ar-SA"
        default: return raw
        }
    }

    private static func normalizedLanguage(from raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty, raw.lowercased() != "auto" else {
            return "en"
        }
        return AppleTranslationService.normalizeLanguageIdentifier(raw)
    }
}

enum AppleLiveMode: String, Sendable {
    case speech
    case dictation
    case sf

    static func parse(_ raw: String?) -> AppleLiveMode {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else {
            return .dictation
        }
        switch raw {
        case "speech", "accurate": return .speech
        case "sf", "legacy", "sfspeech": return .sf
        case "dictation", "dict", "fast": return .dictation
        default: return .dictation
        }
    }
}

protocol AppleLiveStreaming: AnyObject, Sendable {
    var normalizedLang: String { get }
    var modeName: String { get }
    func start() async throws
    func feed(samples: [Float])
    func finish() async
    func cancel() async
}

/// Persistent continuous streaming session backed by iOS 26 SpeechAnalyzer (SpeechTranscriber or DictationTranscriber).
/// Feeds incoming 16kHz Float32 PCM chunks directly into AsyncStream<AnalyzerInput> without VAD cuts.
@available(iOS 26.0, *)
final class AppleLiveStreamSession: AppleLiveStreaming, @unchecked Sendable {
    let normalizedLang: String
    let modeName: String
    private let inputFormat: AVAudioFormat
    private let targetFormat: AVAudioFormat
    private let speechTranscriber: SpeechTranscriber?
    private let dictationTranscriber: DictationTranscriber?
    private let analyzer: SpeechAnalyzer
    private let inputStream: AsyncStream<AnalyzerInput>
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    private let converter: AVAudioConverter?
    private let lock = NSLock()
    private var resultsTask: Task<Void, Never>?
    private let onTranscript: @Sendable (_ text: String, _ isFinal: Bool) -> Void
    private var finished = false

    init(
        locale: Locale,
        normalizedLang: String,
        mode: AppleLiveMode,
        inputFormat: AVAudioFormat,
        targetFormat: AVAudioFormat,
        onTranscript: @escaping @Sendable (_ text: String, _ isFinal: Bool) -> Void
    ) {
        self.normalizedLang = normalizedLang
        self.modeName = mode.rawValue
        self.inputFormat = inputFormat
        self.targetFormat = targetFormat
        self.onTranscript = onTranscript

        let options = SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .whileInUse)
        if mode == .dictation {
            let dictation = DictationTranscriber(
                locale: locale,
                contentHints: [],
                transcriptionOptions: [.punctuation],
                reportingOptions: [.volatileResults, .frequentFinalization],
                attributeOptions: []
            )
            self.speechTranscriber = nil
            self.dictationTranscriber = dictation
            self.analyzer = SpeechAnalyzer(modules: [dictation], options: options)
        } else {
            let transcriber = SpeechTranscriber(
                locale: locale,
                transcriptionOptions: [],
                reportingOptions: [.volatileResults, .fastResults],
                attributeOptions: []
            )
            self.speechTranscriber = transcriber
            self.dictationTranscriber = nil
            self.analyzer = SpeechAnalyzer(modules: [transcriber], options: options)
        }

        let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream()
        self.inputStream = stream
        self.continuation = cont

        let needsConvert = targetFormat.sampleRate != inputFormat.sampleRate
            || targetFormat.channelCount != inputFormat.channelCount
            || targetFormat.commonFormat != inputFormat.commonFormat
        self.converter = needsConvert ? AVAudioConverter(from: inputFormat, to: targetFormat) : nil
    }

    func start() async throws {
        try await analyzer.prepareToAnalyze(in: targetFormat)
        let callback = self.onTranscript
        if let transcriber = self.speechTranscriber {
            self.resultsTask = Task {
                do {
                    for try await result in transcriber.results {
                        let piece = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                        callback(piece, result.isFinal)
                    }
                } catch {
                    if !Task.isCancelled {
                        print("[AppleLiveStream:speech] results error: \(error.localizedDescription)")
                    }
                }
            }
        } else if let dictation = self.dictationTranscriber {
            self.resultsTask = Task {
                do {
                    for try await result in dictation.results {
                        let piece = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                        callback(piece, result.isFinal)
                    }
                } catch {
                    if !Task.isCancelled {
                        print("[AppleLiveStream:dictation] results error: \(error.localizedDescription)")
                    }
                }
            }
        }
        try await analyzer.start(inputSequence: inputStream)
    }

    func feed(samples: [Float]) {
        guard !samples.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return }

        let frameCount = AVAudioFrameCount(samples.count)
        guard let srcBuffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: frameCount) else {
            return
        }
        srcBuffer.frameLength = frameCount
        if let ch = srcBuffer.floatChannelData?[0] {
            samples.withUnsafeBufferPointer { raw in
                guard let base = raw.baseAddress else { return }
                memcpy(ch, base, samples.count * MemoryLayout<Float>.stride)
            }
        }

        guard let converter else {
            continuation.yield(AnalyzerInput(buffer: srcBuffer))
            return
        }

        let ratio = targetFormat.sampleRate / inputFormat.sampleRate
        let outCap = AVAudioFrameCount((Double(frameCount) * ratio).rounded(.up)) + 512
        guard let dstBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCap) else {
            return
        }

        var provided = false
        var convError: NSError?
        _ = converter.convert(to: dstBuffer, error: &convError) { _, outStatus in
            if provided {
                // CRITICAL: Keep persistent streaming converter open; never return .endOfStream here.
                outStatus.pointee = .noDataNow
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return srcBuffer
        }

        if let convError {
            print("[AppleLiveStream] convert error: \(convError.localizedDescription)")
            return
        }
        if dstBuffer.frameLength > 0 {
            continuation.yield(AnalyzerInput(buffer: dstBuffer))
        }
    }

    func finish() async {
        lock.lock()
        let alreadyFinished = finished
        finished = true
        lock.unlock()
        if !alreadyFinished {
            continuation.finish()
        }
        try? await analyzer.finalizeAndFinishThroughEndOfInput()
        await resultsTask?.value
        resultsTask = nil
    }

    func cancel() async {
        lock.lock()
        let alreadyFinished = finished
        finished = true
        lock.unlock()
        if !alreadyFinished {
            continuation.finish()
        }
        await analyzer.cancelAndFinishNow()
        resultsTask?.cancel()
        resultsTask = nil
    }
}

/// On-device SFSpeechRecognizer streaming session for A/B latency benchmarking against SpeechAnalyzer.
final class SFLiveStreamSession: AppleLiveStreaming, @unchecked Sendable {
    let normalizedLang: String
    let modeName = "sf"
    private let locale: Locale
    private let inputFormat: AVAudioFormat
    private let onTranscript: @Sendable (_ text: String, _ isFinal: Bool) -> Void
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let lock = NSLock()
    private var finished = false
    private var finishContinuation: CheckedContinuation<Void, Never>?

    init(
        locale: Locale,
        normalizedLang: String,
        inputFormat: AVAudioFormat,
        onTranscript: @escaping @Sendable (_ text: String, _ isFinal: Bool) -> Void
    ) {
        self.locale = locale
        self.normalizedLang = normalizedLang
        self.inputFormat = inputFormat
        self.onTranscript = onTranscript
    }

    func start() async throws {
        var auth = SFSpeechRecognizer.authorizationStatus()
        if auth == .notDetermined {
            auth = await withCheckedContinuation { cont in
                SFSpeechRecognizer.requestAuthorization { status in
                    cont.resume(returning: status)
                }
            }
        }
        guard auth == .authorized else {
            throw AppleSpeechError.audioConversionFailed("SFSpeechRecognizer 권한 필요 (status=\(auth.rawValue))")
        }
        guard let rec = SFSpeechRecognizer(locale: locale), rec.isAvailable else {
            throw AppleSpeechError.noSupportedLocale(locale.identifier)
        }
        guard rec.supportsOnDeviceRecognition else {
            throw AppleSpeechError.audioConversionFailed("온디바이스 SFSpeechRecognizer 미지원: \(locale.identifier)")
        }

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.requiresOnDeviceRecognition = true
        req.shouldReportPartialResults = true
        req.addsPunctuation = true

        self.recognizer = rec
        self.request = req

        let callback = self.onTranscript
        self.task = rec.recognitionTask(with: req) { [weak self] result, error in
            if let result {
                let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                callback(text, result.isFinal)
                if result.isFinal {
                    self?.resumeFinish()
                }
            } else if let error {
                print("[SFLiveStream] error: \(error.localizedDescription)")
                self?.resumeFinish()
            }
        }
    }

    func feed(samples: [Float]) {
        guard !samples.isEmpty else { return }
        lock.lock()
        let req = self.request
        let done = self.finished
        lock.unlock()
        guard !done, let req else { return }

        let frameCount = AVAudioFrameCount(samples.count)
        guard let srcBuffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: frameCount) else { return }
        srcBuffer.frameLength = frameCount
        if let ch = srcBuffer.floatChannelData?[0] {
            samples.withUnsafeBufferPointer { raw in
                guard let base = raw.baseAddress else { return }
                memcpy(ch, base, samples.count * MemoryLayout<Float>.stride)
            }
        }
        req.append(srcBuffer)
    }

    func finish() async {
        lock.lock()
        let already = finished
        finished = true
        let req = self.request
        lock.unlock()
        guard !already else { return }
        req?.endAudio()

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            lock.lock()
            if self.task == nil {
                lock.unlock()
                cont.resume()
                return
            }
            self.finishContinuation = cont
            lock.unlock()

            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                self?.resumeFinish()
            }
        }
        task = nil
        request = nil
    }

    func cancel() async {
        lock.lock()
        finished = true
        let t = self.task
        let req = self.request
        self.task = nil
        self.request = nil
        lock.unlock()
        req?.endAudio()
        t?.cancel()
        resumeFinish()
    }

    private func resumeFinish() {
        lock.lock()
        let cont = finishContinuation
        finishContinuation = nil
        lock.unlock()
        cont?.resume()
    }
}
