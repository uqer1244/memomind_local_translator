import SwiftUI

struct SpeechTranslationSectionView: View {
    @ObservedObject var vm: SpikeViewModel
    @ObservedObject var recorder: AudioRecorderHelper
    @Binding var showLanguagePacks: Bool
    @Binding var showDiagnostics: Bool

    var body: some View {
        let installedCount = vm.packStatuses.filter { $0.status == "installed" }.count
        let totalCount = vm.packStatuses.count

        VStack(alignment: .leading, spacing: 16) {
            speechEngineBlock
            translationEngineBlock(installedCount: installedCount, totalCount: totalCount)
        }
    }

    // MARK: - Speech recognition

    private var speechEngineBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(title: "음성 인식")

            Card {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("엔진", selection: Binding(
                        get: { vm.selectedBackend },
                        set: { vm.selectBackend($0) }
                    )) {
                        ForEach(ASRBackend.allCases) { backend in
                            Text(backend.displayName).tag(backend)
                        }
                    }
                    .pickerStyle(.segmented)

                    if case .loading = vm.modelState {
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressView(value: vm.modelProgress)
                                .tint(DS.accent)
                            Text(vm.modelStatusText)
                                .font(.system(size: 12))
                                .foregroundStyle(DS.textSecondary)
                        }
                    }

                    if vm.isModelReady {
                        Button("엔진 언로드") {
                            vm.unloadModel()
                        }
                        .buttonStyle(DSButtonStyle(kind: .danger))
                    } else {
                        Button("준비") {
                            vm.loadModel()
                        }
                        .buttonStyle(DSButtonStyle(kind: .primary))
                        .disabled({
                            if case .loading = vm.modelState { return true }
                            return false
                        }())
                    }

                    RowDivider()

