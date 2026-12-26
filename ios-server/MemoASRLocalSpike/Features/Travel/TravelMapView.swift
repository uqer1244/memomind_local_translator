import SwiftUI
import MapKit
import UIKit

private struct ExportFileItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct TravelMapView: View {
    @ObservedObject var store: TravelLogStore
    @ObservedObject var keepAlive: BackgroundKeepAlive

    @State private var selectedDay: String? = TravelLogStore.dayKey()
    @State private var cameraPosition: MapCameraPosition = .automatic
    @State private var selectedSpot: TravelSpot?
    @State private var showFullMap: Bool = false
    @State private var exportItem: ExportFileItem?
    @State private var showClearDialog: Bool = false

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df
    }()

    var body: some View {
        let filteredSpots = store.spots(for: selectedDay)
        let segments = store.trackSegments(for: selectedDay)
        let totalDistance = store.totalDistanceMeters(for: selectedDay)
        let totalNotes = filteredSpots.reduce(0) { $0 + $1.notes.count }

        NavigationStack {
            PageScroll {
                PageHeader(title: "여행 지도")
                topControlsRow
                mapCard(segments: segments, spots: filteredSpots)
                summaryMetricsRow(
                    distanceMeters: totalDistance,
                    spotCount: filteredSpots.count,
                    noteCount: totalNotes
                )
                spotListSection(spots: filteredSpots)
            }
            .dsPageChrome()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        cameraPosition = .automatic
                    } label: {
                        Image(systemName: "scope")
                    }
                    .accessibilityLabel("전체 범위 보기")
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        if let url = store.exportGPX(dayKey: selectedDay) {
                            exportItem = ExportFileItem(url: url)
                        }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(filteredSpots.isEmpty && segments.isEmpty)
                    .accessibilityLabel("GPX 내보내기")

                    Button(role: .destructive) {
                        showClearDialog = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .disabled(store.spots.isEmpty && store.trackPoints.isEmpty)
                    .accessibilityLabel("기록 삭제")
                }
            }
            .fullScreenCover(isPresented: $showFullMap) {
                TravelFullMapSheet(
                    title: selectedDay.map { dayLabel($0) } ?? "전체 여행 지도",
                    segments: segments,
                    spots: filteredSpots
                )
            }
            .sheet(item: $selectedSpot) { spot in
                TravelSpotDetailSheet(spot: spot)
            }
            .sheet(item: $exportItem) { item in
                ActivityShareSheet(items: [item.url])
            }
            .confirmationDialog("여행 기록 삭제", isPresented: $showClearDialog, titleVisibility: .visible) {
                if let day = selectedDay {
                    Button("\(day) 기록만 삭제", role: .destructive) {
                        store.clearDay(day)
                    }
                }
                Button("전체 기록 삭제", role: .destructive) {
                    store.clearAll()
                }
                Button("취소", role: .cancel) {}
            }
        }
    }

    // MARK: - Controls

    private var topControlsRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ChipButton(title: "전체", isSelected: selectedDay == nil) {
                        selectedDay = nil
                        cameraPosition = .automatic
                    }
                    ForEach(store.availableDays, id: \.self) { day in
                        ChipButton(title: dayLabel(day), isSelected: selectedDay == day) {
                            selectedDay = day
                            cameraPosition = .automatic
                        }
                    }
                }
                .padding(.vertical, 2)
            }

            HStack(spacing: 8) {
                Button {
                    if !keepAlive.isRunning {
                        keepAlive.precisionMode = .travel
                        keepAlive.start()
                    } else {
                        keepAlive.precisionMode = (keepAlive.precisionMode == .travel) ? .powerSave : .travel
                    }
                } label: {
                    HStack(spacing: 6) {
                        StatusDot(
                            color: keepAlive.isRunning
                                ? (keepAlive.precisionMode == .travel ? DS.success : DS.warning)
                                : DS.textTertiary,
                            active: keepAlive.isRunning
                        )
                        Text(keepAlive.isRunning ? keepAlive.precisionMode.shortTitle : "GPS 꺼짐 · 켜기")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(DS.textPrimary)
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 36)
                    .background(DS.surface, in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(DS.hairline, lineWidth: 0.75)
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)

                if keepAlive.lastLocationText != "없음" {
                    Text(keepAlive.lastLocationText)
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(DS.textTertiary)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - Map

    private func mapCard(
        segments: [[CLLocationCoordinate2D]],
        spots: [TravelSpot]
    ) -> some View {
        ZStack(alignment: .topLeading) {
            Map(position: $cameraPosition) {
                UserAnnotation()

                ForEach(Array(segments.enumerated()), id: \.offset) { _, coords in
                    MapPolyline(coordinates: coords)
                        .stroke(.white.opacity(0.9), style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
                    MapPolyline(coordinates: coords)
                        .stroke(DS.mapRoute, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                }

                ForEach(spots) { spot in
                    Annotation(spot.displayTitle, coordinate: spot.coordinate) {
                        Button {
                            selectedSpot = spot
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "bubble.left.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("\(spot.notes.count)")
                                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(DS.accent, in: Capsule())
                            .foregroundStyle(DS.onAccent)
                            .overlay {
                                Capsule().stroke(.white, lineWidth: 1.5)
                            }
                            .shadow(color: .black.opacity(0.22), radius: 3, y: 1)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(spot.displayTitle), 번역 \(spot.notes.count)건")
                    }
                }
            }
            .mapControls {
                MapUserLocationButton()
                MapCompass()
                MapScaleView()
            }

            Button {
                showFullMap = true
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DS.textPrimary)
                    .frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay {
                        Circle().strokeBorder(DS.hairline, lineWidth: 0.5)
                    }
                    .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
            }
            .buttonStyle(.plain)
            .padding(10)
            .accessibilityLabel("지도 전체 화면으로 보기")
        }
        .frame(height: 330)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(DS.hairline, lineWidth: 0.75)
        }
    }

    // MARK: - Summary

    private func summaryMetricsRow(distanceMeters: Double, spotCount: Int, noteCount: Int) -> some View {
        Card(padding: 0) {
            HStack(spacing: 0) {
                MetricCell(
                    title: "이동 거리",
                    value: formatDistance(distanceMeters),
                    icon: "point.topleft.down.to.point.bottomright.curvepath"
                )
                .padding(.horizontal, 14)

                Rectangle().fill(DS.hairline).frame(width: 0.75, height: 34)

                MetricCell(
                    title: "번역 스팟",
                    value: "\(spotCount)곳",
                    icon: "mappin.and.ellipse"
                )
                .padding(.horizontal, 14)

                Rectangle().fill(DS.hairline).frame(width: 0.75, height: 34)

                MetricCell(
                    title: "번역 문장",
                    value: "\(noteCount)건",
                    icon: "text.bubble"
                )
                .padding(.horizontal, 14)
            }
            .padding(.vertical, 14)
        }
    }

    // MARK: - Spot timeline

    private func spotListSection(spots: [TravelSpot]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(title: "스팟", trailing: spots.isEmpty ? nil : "\(spots.count)곳")

            if spots.isEmpty {
                EmptyStateCard(
                    systemImage: "mappin.and.ellipse",
                    title: "번역 스팟 없음",
                    message: "GPS를 켜면 자동 기록됩니다."
                )
            } else {
                VStack(spacing: 8) {
                    ForEach(spots) { spot in
                        Button {
                            selectedSpot = spot
                        } label: {
                            HStack(alignment: .top, spacing: 12) {
                                SoftIcon(systemName: "mappin.and.ellipse", tint: DS.accent, size: 34)
                                    .padding(.top, 1)

                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(spot.displayTitle)
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundStyle(DS.textPrimary)
                                            .lineLimit(1)
                                        Spacer(minLength: 6)
                                        Text(Self.timeFormatter.string(from: spot.updatedAt))
                                            .font(.system(size: 11.5).monospacedDigit())
                                            .foregroundStyle(DS.textTertiary)
                                    }

                                    if let latest = spot.notes.last {
                                        Text(latest.translated.isEmpty ? latest.source : latest.translated)
                                            .font(.system(size: 13))
                                            .foregroundStyle(DS.textSecondary)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                    }
                                }

                                Pill(text: "\(spot.notes.count)")
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(DS.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(DS.hairline, lineWidth: 0.75)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func dayLabel(_ key: String) -> String {
        if key == TravelLogStore.dayKey() {
            return "오늘"
        }
        return String(key.dropFirst(5))
    }

    private func formatDistance(_ meters: Double) -> String {
        if meters >= 1000 {
            return String(format: "%.2f km", meters / 1000.0)
        }
        return String(format: "%.0f m", meters)
    }
}

private struct TravelFullMapSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let segments: [[CLLocationCoordinate2D]]
    let spots: [TravelSpot]

    @State private var cameraPosition: MapCameraPosition = .automatic
    @State private var selectedSpot: TravelSpot?

    var body: some View {
        NavigationStack {
            Map(position: $cameraPosition) {
                UserAnnotation()

                ForEach(Array(segments.enumerated()), id: \.offset) { _, coords in
                    MapPolyline(coordinates: coords)
                        .stroke(.white.opacity(0.9), style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
                    MapPolyline(coordinates: coords)
                        .stroke(DS.mapRoute, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                }

                ForEach(spots) { spot in
                    Annotation(spot.displayTitle, coordinate: spot.coordinate) {
                        Button {
                            selectedSpot = spot
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "bubble.left.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("\(spot.notes.count)")
                                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(DS.accent, in: Capsule())
                            .foregroundStyle(DS.onAccent)
                            .overlay {
                                Capsule().stroke(.white, lineWidth: 1.5)
                            }
                            .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .mapControls {
                MapUserLocationButton()
                MapCompass()
                MapScaleView()
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        cameraPosition = .automatic
                    } label: {
                        Image(systemName: "scope")
                    }
                    .accessibilityLabel("전체 범위 보기")
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button("닫기") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .sheet(item: $selectedSpot) { spot in
                TravelSpotDetailSheet(spot: spot)
            }
        }
    }
}

private struct TravelSpotDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let spot: TravelSpot

    @State private var copiedToast: Bool = false

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df
    }()

    var body: some View {
        NavigationStack {
            PageScroll {
                PageHeader(title: spot.displayTitle)

                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(title: "위치 정보")
                    Card {
                        VStack(spacing: 0) {
                            InfoRow(title: "장소", value: spot.displayTitle)
                            RowDivider()
                            InfoRow(title: "좌표", value: String(format: "%.5f, %.5f", spot.latitude, spot.longitude))
                            RowDivider()
                            InfoRow(title: "날짜", value: spot.dayKey)
                            RowDivider()
                            InfoRow(title: "기록 수", value: "\(spot.notes.count)건")
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(title: "번역 기록", trailing: "\(spot.notes.count)건")

                    VStack(spacing: 8) {
                        ForEach(spot.notes.reversed()) { note in
                            noteCard(note)
                        }
                    }
                }
            }
            .dsPageChrome()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("닫기") { dismiss() }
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
                }
            }
        }
    }

    private func noteCard(_ note: TravelCaptionNote) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(Self.timeFormatter.string(from: note.timestamp))
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(DS.textTertiary)
                if !note.langPair.isEmpty {
                    Pill(text: note.langPair)
                }
                Spacer(minLength: 4)
                Button {
                    copyToClipboard(note.translated.isEmpty ? note.source : note.translated)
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
            if !note.source.isEmpty {
                Text(note.source)
                    .font(.system(size: 14))
                    .foregroundStyle(DS.textSecondary)
                    .textSelection(.enabled)
            }
            if !note.translated.isEmpty {
                Text(note.translated)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(DS.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(DS.hairline, lineWidth: 0.75)
        }
        .contextMenu {
            if !note.translated.isEmpty {
                Button {
                    copyToClipboard(note.translated)
                } label: {
                    Label("번역 복사", systemImage: "doc.on.doc")
                }
            }
            if !note.source.isEmpty {
                Button {
                    copyToClipboard(note.source)
                } label: {
                    Label("원문 복사", systemImage: "text.alignleft")
                }
            }
            if !note.source.isEmpty && !note.translated.isEmpty {
                Button {
                    copyToClipboard("\(note.source)\n\(note.translated)")
                } label: {
                    Label("원문 + 번역 복사", systemImage: "square.on.square")
                }
            }
        }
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
