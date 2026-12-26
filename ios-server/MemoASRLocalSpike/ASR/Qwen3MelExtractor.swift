import Foundation
import Accelerate

/// MLX-free container for mel spectrogram data.
/// Layout: `data` is a flat `[Float]` in row-major `[melBins, timeFrames]` order.
struct MelFeatures {
    let data: [Float]
    let melBins: Int
    let timeFrames: Int
}

/// Whisper-style 128-bin Slaney log-mel feature extractor for Qwen3-ASR.
/// Uses Accelerate (vDSP / vForce) only — zero MLX / Metal GPU dependency.
final class Qwen3MelExtractor {
    static let sampleRate: Int = 16000
    static let nFFT: Int = 400
    static let paddedFFT: Int = 512
    static let log2PaddedFFT: vDSP_Length = 9
    static let hopLength: Int = 160
    static let nMels: Int = 128
    static let maxFrames: Int = 3000 // Fixed 30s encoder window

    private let hannWindow: [Float]
    private let melFilterbankT: [Float] // [nBins, nMels] transposed for vDSP_mmul
    private let fftSetup: FFTSetup

    init() {
        var window = [Float](repeating: 0, count: Self.nFFT)
        for i in 0..<Self.nFFT {
            window[i] = 0.5 * (1.0 - cos(2.0 * Float.pi * Float(i) / Float(Self.nFFT)))
        }
        self.hannWindow = window

        guard let setup = vDSP_create_fftsetup(Self.log2PaddedFFT, FFTRadix(kFFTRadix2)) else {
            fatalError("Failed to create vDSP FFT setup")
        }
        self.fftSetup = setup
        self.melFilterbankT = Self.buildSlaneyMelFilterbankTransposed()
    }

    deinit {
        vDSP_destroy_fftsetup(fftSetup)
    }

    /// Build Slaney-normalized triangular mel filterbank matching HuggingFace WhisperFeatureExtractor.
    /// Returns `[nBins, nMels]` row-major for `vDSP_mmul(power[nFrames, nBins], filterbankT[nBins, nMels])`.
    private static func buildSlaneyMelFilterbankTransposed() -> [Float] {
        let fMin: Float = 0.0
        let fMax: Float = Float(sampleRate) / 2.0
        let minLogHertz: Float = 1000.0
        let minLogMel: Float = 15.0
        let logstepHzToMel: Float = 27.0 / log(6.4)
        let logstepMelToHz: Float = log(6.4) / 27.0

        func hzToMel(_ hz: Float) -> Float {
            hz < minLogHertz
                ? (3.0 * hz / 200.0)
                : (minLogMel + log(hz / minLogHertz) * logstepHzToMel)
        }

        func melToHz(_ mel: Float) -> Float {
            mel < minLogMel
                ? (200.0 * mel / 3.0)
                : (minLogHertz * exp((mel - minLogMel) * logstepMelToHz))
        }

        let nBins = paddedFFT / 2 + 1 // 257
        var fftFreqs = [Float](repeating: 0, count: nBins)
        for k in 0..<nBins {
            fftFreqs[k] = Float(k) * Float(sampleRate) / Float(paddedFFT)
        }

        let melMin = hzToMel(fMin)
        let melMax = hzToMel(fMax)
        let nMelPoints = nMels + 2
        var filterFreqs = [Float](repeating: 0, count: nMelPoints)
        for i in 0..<nMelPoints {
            let mel = melMin + Float(i) * (melMax - melMin) / Float(nMelPoints - 1)
            filterFreqs[i] = melToHz(mel)
        }

        var filterDiff = [Float](repeating: 0, count: nMelPoints - 1)
        for i in 0..<(nMelPoints - 1) {
            filterDiff[i] = max(filterFreqs[i + 1] - filterFreqs[i], 1e-12)
        }

        var filterbankT = [Float](repeating: 0, count: nBins * nMels)
        for m in 0..<nMels {
            let enorm = 2.0 / max(filterFreqs[m + 2] - filterFreqs[m], 1e-12)
            for bin in 0..<nBins {
                let f = fftFreqs[bin]
                let lower = (f - filterFreqs[m]) / filterDiff[m]
                let upper = (filterFreqs[m + 2] - f) / filterDiff[m + 1]
                let val = max(0.0, min(lower, upper)) * enorm
                filterbankT[bin * nMels + m] = val
            }
        }
        return filterbankT
    }

