import Foundation
import CoreML

enum Qwen3CoreMLError: LocalizedError {
    case downloadFailed(String, Int)
    case missingOutput(String)
    case invalidTensor(String)
    case cacheOverflow

    var errorDescription: String? {
        switch self {
        case .downloadFailed(let file, let status):
            return "다운로드 실패 (\(status)): \(file)"
        case .missingOutput(let name):
            return "CoreML 출력 누락: \(name)"
        case .invalidTensor(let reason):
            return "CoreML 텐서 오류: \(reason)"
        case .cacheOverflow:
            return "디코더 KV 캐시 한도를 초과했습니다."
        }
    }
}

/// Zero-dependency, MLX-free CoreML runner for `aufklarer/Qwen3-ASR-CoreML`.
/// Safe for iOS background execution: uses `.cpuAndNeuralEngine` (encoder/decoder)
/// and `.cpuOnly` (embedding) with zero Metal/GPU calls.
final class Qwen3CoreMLRunner {
    private static let modelRepoBase = "https://huggingface.co/aufklarer/Qwen3-ASR-CoreML/resolve/main/"
    private static let tokenizerRepoBase = "https://huggingface.co/aufklarer/Qwen3-ASR-0.6B-MLX-4bit/resolve/main/"

    private static let modelBundles = [
        "encoder.mlmodelc",
        "embedding.mlmodelc",
        "decoder_part1.mlmodelc",
        "decoder_part2.mlmodelc",
    ]

    private static let bundleSubpaths = [
        "analytics/coremldata.bin",
        "coremldata.bin",
        "metadata.json",
        "model.mil",
        "weights/weight.bin",
    ]

    private static let tokenizerFiles = [
        "vocab.json",
        "merges.txt",
        "tokenizer_config.json",
    ]

    private static let paddedMelLength = 3000

    private let melExtractor = Qwen3MelExtractor()
    private let tokenizer: Qwen3Tokenizer
    private let encoderModel: MLModel
    private let embeddingModel: MLModel
    private let decoderPart1Model: MLModel
    private let decoderPart2Model: MLModel

    private let maxSeqLength: Int
    private let hiddenSize: Int
    private let batchSize: Int
    private var scratchStart: Int { maxSeqLength - (batchSize - 1) }

    private var part1State: MLState
    private var part2State: MLState
    private var currentPosition: Int = 0

    private init(
        tokenizer: Qwen3Tokenizer,
        encoderModel: MLModel,
        embeddingModel: MLModel,
        decoderPart1Model: MLModel,
        decoderPart2Model: MLModel,
        maxSeqLength: Int,
        hiddenSize: Int,
        batchSize: Int
    ) {
        self.tokenizer = tokenizer
        self.encoderModel = encoderModel
        self.embeddingModel = embeddingModel
        self.decoderPart1Model = decoderPart1Model
        self.decoderPart2Model = decoderPart2Model
        self.maxSeqLength = maxSeqLength
        self.hiddenSize = hiddenSize
        self.batchSize = batchSize
        self.part1State = decoderPart1Model.makeState()
        self.part2State = decoderPart2Model.makeState()
    }

