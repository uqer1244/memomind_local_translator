import Foundation
import Accelerate

struct AdaptiveSpeechSegmenter {
    static let frameSize = 320 // 20ms @ 16kHz
    private static let prerollMaxFrames = 15 // 300ms
    private static let startConsecutiveFrames = 3 // 60ms
    private static let trailingPadFrames = 5 // 100ms

    struct SegmentPayload: Sendable {
        let segmentId: Int
        let samples: [Float]
    }

    struct StepOutput: Sendable {
        var interimSnapshots: [SegmentPayload] = []
        var finalSegments: [SegmentPayload] = []
    }

    let profile: StreamProfile
    let interimEnabled: Bool

    private var residual: [Float] = []
    private var preroll: [[Float]] = []
    private var noiseFloor: Float = 0.008
    private var consecutiveStartFrames: Int = 0

    private(set) var isSpeaking: Bool = false
    private(set) var currentSegmentId: Int = 0
    private(set) var lastRms: Double = 0

    private var segmentSamples: [Float] = []
    private var segmentFrames: Int = 0
    private var activeSpeechFrames: Int = 0
    private var trailingSilenceFrames: Int = 0
    private var lastInterimFrame: Int = 0

    var currentSpeechMs: Int {
        isSpeaking ? segmentFrames * 20 : 0
    }

    init(profile: StreamProfile, interimEnabled: Bool) {
        self.profile = profile
        self.interimEnabled = interimEnabled
        self.lastInterimFrame = -profile.interimStepFrames
    }

    mutating func push(samples: [Float]) -> StepOutput {
        var output = StepOutput()
        guard !samples.isEmpty else { return output }

        residual.append(contentsOf: samples)
        var cursor = 0
        let total = residual.count

        while total - cursor >= Self.frameSize {
            let frame = Array(residual[cursor..<(cursor + Self.frameSize)])
            cursor += Self.frameSize
            processFrame(frame, output: &output)
        }

        if cursor > 0 {
            residual.removeFirst(cursor)
        }
        return output
    }

    mutating func flush() -> SegmentPayload? {
        guard isSpeaking else { return nil }
        defer { resetSegmentBuffer() }

        guard activeSpeechFrames >= profile.minSpeechFrames else {
            return nil
        }
        let trimmed = trimTrailingSilence(segmentSamples, trailingSilenceFrames: trailingSilenceFrames)
        guard !trimmed.isEmpty else { return nil }
        return SegmentPayload(segmentId: currentSegmentId, samples: trimmed)
    }

    private mutating func processFrame(_ frame: [Float], output: inout StepOutput) {
        var rmsValue: Float = 0
        vDSP_rmsqv(frame, 1, &rmsValue, vDSP_Length(frame.count))
        lastRms = Double(rmsValue)

        let startThreshold = max(0.014, noiseFloor * 2.6)
        let keepThreshold = max(0.010, noiseFloor * 1.9)

        if !isSpeaking {
            // Update noise floor EMA during silence only.
            let clamped = min(rmsValue, 0.06)
            let updated = 0.96 * noiseFloor + 0.04 * clamped
            noiseFloor = min(max(updated, 0.003), 0.05)

            preroll.append(frame)
            if preroll.count > Self.prerollMaxFrames {
                preroll.removeFirst(preroll.count - Self.prerollMaxFrames)
            }

            if rmsValue >= startThreshold {
                consecutiveStartFrames += 1
                if consecutiveStartFrames >= Self.startConsecutiveFrames {
                    isSpeaking = true
                    currentSegmentId += 1
                    segmentSamples.removeAll(keepingCapacity: true)
                    for pre in preroll {
                        segmentSamples.append(contentsOf: pre)
                    }
                    segmentFrames = preroll.count
                    activeSpeechFrames = consecutiveStartFrames
                    trailingSilenceFrames = 0
                    lastInterimFrame = -profile.interimStepFrames
                    consecutiveStartFrames = 0
                    preroll.removeAll(keepingCapacity: true)
                }
            } else {
                consecutiveStartFrames = 0
            }
            return
        }

        // Speaking state
        segmentSamples.append(contentsOf: frame)
        segmentFrames += 1

        if rmsValue >= keepThreshold {
            trailingSilenceFrames = 0
            activeSpeechFrames += 1
        } else {
            trailingSilenceFrames += 1
        }

        let reachedEndSilence = trailingSilenceFrames >= profile.endSilenceFrames
        let reachedSoftBreak = segmentFrames >= profile.softBreakMinFrames &&
            trailingSilenceFrames >= profile.softBreakSilenceFrames
        let reachedMaxLength = segmentFrames >= profile.maxSegmentFrames

        if reachedEndSilence || reachedSoftBreak || reachedMaxLength {
            // Preserve a tiny overlap when hard-splitting mid-sentence so the next chunk keeps its onset.
            var overlapFrames: [[Float]] = []
            if reachedMaxLength && !reachedEndSilence && !reachedSoftBreak {
                let tailCount = Self.frameSize * 5
                if segmentSamples.count >= tailCount {
                    let start = segmentSamples.count - tailCount
                    for i in 0..<5 {
                        let s = start + i * Self.frameSize
                        overlapFrames.append(Array(segmentSamples[s..<(s + Self.frameSize)]))
                    }
                }
            }
            let trimmed = trimTrailingSilence(segmentSamples, trailingSilenceFrames: trailingSilenceFrames)
            let hadEnoughSpeech = activeSpeechFrames >= profile.minSpeechFrames
            let segId = currentSegmentId
            resetSegmentBuffer()
            if !overlapFrames.isEmpty {
                preroll = overlapFrames
            }
            if hadEnoughSpeech && !trimmed.isEmpty {
                output.finalSegments.append(SegmentPayload(segmentId: segId, samples: trimmed))
            }
            return
        }

        if interimEnabled &&
            trailingSilenceFrames < 10 &&
            segmentFrames >= profile.interimMinFrames &&
            (segmentFrames - lastInterimFrame) >= profile.interimStepFrames {
            lastInterimFrame = segmentFrames
            output.interimSnapshots.append(SegmentPayload(segmentId: currentSegmentId, samples: segmentSamples))
        }
    }

    private func trimTrailingSilence(_ samples: [Float], trailingSilenceFrames: Int) -> [Float] {
        let excessFrames = max(0, trailingSilenceFrames - Self.trailingPadFrames)
        let trimSamples = excessFrames * Self.frameSize
        if trimSamples <= 0 || trimSamples >= samples.count {
            return samples
        }
        return Array(samples.prefix(samples.count - trimSamples))
    }

    private mutating func resetSegmentBuffer() {
        isSpeaking = false
        segmentSamples.removeAll(keepingCapacity: false)
        segmentFrames = 0
        activeSpeechFrames = 0
        trailingSilenceFrames = 0
        lastInterimFrame = -profile.interimStepFrames
        consecutiveStartFrames = 0
        preroll.removeAll(keepingCapacity: true)
    }
}

