import ActivityKit
import Foundation

public struct MemoASRActivityAttributes: ActivityAttributes {
    public struct CaptionItem: Codable, Hashable, Identifiable {
        public var id: Int
        public var source: String
        public var translated: String
        public var langPair: String

        public init(id: Int, source: String, translated: String, langPair: String) {
            self.id = id
            self.source = source
            self.translated = translated
            self.langPair = langPair
        }
    }

    public struct ContentState: Codable, Hashable {
        public var phase: String // "idle" | "recording" | "transcribing" | "done" | "error" | "loading"
        public var statusLabel: String
        public var isServerRunning: Bool
        public var isGPSActive: Bool
        public var modelReady: Bool
        public var language: String
        public var heartbeatCount: Int
        public var requestCount: Int
        public var lastLatencyMs: Int
        public var lastRTFx: Double
        public var availableMemoryMB: Int
        public var thermalState: String
        public var lastTranscript: String
        public var tailscaleIP: String
        public var targetLanguage: String
        public var lastTranslation: String
        public var recentCaptions: [CaptionItem]
        public var liveInterimSource: String
        public var liveInterimTranslated: String
        public var liveLangPair: String

        public init(
            phase: String,
            statusLabel: String,
            isServerRunning: Bool,
            isGPSActive: Bool,
            modelReady: Bool,
            language: String,
            heartbeatCount: Int,
            requestCount: Int,
            lastLatencyMs: Int,
            lastRTFx: Double,
            availableMemoryMB: Int,
            thermalState: String,
            lastTranscript: String,
            tailscaleIP: String,
            targetLanguage: String = "",
            lastTranslation: String = "",
            recentCaptions: [CaptionItem] = [],
            liveInterimSource: String = "",
            liveInterimTranslated: String = "",
            liveLangPair: String = ""
        ) {
            self.phase = phase
            self.statusLabel = statusLabel
            self.isServerRunning = isServerRunning
            self.isGPSActive = isGPSActive
            self.modelReady = modelReady
            self.language = language
            self.heartbeatCount = heartbeatCount
            self.requestCount = requestCount
            self.lastLatencyMs = lastLatencyMs
            self.lastRTFx = lastRTFx
            self.availableMemoryMB = availableMemoryMB
            self.thermalState = thermalState
            self.lastTranscript = lastTranscript
            self.tailscaleIP = tailscaleIP
            self.targetLanguage = targetLanguage
            self.lastTranslation = lastTranslation
            self.recentCaptions = recentCaptions
            self.liveInterimSource = liveInterimSource
            self.liveInterimTranslated = liveInterimTranslated
            self.liveLangPair = liveLangPair
        }
    }

    public var port: Int

    public init(port: Int) {
        self.port = port
    }
}
