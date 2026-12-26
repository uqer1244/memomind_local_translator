import Foundation
import CoreLocation

struct TravelTrackPoint: Codable, Hashable, Identifiable {
    var id: UUID
    var timestamp: Date
    var latitude: Double
    var longitude: Double
    var accuracy: Double
    var dayKey: String

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

struct TravelCaptionNote: Codable, Hashable, Identifiable {
    var id: UUID
    var timestamp: Date
    var source: String
    var translated: String
    var langPair: String
}

struct TravelSpot: Codable, Hashable, Identifiable {
    var id: UUID
    var dayKey: String
    var latitude: Double
    var longitude: Double
    var createdAt: Date
    var updatedAt: Date
    var placeName: String?
    var notes: [TravelCaptionNote]

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    var displayTitle: String {
        if let placeName, !placeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return placeName
        }
        return String(format: "%.4f, %.4f", latitude, longitude)
    }
}

private struct TravelLogSnapshot: Codable {
    var trackPoints: [TravelTrackPoint]
    var spots: [TravelSpot]
}

@MainActor
final class TravelLogStore: ObservableObject {
    private static let maxTrackPoints = 5_000
    private static let maxTrackAccuracyMeters: CLLocationAccuracy = 120.0
    private static let minMoveMeters: CLLocationDistance = 15.0
    private static let minIntervalSec: TimeInterval = 60.0
    private static let spotClusterRadiusMeters: CLLocationDistance = 50.0
    private static let maxNotesPerSpot = 50
    private static let maxSegmentJumpMeters: CLLocationDistance = 5_000.0
    private static let maxSegmentGapSec: TimeInterval = 1_800.0

    @Published private(set) var trackPoints: [TravelTrackPoint] = []
    @Published private(set) var spots: [TravelSpot] = []

    private let fileURL: URL
    private var saveWorkItem: DispatchWorkItem?
    private let geocoder = CLGeocoder()

    private static let dayFormatter: DateFormatter = {
        let df = DateFormatter()
        df.calendar = Calendar.current
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        return df
    }()

    private static let isoFormatter: ISO8601DateFormatter = {
        let df = ISO8601DateFormatter()
        df.formatOptions = [.withInternetDateTime]
        return df
    }()

    init() {
        let baseDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let appDir = baseDir.appendingPathComponent("MemoASRLocalSpike", isDirectory: true)
        try? FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        self.fileURL = appDir.appendingPathComponent("travel_log_v1.json")
        load()
    }

    static func dayKey(for date: Date = Date()) -> String {
        dayFormatter.string(from: date)
    }

    var availableDays: [String] {
        var set = Set<String>()
        set.insert(Self.dayKey())
        for p in trackPoints { set.insert(p.dayKey) }
        for s in spots { set.insert(s.dayKey) }
        return set.sorted(by: >)
    }

    private func points(for dayKey: String?) -> [TravelTrackPoint] {
        guard let dayKey else { return trackPoints }
        return trackPoints.filter { $0.dayKey == dayKey }
    }

    func spots(for dayKey: String?) -> [TravelSpot] {
        guard let dayKey else { return spots }
        return spots.filter { $0.dayKey == dayKey }
    }

    func totalDistanceMeters(for dayKey: String?) -> Double {
        let filtered = points(for: dayKey).sorted { $0.timestamp < $1.timestamp }
        guard filtered.count >= 2 else { return 0 }

        var total: Double = 0
        for idx in 1..<filtered.count {
            let prev = filtered[idx - 1]
            let curr = filtered[idx]
            guard prev.dayKey == curr.dayKey else { continue }
            guard curr.timestamp.timeIntervalSince(prev.timestamp) <= Self.maxSegmentGapSec else { continue }
            let d = CLLocation(latitude: prev.latitude, longitude: prev.longitude)
                .distance(from: CLLocation(latitude: curr.latitude, longitude: curr.longitude))
            if d <= Self.maxSegmentJumpMeters {
                total += d
            }
        }
        return total
    }

    func trackSegments(for dayKey: String?) -> [[CLLocationCoordinate2D]] {
        let filtered = points(for: dayKey).sorted { $0.timestamp < $1.timestamp }
        guard !filtered.isEmpty else { return [] }

        var segments: [[CLLocationCoordinate2D]] = []
        var current: [CLLocationCoordinate2D] = [filtered[0].coordinate]

        for idx in 1..<filtered.count {
            let prev = filtered[idx - 1]
            let curr = filtered[idx]
            let gap = curr.timestamp.timeIntervalSince(prev.timestamp)
            let dist = CLLocation(latitude: prev.latitude, longitude: prev.longitude)
                .distance(from: CLLocation(latitude: curr.latitude, longitude: curr.longitude))

            if prev.dayKey != curr.dayKey || gap > Self.maxSegmentGapSec || dist > Self.maxSegmentJumpMeters {
                if current.count >= 2 {
                    segments.append(current)
                }
                current = [curr.coordinate]
            } else {
                current.append(curr.coordinate)
            }
        }

        if current.count >= 2 {
            segments.append(current)
        }
        return segments
    }

