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
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    topControlsRow
                    mapCard(segments: segments, spots: filteredSpots)
                    summaryMetricsRow(
                        distanceMeters: totalDistance,
                        spotCount: filteredSpots.count,
                        noteCount: totalNotes
                    )
                    spotListSection(spots: filteredSpots)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("여행 지도")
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

    private var topControlsRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    dayChip(title: "전체", dayKey: nil)
                    ForEach(store.availableDays, id: \.self) { day in
                        dayChip(title: dayLabel(day), dayKey: day)
                    }
                }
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
                        Circle()
                            .fill(keepAlive.isRunning
                                  ? (keepAlive.precisionMode == .travel ? Color.green : Color.orange)
                                  : Color.secondary)
                            .frame(width: 8, height: 8)
                        Text(keepAlive.isRunning ? keepAlive.precisionMode.shortTitle : "GPS 꺼짐 · 켜기")
                            .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 34)
                    .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                    .overlay {
                        Capsule()
                            .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)

                if keepAlive.lastLocationText != "없음" {
                    Text(keepAlive.lastLocationText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)
            }
        }
    }

    private func dayChip(title: String, dayKey: String?) -> some View {
        let isSelected = selectedDay == dayKey
        return Button {
            selectedDay = dayKey
            cameraPosition = .automatic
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
                            .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
                    }
                }
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func mapCard(
        segments: [[CLLocationCoordinate2D]],
        spots: [TravelSpot]
    ) -> some View {
        ZStack(alignment: .topLeading) {
            Map(position: $cameraPosition) {
                UserAnnotation()

                ForEach(Array(segments.enumerated()), id: \.offset) { _, coords in
                    MapPolyline(coordinates: coords)
                        .stroke(.white.opacity(0.85), style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
                    MapPolyline(coordinates: coords)
                        .stroke(.blue, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                }

                ForEach(spots) { spot in
                    Annotation(spot.displayTitle, coordinate: spot.coordinate) {
                        Button {
                            selectedSpot = spot
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "bubble.left.fill")
                                    .font(.caption2)
                                Text("\(spot.notes.count)")
                                    .font(.caption2.weight(.bold).monospacedDigit())
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.accentColor, in: Capsule())
                            .foregroundStyle(.white)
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
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay {
                        Circle()
                            .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
                    }
                    .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
            }
            .buttonStyle(.plain)
            .padding(.top, 10)
            .padding(.leading, 10)
            .accessibilityLabel("지도 전체 화면으로 보기")
        }
        .frame(height: 340)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        }
    }

    private func summaryMetricsRow(distanceMeters: Double, spotCount: Int, noteCount: Int) -> some View {
        HStack(spacing: 10) {
            metricTile(
                title: "이동 거리",
                value: formatDistance(distanceMeters),
                icon: "point.topleft.down.to.point.bottomright.curvepath"
            )
            metricTile(
                title: "번역 스팟",
                value: "\(spotCount)곳",
                icon: "mappin.and.ellipse"
            )
            metricTile(
                title: "번역 문장",
                value: "\(noteCount)건",
                icon: "text.bubble"
            )
        }
    }

    private func metricTile(title: String, value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(value)
                .font(.headline.weight(.bold).monospacedDigit())
                .minimumScaleFactor(0.8)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func spotListSection(spots: [TravelSpot]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("번역 스팟 타임라인")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            if spots.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("아직 기록된 번역 스팟이 없습니다.")
                        .font(.subheadline.weight(.semibold))
                    Text("GPS를 '여행 기록 · 25m'로 켜두고 MemoMind One으로 번역하면, 이동 경로와 50m 단위로 묶인 번역 핀이 자동으로 기록됩니다.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                ForEach(spots) { spot in
                    Button {
                        selectedSpot = spot
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "mappin.circle.fill")
                                .font(.title3)
                                .foregroundStyle(Color.accentColor)
                                .padding(.top, 2)

                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(spot.displayTitle)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer(minLength: 6)
                                    Text(Self.timeFormatter.string(from: spot.updatedAt))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }

                                if let latest = spot.notes.last {
                                    Text(latest.translated.isEmpty ? latest.source : latest.translated)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                }
                            }

                            Text("\(spot.notes.count)")
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.accentColor.opacity(0.15), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                        }
                        .padding(13)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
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
                        .stroke(.white.opacity(0.85), style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
                    MapPolyline(coordinates: coords)
                        .stroke(.blue, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                }

                ForEach(spots) { spot in
                    Annotation(spot.displayTitle, coordinate: spot.coordinate) {
                        Button {
                            selectedSpot = spot
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "bubble.left.fill")
                                    .font(.caption2)
                                Text("\(spot.notes.count)")
                                    .font(.caption2.weight(.bold).monospacedDigit())
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(Color.accentColor, in: Capsule())
                            .foregroundStyle(.white)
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
            List {
                Section("위치 정보") {
                    LabeledContent("장소", value: spot.displayTitle)
                    LabeledContent("좌표", value: String(format: "%.5f, %.5f", spot.latitude, spot.longitude))
                    LabeledContent("날짜", value: spot.dayKey)
                    LabeledContent("기록 수", value: "\(spot.notes.count)건")
                }

                Section("이 위치의 번역 기록") {
                    ForEach(spot.notes.reversed()) { note in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Text(Self.timeFormatter.string(from: note.timestamp))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                if !note.langPair.isEmpty {
                                    Text(note.langPair)
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                                        .foregroundStyle(Color.accentColor)
                                }
                                Spacer(minLength: 4)
                                Button {
                                    copyToClipboard(note.translated.isEmpty ? note.source : note.translated)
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
                            if !note.source.isEmpty {
                                Text(note.source)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                            if !note.translated.isEmpty {
                                Text(note.translated)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(.vertical, 3)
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
                }
            }
            .navigationTitle(spot.displayTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("닫기") { dismiss() }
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

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
