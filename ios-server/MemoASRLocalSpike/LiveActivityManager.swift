import ActivityKit
import Foundation

@MainActor
final class LiveActivityManager: ObservableObject {
    @Published private(set) var isActive: Bool = false
    @Published private(set) var lastError: String?

    private var activity: Activity<MemoASRActivityAttributes>?
    private var lastRoutineUpdate: Date = .distantPast

    var areActivitiesEnabled: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    init() {
        if let existing = Activity<MemoASRActivityAttributes>.activities.first {
            self.activity = existing
            self.isActive = true
        }
    }

    func start(initialState: MemoASRActivityAttributes.ContentState, port: Int) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            lastError = "설정에서 '실시간 현황(Live Activities)'을 허용해 주세요."
            isActive = false
            return
        }

        lastError = nil

        // End any stale activities from previous launches before creating a new one.
        let stale = Activity<MemoASRActivityAttributes>.activities
        if !stale.isEmpty {
            Task {
                for item in stale {
                    await item.end(nil, dismissalPolicy: .immediate)
                }
            }
        }

        do {
            let attributes = MemoASRActivityAttributes(port: port)
            let content = ActivityContent(state: initialState, staleDate: nil)
            let created = try Activity.request(
                attributes: attributes,
                content: content,
                pushType: nil
            )
            self.activity = created
            self.isActive = true
            self.lastRoutineUpdate = Date()
        } catch {
            self.activity = nil
            self.isActive = false
            self.lastError = "Live Activity 시작 실패: \(error.localizedDescription)"
        }
    }

    func update(state: MemoASRActivityAttributes.ContentState, force: Bool, minInterval: TimeInterval = 5.0) {
        if activity == nil, let existing = Activity<MemoASRActivityAttributes>.activities.first {
            activity = existing
            isActive = true
        }
        guard let current = activity else { return }

        if !force && Date().timeIntervalSince(lastRoutineUpdate) < minInterval {
            return
        }

        lastRoutineUpdate = Date()
        let content = ActivityContent(state: state, staleDate: nil)
        Task {
            await current.update(content)
        }
    }

    func stop(finalState: MemoASRActivityAttributes.ContentState) {
        let targets = Activity<MemoASRActivityAttributes>.activities
        let content = ActivityContent(state: finalState, staleDate: nil)
        self.activity = nil
        self.isActive = false
        self.lastError = nil

        guard !targets.isEmpty else { return }
        Task {
            for item in targets {
                await item.end(content, dismissalPolicy: .immediate)
            }
        }
    }
}
