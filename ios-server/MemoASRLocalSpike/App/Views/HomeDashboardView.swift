import SwiftUI
import Translation

struct HomeDashboardView: View {
    @ObservedObject var vm: SpikeViewModel

    @State private var showLanguagePacks: Bool = false
    @State private var didAutoExpandPacks: Bool = false
    @State private var showDiagnostics: Bool = false
    @State private var showLLMChatTest: Bool = false

    var body: some View {
        NavigationStack {
            PageScroll {
                PageHeader(title: "MemoLocal")
                LiveStatusSectionView(
                    vm: vm,
                    keepAlive: vm.keepAlive,
                    liveActivity: vm.liveActivity
                )
                LocalLLMSectionView(
                    vm: vm,
                    support: vm.conversationSupport,
                    showLLMChatTest: $showLLMChatTest
                )
                SpeechTranslationSectionView(
                    vm: vm,
                    recorder: vm.recorder,
                    showLanguagePacks: $showLanguagePacks,
                    showDiagnostics: $showDiagnostics
                )
                GPSSectionView(
                    keepAlive: vm.keepAlive,
                    toggleGPS: vm.toggleGPS,
                    openSettings: vm.openAppSettings
                )
            }
            .dsPageChrome()
            .translationTask(vm.installConfig) { session in
                try? await session.prepareTranslation()
                await MainActor.run {
                    vm.installConfig = nil
                    vm.refreshPackStatuses()
                }
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    #if targetEnvironment(simulator)
                    Menu {
                        Button {
                            vm.loadSimulatorDemo(phase: "recording")
                        } label: {
                            Label("데모 로드 (실시간 듣기)", systemImage: "waveform")
                        }
                        Button {
                            vm.setSimulatorDemoPhase("done")
                        } label: {
                            Label("상태: 처리 완료", systemImage: "checkmark.circle")
                        }
                        Button {
                            vm.setSimulatorDemoPhase("loading")
                        } label: {
                            Label("상태: 로딩중", systemImage: "arrow.down.circle")
                        }
                        Button {
                            vm.setSimulatorDemoPhase("error")
                        } label: {
                            Label("상태: 오류", systemImage: "exclamationmark.triangle")
                        }
                        Divider()
                        Button(role: .destructive) {
                            vm.clearSimulatorDemo()
                        } label: {
                            Label("데모 초기화", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "sparkles")
                    }
                    .accessibilityLabel("시뮬레이터 데모")
                    #endif

                    Button {
                        vm.refreshStats()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("상태 새로고침")
                }
            }
            .onChange(of: vm.packStatuses.count) { _, _ in
                if !didAutoExpandPacks && !vm.packStatuses.isEmpty {
                    let installedCount = vm.packStatuses.filter { $0.status == "installed" }.count
                    if installedCount == 0 {
                        showLanguagePacks = true
                    }
                    didAutoExpandPacks = true
                }
            }
        }
    }
}