                    HStack(spacing: 8) {
                        Text("활성 언어")
                            .font(.system(size: 14.5, weight: .medium))
                            .foregroundStyle(DS.textPrimary)
                        Spacer(minLength: 8)
                        Pill(text: vm.resolvedMonitorLangPair.isEmpty ? "MemoMind 앱 연동" : vm.resolvedMonitorLangPair)
                    }
                }
            }

        }
    }

    // MARK: - Translation

    private func translationEngineBlock(installedCount: Int, totalCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(title: "번역")

            Card {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("번역 엔진", selection: Binding(
                        get: { vm.selectedTranslationBackend },
                        set: { vm.selectTranslationBackend($0) }
                    )) {
                        ForEach(TranslationBackend.allCases) { backend in
                            Text(backend.displayName).tag(backend)
                        }
                    }
                    .pickerStyle(.segmented)

                    if vm.selectedTranslationBackend == .plamo3 {
                        plamo3Controls
                    }

                    RowDivider()

                    DisclosureGroup(isExpanded: $showLanguagePacks) {
                        languagePackList
                            .padding(.top, 8)
                    } label: {
                        disclosureLabel("오프라인 언어팩", trailing: "\(installedCount)/\(totalCount)")
                    }
                    .tint(DS.textSecondary)

                    RowDivider()

                    DisclosureGroup(isExpanded: $showDiagnostics) {
                        diagnosticsContent
                            .padding(.top, 10)
                    } label: {
                        disclosureLabel("음성·번역 진단 테스트", trailing: nil)
                    }
                    .tint(DS.textSecondary)
                }
            }
        }
    }

    private func disclosureLabel(_ title: String, trailing: String?) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(DS.textPrimary)
            if let trailing {
                Text(trailing)
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(DS.textTertiary)
            }
        }
    }

    private var languagePackList: some View {
        VStack(alignment: .leading, spacing: 8) {
            if vm.packStatuses.isEmpty {
                Text("언어팩 상태를 불러오는 중…")
                    .font(.system(size: 12.5))
                    .foregroundStyle(DS.textSecondary)
            } else {
                ForEach(vm.packStatuses) { pack in
                    HStack(spacing: 8) {
                        Text(pack.label)
                            .font(.system(size: 12.5, weight: .semibold).monospaced())
                            .foregroundStyle(DS.textPrimary)
                        Spacer(minLength: 6)
                        if pack.status == "installed" {
                            Pill(text: "설치됨", tint: DS.success)
                        } else if pack.status == "supported" {
                            Button("설치") {
                                vm.installLanguagePack(source: pack.source, target: pack.target)
                            }
                            .buttonStyle(DSButtonStyle(kind: .secondary, compact: true, expand: false))
                        } else {
                            Text("미지원")
                                .font(.system(size: 12))
                                .foregroundStyle(DS.textTertiary)
                        }
                    }
                    .frame(minHeight: 34)
                }
            }

            Button("상태 새로고침") {
                vm.refreshPackStatuses()
            }
            .buttonStyle(DSButtonStyle(kind: .quiet, compact: true, expand: false))
            .padding(.leading, -12)
        }
    }

    @ViewBuilder
    private var plamo3Controls: some View {
        if case .loading = vm.plamoModelState {
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: vm.plamoProgress)
                    .tint(DS.accent)
                Text(vm.plamoStatusText)
                    .font(.system(size: 12))
                    .foregroundStyle(DS.textSecondary)
            }
        }

        if case .failed(let errMsg) = vm.plamoModelState {
            Text(errMsg)
                .font(.system(size: 12))
                .foregroundStyle(DS.danger)
        }

        if case .ready = vm.plamoModelState {
            Button("언로드") {
                vm.unloadPlamo3()
            }
            .buttonStyle(DSButtonStyle(kind: .danger))
        } else {
            HStack(spacing: 8) {
                Button(vm.isPlamoCachedOnDisk ? "PLaMo 3 0.8B 로드" : "PLaMo 3 0.8B 준비") {
                    vm.loadPlamo3()
                }
                .buttonStyle(DSButtonStyle(kind: .primary))
                .disabled({
                    if case .loading = vm.plamoModelState { return true }
                    return false
                }())

                if vm.isPlamoCachedOnDisk {
                    Button("캐시 삭제") {
                        vm.clearPlamo3Cache()
                    }
                    .buttonStyle(DSButtonStyle(kind: .danger, expand: false))
                    .disabled({
                        if case .loading = vm.plamoModelState { return true }
                        return false
                    }())
                }
            }

            if vm.isPlamoCachedOnDisk && vm.plamoCachedSizeMB > 0 {
                Text(String(format: "%d MB", vm.plamoCachedSizeMB))
                    .font(.system(size: 12))
                    .foregroundStyle(DS.textSecondary)
            }
        }
    }

    @ViewBuilder
    private var diagnosticsContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("원본 언어", selection: $vm.selectedLanguage) {
                ForEach(SpikeViewModel.languageOptions, id: \.self) { lang in
                    Text(lang).tag(lang)
                }
            }
            .pickerStyle(.menu)
            .tint(DS.accent)

            Picker("번역 언어", selection: $vm.targetLanguage) {
                ForEach(SpikeViewModel.targetLanguageOptions, id: \.self) { lang in
                    Text(lang).tag(lang)
                }
            }
            .pickerStyle(.menu)
            .tint(DS.accent)

            Button {
                vm.toggleRecordSample()
            } label: {
                Label(
                    recorder.isRecording ? "녹음 중지" : "테스트 녹음",
                    systemImage: recorder.isRecording ? "stop.circle.fill" : "mic.circle"
                )
            }
            .buttonStyle(DSButtonStyle(kind: recorder.isRecording ? .danger : .secondary))

            Button {
                vm.runLocalBenchmark()
            } label: {
                Label("벤치마크", systemImage: "gauge.with.dots.needle.67percent")
            }
            .buttonStyle(DSButtonStyle(kind: .primary))
            .disabled(vm.isBenchmarking || !vm.isModelReady)

            Button {
                vm.runTranslationTest()
            } label: {
                Label("번역 테스트", systemImage: "character.bubble")
            }
            .buttonStyle(DSButtonStyle(kind: .secondary))
            .disabled(vm.isTestingTranslation)

            if recorder.lastDurationSec > 0 {
                Text(String(format: "녹음 %.1f초", recorder.lastDurationSec))
                    .font(.system(size: 12))
                    .foregroundStyle(DS.textSecondary)
            }
            if let recErr = recorder.lastError {
                Text(recErr)
                    .font(.system(size: 12))
                    .foregroundStyle(DS.danger)
            }
            if !vm.lastBenchmarkText.isEmpty {
                diagnosticOutput(vm.lastBenchmarkText)
            }
            if !vm.translationTestText.isEmpty {
                diagnosticOutput(vm.translationTestText)
            }
        }
    }

    private func diagnosticOutput(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12).monospaced())
            .foregroundStyle(DS.textPrimary)
            .textSelection(.enabled)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DS.surfaceMuted, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
