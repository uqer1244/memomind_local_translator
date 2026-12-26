import Foundation
import AVFoundation

@MainActor
final class AudioRecorderHelper: NSObject, ObservableObject {
    @Published private(set) var isRecording: Bool = false
    @Published private(set) var lastDurationSec: Double = 0
    @Published private(set) var lastError: String?

    private var recorder: AVAudioRecorder?

    private var sampleURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return docs.appendingPathComponent("benchmark_sample.wav")
    }

    func toggleRecording(onSaved: @escaping @MainActor (URL) async -> Void) {
        if isRecording {
            stopRecording(onSaved: onSaved)
        } else {
            startRecording()
        }
    }

    private func startRecording() {
        lastError = nil
        Task { @MainActor in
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
                self.lastError = "마이크 권한이 거부되었습니다."
                return
            }

            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
                try session.setActive(true)

                let settings: [String: Any] = [
                    AVFormatIDKey: Int(kAudioFormatLinearPCM),
                    AVSampleRateKey: 16000.0,
                    AVNumberOfChannelsKey: 1,
                    AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsBigEndianKey: false,
                    AVLinearPCMIsFloatKey: false
                ]

                let rec = try AVAudioRecorder(url: self.sampleURL, settings: settings)
                rec.prepareToRecord()
                guard rec.record() else {
                    self.lastError = "녹음을 시작하지 못했습니다."
                    try? session.setActive(false, options: .notifyOthersOnDeactivation)
                    return
                }
                self.recorder = rec
                self.isRecording = true
            } catch {
                self.lastError = error.localizedDescription
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }

    private func stopRecording(onSaved: @escaping @MainActor (URL) async -> Void) {
        recorder?.stop()
        recorder = nil
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)

        let url = sampleURL
        Task { @MainActor in
            await onSaved(url)
        }
    }

    func setLastDuration(_ duration: Double) {
        lastDurationSec = duration
    }
}
