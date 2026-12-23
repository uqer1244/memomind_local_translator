import Foundation
import CoreML

enum SenseVoiceError: LocalizedError {
    case downloadFailed(String, Int)
    case invalidVocab
    case missingOutput(String)
    case invalidTensor(String)

    var errorDescription: String? {
        switch self {
        case .downloadFailed(let file, let status):
            return "SenseVoice 다운로드 실패 (\(status)): \(file)"
        case .invalidVocab:
            return "SenseVoice vocab.json 파싱 실패"
        case .missingOutput(let name):
            return "SenseVoice 출력 누락: \(name)"
        case .invalidTensor(let reason):
            return "SenseVoice 텐서 오류: \(reason)"
        }
    }
}

/// Zero-dependency CoreML runner for `FluidInference/sensevoice-small-coreml` (INT8 ANE).
/// Preprocessor runs FP32 `.cpuOnly`; Encoder+CTC runs INT8 `.cpuAndNeuralEngine` (zero GPU).
final class SenseVoiceCoreMLRunner {
    private static let repoBase = "https://huggingface.co/FluidInference/sensevoice-small-coreml/resolve/main/"

    private static let modelBundles = [
        "SenseVoicePreprocessor.mlmodelc",
        "SenseVoiceSmall_int8.mlmodelc",
    ]

    private static let bundleSubpaths = [
        "analytics/coremldata.bin",
        "coremldata.bin",
        "model.mil",
        "weights/weight.bin",
    ]

    private static let buckets = [128, 256, 512, 1024, 1800]
    private static let maxFrames = 1800
    private static let featureDim = 560

    private static let tagToLanguage: [String: String] = [
        "<|zh|>": "zh-Hans",
        "<|en|>": "en",
        "<|ja|>": "ja",
        "<|ko|>": "ko",
        "<|yue|>": "zh-Hant",
    ]

    private let preprocessor: MLModel
    private let encoder: MLModel
    private let vocab: [String]

    private init(preprocessor: MLModel, encoder: MLModel, vocab: [String]) {
        self.preprocessor = preprocessor
        self.encoder = encoder
        self.vocab = vocab
    }

