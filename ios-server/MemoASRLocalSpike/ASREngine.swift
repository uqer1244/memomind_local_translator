import Foundation
import CoreML
import AVFoundation

enum ASRBackend: String, Codable, Sendable, CaseIterable, Identifiable {
    case qwen
    case sensevoice
    case apple

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .qwen: return "Qwen3"
        case .sensevoice: return "SenseVoice"
        case .apple: return "Apple STT"
        }
    }

    var shortSubtitle: String {
        switch self {
        case .qwen: return "Qwen3-ASR 0.6B · 다국어 10종+ (자동 감지)"
        case .sensevoice: return "SenseVoiceSmall INT8 · ANE 초고속 (~235MB, 한/영/일/중)"
        case .apple: return "Apple Speech (iOS 26) · RAM +0MB (언어 지정)"
        }
    }

    static func parse(_ raw: String?) -> ASRBackend? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty, raw != "auto", raw != "default" else {
            return nil
        }
        switch raw {
        case "qwen", "qwen3", "qwen3-asr": return .qwen
        case "sensevoice", "sense", "sv": return .sensevoice
        case "apple", "speech", "applestt", "speechanalyzer": return .apple
        default: return nil
        }
    }
}

struct ASRRunResult: Codable, Sendable {
    let ok: Bool
    let engine: String
    let text: String
    let elapsedMs: Int
    let asrMs: Int
    let translateMs: Int?
    let translatedText: String?
    let targetLanguage: String?
    let translationError: String?
    let audioSec: Double
    let rtfx: Double
    let language: String?
    let appState: String
    let availableMemoryMB: Int
    let thermalState: String
    let source: String
    let error: String?

    func withTranslation(
        translatedText: String?,
        targetLanguage: String?,
        translateMs: Int?,
        translationError: String?,
        availableMemoryMB: Int? = nil
    ) -> ASRRunResult {
        ASRRunResult(
            ok: ok,
            engine: engine,
            text: text,
            elapsedMs: asrMs + (translateMs ?? 0),
            asrMs: asrMs,
            translateMs: translateMs,
            translatedText: translatedText,
            targetLanguage: targetLanguage,
            translationError: translationError,
            audioSec: audioSec,
            rtfx: rtfx,
            language: language,
            appState: appState,
            availableMemoryMB: availableMemoryMB ?? self.availableMemoryMB,
            thermalState: thermalState,
            source: source,
            error: error
        )
    }
}

enum ASRModelState: Sendable, Equatable {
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

enum ASREngineError: LocalizedError {
    case modelNotLoaded
    case invalidAudioData(String)
    case alreadyLoading

