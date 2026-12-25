import Foundation
import CoreML

enum PLaMo3TranslateError: LocalizedError {
    case modelNotFound(String)
    case missingOutput(String)
    case invalidTensor(String)
    case contextOverflow(promptTokens: Int, limit: Int)
    case emptyText

    var errorDescription: String? {
        switch self {
        case .modelNotFound(let hint):
            return "PLaMo 3 0.8B CoreML 모델을 찾을 수 없습니다. (\(hint))"
        case .missingOutput(let name):
            return "PLaMo 3 CoreML 출력 누락: \(name)"
        case .invalidTensor(let reason):
            return "PLaMo 3 텐서 오류: \(reason)"
        case .contextOverflow(let promptTokens, let limit):
            return "입력이 너무 깁니다 (\(promptTokens) 토큰 / 한도 \(limit))."
        case .emptyText:
            return "번역할 텍스트가 비어 있습니다."
        }
    }
}

/// Zero-dependency stateful CoreML runner for converted `pfnet/plamo-3-translate-0.8b`
/// (`PLaMo3Translate08B-INT4.mlmodelc` + `tokenizer.jsonl`).
/// Uses `.cpuAndNeuralEngine` (never `.all` / Metal GPU) for iOS background execution safety,
/// and reuses a single ~8 MB `MLState` buffer across translations.
final class PLaMo3TranslateCoreMLRunner: @unchecked Sendable {
    static let folderName = "plamo3-translate-0.8b"
    static let compiledBundleName = "PLaMo3Translate08B-INT4.mlmodelc"
    static let tokenizerFileName = "tokenizer.jsonl"

    private static let maxContextLength = 1024
    private static let fp16Zero: UInt16 = 0x0000
    private static let fp16NegInf: UInt16 = 0xFBFF // -65504.0 in IEEE-754 Float16

    private let tokenizer: Plamo3Tokenizer
    private let model: MLModel
    private let sharedState: MLState
    private let inferenceLock = NSLock()

    private init(tokenizer: Plamo3Tokenizer, model: MLModel) {
        self.tokenizer = tokenizer
        self.model = model
        self.sharedState = model.makeState()
    }

    static func documentsDirectory() throws -> URL {
        let docs = try FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return docs
            .appendingPathComponent("Models", isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)
    }

    static func appSupportDirectory() throws -> URL {
        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return appSupport
            .appendingPathComponent("MemoASRLocalSpike", isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)
    }

