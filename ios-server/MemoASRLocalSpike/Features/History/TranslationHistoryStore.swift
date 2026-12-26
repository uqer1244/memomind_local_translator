import Foundation

struct TranslationRecord: Codable, Hashable, Identifiable {
    var id: UUID
    var timestamp: Date
    var dayKey: String
    var source: String
    var translated: String
    var langPair: String
    var engine: String
    var elapsedMs: Int
    var translateMs: Int?
    var origin: String
    var placeName: String?
}

@MainActor
final class TranslationHistoryStore: ObservableObject {
    private static let maxRecords = 1_000

    @Published private(set) var records: [TranslationRecord] = []

    private let fileURL: URL

    private static let mdTimeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df
    }()

    init() {
        let baseDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let appDir = baseDir.appendingPathComponent("MemoASRLocalSpike", isDirectory: true)
        try? FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        self.fileURL = appDir.appendingPathComponent("translation_history_v1.json")
        load()
    }

    var availableLangPairs: [String] {
        var set = Set<String>()
        for r in records where !r.langPair.isEmpty {
            set.insert(r.langPair)
        }
        return set.sorted()
    }

    func record(
        source: String,
        translated: String,
        langPair: String,
        engine: String,
        elapsedMs: Int,
        translateMs: Int?,
        origin: String,
        placeName: String?
    ) {
        let trimmedSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTranslated = translated.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSource.isEmpty || !trimmedTranslated.isEmpty else { return }

        let now = Date()
        let item = TranslationRecord(
            id: UUID(),
            timestamp: now,
            dayKey: TravelLogStore.dayKey(for: now),
            source: trimmedSource,
            translated: trimmedTranslated,
            langPair: langPair,
            engine: engine,
            elapsedMs: elapsedMs,
            translateMs: translateMs,
            origin: origin,
            placeName: placeName
        )
        records.insert(item, at: 0)
        if records.count > Self.maxRecords {
            records = Array(records.prefix(Self.maxRecords))
        }
        save()
    }

    func filtered(query: String, langPair: String?) -> [TranslationRecord] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return records.filter { item in
            if let langPair, item.langPair != langPair {
                return false
            }
            guard !trimmedQuery.isEmpty else { return true }
            if item.source.lowercased().contains(trimmedQuery) { return true }
            if item.translated.lowercased().contains(trimmedQuery) { return true }
            if let place = item.placeName?.lowercased(), place.contains(trimmedQuery) { return true }
            return false
        }
    }

    func groupedByDay(_ items: [TranslationRecord]) -> [(dayKey: String, items: [TranslationRecord])] {
        var order: [String] = []
        var dict: [String: [TranslationRecord]] = [:]
        for item in items {
            if dict[item.dayKey] == nil {
                order.append(item.dayKey)
                dict[item.dayKey] = []
            }
            dict[item.dayKey]?.append(item)
        }
        return order.map { key in
            (dayKey: key, items: dict[key] ?? [])
        }
    }

    func delete(id: UUID) {
        records.removeAll { $0.id == id }
        save()
    }

    func clearDay(_ dayKey: String) {
        records.removeAll { $0.dayKey == dayKey }
        save()
    }

    func clearAll() {
        records.removeAll()
        save()
    }

    #if targetEnvironment(simulator)
    func seedDemoHistory() {
        let now = Date()
        let today = TravelLogStore.dayKey(for: now)
        let yesterdayDate = Calendar.current.date(byAdding: .day, value: -1, to: now) ?? now.addingTimeInterval(-86_400)
        let yesterday = TravelLogStore.dayKey(for: yesterdayDate)

        records = [
            TranslationRecord(
                id: UUID(),
                timestamp: now.addingTimeInterval(-45),
                dayKey: today,
                source: "Please take the exit on the left toward Shibuya Crossing.",
                translated: "시부야 교차로 방면 왼쪽 출구로 나가 주세요.",
                langPair: "EN→KO",
                engine: "apple",
                elapsedMs: 680,
                translateMs: 0,
                origin: "실시간",
                placeName: "시부야 스크램블 교차로"
            ),
            TranslationRecord(
                id: UUID(),
                timestamp: now.addingTimeInterval(-210),
                dayKey: today,
                source: "この電車は原宿駅に停まりますか？",
                translated: "이 전철은 하라주쿠역에 정차하나요?",
                langPair: "JA→KO",
                engine: "apple",
                elapsedMs: 820,
                translateMs: 140,
                origin: "실시간",
                placeName: "시부야 스크램블 교차로"
            ),
            TranslationRecord(
                id: UUID(),
                timestamp: now.addingTimeInterval(-1_120),
                dayKey: today,
                source: "Two iced lattes and one matcha crepe, please.",
                translated: "아이스 라떼 두 잔이랑 말차 크레페 하나 주세요.",
                langPair: "EN→KO",
                engine: "sensevoice",
                elapsedMs: 540,
                translateMs: 110,
                origin: "실시간",
                placeName: "하라주쿠 다케시타 거리"
            ),
            TranslationRecord(
                id: UUID(),
                timestamp: now.addingTimeInterval(-2_400),
                dayKey: today,
                source: "请问洗手间在哪里？",
                translated: "화장실이 어디에 있나요?",
                langPair: "ZH→KO",
                engine: "apple",
                elapsedMs: 740,
                translateMs: 95,
                origin: "실시간",
                placeName: "메이지 신궁 입구"
            ),
            TranslationRecord(
                id: UUID(),
                timestamp: yesterdayDate.addingTimeInterval(-600),
                dayKey: yesterday,
                source: "The train leaves at six, not seven.",
                translated: "기차는 7시가 아니라 6시에 출발합니다.",
                langPair: "EN→KO",
                engine: "apple",
                elapsedMs: 410,
                translateMs: 85,
                origin: "번역 테스트",
                placeName: nil
            ),
            TranslationRecord(
                id: UUID(),
                timestamp: yesterdayDate.addingTimeInterval(-3_600),
                dayKey: yesterday,
                source: "明日の会議は午後3時から始まります。",
                translated: "내일 회의는 오후 3시에 시작합니다.",
                langPair: "JA→KO",
                engine: "qwen",
                elapsedMs: 1_258,
                translateMs: 180,
                origin: "벤치마크",
                placeName: nil
            ),
        ]
        save()
    }
    #endif

    func exportMarkdown(items: [TranslationRecord], label: String) -> URL? {
        let groups = groupedByDay(items)
        var md = "# MemoMind 번역 기록\n\n"
        md += "- 내보내기 대상: \(label)\n"
        md += "- 총 문장 수: \(items.count)건\n\n"

        for group in groups {
            md += "## \(group.dayKey)\n\n"
            for item in group.items {
                var meta: [String] = [Self.mdTimeFormatter.string(from: item.timestamp)]
                if !item.langPair.isEmpty { meta.append(item.langPair) }
                if !item.engine.isEmpty { meta.append(item.engine) }
                if item.translateMs == 0 {
                    meta.append("캐시 0ms")
                } else if item.elapsedMs > 0 {
                    meta.append("\(item.elapsedMs)ms")
                }
                if let place = item.placeName, !place.isEmpty {
                    meta.append(place)
                }
                md += "### \(meta.joined(separator: " · "))\n"
                if !item.source.isEmpty {
                    md += "- 원문: \(item.source)\n"
                }
                if !item.translated.isEmpty {
                    md += "- 번역: **\(item.translated)**\n"
                }
                md += "\n"
            }
        }

        let safeLabel = label.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("MemoMind_Translations_\(safeLabel).md")
        do {
            try Data(md.utf8).write(to: outURL, options: .atomic)
            return outURL
        } catch {
            print("[TranslationHistoryStore] export failed: \(error.localizedDescription)")
            return nil
        }
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            self.records = try decoder.decode([TranslationRecord].self, from: data)
        } catch {
            print("[TranslationHistoryStore] load failed: \(error.localizedDescription)")
        }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            let data = try encoder.encode(records)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            print("[TranslationHistoryStore] save failed: \(error.localizedDescription)")
        }
    }
}