    func recordTrackPoint(_ location: CLLocation) {
        guard location.horizontalAccuracy >= 0,
              location.horizontalAccuracy <= Self.maxTrackAccuracyMeters else {
            return
        }

        let key = Self.dayKey(for: location.timestamp)
        if let last = trackPoints.last, last.dayKey == key {
            let lastLoc = CLLocation(latitude: last.latitude, longitude: last.longitude)
            let dist = location.distance(from: lastLoc)
            let dt = location.timestamp.timeIntervalSince(last.timestamp)
            if dist < Self.minMoveMeters && dt < Self.minIntervalSec {
                return
            }
        }

        let point = TravelTrackPoint(
            id: UUID(),
            timestamp: location.timestamp,
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            accuracy: location.horizontalAccuracy,
            dayKey: key
        )
        trackPoints.append(point)
        if trackPoints.count > Self.maxTrackPoints {
            trackPoints.removeFirst(trackPoints.count - Self.maxTrackPoints)
        }
        scheduleSave()
    }

    func recordTranslation(
        source: String,
        translated: String?,
        langPair: String,
        location: CLLocation?
    ) {
        guard let location, location.horizontalAccuracy >= 0 else { return }
        let trimmedSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTranslated = (translated ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSource.isEmpty || !trimmedTranslated.isEmpty else { return }

        let now = Date()
        let key = Self.dayKey(for: now)
        let note = TravelCaptionNote(
            id: UUID(),
            timestamp: now,
            source: trimmedSource,
            translated: trimmedTranslated,
            langPair: langPair
        )

        if let existingIdx = spots.firstIndex(where: { spot in
            guard spot.dayKey == key else { return false }
            let spotLoc = CLLocation(latitude: spot.latitude, longitude: spot.longitude)
            return location.distance(from: spotLoc) <= Self.spotClusterRadiusMeters
        }) {
            var updated = spots.remove(at: existingIdx)
            updated.updatedAt = now
            updated.notes.append(note)
            if updated.notes.count > Self.maxNotesPerSpot {
                updated.notes.removeFirst(updated.notes.count - Self.maxNotesPerSpot)
            }
            spots.insert(updated, at: 0)
            saveNow()
            return
        }

        let newSpot = TravelSpot(
            id: UUID(),
            dayKey: key,
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            createdAt: now,
            updatedAt: now,
            placeName: nil,
            notes: [note]
        )
        spots.insert(newSpot, at: 0)
        saveNow()
        resolvePlaceName(for: newSpot.id, location: location)
    }

    func clearDay(_ dayKey: String) {
        trackPoints.removeAll { $0.dayKey == dayKey }
        spots.removeAll { $0.dayKey == dayKey }
        saveNow()
    }

    func clearAll() {
        trackPoints.removeAll()
        spots.removeAll()
        saveNow()
    }

    #if targetEnvironment(simulator)
    func seedDemoTrip() {
        let now = Date()
        let today = Self.dayKey(for: now)
        let coords: [(Double, Double, TimeInterval)] = [
            (35.6595, 139.7005, -2_700),
            (35.6612, 139.7009, -2_400),
            (35.6634, 139.7016, -2_050),
            (35.6658, 139.7024, -1_700),
            (35.6682, 139.7029, -1_300),
            (35.6702, 139.7031, -950),
            (35.6716, 139.7019, -520),
            (35.6725, 139.7002, -180),
        ]

        trackPoints = coords.map { lat, lon, offset in
            TravelTrackPoint(
                id: UUID(),
                timestamp: now.addingTimeInterval(offset),
                latitude: lat,
                longitude: lon,
                accuracy: 10.0,
                dayKey: today
            )
        }

        spots = [
            TravelSpot(
                id: UUID(),
                dayKey: today,
                latitude: 35.6725,
                longitude: 139.7002,
                createdAt: now.addingTimeInterval(-2_400),
                updatedAt: now.addingTimeInterval(-180),
                placeName: "메이지 신궁 입구",
                notes: [
                    TravelCaptionNote(
                        id: UUID(),
                        timestamp: now.addingTimeInterval(-2_400),
                        source: "请问洗手间在哪里？",
                        translated: "화장실이 어디에 있나요?",
                        langPair: "ZH→KO"
                    ),
                    TravelCaptionNote(
                        id: UUID(),
                        timestamp: now.addingTimeInterval(-180),
                        source: "Please refrain from taking flash photos inside.",
                        translated: "내부에서는 플래시 촬영을 삼가 주세요.",
                        langPair: "EN→KO"
                    ),
                ]
            ),
            TravelSpot(
                id: UUID(),
                dayKey: today,
                latitude: 35.6702,
                longitude: 139.7031,
                createdAt: now.addingTimeInterval(-1_120),
                updatedAt: now.addingTimeInterval(-950),
                placeName: "하라주쿠 다케시타 거리",
                notes: [
                    TravelCaptionNote(
                        id: UUID(),
                        timestamp: now.addingTimeInterval(-1_120),
                        source: "Two iced lattes and one matcha crepe, please.",
                        translated: "아이스 라떼 두 잔이랑 말차 크레페 하나 주세요.",
                        langPair: "EN→KO"
                    ),
                ]
            ),
            TravelSpot(
                id: UUID(),
                dayKey: today,
                latitude: 35.6595,
                longitude: 139.7005,
                createdAt: now.addingTimeInterval(-210),
                updatedAt: now.addingTimeInterval(-45),
                placeName: "시부야 스크램블 교차로",
                notes: [
                    TravelCaptionNote(
                        id: UUID(),
                        timestamp: now.addingTimeInterval(-210),
                        source: "この電車は原宿駅に停まりますか？",
                        translated: "이 전철은 하라주쿠역에 정차하나요?",
                        langPair: "JA→KO"
                    ),
                    TravelCaptionNote(
                        id: UUID(),
                        timestamp: now.addingTimeInterval(-45),
                        source: "Please take the exit on the left toward Shibuya Crossing.",
                        translated: "시부야 교차로 방면 왼쪽 출구로 나가 주세요.",
                        langPair: "EN→KO"
                    ),
                ]
            ),
        ]
        saveNow()
    }
    #endif

    func nearestPlaceName(for location: CLLocation?) -> String? {
        guard let location, location.horizontalAccuracy >= 0 else { return nil }
        let key = Self.dayKey()
        for spot in spots {
            guard spot.dayKey == key,
                  let name = spot.placeName?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else { continue }
            let spotLoc = CLLocation(latitude: spot.latitude, longitude: spot.longitude)
            if location.distance(from: spotLoc) <= Self.spotClusterRadiusMeters {
                return name
            }
        }
        return nil
    }

    func exportGPX(dayKey: String?) -> URL? {
        let exportPoints = points(for: dayKey).sorted { $0.timestamp < $1.timestamp }
        let exportSpots = spots(for: dayKey).sorted { $0.createdAt < $1.createdAt }
        let label = dayKey ?? "all"

        var xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="MemoMind Local Translator" xmlns="http://www.topografix.com/GPX/1/1">
          <metadata>
            <name>MemoMind Travel \(xmlEscape(label))</name>
            <time>\(Self.isoFormatter.string(from: Date()))</time>
          </metadata>
        """

        for spot in exportSpots {
            let descLines = spot.notes.map { note -> String in
                let text = note.translated.isEmpty ? note.source : "\(note.source) -> \(note.translated)"
                return note.langPair.isEmpty ? text : "[\(note.langPair)] \(text)"
            }
            xml += """

              <wpt lat="\(spot.latitude)" lon="\(spot.longitude)">
                <time>\(Self.isoFormatter.string(from: spot.createdAt))</time>
                <name>\(xmlEscape(spot.displayTitle))</name>
                <desc>\(xmlEscape(descLines.joined(separator: "\n")))</desc>
              </wpt>
            """
        }

        if !exportPoints.isEmpty {
            xml += """

              <trk>
                <name>MemoMind Route \(xmlEscape(label))</name>
                <trkseg>
            """
            for p in exportPoints {
                xml += """

                      <trkpt lat="\(p.latitude)" lon="\(p.longitude)">
                        <time>\(Self.isoFormatter.string(from: p.timestamp))</time>
                      </trkpt>
                """
            }
            xml += """

                </trkseg>
              </trk>
            """
        }

        xml += "\n</gpx>\n"

        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("MemoMind_Travel_\(label).gpx")
        do {
            try Data(xml.utf8).write(to: outURL, options: .atomic)
            return outURL
        } catch {
            print("[TravelLogStore] GPX export failed: \(error.localizedDescription)")
            return nil
        }
    }

    private func resolvePlaceName(for spotID: UUID, location: CLLocation) {
        geocoder.reverseGeocodeLocation(location) { [weak self] placemarks, error in
            guard error == nil, let placemark = placemarks?.first else { return }
            let parts = [placemark.locality, placemark.subLocality ?? placemark.name]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            var unique: [String] = []
            for p in parts where !unique.contains(p) {
                unique.append(p)
            }
            let resolved = unique.joined(separator: " ")
            guard !resolved.isEmpty else { return }

            Task { @MainActor [weak self] in
                guard let self,
                      let idx = self.spots.firstIndex(where: { $0.id == spotID }) else { return }
                self.spots[idx].placeName = resolved
                self.saveNow()
            }
        }
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let snap = try decoder.decode(TravelLogSnapshot.self, from: data)
            self.trackPoints = snap.trackPoints
            self.spots = snap.spots
        } catch {
            print("[TravelLogStore] load failed: \(error.localizedDescription)")
        }
    }

    private func scheduleSave() {
        saveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.saveNow()
            }
        }
        saveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: item)
    }

    private func saveNow() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        let snap = TravelLogSnapshot(trackPoints: trackPoints, spots: spots)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            let data = try encoder.encode(snap)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            print("[TravelLogStore] save failed: \(error.localizedDescription)")
        }
    }

    private func xmlEscape(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
