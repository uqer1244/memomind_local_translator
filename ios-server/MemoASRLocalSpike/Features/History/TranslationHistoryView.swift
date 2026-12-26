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
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            PageHeader(title: "번역 기록")
                            EmptyStateCard(
                                systemImage: "text.bubble",
                                title: "번역 기록 없음"
                            )
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 32)
                    }
                    .scrollIndicators(.hidden)
                    .background(DS.canvas.ignoresSafeArea())
                } else if filteredItems.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            PageHeader(title: "번역 기록")
                            filterBar(filteredCount: 0)
                            EmptyStateCard(
                                systemImage: "magnifyingglass",
                                title: "검색 결과 없음"
                            )
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 32)
                    }
                    .scrollIndicators(.hidden)
                    .background(DS.canvas.ignoresSafeArea())
                } else {
                    List {
                        PageHeader(title: "번역 기록")
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                            .listRowSeparator(.hidden)

                        filterBar(filteredCount: filteredItems.count)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                            .listRowSeparator(.hidden)

                        ForEach(groups, id: \.dayKey) { group in
                            Section {
                                ForEach(group.items) { item in
                                    TranslationRecordRow(
                                        item: item,
                                        timeText: Self.timeFormatter.string(from: item.timestamp),
                                        onCopy: { text in copyToClipboard(text) },
                                        onDelete: { store.delete(id: item.id) }
                                    )
                                    .listRowBackground(Color.clear)
                                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                                    .listRowSeparator(.hidden)
                                }
                            } header: {
                                Text(daySectionTitle(group.dayKey, count: group.items.count))
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(DS.textSecondary)
                                    .textCase(nil)
                                    .padding(.horizontal, 4)
                                    .padding(.top, 6)
                                    .padding(.bottom, 2)
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .background(DS.canvas.ignoresSafeArea())
                }
            }
            .dsPageChrome()
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "검색"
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
                        .foregroundStyle(DS.onAccent)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(DS.accent, in: Capsule())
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
                    ChipButton(title: "전체", isSelected: selectedLangPair == nil) {
                        selectedLangPair = nil
                    }
                    ForEach(store.availableLangPairs, id: \.self) { pair in
                        ChipButton(title: pair, isSelected: selectedLangPair == pair) {
                            selectedLangPair = pair
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 2)
            }

            if selectedLangPair != nil || !searchText.isEmpty {
                HStack(spacing: 8) {
                    Text("검색 결과 \(filteredCount)건")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(DS.textTertiary)
                    Spacer(minLength: 8)
                    Button("필터 해제") {
                        selectedLangPair = nil
                        searchText = ""
                    }
                    .buttonStyle(DSButtonStyle(kind: .quiet, compact: true, expand: false))
                    .padding(.trailing, 6)
                }
                .padding(.horizontal, 16)
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 2)
        .overlay(alignment: .bottom) {
            RowDivider()
        }
    }

    private func daySectionTitle(_ dayKey: String, count: Int) -> String {
        let today = TravelLogStore.dayKey()
        if dayKey == today {
            return "오늘 · \(count)건"
        }
        if let yesterdayDate = Calendar.current.date(byAdding: .day, value: -1, to: Date()),
           dayKey == TravelLogStore.dayKey(for: yesterdayDate) {
            return "어제 · \(count)건"
        }
        return "\(dayKey) · \(count)건"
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
            HStack(alignment: .center, spacing: 8) {
                HStack(spacing: 6) {
                    Text(timeText)
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(DS.textTertiary)
                    if !item.langPair.isEmpty {
                        Pill(text: item.langPair)
                    }
                }
                Spacer(minLength: 4)
                Button {
                    onCopy(item.translated.isEmpty ? item.source : item.translated)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DS.textSecondary)
                        .frame(width: 34, height: 34)
                        .background(DS.surfaceMuted, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("번역 복사")
            }

            if let place = item.placeName, !place.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "mappin.and.ellipse")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text(place)
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(DS.textTertiary)
            }

            if !item.source.isEmpty {
                Text(item.source)
                    .font(.system(size: 14))
                    .foregroundStyle(DS.textSecondary)
                    .textSelection(.enabled)
            }

            if !item.translated.isEmpty {
                Text(item.translated)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(DS.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            metaGroup
                .padding(.top, 2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(DS.hairline, lineWidth: 0.75)
        }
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
    private var metaGroup: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 3) {
                engineLabel
                secondaryMetaLine
            }
        } else {
            HStack(spacing: 6) {
                engineLabel
                secondaryMetaLine
            }
        }
    }

    @ViewBuilder
    private var engineLabel: some View {
        if !item.engine.isEmpty {
            Text(engineDisplayName(item.engine))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(DS.textTertiary)
        }
    }

    private var secondaryMetaLine: some View {
        HStack(spacing: 6) {
            if !item.origin.isEmpty && item.origin != "실시간" {
                Text(item.origin)
                    .font(.system(size: 10.5, weight: .medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(DS.surfaceMuted, in: Capsule())
                    .foregroundStyle(DS.textSecondary)
            }

            if item.translateMs == 0 {
                Text("캐시 0ms")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(DS.success)
            } else if item.elapsedMs > 0 {
                Text("\(item.elapsedMs)ms")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(DS.textTertiary)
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