    var errorDescription: String? {
        switch self {
        case .modelNotLoaded:
            return "CoreML 모델이 아직 로드되지 않았습니다."
        case .invalidAudioData(let reason):
            return "오디오 디코딩 실패: \(reason)"
        case .alreadyLoading:
            return "모델을 이미 로드 중입니다."
        }
    }
}

actor ASREngine {
    private var activeBackend: ASRBackend = .apple
    private var qwenModel: Qwen3CoreMLRunner?
    private var senseVoiceModel: SenseVoiceCoreMLRunner?
    private var appleRunner: AppleSpeechRunner?
    private var states: [ASRBackend: ASRModelState] = [
        .qwen: .idle,
        .sensevoice: .idle,
        .apple: .idle,
    ]
    private var savedTestSamples: [Float]?
    private var savedTestDurationSec: Double = 0

    func currentBackend() -> ASRBackend {
        activeBackend
    }

    func currentState() -> ASRModelState {
        states[activeBackend] ?? .idle
    }

    func state(for backend: ASRBackend) -> ASRModelState {
        states[backend] ?? .idle
    }

    func allStateSummaries() -> [String: String] {
        var out: [String: String] = [:]
        for b in ASRBackend.allCases {
            out[b.rawValue] = (states[b] ?? .idle).summary
        }
        return out
    }

    func selectBackend(_ backend: ASRBackend) {
        activeBackend = backend
    }

    func hasRecordedSample() -> Bool {
        savedTestSamples != nil
    }

    func recordedSampleDurationSec() -> Double {
        savedTestDurationSec
    }

    func loadModel(
        backend: ASRBackend? = nil,
        progress: @escaping @Sendable (Double, String) -> Void
    ) async throws {
        let target = backend ?? activeBackend
        if case .loading = states[target] ?? .idle {
            throw ASREngineError.alreadyLoading
        }
        states[target] = .loading(progress: 0.0, status: "초기화 중...")
        progress(0.0, "초기화 중...")

        do {
            switch target {
            case .qwen:
                // Free other CoreML model to keep background Jetsam headroom high.
                senseVoiceModel = nil
                if case .ready = states[.sensevoice] ?? .idle {
                    states[.sensevoice] = .idle
                }
                let loaded = try await Qwen3CoreMLRunner.load { pct, msg in
                    progress(pct, msg)
                }
                qwenModel = loaded
                states[.qwen] = .ready
                activeBackend = .qwen
                progress(1.0, "준비 완료 (Qwen3 ANE + CPU)")

            case .sensevoice:
                qwenModel = nil
                if case .ready = states[.qwen] ?? .idle {
                    states[.qwen] = .idle
                }
                let loaded = try await SenseVoiceCoreMLRunner.load { pct, msg in
                    progress(pct, msg)
                }
                senseVoiceModel = loaded
                states[.sensevoice] = .ready
                activeBackend = .sensevoice
                progress(1.0, "준비 완료 (SenseVoice INT8 ANE)")

            case .apple:
                let runner = appleRunner ?? AppleSpeechRunner()
                appleRunner = runner
                try await runner.prepare { pct, msg in
                    progress(pct, msg)
                }
                states[.apple] = .ready
                activeBackend = .apple
            }
        } catch {
            let msg = error.localizedDescription
            switch target {
            case .qwen: qwenModel = nil
            case .sensevoice: senseVoiceModel = nil
            case .apple: break
            }
            states[target] = .failed(msg)
            throw error
        }
    }

    func unloadModel(backend: ASRBackend? = nil) {
        let target = backend ?? activeBackend
        switch target {
        case .qwen:
            qwenModel = nil
        case .sensevoice:
            senseVoiceModel = nil
        case .apple:
            appleRunner = nil
        }
        states[target] = .idle
    }

    @available(iOS 26.0, *)
    func createAppleLiveStream(
        language: String?,
        mode: AppleLiveMode = .dictation,
        onTranscript: @escaping @Sendable (_ text: String, _ isFinal: Bool) -> Void
    ) async throws -> any AppleLiveStreaming {
        guard case .ready = states[.apple] ?? .idle,
              let runner = appleRunner else {
            throw ASREngineError.modelNotLoaded
        }
        return try await runner.createLiveStreamSession(
            language: language,
            mode: mode,
            onTranscript: onTranscript
        )
    }

    func setTestAudio(wavURL: URL) throws -> Double {
        let data = try Data(contentsOf: wavURL)
        let samples = try Self.decodeAudioTo16kMonoFloat(data)
        self.savedTestSamples = samples
        let duration = Double(samples.count) / 16000.0
        self.savedTestDurationSec = duration
        return duration
    }

    func transcribeAudioData(
        _ data: Data,
        language: String?,
        backend: ASRBackend? = nil,
        appState: String
    ) async throws -> ASRRunResult {
        let samples = try Self.decodeAudioTo16kMonoFloat(data)
        return try await runInference(
            backend: backend ?? activeBackend,
            samples: samples,
            language: language,
            appState: appState,
            source: "uploaded"
        )
    }

    func transcribeSamples(
        _ samples: [Float],
        language: String?,
        backend: ASRBackend? = nil,
        appState: String,
        source: String = "stream"
    ) async throws -> ASRRunResult {
        guard !samples.isEmpty else {
            throw ASREngineError.invalidAudioData("빈 PCM 샘플")
        }
        return try await runInference(
            backend: backend ?? activeBackend,
            samples: samples,
            language: language,
            appState: appState,
            source: source
        )
    }

    func runBenchmark(
        language: String?,
        backend: ASRBackend? = nil,
        appState: String
    ) async throws -> ASRRunResult {
        let samples: [Float]
        let source: String
        if let saved = savedTestSamples, !saved.isEmpty {
            samples = saved
            source = "recorded"
        } else {
            let sampleCount = 32000
            let sr = 16000.0
            let freq = 440.0
            var generated = [Float](repeating: 0, count: sampleCount)
            for i in 0..<sampleCount {
                let t = Double(i) / sr
                generated[i] = Float(0.05 * sin(2.0 * Double.pi * freq * t))
            }
            samples = generated
            source = "synthetic_2s_tone"
        }

        return try await runInference(
            backend: backend ?? activeBackend,
            samples: samples,
            language: language,
            appState: appState,
            source: source
        )
    }

    private func runInference(
        backend: ASRBackend,
        samples: [Float],
        language: String?,
        appState: String,
        source: String
    ) async throws -> ASRRunResult {
        let normalizedLang = (language?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty || $0.lowercased() == "auto" ? nil : $0
        }
        let audioSec = Double(samples.count) / 16000.0
        let start = CFAbsoluteTimeGetCurrent()

        let text: String
        let detectedLang: String?

        switch backend {
        case .qwen:
            guard let model = qwenModel else {
                throw ASREngineError.modelNotLoaded
            }
            text = try model.transcribe(
                audio: samples,
                sampleRate: 16000,
                language: normalizedLang,
                maxTokens: 256
            )
            detectedLang = normalizedLang

        case .sensevoice:
            guard let model = senseVoiceModel else {
                throw ASREngineError.modelNotLoaded
            }
            let out = try model.transcribe(audio: samples, language: normalizedLang)
            text = out.text
            detectedLang = out.detectedLanguage ?? normalizedLang

        case .apple:
            guard let runner = appleRunner, case .ready = states[.apple] ?? .idle else {
                throw ASREngineError.modelNotLoaded
            }
            let out = try await runner.transcribe(audio: samples, language: normalizedLang)
            text = out.text
            detectedLang = out.detectedLanguage ?? normalizedLang
        }

        let elapsedSec = CFAbsoluteTimeGetCurrent() - start
        let asrMs = Int((elapsedSec * 1000.0).rounded())
        let rtfx = audioSec / max(elapsedSec, 0.001)

        return ASRRunResult(
            ok: true,
            engine: backend.rawValue,
            text: text,
            elapsedMs: asrMs,
            asrMs: asrMs,
            translateMs: nil,
            translatedText: nil,
            targetLanguage: nil,
            translationError: nil,
            audioSec: (audioSec * 100).rounded() / 100,
            rtfx: (rtfx * 100).rounded() / 100,
            language: detectedLang,
            appState: appState,
            availableMemoryMB: NetworkUtils.availableMemoryMB(),
            thermalState: NetworkUtils.thermalStateName(),
            source: source,
            error: nil
        )
    }

    static func decodeAudioTo16kMonoFloat(_ data: Data) throws -> [Float] {
        guard !data.isEmpty else {
            throw ASREngineError.invalidAudioData("빈 오디오 데이터")
        }

        // Framed raw Opus stream from MemoMind Web plugin:
        // "GMOP" (4 bytes) + repeated [uint16 big-endian packetLength][packet bytes]
        let isGMOP = data.count >= 4 &&
            data[data.startIndex] == 0x47 && // G
            data[data.startIndex + 1] == 0x4D && // M
            data[data.startIndex + 2] == 0x4F && // O
            data[data.startIndex + 3] == 0x50 // P
        if isGMOP {
            return try decodeFramedOpusTo16kMonoFloat(data)
        }

        let isRIFF = data.count >= 4 &&
            data[data.startIndex] == 0x52 && // R
            data[data.startIndex + 1] == 0x49 && // I
            data[data.startIndex + 2] == 0x46 && // F
            data[data.startIndex + 3] == 0x46 // F

        if isRIFF {
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("memo_asr_\(UUID().uuidString).wav")
            try data.write(to: tempURL, options: .atomic)
            defer { try? FileManager.default.removeItem(at: tempURL) }

            let inputFile = try AVAudioFile(forReading: tempURL)
            let inputFormat = inputFile.processingFormat
            guard let targetFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 16000,
                channels: 1,
                interleaved: false
            ) else {
                throw ASREngineError.invalidAudioData("타깃 오디오 포맷 생성 실패")
            }

            let frameCount = AVAudioFrameCount(inputFile.length)
            guard frameCount > 0,
                  let inputBuffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: frameCount) else {
                throw ASREngineError.invalidAudioData("입력 버퍼 생성 실패")
            }
            try inputFile.read(into: inputBuffer)

            if inputFormat.sampleRate == 16000 && inputFormat.channelCount == 1 && inputFormat.commonFormat == .pcmFormatFloat32,
               let channelData = inputBuffer.floatChannelData?[0] {
                return Array(UnsafeBufferPointer(start: channelData, count: Int(inputBuffer.frameLength)))
            }

            guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
                throw ASREngineError.invalidAudioData("AVAudioConverter 생성 실패")
            }