    static func resolveModelDirectory() -> URL? {
        let fm = FileManager.default
        let candidates = [
            try? documentsDirectory(),
            try? appSupportDirectory(),
        ].compactMap { $0 }

        for dir in candidates {
            let compiled = dir.appendingPathComponent(compiledBundleName, isDirectory: true)
            let tok = dir.appendingPathComponent(tokenizerFileName)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: compiled.path, isDirectory: &isDir),
               isDir.boolValue,
               fm.fileExists(atPath: tok.path) {
                return dir
            }
        }
        return nil
    }

    static func isModelCachedOnDisk() -> Bool {
        resolveModelDirectory() != nil
    }

    static func cachedSizeMB() -> Int {
        guard let dir = resolveModelDirectory() else { return 0 }
        return Int((Double(directorySize(at: dir)) / (1024.0 * 1024.0)).rounded())
    }

    static func clearCache() throws {
        let fm = FileManager.default
        for dir in [try? documentsDirectory(), try? appSupportDirectory()].compactMap({ $0 }) {
            if fm.fileExists(atPath: dir.path) {
                try fm.removeItem(at: dir)
            }
        }
    }

    static func load(
        progressHandler: @escaping @Sendable (Double, String) -> Void
    ) async throws -> PLaMo3TranslateCoreMLRunner {
        progressHandler(0.05, "로컬 PLaMo 3 모델 경로 확인 중...")
        guard let dir = resolveModelDirectory() else {
            throw PLaMo3TranslateError.modelNotFound("Documents/Models/\(folderName)/")
        }

        let tokenizerURL = dir.appendingPathComponent(tokenizerFileName)
        let compiledURL = dir.appendingPathComponent(compiledBundleName, isDirectory: true)

        progressHandler(0.30, "PLaMo 3 토크나이저 로드 중...")
        let tokenizer = try Plamo3Tokenizer.load(from: tokenizerURL)

        // Use .cpuOnly (Apple AMX/BNNS): faster load/decode for monolithic RangeDim + MLState
        // and zero Metal GPU for iOS background execution safety.
        progressHandler(0.70, "PLaMo 3 CoreML 로드 중 (CPU/AMX)...")
        let config = MLModelConfiguration()
        config.computeUnits = .cpuOnly
        let model = try MLModel(contentsOf: compiledURL, configuration: config)

        let runner = PLaMo3TranslateCoreMLRunner(tokenizer: tokenizer, model: model)
        progressHandler(1.0, "준비 완료 (PLaMo 3 0.8B)")
        return runner
    }

    func translate(
        text: String,
        sourceCode: String?,
        targetCode: String,
        maxNewTokens: Int? = nil
    ) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw PLaMo3TranslateError.emptyText
        }

        inferenceLock.lock()
        defer { inferenceLock.unlock() }

        let promptIds = tokenizer.buildTranslationPromptTokens(
            text: trimmed,
            sourceCode: sourceCode,
            targetCode: targetCode
        )
        let promptLen = promptIds.count
        guard promptLen > 0, promptLen < Self.maxContextLength - 8 else {
            throw PLaMo3TranslateError.contextOverflow(
                promptTokens: promptLen,
                limit: Self.maxContextLength - 8
            )
        }

        // Prefill
        let prefillInputIds = try makeInt32Array(shape: [1, promptLen], values: promptIds)
        let prefillMask = try makePrefillMask(queryLength: promptLen)

        let prefillProvider = try MLDictionaryFeatureProvider(dictionary: [
            "inputIds": MLFeatureValue(multiArray: prefillInputIds),
            "causalMask": MLFeatureValue(multiArray: prefillMask),
        ])

        let prefillOut = try model.prediction(from: prefillProvider, using: sharedState)
        guard let prefillLogits = prefillOut.featureValue(for: "logits")?.multiArrayValue else {
            throw PLaMo3TranslateError.missingOutput("logits")
        }

        var nextToken = try argmaxLastQueryLogits(prefillLogits)
        let requestedBudget = maxNewTokens ?? min(256, max(48, trimmed.count * 3 + 32))
        let maxBudget = min(requestedBudget, Self.maxContextLength - promptLen)

        var generated: [Int32] = []
        generated.reserveCapacity(min(maxBudget, 128))

        let stepInputIds = try MLMultiArray(shape: [1, 1], dataType: .int32)
        let stepInputPtr = stepInputIds.dataPointer.bindMemory(to: Int32.self, capacity: 1)

        while generated.count < maxBudget {
            if Plamo3Tokenizer.stopTokenIds.contains(nextToken) {
                break
            }

            generated.append(nextToken)
            if generated.count >= maxBudget {
                break
            }

            let endStep = promptLen + generated.count
            stepInputPtr[0] = nextToken
            let stepMask = try makeDecodeMask(endStep: endStep)

            let stepProvider = try MLDictionaryFeatureProvider(dictionary: [
                "inputIds": MLFeatureValue(multiArray: stepInputIds),
                "causalMask": MLFeatureValue(multiArray: stepMask),
            ])

            let stepOut = try model.prediction(from: stepProvider, using: sharedState)
            guard let stepLogits = stepOut.featureValue(for: "logits")?.multiArrayValue else {
                throw PLaMo3TranslateError.missingOutput("logits")
            }
            nextToken = try argmaxLastQueryLogits(stepLogits)
        }

        return tokenizer.decode(generated)
    }

    private func makeInt32Array(shape: [Int], values: [Int32]) throws -> MLMultiArray {
        let array = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .int32)
        let ptr = array.dataPointer.bindMemory(to: Int32.self, capacity: values.count)
        values.withUnsafeBufferPointer { buf in
            if let base = buf.baseAddress {
                ptr.update(from: base, count: buf.count)
            }
        }
        return array
    }

    private func makePrefillMask(queryLength: Int) throws -> MLMultiArray {
        let mask = try MLMultiArray(
            shape: [1, 1, NSNumber(value: queryLength), NSNumber(value: queryLength)],
            dataType: .float16
        )
        let ptr = mask.dataPointer.bindMemory(to: UInt16.self, capacity: queryLength * queryLength)
        let sQ = mask.strides[2].intValue
        let sK = mask.strides[3].intValue

        for q in 0..<queryLength {
            let rowBase = q * sQ
            for k in 0..<queryLength {
                ptr[rowBase + k * sK] = (k <= q) ? Self.fp16Zero : Self.fp16NegInf
            }
        }
        return mask
    }

    private func makeDecodeMask(endStep: Int) throws -> MLMultiArray {
        let mask = try MLMultiArray(
            shape: [1, 1, 1, NSNumber(value: endStep)],
            dataType: .float16
        )
        let ptr = mask.dataPointer.bindMemory(to: UInt16.self, capacity: endStep)
        let sK = mask.strides[3].intValue
        if sK == 1 {
            ptr.initialize(repeating: Self.fp16Zero, count: endStep)
        } else {
            for k in 0..<endStep {
                ptr[k * sK] = Self.fp16Zero
            }
        }
        return mask
    }

    private func argmaxLastQueryLogits(_ array: MLMultiArray) throws -> Int32 {
        let shape = array.shape.map(\.intValue)
        let strides = array.strides.map(\.intValue)
        guard shape.count == 3, strides.count == 3 else {
            throw PLaMo3TranslateError.invalidTensor("Expected 3D logits, got shape=\(shape)")
        }

        let lastQ = shape[1] - 1
        let vocabSize = shape[2]
        let baseOffset = lastQ * strides[1]
        let strideV = strides[2]

        var bestIndex = 0

        switch array.dataType {
        case .float16:
            let ptr = array.dataPointer.bindMemory(to: UInt16.self, capacity: array.count)
            var bestValue = Float16(bitPattern: ptr[baseOffset])
            if strideV == 1 {
                for v in 1..<vocabSize {
                    let candidate = Float16(bitPattern: ptr[baseOffset + v])
                    if candidate > bestValue {
                        bestValue = candidate
                        bestIndex = v
                    }
                }
            } else {
                for v in 1..<vocabSize {
                    let candidate = Float16(bitPattern: ptr[baseOffset + v * strideV])
                    if candidate > bestValue {
                        bestValue = candidate
                        bestIndex = v
                    }
                }
            }
        case .float32:
            let ptr = array.dataPointer.bindMemory(to: Float.self, capacity: array.count)
            var bestValue = ptr[baseOffset]
            if strideV == 1 {
                for v in 1..<vocabSize {
                    let candidate = ptr[baseOffset + v]
                    if candidate > bestValue {
                        bestValue = candidate
                        bestIndex = v
                    }
                }
            } else {
                for v in 1..<vocabSize {
                    let candidate = ptr[baseOffset + v * strideV]
                    if candidate > bestValue {
                        bestValue = candidate
                        bestIndex = v
                    }
                }
            }
        default:
            throw PLaMo3TranslateError.invalidTensor("Unsupported logits dataType: \(array.dataType.rawValue)")
        }

        return Int32(bestIndex)
    }

    private static func directorySize(at url: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
               values.isRegularFile == true,
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }
}
