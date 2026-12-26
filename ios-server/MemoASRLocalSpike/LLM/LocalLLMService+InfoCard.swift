import Foundation

struct InfoCardResult: Sendable {
    let card: InfoCard?
    let query: String
    let usedWebSearch: Bool
    let elapsedMs: Int
}

extension LocalLLMService {
    func generateInfoCard(
        recentTurns: [ConversationTurn],
        query: String,
        searchResults: [WebSearchResult],
        webSearchEnabled: Bool
    ) async throws -> InfoCardResult {
        guard loadedModel != nil, statefulRunner != nil else {
            throw LocalLLMError.modelNotLoaded(activeModel.displayName)
        }

        var historyLines: [String] = []
        for turn in recentTurns.suffix(4) {
            let label = turn.speaker == "me" ? "나" : "상대"
            let primary = turn.translated.isEmpty ? turn.text : turn.translated
            let clean = primary.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty {
                historyLines.append("\(label): \(clean)")
            }
        }
        guard !historyLines.isEmpty else {
            throw LocalLLMError.emptyPrompt
        }

        let webBlock: String
        if searchResults.isEmpty {
            webBlock = "없음"
        } else {
            webBlock = searchResults.enumerated().map { idx, item in
                let snippet = item.snippet.replacingOccurrences(of: "\n", with: " ")
                return "[\(idx + 1)] \(item.title): \(snippet)"
            }.joined(separator: "\n")
        }

        let prompt = """
        한국어 대화 중이다. 아래 대화를 읽고, 상대에게 말하거나 답할 때 실제로 도움이 되는 추가 정보를 카드 한 장으로 만든다.
        형식 (정확히 1줄, 다른 말 없이):
        종류|제목|본문
        종류는 정보, 용어, 확인 중 하나. 제목은 12자 이내. 본문은 한국어 1~2문장, 60자 이내.
        웹 검색 자료에 대화와 관련된 사실이 있으면 반드시 자료를 근거로 카드를 작성한다.
        대화와 전혀 관련 없는 자료만 있고 상식으로도 도움될 정보가 없을 때만 "없음"을 출력한다.
        예시: 정보|쓰키지 시장|일요일과 공휴일에는 대부분 점포가 휴무하니 방문 전 영업 여부를 확인한다.
        대화:
        \(historyLines.joined(separator: "\n"))
        웹 검색 자료:
        \(webBlock)
        출력:
        """

        let start = CFAbsoluteTimeGetCurrent()
        let res = try await runFreshText(userPrompt: prompt, maxTokens: 96)
        let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)

        let sourceNote: String
        if searchResults.isEmpty {
            sourceNote = "로컬 지식"
        } else {
            let firstTitle = searchResults.first?.title ?? ""
            sourceNote = webSearchEnabled && !firstTitle.isEmpty ? "웹 · \(firstTitle)" : "로컬 지식"
        }

        print("[InfoCard] raw=\(res.text.replacingOccurrences(of: "\n", with: " ↵ ")) webTitles=\(searchResults.map(\.title))")
        let card = Self.parseInfoCard(res.text, sourceNote: sourceNote)
        return InfoCardResult(
            card: card,
            query: query,
            usedWebSearch: !searchResults.isEmpty,
            elapsedMs: elapsedMs
        )
    }

    static func parseInfoCard(_ raw: String, sourceNote: String) -> InfoCard? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()
        if text.hasPrefix("없음") || lower.hasPrefix("none") || lower.contains("해당 없") || lower.contains("정보 없") {
            return nil
        }

        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let line = lines.first(where: { $0.contains("|") }) ?? lines.joined(separator: " ")
        let parts = line
            .split(separator: "|", omittingEmptySubsequences: false)
            .map { Self.cleanCardPart(String($0)) }
        guard parts.count >= 3 else { return nil }

        let kind = InfoCardKind.parse(parts[0])
        var title = parts[1]
        var body = parts[2...].joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty || (title == "제목" && body == "본문") {
            return nil
        }
        title = String(title.prefix(24))
        body = String(body.prefix(140))
        guard !body.isEmpty else { return nil }
        return InfoCard(kind: kind, title: title, body: body, sourceNote: sourceNote)
    }

    private static func cleanCardPart(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixes = ["1.", "2.", "3.", "-", "•", "*", "\"", "'", "“", "‘", "[", "("]
        var changed = true
        while changed {
            changed = false
            for prefix in prefixes where s.hasPrefix(prefix) {
                s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
            }
        }
        let suffixes = ["\"", "'", "”", "’", "]", ")"]
        for suffix in suffixes where s.hasSuffix(suffix) {
            s = String(s.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s
    }
}
