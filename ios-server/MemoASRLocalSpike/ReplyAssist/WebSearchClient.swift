import Foundation

struct WebSearchResult: Sendable, Equatable {
    let title: String
    let snippet: String
    let url: String
}

actor WebSearchClient {
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 5
        config.waitsForConnectivity = false
        session = URLSession(configuration: config)
    }

    func search(query: String, limit: Int = 3) async -> [WebSearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }

        async let wiki = searchWikipedia(query: trimmed, limit: limit)
        async let ddg = searchDuckDuckGo(query: trimmed)
        async let weather = searchWeatherIfNeeded(query: trimmed)
        let (wikiResults, ddgResult, weatherResult) = await (wiki, ddg, weather)

        var results: [WebSearchResult] = []
        if let weatherResult {
            results.append(weatherResult)
        }
        results.append(contentsOf: wikiResults)
        if let ddgResult {
            results.append(ddgResult)
        }

        var seen = Set<String>()
        var deduped: [WebSearchResult] = []
        for item in results where !seen.contains(item.title) {
            seen.insert(item.title)
            deduped.append(item)
        }
        return Array(deduped.prefix(limit))
    }

    // MARK: - Wikipedia (MediaWiki generator=search + extracts)

    private func searchWikipedia(query: String, limit: Int) async -> [WebSearchResult] {
        var components = URLComponents(string: "https://ko.wikipedia.org/w/api.php")
        components?.queryItems = [
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(name: "generator", value: "search"),
            URLQueryItem(name: "gsrsearch", value: query),
            URLQueryItem(name: "gsrlimit", value: String(min(2, max(1, limit)))),
            URLQueryItem(name: "prop", value: "extracts"),
            URLQueryItem(name: "exintro", value: "1"),
            URLQueryItem(name: "explaintext", value: "1"),
            URLQueryItem(name: "exlimit", value: "2"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "utf8", value: "1"),
        ]
        guard let url = components?.url else { return [] }
        guard let data = await fetchData(url) else { return [] }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pages = (json["query"] as? [String: Any])?["pages"] as? [String: Any] else {
            return []
        }

        var ordered: [(index: Int, title: String, extract: String)] = []
        for (_, value) in pages {
            guard let page = value as? [String: Any],
                  let title = page["title"] as? String else { continue }
            let extract = (page["extract"] as? String ?? "")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !extract.isEmpty else { continue }
            let index = page["index"] as? Int ?? 0
            ordered.append((index, title, String(extract.prefix(220))))
        }
        ordered.sort { $0.index < $1.index }
        return ordered.map {
            WebSearchResult(
                title: $0.title,
                snippet: $0.extract,
                url: "https://ko.wikipedia.org/wiki/\($0.title.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? $0.title)"
            )
        }
    }

    // MARK: - DuckDuckGo Instant Answer

    private func searchDuckDuckGo(query: String) async -> WebSearchResult? {
        var components = URLComponents(string: "https://api.duckduckgo.com/")
        components?.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "no_html", value: "1"),
            URLQueryItem(name: "skip_disambig", value: "1"),
        ]
        guard let url = components?.url else { return nil }
        guard let data = await fetchData(url) else { return nil }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let abstractText = (json["AbstractText"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let answer = (json["Answer"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let heading = (json["Heading"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let source = (json["AbstractSource"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let pageURL = (json["AbstractURL"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        if !answer.isEmpty {
            return WebSearchResult(title: heading.isEmpty ? query : heading, snippet: String(answer.prefix(220)), url: pageURL)
        }
        if !abstractText.isEmpty {
            return WebSearchResult(
                title: heading.isEmpty ? (source.isEmpty ? query : source) : heading,
                snippet: String(abstractText.prefix(220)),
                url: pageURL
            )
        }
        if let related = json["RelatedTopics"] as? [[String: Any]],
           let first = related.first,
           let text = first["Text"] as? String, !text.isEmpty {
            return WebSearchResult(
                title: source.isEmpty ? query : source,
                snippet: String(text.prefix(220)),
                url: first["FirstURL"] as? String ?? ""
            )
        }
        return nil
    }

    // MARK: - Weather (wttr.in)

    private func searchWeatherIfNeeded(query: String) async -> WebSearchResult? {
        let lower = query.lowercased()
        guard lower.contains("날씨") || lower.contains("weather") || lower.contains("기온") || lower.contains("天気") else {
            return nil
        }
        var location = "Seoul"
        let cityTokens = ["서울", "부산", "대구", "인천", "제주", "도쿄", "오사카", "교토", "파리", "뉴욕", "런던", "방콕", "하노이", "후쿠오카", "삿포로"]
        if let found = cityTokens.first(where: { query.contains($0) }) {
            location = found
        }
        guard let encoded = location.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://wttr.in/\(encoded)?format=%l:+%c+%t+%w&lang=ko") else {
            return nil
        }
        guard let data = await fetchData(url),
              let text = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return nil
        }
        return WebSearchResult(title: "날씨", snippet: String(text.prefix(220)), url: "https://wttr.in/\(encoded)")
    }

    private func fetchData(_ url: URL) async -> Data? {
        var request = URLRequest(url: url)
        request.setValue("MemoMindLocal/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            return data
        } catch {
            return nil
        }
    }
}
