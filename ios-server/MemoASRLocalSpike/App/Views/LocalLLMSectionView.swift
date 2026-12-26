import SwiftUI

struct LocalLLMSectionView: View {
    @ObservedObject var vm: SpikeViewModel
    @ObservedObject var support: ConversationSupportSettings
    @Binding var showLLMChatTest: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Card {
                HStack(spacing: 12) {
                    SoftIcon(
                        systemName: "bubble.left.and.bubble.right.fill",
                        tint: support.isEnabled ? DS.accent : DS.textSecondary
                    )
                    Text("대화 지원")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(DS.textPrimary)
                    Spacer(minLength: 8)
                    Toggle("대화 지원", isOn: $support.isEnabled)
                        .labelsHidden()
                        .tint(DS.accent)
                }
            }

            if support.isEnabled {
                llmSection
            }
        }
    }

    // MARK: - Local LLM model

    private var llmSection: some View {
        let model = vm.selectedLLMModel
        let state = vm.llmStates[model] ?? .idle
        let isCached = vm.llmCachedModels.contains(model)
        let isReady: Bool = {
            if case .ready = state { return true }
            return false
        }()
        let isLoading: Bool = {
            if case .loading = state { return true }
            return false
        }()

        return VStack(alignment: .leading, spacing: 8) {
            SectionLabel(title: "로컬 LLM")

            Card {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 12) {
                        SoftIcon(
                            systemName: "brain.head.profile",
                            tint: isReady ? DS.accent : DS.textSecondary
                        )
                        Text(model.displayName)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(DS.textPrimary)
                        Spacer(minLength: 4)
                        if isReady {
                            Pill(text: "준비됨")
                        } else if isLoading {
                            Pill(text: "로딩", tint: DS.warning)
                        } else if isCached {
                            Pill(text: "캐시됨", tint: DS.textSecondary)
                        }
                    }

                    if isLoading {
                        VStack(alignment: .leading, spacing: 8) {
                            ProgressView(value: vm.llmProgress)
                                .tint(DS.accent)
                            HStack(alignment: .top, spacing: 8) {
                                Text(vm.llmStatusText)
                                    .font(.system(size: 12))
                                    .foregroundStyle(DS.textSecondary)
                                    .lineLimit(2)
                                Spacer(minLength: 4)
                                Button("취소") {
                                    vm.cancelLLMDownload()
                                }
                                .buttonStyle(DSButtonStyle(kind: .danger, compact: true, expand: false))
                            }
                        }
                    }

                    if case .failed(let errMsg) = state {
                        Text(errMsg)
                            .font(.system(size: 12))
                            .foregroundStyle(DS.danger)
                    }

                    if isReady {
                        Button("언로드") {
                            vm.unloadLLMModel()
                        }
                        .buttonStyle(DSButtonStyle(kind: .danger))
                    } else {
                        HStack(spacing: 8) {
                            Button(isCached ? "로드" : "준비") {
                                vm.loadLLMModel()
                            }
                            .buttonStyle(DSButtonStyle(kind: .primary))
                            .disabled(isLoading)

                            if isCached {
                                Button("캐시 삭제") {
                                    vm.deleteLLMCache()
                                }
                                .buttonStyle(DSButtonStyle(kind: .danger, expand: false))
                                .disabled(isLoading)
                            }
                        }
                    }

                    RowDivider()

                    DisclosureGroup(isExpanded: $showLLMChatTest) {
                        chatTestContent(isReady: isReady)
                            .padding(.top, 10)
                    } label: {
                        Text("대화 테스트")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(DS.textPrimary)
                    }
                    .tint(DS.textSecondary)
                }
            }
        }
    }

    private func chatTestContent(isReady: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("질문", text: $vm.llmTestInput, axis: .vertical)
                .lineLimit(1...3)
                .font(.system(size: 14.5))
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(DS.surfaceMuted, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            Button {
                vm.runLLMChatTest()
            } label: {
                Label("전송", systemImage: "paperplane.fill")
            }
            .buttonStyle(DSButtonStyle(kind: .primary))
            .disabled(vm.isTestingLLM || !isReady)

            if !vm.llmTestReply.isEmpty {
                Text(vm.llmTestReply)
                    .font(.system(size: 12.5).monospaced())
                    .foregroundStyle(DS.textPrimary)
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(DS.surfaceMuted, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }
}