            let ratio = 16000.0 / inputFormat.sampleRate
            let estimatedFrames = AVAudioFrameCount((Double(inputBuffer.frameLength) * ratio).rounded(.up)) + 1024
            var outputSamples: [Float] = []
            outputSamples.reserveCapacity(Int(estimatedFrames))

            var providedInput = false
            var conversionError: NSError?

            while true {
                guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: max(4096, estimatedFrames)) else {
                    throw ASREngineError.invalidAudioData("출력 버퍼 생성 실패")
                }
                let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
                    if providedInput {
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                    providedInput = true
                    outStatus.pointee = .haveData
                    return inputBuffer
                }

                if let conversionError {
                    throw ASREngineError.invalidAudioData(conversionError.localizedDescription)
                }

                if outputBuffer.frameLength > 0, let ptr = outputBuffer.floatChannelData?[0] {
                    outputSamples.append(contentsOf: UnsafeBufferPointer(start: ptr, count: Int(outputBuffer.frameLength)))
                }

                if status == .endOfStream || status == .error || outputBuffer.frameLength == 0 {
                    break
                }
            }

            guard !outputSamples.isEmpty else {
                throw ASREngineError.invalidAudioData("변환된 샘플이 비어 있습니다")
            }
            return outputSamples
        }

        // Raw 16kHz mono little-endian Int16 PCM fallback.
        guard data.count >= 2 && data.count % 2 == 0 else {
            throw ASREngineError.invalidAudioData("WAV(RIFF) 헤더가 없으며 PCM16 짝수 바이트도 아닙니다 (\(data.count)B)")
        }

        let sampleCount = data.count / 2
        var samples = [Float](repeating: 0, count: sampleCount)
        data.withUnsafeBytes { rawBuffer in
            for i in 0..<sampleCount {
                let lo = UInt16(rawBuffer[i * 2])
                let hi = UInt16(rawBuffer[i * 2 + 1])
                let value = Int16(bitPattern: lo | (hi << 8))
                samples[i] = Float(value) / 32768.0
            }
        }
        return samples
    }

    private static func decodeFramedOpusTo16kMonoFloat(_ data: Data) throws -> [Float] {
        var offset = data.startIndex + 4
        let end = data.endIndex
        var packets: [Data] = []

        while offset < end {
            guard end - offset >= 2 else {
                throw ASREngineError.invalidAudioData("GMOP 프레임 길이 헤더가 잘렸습니다.")
            }
            let hi = Int(data[offset])
            let lo = Int(data[offset + 1])
            let packetLen = (hi << 8) | lo
            offset += 2

            guard packetLen >= 1 && packetLen <= 1275 else {
                throw ASREngineError.invalidAudioData("유효하지 않은 Opus 패킷 길이: \(packetLen)")
            }
            guard end - offset >= packetLen else {
                throw ASREngineError.invalidAudioData("GMOP 패킷 데이터가 잘렸습니다.")
            }

            packets.append(data.subdata(in: offset..<(offset + packetLen)))
            offset += packetLen
        }

        guard !packets.isEmpty else {
            throw ASREngineError.invalidAudioData("GMOP 스트림에 Opus 패킷이 없습니다.")
        }

        var opusAsbd = AudioStreamBasicDescription(
            mSampleRate: 16000,
            mFormatID: kAudioFormatOpus,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: 320,
            mBytesPerFrame: 0,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 0,
            mReserved: 0
        )
        guard let opusFormat = AVAudioFormat(streamDescription: &opusAsbd),
              let pcmFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 16000,
                channels: 1,
                interleaved: false
              ),
              let converter = AVAudioConverter(from: opusFormat, to: pcmFormat) else {
            throw ASREngineError.invalidAudioData("CoreAudio Opus 디코더 초기화 실패")
        }

        let compBuffer = AVAudioCompressedBuffer(
            format: opusFormat,
            packetCapacity: 1,
            maximumPacketSize: 1275
        )
        var allSamples: [Float] = []
        allSamples.reserveCapacity(packets.count * 320)

        for packet in packets {
            packet.withUnsafeBytes { rawBuf in
                guard let src = rawBuf.baseAddress else { return }
                memcpy(compBuffer.data, src, packet.count)
            }
            compBuffer.byteLength = UInt32(packet.count)
            compBuffer.packetCount = 1
            if let pd = compBuffer.packetDescriptions {
                pd[0] = AudioStreamPacketDescription(
                    mStartOffset: 0,
                    mVariableFramesInPacket: 0,
                    mDataByteSize: UInt32(packet.count)
                )
            }

            guard let outBuffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: 960) else {
                throw ASREngineError.invalidAudioData("Opus 출력 PCM 버퍼 생성 실패")
            }

            var provided = false
            var convError: NSError?
            let status = converter.convert(to: outBuffer, error: &convError) { _, outStatus in
                if provided {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                provided = true
                outStatus.pointee = .haveData
                return compBuffer
            }

            if let convError {
                throw ASREngineError.invalidAudioData("Opus 디코드 실패: \(convError.localizedDescription)")
            }
            if status == .error {
                throw ASREngineError.invalidAudioData("Opus 디코더 오류 상태")
            }
            if outBuffer.frameLength > 0, let ch = outBuffer.floatChannelData?[0] {
                allSamples.append(contentsOf: UnsafeBufferPointer(start: ch, count: Int(outBuffer.frameLength)))
            }
        }

        guard !allSamples.isEmpty else {
            throw ASREngineError.invalidAudioData("Opus 디코드 결과가 비어 있습니다.")
        }
        return allSamples
    }
}