    func extractFeatures(from audio: [Float]) -> MelFeatures {
        let safeAudio = audio.count >= 2 ? audio : [Float](repeating: 0, count: 2)
        let nBins = Self.paddedFFT / 2 + 1 // 257
        let halfPadded = Self.paddedFFT / 2 // 256
        let padLength = Self.nFFT / 2 // 200

        // Reflect padding matching Whisper/librosa
        var paddedAudio = [Float](repeating: 0, count: padLength + safeAudio.count + padLength)
        for i in 0..<padLength {
            let srcIdx = min(padLength - i, safeAudio.count - 1)
            paddedAudio[i] = safeAudio[max(0, srcIdx)]
        }
        for i in 0..<safeAudio.count {
            paddedAudio[padLength + i] = safeAudio[i]
        }
        for i in 0..<padLength {
            let srcIdx = safeAudio.count - 2 - i
            paddedAudio[padLength + safeAudio.count + i] = safeAudio[max(0, srcIdx)]
        }

        let nFrames = max(2, (paddedAudio.count - Self.nFFT) / Self.hopLength + 1)
        var powerSpec = [Float](repeating: 0, count: nFrames * nBins)

        var windowedFrame = [Float](repeating: 0, count: Self.paddedFFT)
        var realp = [Float](repeating: 0, count: halfPadded)
        var imagp = [Float](repeating: 0, count: halfPadded)

        realp.withUnsafeMutableBufferPointer { rBuf in
            imagp.withUnsafeMutableBufferPointer { iBuf in
                var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)

                for frameIdx in 0..<nFrames {
                    let start = frameIdx * Self.hopLength

                    // Window first nFFT samples, zero-pad rest to paddedFFT (512).
                    paddedAudio.withUnsafeBufferPointer { padBuf in
                        vDSP_vmul(
                            padBuf.baseAddress! + start, 1,
                            hannWindow, 1,
                            &windowedFrame, 1,
                            vDSP_Length(Self.nFFT)
                        )
                    }
                    for j in Self.nFFT..<Self.paddedFFT {
                        windowedFrame[j] = 0
                    }

                    windowedFrame.withUnsafeBufferPointer { wBuf in
                        wBuf.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfPadded) { cPtr in
                            vDSP_ctoz(cPtr, 2, &split, 1, vDSP_Length(halfPadded))
                        }
                    }

                    vDSP_fft_zrip(fftSetup, &split, 1, Self.log2PaddedFFT, FFTDirection(FFT_FORWARD))

                    // vDSP_fft_zrip produces 2x DFT scale; multiply by 0.5 before squaring.
                    let rowOffset = frameIdx * nBins
                    let dc = rBuf[0] * 0.5
                    let nyq = iBuf[0] * 0.5
                    powerSpec[rowOffset] = dc * dc
                    for k in 1..<halfPadded {
                        let re = rBuf[k] * 0.5
                        let im = iBuf[k] * 0.5
                        powerSpec[rowOffset + k] = re * re + im * im
                    }
                    powerSpec[rowOffset + halfPadded] = nyq * nyq
                }
            }
        }

        // [nFrames, nBins] * [nBins, nMels] -> [nFrames, nMels]
        var melSpec = [Float](repeating: 0, count: nFrames * Self.nMels)
        vDSP_mmul(
            powerSpec, 1,
            melFilterbankT, 1,
            &melSpec, 1,
            vDSP_Length(nFrames),
            vDSP_Length(Self.nMels),
            vDSP_Length(nBins)
        )

        // Clamp min 1e-10, log10, dynamic range clamp (max - 8.0), normalize (x + 4.0) / 4.0
        let count = melSpec.count
        var countN = Int32(count)
        var epsilon: Float = 1e-10
        var maxBound: Float = Float.greatestFiniteMagnitude
        vDSP_vclip(melSpec, 1, &epsilon, &maxBound, &melSpec, 1, vDSP_Length(count))
        vvlog10f(&melSpec, melSpec, &countN)

        var maxVal: Float = -Float.infinity
        vDSP_maxv(melSpec, 1, &maxVal, vDSP_Length(count))
        var minClamp = maxVal - 8.0
        vDSP_vclip(melSpec, 1, &minClamp, &maxBound, &melSpec, 1, vDSP_Length(count))

        var scale: Float = 0.25
        var offset: Float = 1.0
        vDSP_vsmsa(melSpec, 1, &scale, &offset, &melSpec, 1, vDSP_Length(count))

        // Drop last frame matching HuggingFace WhisperFeatureExtractor (log_spec[:, :-1]).
        let trimmedFrames = max(1, min(nFrames - 1, Self.maxFrames))

        // Transpose [trimmedFrames, nMels] -> [nMels, trimmedFrames]
        var transposed = [Float](repeating: 0, count: Self.nMels * trimmedFrames)
        for t in 0..<trimmedFrames {
            let srcRow = t * Self.nMels
            for m in 0..<Self.nMels {
                transposed[m * trimmedFrames + t] = melSpec[srcRow + m]
            }
        }

        return MelFeatures(data: transposed, melBins: Self.nMels, timeFrames: trimmedFrames)
    }
}
