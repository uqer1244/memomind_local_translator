import Foundation
import AVFoundation

enum LocalMicStreamError: LocalizedError {
    case permissionDenied
    case formatUnavailable
    case engineUnavailable

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "마이크 권한이 거부되었습니다. 설정에서 마이크 권한을 허용하세요."
        case .formatUnavailable:
            return "16kHz PCM 오디오 변환기를 초기화하지 못했습니다."
        case .engineUnavailable:
            return "오디오 입력 장치를 사용할 수 없습니다."
        }
    }
}

/// Captures live iPhone microphone audio as 16kHz mono Int16 PCM in 100ms (3,200B) chunks.
final class LocalMicStreamCapturer: @unchecked Sendable {
    private static let chunkBytes = 3200 // 1,600 samples * 2 bytes = 100ms @ 16kHz

    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var converter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?
    private var pendingBytes = Data()
    private var onChunk: (@Sendable (Data) -> Void)?
    private var running = false

    func start(onChunk: @escaping @Sendable (Data) -> Void) async throws {
        let granted: Bool
        if #available(iOS 17.0, *) {
            granted = await AVAudioApplication.requestRecordPermission()
        } else {
            granted = await withCheckedContinuation { continuation in
                AVAudioSession.sharedInstance().requestRecordPermission { ok in
                    continuation.resume(returning: ok)
                }
            }
        }
        guard granted else {
            throw LocalMicStreamError.permissionDenied
        }

        stop(flush: false)

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            throw LocalMicStreamError.engineUnavailable
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16000,
            channels: 1,
            interleaved: true
        ), let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            throw LocalMicStreamError.formatUnavailable
        }

        lock.lock()
        self.engine = engine
        self.converter = converter
        self.targetFormat = targetFormat
        self.pendingBytes = Data()
        self.onChunk = onChunk
        self.running = true
        lock.unlock()

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            self?.handleTapBuffer(buffer)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            stop(flush: false)
            throw error
        }
    }

    func stop(flush: Bool = true) {
        lock.lock()
        let eng = engine
        let callback = onChunk
        let leftover = flush ? pendingBytes : Data()
        engine = nil
        converter = nil
        targetFormat = nil
        pendingBytes.removeAll(keepingCapacity: false)
        onChunk = nil
        running = false
        lock.unlock()

        if let eng {
            eng.inputNode.removeTap(onBus: 0)
            eng.stop()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        if flush && !leftover.isEmpty && leftover.count >= 2 {
            let alignedCount = leftover.count - (leftover.count % 2)
            if alignedCount > 0 {
                callback?(leftover.prefix(alignedCount))
            }
        }
    }

    private func handleTapBuffer(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        guard running, let converter, let targetFormat, let callback = onChunk else {
            lock.unlock()
            return
        }
        lock.unlock()

        let ratio = targetFormat.sampleRate / max(buffer.format.sampleRate, 1)
        let outCap = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 256
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCap) else {
            return
        }

        var provided = false
        var convError: NSError?
        _ = converter.convert(to: outBuffer, error: &convError) { _, outStatus in
            if provided {
                outStatus.pointee = .noDataNow
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return buffer
        }

        guard convError == nil,
              outBuffer.frameLength > 0,
              let ch = outBuffer.int16ChannelData?[0] else {
            return
        }

        let byteCount = Int(outBuffer.frameLength) * MemoryLayout<Int16>.size
        let newBytes = Data(bytes: ch, count: byteCount)

        var readyChunks: [Data] = []
        lock.lock()
        pendingBytes.append(newBytes)
        while pendingBytes.count >= Self.chunkBytes {
            readyChunks.append(Data(pendingBytes.prefix(Self.chunkBytes)))
            pendingBytes.removeFirst(Self.chunkBytes)
        }
        lock.unlock()

        for chunk in readyChunks {
            callback(chunk)
        }
    }
}
