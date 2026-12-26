import Combine
import Foundation

final class ConversationSupportSettings: ObservableObject {
    static let defaultsKey = "conversationSupportEnabled"

    @Published var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: Self.defaultsKey)
        }
    }

    init() {
        isEnabled = UserDefaults.standard.bool(forKey: Self.defaultsKey)
    }

    static var isEnabledInDefaults: Bool {
        UserDefaults.standard.bool(forKey: defaultsKey)
    }
}
