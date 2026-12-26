import SwiftUI

struct ContentView: View {
    @StateObject private var vm = SpikeViewModel()

    @State private var selectedTab: Int = {
        #if targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "-ui-tab"), idx + 1 < args.count,
           let parsed = Int(args[idx + 1]), (0...3).contains(parsed) {
            return parsed
        }
        #endif
        return 0
    }()

    var body: some View {
        TabView(selection: $selectedTab) {
            HomeDashboardView(vm: vm)
                .tabItem {
                    Label("홈", systemImage: "waveform.circle")
                }
                .tag(0)

            GlassesHUDSimulatorView(
                simulator: vm.hudSimulator,
                conversationSupport: vm.conversationSupport
            )
                .tabItem {
                    Label("안경 HUD", systemImage: "eyeglasses")
                }
                .tag(1)

            TranslationHistoryView(store: vm.historyStore)
                .tabItem {
                    Label("번역 기록", systemImage: "text.bubble.fill")
                }
                .tag(2)

            TravelMapView(store: vm.travelLog, keepAlive: vm.keepAlive)
                .tabItem {
                    Label("여행 지도", systemImage: "map.fill")
                }
                .tag(3)
        }
        .tint(DS.accent)
        .onOpenURL { _ in
            selectedTab = 0
        }
    }
}