    static func cacheDirectory() throws -> URL {
        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = appSupport
            .appendingPathComponent("MemoASRLocalSpike", isDirectory: true)
            .appendingPathComponent("qwen3-asr-coreml", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func load(
        progressHandler: @escaping @Sendable (Double, String) -> Void
    ) async throws -> Qwen3CoreMLRunner {
        let cacheDir = try cacheDirectory()
        let fm = FileManager.default

        var downloadList: [(url: URL, dest: URL, label: String)] = []
        downloadList.append((
            url: URL(string: modelRepoBase + "config.json")!,
            dest: cacheDir.appendingPathComponent("config.json"),
            label: "config.json"
        ))
        for bundle in modelBundles {
            for sub in bundleSubpaths {
                let rel = "\(bundle)/\(sub)"
                downloadList.append((
                    url: URL(string: modelRepoBase + rel)!,
                    dest: cacheDir.appendingPathComponent(rel),
                    label: rel
                ))
            }
        }
        for file in tokenizerFiles {
            downloadList.append((
                url: URL(string: tokenizerRepoBase + file)!,
                dest: cacheDir.appendingPathComponent(file),
                label: file
            ))
        }

        let totalCount = Double(downloadList.count)
        for (idx, item) in downloadList.enumerated() {
            if let attrs = try? fm.attributesOfItem(atPath: item.dest.path),
               let size = attrs[.size] as? NSNumber,
               size.int64Value > 0 {
                let pct = Double(idx + 1) / totalCount * 0.85
                progressHandler(pct, "캐시 확인 (\(idx + 1)/\(downloadList.count)): \(item.label)")
                continue
            }

            let pct = Double(idx) / totalCount * 0.85
            progressHandler(pct, "다운로드 중 (\(idx + 1)/\(downloadList.count)): \(item.label)")
            try fm.createDirectory(at: item.dest.deletingLastPathComponent(), withIntermediateDirectories: true)

            let (tempURL, response) = try await URLSession.shared.download(from: item.url)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw Qwen3CoreMLError.downloadFailed(item.label, http.statusCode)
            }
            if fm.fileExists(atPath: item.dest.path) {
                try? fm.removeItem(at: item.dest)
            }
            try fm.moveItem(at: tempURL, to: item.dest)
        }

        progressHandler(0.88, "config.json 및 토크나이저 로드 중...")
        var maxSeq = 1024
        var hidden = 1024
        var batch = 128
        if let cfgData = try? Data(contentsOf: cacheDir.appendingPathComponent("config.json")),
           let json = try? JSONSerialization.jsonObject(with: cfgData) as? [String: Any] {
            maxSeq = json["max_seq_length"] as? Int ?? 1024
            hidden = json["hidden_size"] as? Int ?? 1024
            if let ts = json["enumerated_t"] as? [Int], let first = ts.first, first > 0 {
                batch = first
            }
        }

        let tokenizer = Qwen3Tokenizer()
        try tokenizer.load(fromDirectory: cacheDir)

        // Strictly avoid .all (Metal GPU) for iOS background safety.
        let aneConfig = MLModelConfiguration()
        aneConfig.computeUnits = .cpuAndNeuralEngine

        let cpuConfig = MLModelConfiguration()
        cpuConfig.computeUnits = .cpuOnly

        progressHandler(0.90, "CoreML 인코더 로드 중 (ANE+CPU)...")
        let encoder = try MLModel(
            contentsOf: cacheDir.appendingPathComponent("encoder.mlmodelc", isDirectory: true),
            configuration: aneConfig
        )

        progressHandler(0.93, "CoreML 임베딩 로드 중 (CPU)...")
        let embedding = try MLModel(
            contentsOf: cacheDir.appendingPathComponent("embedding.mlmodelc", isDirectory: true),
            configuration: cpuConfig
        )

        progressHandler(0.96, "CoreML 디코더 part1 로드 중 (ANE+CPU)...")
        let part1 = try MLModel(
            contentsOf: cacheDir.appendingPathComponent("decoder_part1.mlmodelc", isDirectory: true),
            configuration: aneConfig
        )

        progressHandler(0.98, "CoreML 디코더 part2 로드 중 (ANE+CPU)...")
        let part2 = try MLModel(
            contentsOf: cacheDir.appendingPathComponent("decoder_part2.mlmodelc", isDirectory: true),
            configuration: aneConfig
        )

        progressHandler(1.0, "준비 완료 (ANE + CPU)")
        return Qwen3CoreMLRunner(
            tokenizer: tokenizer,
            encoderModel: encoder,
            embeddingModel: embedding,
            decoderPart1Model: part1,
            decoderPart2Model: part2,
            maxSeqLength: maxSeq,
            hiddenSize: hidden,
            batchSize: batch
        )
    }

    func transcribe(
        audio: [Float],
        sampleRate: Int = 16000,
        language: String? = nil,
        maxTokens: Int = 256
    ) throws -> String {
        let mel = melExtractor.extractFeatures(from: audio)
        let (audioEmbedsFlat, numAudioTokens) = try encodeAudio(mel: mel)

        resetCache()

        // <|im_start|>system\n<|im_end|>\n<|im_start|>user\n<|audio_start|>
        let prefixTokens: [Int32] = [
            Qwen3ASRTokens.imStartTokenId,
            Qwen3ASRTokens.systemTokenId,
            Qwen3ASRTokens.newlineTokenId,
            Qwen3ASRTokens.imEndTokenId,
            Qwen3ASRTokens.newlineTokenId,
            Qwen3ASRTokens.imStartTokenId,
            Qwen3ASRTokens.userTokenId,
            Qwen3ASRTokens.newlineTokenId,
            Qwen3ASRTokens.audioStartTokenId,
        ]

        // <|audio_end|><|im_end|>\n<|im_start|>assistant\n[language X]<asr_text>
        var suffixTokens: [Int32] = [
            Qwen3ASRTokens.audioEndTokenId,
            Qwen3ASRTokens.imEndTokenId,
            Qwen3ASRTokens.newlineTokenId,
            Qwen3ASRTokens.imStartTokenId,
            Qwen3ASRTokens.assistantTokenId,
            Qwen3ASRTokens.newlineTokenId,
        ]
        if let lang = language, !lang.isEmpty {
            let encodedLang = tokenizer.encode("language \(lang)")
            suffixTokens.append(contentsOf: encodedLang.map { Int32($0) })
        }
        suffixTokens.append(Qwen3ASRTokens.asrTextTokenId)

        // Prefill prefix tokens
        _ = try prefillTokens(prefixTokens)

        // Prefill audio embeddings in batches of batchSize
        var consumed = 0
        while consumed < numAudioTokens {
            let n = min(batchSize, numAudioTokens - consumed)
            _ = try prefillFlatEmbeddings(audioEmbedsFlat, offsetRows: consumed, realCount: n)
            consumed += n
        }

        // Prefill suffix tokens
        var logits = try prefillTokens(suffixTokens)

        // Greedy autoregressive decode
        let imEndId = Qwen3ASRTokens.imEndTokenId
        var generatedTokens: [Int32] = []
        generatedTokens.reserveCapacity(min(maxTokens, 128))

        var nextToken = argmax(logits: logits, skipIndex: Int(imEndId))
        generatedTokens.append(nextToken)

        for _ in 1..<maxTokens {
            if nextToken == imEndId || currentPosition >= scratchStart {
                break
            }
            let emb = try embedToken(nextToken)
            logits = try prefillSingleEmbedding(emb)
            nextToken = argmax(logits: logits, skipIndex: nil)
            generatedTokens.append(nextToken)
        }

        let rawText = tokenizer.decode(tokens: generatedTokens.map { Int($0) })
        if let range = rawText.range(of: "<asr_text>") {
            return String(rawText[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return rawText
    }

    // MARK: - Encoder

    private func encodeAudio(mel: MelFeatures) throws -> (embeddings: [Float], outputLength: Int) {
        let padded = Self.paddedMelLength
        let realFrames = min(mel.timeFrames, padded)

        let melArray = try MLMultiArray(
            shape: [1, mel.melBins as NSNumber, padded as NSNumber],
            dataType: .float32
        )
        let mptr = melArray.dataPointer.assumingMemoryBound(to: Float.self)
        for bin in 0..<mel.melBins {
            let srcBase = bin * mel.timeFrames
            let dstBase = bin * padded
            for t in 0..<realFrames {
                mptr[dstBase + t] = mel.data[srcBase + t]
            }
            for t in realFrames..<padded {
                mptr[dstBase + t] = 0
            }
        }

        let lenArray = try MLMultiArray(shape: [1], dataType: .int32)
        lenArray[0] = NSNumber(value: Int32(realFrames))

        let input = try MLDictionaryFeatureProvider(dictionary: [
            "mel": MLFeatureValue(multiArray: melArray),
            "mel_length": MLFeatureValue(multiArray: lenArray),
        ])
        let output = try encoderModel.prediction(from: input)

        guard let embeddings = output.featureValue(for: "audio_embeddings")?.multiArrayValue else {
            throw Qwen3CoreMLError.missingOutput("audio_embeddings")
        }
        guard let lengthOut = output.featureValue(for: "output_length")?.multiArrayValue else {
            throw Qwen3CoreMLError.missingOutput("output_length")
        }

        let shape = embeddings.shape.map { $0.intValue }
        guard let lastDim = shape.last, lastDim == hiddenSize else {
            throw Qwen3CoreMLError.invalidTensor("audio_embeddings shape \(shape) != hiddenSize \(hiddenSize)")
        }
        let maxRows = shape.count >= 2 ? shape[shape.count - 2] : 1
        let realLen = max(1, min(Int(lengthOut[0].int32Value), maxRows))

        let flat = try extractRows(from: embeddings, count: realLen)
        return (flat, realLen)
    }

    // MARK: - Decoder + MLState KV Cache

    private func resetCache() {
        currentPosition = 0
        part1State = decoderPart1Model.makeState()
        part2State = decoderPart2Model.makeState()
    }

    private func embedToken(_ tokenId: Int32) throws -> MLMultiArray {
        let tokenArray = try MLMultiArray(shape: [1, 1], dataType: .int32)
        tokenArray[0] = NSNumber(value: tokenId)
        let input = try MLDictionaryFeatureProvider(dictionary: [
            "token_id": MLFeatureValue(multiArray: tokenArray),
        ])
        let output = try embeddingModel.prediction(from: input)
        guard let emb = output.featureValue(for: "embedding")?.multiArrayValue else {
            throw Qwen3CoreMLError.missingOutput("embedding")
        }
        return emb
    }

    private func prefillTokens(_ tokenIds: [Int32]) throws -> MLMultiArray {
        var lastLogits: MLMultiArray?
        var consumed = 0
        while consumed < tokenIds.count {
            let n = min(batchSize, tokenIds.count - consumed)
            var packed = [Float](repeating: 0, count: n * hiddenSize)
            packed.withUnsafeMutableBufferPointer { buf in
                let dst = buf.baseAddress!
                for k in 0..<n {
                    if let emb = try? embedToken(tokenIds[consumed + k]) {
                        Self.copyRow(from: emb, sourceRow: 0, hidden: hiddenSize, to: dst, destSlot: k)
                    }
                }
            }
            lastLogits = try prefillFlatEmbeddings(packed, offsetRows: 0, realCount: n)
            consumed += n
        }
        guard let lastLogits else {
            throw Qwen3CoreMLError.invalidTensor("Empty token sequence")
        }
        return lastLogits
    }

    private func prefillSingleEmbedding(_ embedding: MLMultiArray) throws -> MLMultiArray {
        try runChunk(realCount: 1) { slot, dstPtr in
            Self.copyRow(from: embedding, sourceRow: 0, hidden: hiddenSize, to: dstPtr, destSlot: slot)
        }
    }

    private func prefillFlatEmbeddings(_ flat: [Float], offsetRows: Int, realCount n: Int) throws -> MLMultiArray {
        try runChunk(realCount: n) { slot, dstPtr in
            flat.withUnsafeBufferPointer { buf in
                guard let srcBase = buf.baseAddress else { return }
                let copyCount = n * hiddenSize
                let srcStart = offsetRows * hiddenSize
                let dstStart = slot * hiddenSize
                memcpy(dstPtr + dstStart, srcBase + srcStart, copyCount * MemoryLayout<Float>.stride)
            }
        }
    }

    /// Allocate fresh MLMultiArrays per dispatch (CoreML may retain input buffers across calls).
    private func runChunk(
        realCount n: Int,
        fillEmbeddings: (Int, UnsafeMutablePointer<Float>) -> Void
    ) throws -> MLMultiArray {
        guard n > 0 && n <= batchSize else {
            throw Qwen3CoreMLError.invalidTensor("Invalid realCount \(n)")
        }
        guard currentPosition + n <= scratchStart else {
            throw Qwen3CoreMLError.cacheOverflow
        }

        let T = batchSize
        let firstRealSlot = T - n

        let embeds = try MLMultiArray(shape: [1, T as NSNumber, hiddenSize as NSNumber], dataType: .float32)
        let positions = try MLMultiArray(shape: [T as NSNumber], dataType: .int32)
        let mask = try MLMultiArray(shape: [1, 1, T as NSNumber, maxSeqLength as NSNumber], dataType: .float32)

        for i in 0..<firstRealSlot {
            positions[i] = NSNumber(value: Int32(scratchStart + i))
        }
        for i in 0..<n {
            positions[firstRealSlot + i] = NSNumber(value: Int32(currentPosition + i))
        }

        let mptr = mask.dataPointer.assumingMemoryBound(to: Float.self)
        let rowSize = maxSeqLength
        let scratchStartLocal = scratchStart
        for t in 0..<T {
            let rowBase = t * rowSize
            if t < firstRealSlot {
                for j in 0..<rowSize {
                    mptr[rowBase + j] = -1e4
                }
            } else {
                let absPosition = currentPosition + (t - firstRealSlot)
                for j in 0..<rowSize {
                    mptr[rowBase + j] = (j <= absPosition && j < scratchStartLocal) ? 0 : -1e4
                }
            }
        }

        let eptr = embeds.dataPointer.assumingMemoryBound(to: Float.self)
        if firstRealSlot > 0 {
            memset(eptr, 0, firstRealSlot * hiddenSize * MemoryLayout<Float>.stride)
        }
        fillEmbeddings(firstRealSlot, eptr)

        currentPosition += n

        let p1Input = try MLDictionaryFeatureProvider(dictionary: [
            "input_embeds": MLFeatureValue(multiArray: embeds),
            "positions": MLFeatureValue(multiArray: positions),
            "attention_mask": MLFeatureValue(multiArray: mask),
        ])
        let p1Out = try decoderPart1Model.prediction(from: p1Input, using: part1State)
        guard let hidden = p1Out.featureValue(for: "hidden_state")?.multiArrayValue else {
            throw Qwen3CoreMLError.missingOutput("hidden_state")
        }

        let p2Input = try MLDictionaryFeatureProvider(dictionary: [
            "input_embeds": MLFeatureValue(multiArray: hidden),
            "positions": MLFeatureValue(multiArray: positions),
            "attention_mask": MLFeatureValue(multiArray: mask),
        ])
        let p2Out = try decoderPart2Model.prediction(from: p2Input, using: part2State)
        guard let logits = p2Out.featureValue(for: "logits")?.multiArrayValue else {
            throw Qwen3CoreMLError.missingOutput("logits")
        }
        return logits
    }

    // MARK: - Dtype & Stride-Safe Helpers

    private func extractRows(from source: MLMultiArray, count: Int) throws -> [Float] {
        switch source.dataType {
        case .float16, .float32, .double:
            break
        default:
            throw Qwen3CoreMLError.invalidTensor("Unsupported embedding dtype: \(source.dataType.rawValue)")
        }

        var out = [Float](repeating: 0, count: count * hiddenSize)
        out.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            for row in 0..<count {
                Self.copyRow(from: source, sourceRow: row, hidden: hiddenSize, to: base, destSlot: row)
            }
        }
        return out
    }

    private static func copyRow(
        from src: MLMultiArray,
        sourceRow: Int,
        hidden: Int,
        to dst: UnsafeMutablePointer<Float>,
        destSlot: Int
    ) {
        let strides = src.strides.map { $0.intValue }
        let rowStride = strides.count >= 2 ? strides[strides.count - 2] : hidden
        let lastStride = strides.last ?? 1
        let srcBase = sourceRow * rowStride
        let dstBase = destSlot * hidden

        switch src.dataType {
        case .float16:
            let p = src.dataPointer.assumingMemoryBound(to: Float16.self)
            for j in 0..<hidden {
                dst[dstBase + j] = Float(p[srcBase + j * lastStride])
            }
        case .float32:
            let p = src.dataPointer.assumingMemoryBound(to: Float.self)
            for j in 0..<hidden {
                dst[dstBase + j] = p[srcBase + j * lastStride]
            }
        case .double:
            let p = src.dataPointer.assumingMemoryBound(to: Float64.self)
            for j in 0..<hidden {
                dst[dstBase + j] = Float(p[srcBase + j * lastStride])
            }
        default:
            for j in 0..<hidden {
                dst[dstBase + j] = 0
            }
        }
    }

    private func argmax(logits: MLMultiArray, skipIndex: Int?) -> Int32 {
        let vocab = logits.shape.last?.intValue ?? logits.count
        let lastStride = logits.strides.last?.intValue ?? 1
        var maxVal: Float = -Float.infinity
        var maxIdx: Int32 = 0

        switch logits.dataType {
        case .float16:
            let ptr = logits.dataPointer.assumingMemoryBound(to: Float16.self)
            for i in 0..<vocab where i != skipIndex {
                let v = Float(ptr[i * lastStride])
                if !v.isNaN && v > maxVal {
                    maxVal = v
                    maxIdx = Int32(i)
                }
            }
        case .float32:
            let ptr = logits.dataPointer.assumingMemoryBound(to: Float.self)
            for i in 0..<vocab where i != skipIndex {
                let v = ptr[i * lastStride]
                if !v.isNaN && v > maxVal {
                    maxVal = v
                    maxIdx = Int32(i)
                }
            }
        case .double:
            let ptr = logits.dataPointer.assumingMemoryBound(to: Float64.self)
            for i in 0..<vocab where i != skipIndex {
                let v = Float(ptr[i * lastStride])
                if !v.isNaN && v > maxVal {
                    maxVal = v
                    maxIdx = Int32(i)
                }
            }
        default:
            return 0
        }
        return maxIdx
    }
}
