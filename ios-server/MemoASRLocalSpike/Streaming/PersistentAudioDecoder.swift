import Foundation
import AVFoundation

final class PersistentAudioDecoder {
    private var converter: AVAudioConverter?
    private var opusFormat: AVAudioFormat?
    private var pcmFormat: AVAudioFormat?
    private var compBuffer: AVAudioCompressedBuffer?

    private func ensureOpusDecoder() throws -> (AVAudioConverter, AVAudioFormat, AVAudioCompressedBuffer) {
        if let converter, let pcmFormat, let compBuffer {
            return (converter, pcmFormat, compBuffer)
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
        guard let opus = AVAudioFormat(streamDescription: &opusAsbd),
              let pcm = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 16000,
                channels: 1,
                interleaved: false
              ),
              let conv = AVAudioConverter(from: opus, to: pcm) else {
            throw ASREngineError.invalidAudioData("CoreAudio Opus 스트림 디코더 초기화 실패")
        }
        let buf = AVAudioCompressedBuffer(format: opus, packetCapacity: 1, maximumPacketSize: 1275)
        self.opusFormat = opus
        self.pcmFormat = pcm
        self.converter = conv
        self.compBuffer = buf
        return (conv, pcm, buf)
    }

    func decodeChunk(_ data: Data) throws -> [Float] {
        guard !data.isEmpty else { return [] }

        let isGMOP = data.count >= 4 &&
            data[data.startIndex] == 0x47 && // G
            data[data.startIndex + 1] == 0x4D && // M
            data[data.startIndex + 2] == 0x4F && // O
            data[data.startIndex + 3] == 0x50 // P

        if isGMOP {
            return try decodeGMOP(data)
        }

        // Raw 16kHz mono little-endian Int16 PCM fallback.
        guard data.count >= 2 && data.count % 2 == 0 else {
            throw ASREngineError.invalidAudioData("유효하지 않은 스트림 오디오 데이터 (\(data.count)B)")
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

    private func decodeGMOP(_ data: Data) throws -> [Float] {
        let (conv, pcm, compBuffer) = try ensureOpusDecoder()
        var offset = data.startIndex + 4
        let end = data.endIndex
        var allSamples: [Float] = []

        while offset < end {
            guard end - offset >= 2 else {
                throw ASREngineError.invalidAudioData("GMOP 길이 헤더가 잘렸습니다.")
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

            let packetSlice = data[offset..<(offset + packetLen)]
            offset += packetLen

            packetSlice.withUnsafeBytes { rawBuf in
                guard let src = rawBuf.baseAddress else { return }
                memcpy(compBuffer.data, src, packetLen)
            }
            compBuffer.byteLength = UInt32(packetLen)
            compBuffer.packetCount = 1
            if let pd = compBuffer.packetDescriptions {
                pd[0] = AudioStreamPacketDescription(
                    mStartOffset: 0,
                    mVariableFramesInPacket: 0,
                    mDataByteSize: UInt32(packetLen)
                )
            }

            guard let outBuffer = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 960) else {
                throw ASREngineError.invalidAudioData("Opus 출력 PCM 버퍼 생성 실패")
            }

            var provided = false
            var convError: NSError?
            let status = conv.convert(to: outBuffer, error: &convError) { _, outStatus in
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

        return allSamples
    }
}

/// Adaptive energy VAD segmenter operating on 20ms (320-sample @ 16kHz) frames.