    static func cacheDirectory() throws -> URL {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = base
            .appendingPathComponent("MemoASRLocalSpike", isDirectory: true)
            .appendingPathComponent("sensevoice-small-coreml", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func load(
        progressHandler: @escaping @Sendable (Double, String) -> Void
    ) async throws -> SenseVoiceCoreMLRunner {
        let cacheDir = try cacheDirectory()
        let fm = FileManager.default

        var downloadList: [(url: URL, dest: URL, label: String)] = [
            (
                url: URL(string: repoBase + "vocab.json")!,
                dest: cacheDir.appendingPathComponent("vocab.json"),
                label: "vocab.json"
            ),
        ]
        for bundle in modelBundles {
            for sub in bundleSubpaths {
                let rel = "\(bundle)/\(sub)"
                downloadList.append((
                    url: URL(string: repoBase + rel)!,
                    dest: cacheDir.appendingPathComponent(rel),
                    label: rel
                ))
            }
        }

        let total = Double(downloadList.count)
        for (idx, item) in downloadList.enumerated() {
            if let attrs = try? fm.attributesOfItem(atPath: item.dest.path),
               let size = attrs[.size] as? NSNumber,
               size.int64Value > 0 {
                progressHandler(Double(idx + 1) / total * 0.85, "캐시 확인 (\(idx + 1)/\(downloadList.count)): \(item.label)")
                continue
            }

            progressHandler(Double(idx) / total * 0.85, "다운로드 중 (\(idx + 1)/\(downloadList.count)): \(item.label)")
            try fm.createDirectory(at: item.dest.deletingLastPathComponent(), withIntermediateDirectories: true)

            let (tempURL, response) = try await URLSession.shared.download(from: item.url)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw SenseVoiceError.downloadFailed(item.label, http.statusCode)
            }
            if fm.fileExists(atPath: item.dest.path) {
                try? fm.removeItem(at: item.dest)
            }
            try fm.moveItem(at: tempURL, to: item.dest)
        }

        progressHandler(0.88, "vocab.json 로드 중...")
        let vocabData = try Data(contentsOf: cacheDir.appendingPathComponent("vocab.json"))
        guard let vocab = try JSONSerialization.jsonObject(with: vocabData) as? [String], !vocab.isEmpty else {
            throw SenseVoiceError.invalidVocab
        }

        // Preprocessor must run FP32 on CPU (power-spectrum/log exceed fp16 range).
        let cpuConfig = MLModelConfiguration()
        cpuConfig.computeUnits = .cpuOnly
        progressHandler(0.92, "SenseVoice 전처리기 로드 중 (CPU FP32)...")
        let preprocessor = try MLModel(
            contentsOf: cacheDir.appendingPathComponent("SenseVoicePreprocessor.mlmodelc", isDirectory: true),
            configuration: cpuConfig
        )

        // Encoder+CTC INT8 runs on CPU + Apple Neural Engine (zero GPU).
        let aneConfig = MLModelConfiguration()
        aneConfig.computeUnits = .cpuAndNeuralEngine
        progressHandler(0.96, "SenseVoice INT8 인코더 로드 중 (ANE+CPU)...")
        let encoder = try MLModel(
            contentsOf: cacheDir.appendingPathComponent("SenseVoiceSmall_int8.mlmodelc", isDirectory: true),
            configuration: aneConfig
        )

        progressHandler(1.0, "준비 완료 (SenseVoice INT8 ANE)")
        return SenseVoiceCoreMLRunner(preprocessor: preprocessor, encoder: encoder, vocab: vocab)
    }

    func transcribe(audio: [Float], language: String?) throws -> (text: String, detectedLanguage: String?) {
        guard !audio.isEmpty else { return ("", nil) }

        // 1. Kaldi-style waveform scaling (x32768)
        let n = audio.count
        let waveform = try MLMultiArray(shape: [1, n as NSNumber], dataType: .float32)
        let wPtr = waveform.dataPointer.assumingMemoryBound(to: Float.self)
        for i in 0..<n {
            wPtr[i] = audio[i] * 32768.0
        }

        let preInput = try MLDictionaryFeatureProvider(dictionary: [
            "waveform": MLFeatureValue(multiArray: waveform),
        ])
        let preOut = try preprocessor.prediction(from: preInput)
        guard let features = preOut.featureValue(for: "features")?.multiArrayValue else {
            throw SenseVoiceError.missingOutput("features")
        }

        let fShape = features.shape.map(\.intValue)
        guard fShape.count == 3, fShape[2] == Self.featureDim else {
            throw SenseVoiceError.invalidTensor("features shape \(fShape)")
        }
        let rawT = fShape[1]
        let validT = max(1, min(rawT, Self.maxFrames))
        let bucket = Self.buckets.first(where: { $0 >= validT }) ?? Self.maxFrames

        // 2. Copy features into padded [1, bucket, 560] buffer respecting strides
        let speech = try MLMultiArray(shape: [1, bucket as NSNumber, Self.featureDim as NSNumber], dataType: .float32)
        let sPtr = speech.dataPointer.assumingMemoryBound(to: Float.self)
        memset(sPtr, 0, bucket * Self.featureDim * MemoryLayout<Float>.stride)

        let fStrideT = features.strides[1].intValue
        let fStrideD = features.strides[2].intValue
        let fPtr = features.dataPointer.assumingMemoryBound(to: Float.self)
        for t in 0..<validT {
            let dstBase = t * Self.featureDim
            let srcBase = t * fStrideT
            for d in 0..<Self.featureDim {
                sPtr[dstBase + d] = fPtr[srcBase + d * fStrideD]
            }
        }

        let lengths = try MLMultiArray(shape: [1], dataType: .int32)
        lengths[0] = NSNumber(value: Int32(validT))

        let langArray = try MLMultiArray(shape: [1], dataType: .int32)
        langArray[0] = NSNumber(value: Self.languageEmbedIndex(language))

        let textnormArray = try MLMultiArray(shape: [1], dataType: .int32)
        textnormArray[0] = NSNumber(value: Int32(14)) // withitn

        let encInput = try MLDictionaryFeatureProvider(dictionary: [
            "speech": MLFeatureValue(multiArray: speech),
            "speech_lengths": MLFeatureValue(multiArray: lengths),
            "language": MLFeatureValue(multiArray: langArray),
            "textnorm": MLFeatureValue(multiArray: textnormArray),
        ])
        let encOut = try encoder.prediction(from: encInput)
        guard let logits = encOut.featureValue(for: "ctc_logits")?.multiArrayValue else {
            throw SenseVoiceError.missingOutput("ctc_logits")
        }

        // 3. Greedy CTC decode
        let lShape = logits.shape.map(\.intValue)
        guard lShape.count == 3 else {
            throw SenseVoiceError.invalidTensor("ctc_logits shape \(lShape)")
        }
        let decodeSteps = min(validT + 4, lShape[1])
        let vocabSize = min(lShape[2], vocab.count)
        let strideT = logits.strides[1].intValue
        let strideV = logits.strides[2].intValue

        var tokenIds: [Int] = []
        tokenIds.reserveCapacity(decodeSteps)
        var prevId = -1

        switch logits.dataType {
        case .float32:
            let ptr = logits.dataPointer.assumingMemoryBound(to: Float.self)
            for t in 0..<decodeSteps {
                let rowBase = t * strideT
                var bestIdx = 0
                var bestVal = ptr[rowBase]
                for v in 1..<vocabSize {
                    let val = ptr[rowBase + v * strideV]
                    if val > bestVal {
                        bestVal = val
                        bestIdx = v
                    }
                }
                if bestIdx != prevId && bestIdx != 0 {
                    tokenIds.append(bestIdx)
                }
                prevId = bestIdx
            }
        case .float16:
            let ptr = logits.dataPointer.assumingMemoryBound(to: UInt16.self)
            for t in 0..<decodeSteps {
                let rowBase = t * strideT
                var bestIdx = 0
                var bestVal = Self.float16ToFloat(ptr[rowBase])
                for v in 1..<vocabSize {
                    let val = Self.float16ToFloat(ptr[rowBase + v * strideV])
                    if val > bestVal {
                        bestVal = val
                        bestIdx = v
                    }
                }
                if bestIdx != prevId && bestIdx != 0 {
                    tokenIds.append(bestIdx)
                }
                prevId = bestIdx
            }
        default:
            throw SenseVoiceError.invalidTensor("지원하지 않는 ctc_logits dtype: \(logits.dataType.rawValue)")
        }

        // 4. Extract language tag & SentencePiece detokenize
        var detectedLanguage: String?
        var pieces: [String] = []
        pieces.reserveCapacity(tokenIds.count)

        for id in tokenIds {
            let tok = vocab[id]
            if tok.hasPrefix("<|") && tok.hasSuffix("|>") {
                if detectedLanguage == nil, let mapped = Self.tagToLanguage[tok] {
                    detectedLanguage = mapped
                }
                continue
            }
            if tok == "<s>" || tok == "</s>" || tok == "<unk>" {
                continue
            }
            pieces.append(tok)
        }

        let joined = pieces.joined().replacingOccurrences(of: "\u{2581}", with: " ")
        let normalized = joined
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        return (normalized, detectedLanguage ?? Self.canonicalHintLanguage(language))
    }

    private static func languageEmbedIndex(_ raw: String?) -> Int32 {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
            return 0 // auto
        }
        switch raw {
        case "zh", "chinese", "zh-cn", "zh-hans": return 3
        case "en", "english", "en-us", "en-gb": return 4
        case "yue", "cantonese", "zh-hk": return 7
        case "ja", "japanese", "ja-jp": return 11
        case "ko", "korean", "ko-kr": return 12
        default: return 0
        }
    }

    private static func canonicalHintLanguage(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty, raw != "auto" else {
            return nil
        }
        return AppleTranslationService.normalizeLanguageIdentifier(raw)
    }

    /// IEEE-754 binary16 -> Float32 conversion (safe on both arm64 device and x86_64 simulator).
    private static func float16ToFloat(_ h: UInt16) -> Float {
        let sign = UInt32((h >> 15) & 0x1) << 31
        let exp = Int((h >> 10) & 0x1F)
        let mant = UInt32(h & 0x3FF)

        if exp == 0 {
            if mant == 0 {
                return Float(bitPattern: sign)
            }
            var m = mant
            var e = -14
            while (m & 0x400) == 0 {
                m <<= 1
                e -= 1
            }
            m &= 0x3FF
            let bits = sign | (UInt32(e + 127) << 23) | (m << 13)
            return Float(bitPattern: bits)
        } else if exp == 31 {
            let bits = sign | 0x7F800000 | (mant << 13)
            return Float(bitPattern: bits)
        } else {
            let bits = sign | (UInt32(exp - 15 + 127) << 23) | (mant << 13)
            return Float(bitPattern: bits)
        }
    }
}
