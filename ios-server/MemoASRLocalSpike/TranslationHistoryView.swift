import SwiftUI
import UIKit

private struct HistoryExportItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct TranslationHistoryView: View {
    @ObservedObject var store: TranslationHistoryStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var searchText: String = ""
    @State private var selectedLangPair: String?
    @State private var exportItem: HistoryExportItem?
    @State private var showClearDialog: Bool = false
    @State private var copiedToast: Bool = false

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df
    }()

    var body: some View {
        let filteredItems = store.filtered(query: searchText, langPair: selectedLangPair)
        let groups = store.groupedByDay(filteredItems)

        NavigationStack {
            Group {
                if store.records.isEmpty {
                    ContentUnavailableView(
                        "번역 기록 없음",
                        systemImage: "text.bubble",
                        description: Text("실시간 듣기나 번역 테스트를 실행하면 날짜별로 자동 저장됩니다.")
                    )
                } else if filteredItems.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                } else {
                    List {
                        ForEach(groups, id: \.dayKey) { group in
                            Section(daySectionTitle(group.dayKey, count: group.items.count)) {
                                ForEach(group.items) { item in
                                    TranslationRecordRow(
                                        item: item,
                                        timeText: Self.timeFormatter.string(from: item.timestamp),
                                        onCopy: { text in copyToClipboard(text) },
                                        onDelete: { store.delete(id: item.id) }
                                    )
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if !store.records.isEmpty {
                    filterBar(filteredCount: filteredItems.count)
                        .background(.bar)
                        .overlay(alignment: .bottom) {
                            Divider()
                        }
                }
            }
            .navigationTitle("번역 기록")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "원문·번역·장소 검색"
            )
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        let label = selectedLangPair ?? TravelLogStore.dayKey()
                        if let url = store.exportMarkdown(items: filteredItems, label: label) {
                            exportItem = HistoryExportItem(url: url)
                        }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(filteredItems.isEmpty)
                    .accessibilityLabel("마크다운 내보내기")

                    Button(role: .destructive) {
                        showClearDialog = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .disabled(store.records.isEmpty)
                    .accessibilityLabel("기록 삭제")
                }
            }
            .overlay(alignment: .bottom) {
                if copiedToast {
                    Label("복사됨", systemImage: "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(.regularMaterial, in: Capsule())
                        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                        .padding(.bottom, 14)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                        .accessibilityAddTraits(.isStaticText)
                }
            }
            .sheet(item: $exportItem) { item in
                ActivityShareSheet(items: [item.url])
            }
            .confirmationDialog("번역 기록 삭제", isPresented: $showClearDialog, titleVisibility: .visible) {
                Button("오늘 기록만 삭제", role: .destructive) {
                    store.clearDay(TravelLogStore.dayKey())
                }
                Button("전체 기록 삭제", role: .destructive) {
                    store.clearAll()
                }
                Button("취소", role: .cancel) {}
            }
        }
    }

    private func filterBar(filteredCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    langChip(title: "전체", value: nil)
                    ForEach(store.availableLangPairs, id: \.self) { pair in
                        langChip(title: pair, value: pair)
                    }
                }
                .padding(.horizontal, 16)
            }

            HStack {
                Text("총 \(filteredCount)건")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                if selectedLangPair != nil || !searchText.isEmpty {
                    Button("필터 해제") {
                        selectedLangPair = nil
                        searchText = ""
                    }
                    .font(.caption.weight(.semibold))
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.vertical, 8)
    }

    private func langChip(title: String, value: String?) -> some View {
        let isSelected = selectedLangPair == value
        return Button {
            selectedLangPair = value
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 13)
                .frame(minHeight: 34)
                .background(
                    isSelected ? Color.accentColor : Color(.secondarySystemGroupedBackground),
                    in: Capsule()
                )
                .overlay {
                    if !isSelected {
                        Capsule()
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    }
                }
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func daySectionTitle(_ dayKey: String, count: Int) -> String {
        let today = TravelLogStore.dayKey()
        if dayKey == today {
            return "오늘 (\(count))"
        }
        if let yesterdayDate = Calendar.current.date(byAdding: .day, value: -1, to: Date()),
           dayKey == TravelLogStore.dayKey(for: yesterdayDate) {
            return "어제 (\(count))"
        }
        return "\(dayKey) (\(count))"
    }

    private func copyToClipboard(_ text: String) {
        UIPasteboard.general.string = text
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if reduceMotion {
            copiedToast = true
        } else {
            withAnimation(.snappy(duration: 0.22)) { copiedToast = true }
        }
        Task {
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            if reduceMotion {
                copiedToast = false
            } else {
                withAnimation(.easeOut(duration: 0.2)) { copiedToast = false }
            }
        }
    }
}

private struct TranslationRecordRow: View {
    let item: TranslationRecord
    let timeText: String
    let onCopy: (String) -> Void
    let onDelete: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                metadataGroup
                Spacer(minLength: 4)
                Button {
                    onCopy(item.translated.isEmpty ? item.source : item.translated)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 40, minHeight: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, -10)
                .padding(.vertical, -10)
                .accessibilityLabel("번역 복사")
            }

            if let place = item.placeName, !place.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "mappin.and.ellipse")
                        .font(.caption2)
                    Text(place)
                        .font(.caption)
                }
                .foregroundStyle(.secondary)
            }

            if !item.source.isEmpty {
                Text(item.source)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            if !item.translated.isEmpty {
                Text(item.translated)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 4)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                onDelete()
            } label: {
                Label("삭제", systemImage: "trash")
            }
        }
        .contextMenu {
            if !item.translated.isEmpty {
                Button {
                    onCopy(item.translated)
                } label: {
                    Label("번역 복사", systemImage: "doc.on.doc")
                }
            }
            if !item.source.isEmpty {
                Button {
                    onCopy(item.source)
                } label: {
                    Label("원문 복사", systemImage: "text.alignleft")
                }
            }
            if !item.source.isEmpty && !item.translated.isEmpty {
                Button {
                    onCopy("\(item.source)\n\(item.translated)")
                } label: {
                    Label("원문 + 번역 복사", systemImage: "square.on.square")
                }
            }
            Button(role: .destructive) {
                onDelete()
            } label: {
                Label("삭제", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private var metadataGroup: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                primaryMetaLine
                secondaryMetaLine
            }
        } else {
            HStack(spacing: 6) {
                primaryMetaLine
                secondaryMetaLine
            }
        }
    }

    private var primaryMetaLine: some View {
        HStack(spacing: 6) {
            Text(timeText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)

            if !item.langPair.isEmpty {
                Text(item.langPair)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.accentColor)
            }
        }
    }

    private var secondaryMetaLine: some View {
        HStack(spacing: 6) {
            if !item.engine.isEmpty {
                Text(engineDisplayName(item.engine))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !item.origin.isEmpty && item.origin != "실시간" {
                Text(item.origin)
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Color(.tertiarySystemFill), in: Capsule())
                    .foregroundStyle(.secondary)
            }

            if item.translateMs == 0 {
                Text("캐시 0ms")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.green)
            } else if item.elapsedMs > 0 {
                Text("\(item.elapsedMs)ms")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func engineDisplayName(_ raw: String) -> String {
        switch raw.lowercased() {
        case "apple": return "Apple"
        case "sensevoice": return "SenseVoice"
        case "qwen": return "Qwen3"
        default: return raw
        }
    }
}
