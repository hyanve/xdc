import Foundation

public struct ParsedTweetReference: Sendable, Equatable, Hashable {
    public let tweetID: String
    public let username: String?
    public let originalURL: URL

    public init(tweetID: String, username: String? = nil, originalURL: URL) {
        self.tweetID = tweetID
        self.username = username
        self.originalURL = originalURL
    }

    public var canonicalURL: URL {
        if let username, !username.isEmpty, username != "i" {
            return URL(string: "https://x.com/\(username)/status/\(tweetID)")!
        }
        return URL(string: "https://x.com/i/status/\(tweetID)")!
    }
}

public enum TweetURLParserError: LocalizedError, Sendable, Equatable {
    case invalidInput
    case tweetIDNotFound

    public var errorDescription: String? {
        switch self {
        case .invalidInput:
            return "未检测到有效的 X (Twitter) 推文链接"
        case .tweetIDNotFound:
            return "无法从链接中解析推文 ID"
        }
    }
}

public enum TweetURLParser {
    private static let supportedHostSuffixes: [String] = [
        "x.com",
        "twitter.com",
        "fxtwitter.com",
        "vxtwitter.com",
        "fixupx.com",
        "fixvx.com",
        "twittpr.com",
        "girlcockx.com",
        "nitter.net"
    ]

    /// Extracts a tweet reference from a raw URL, pure numeric tweet ID, or mixed share text.
    public static func parse(_ rawInput: String) throws -> ParsedTweetReference {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TweetURLParserError.invalidInput
        }

        // Pure numeric Tweet ID shortcut (15..22 digits)
        if trimmed.range(of: #"^\d{10,22}$"#, options: .regularExpression) != nil {
            let url = URL(string: "https://x.com/i/status/\(trimmed)")!
            return ParsedTweetReference(tweetID: trimmed, username: nil, originalURL: url)
        }

        // Extract all candidate URLs from mixed text
        let candidates = extractURLs(from: trimmed)
        for candidate in candidates {
            if let ref = parseURL(candidate) {
                return ref
            }
        }

        // Fallback regex scan for scheme-less strings like "x.com/user/status/12345"
        let pattern = #"(?:https?://)?(?:[a-zA-Z0-9-]+\.)?(?:x\.com|twitter\.com|fxtwitter\.com|vxtwitter\.com|fixupx\.com|fixvx\.com)/(?:([^/\s?]+)/)?(?:status|statuses)/(\d{1,22})"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
            let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            if let match = regex.firstMatch(in: trimmed, options: [], range: nsRange),
               let idRange = Range(match.range(at: 2), in: trimmed) {
                let tweetID = String(trimmed[idRange])
                var username: String?
                if match.range(at: 1).location != NSNotFound,
                   let userRange = Range(match.range(at: 1), in: trimmed) {
                    let candidateUser = String(trimmed[userRange])
                    if candidateUser.lowercased() != "i" && candidateUser.lowercased() != "web" {
                        username = candidateUser
                    }
                }
                let canonical = username.map { "https://x.com/\($0)/status/\(tweetID)" } ?? "https://x.com/i/status/\(tweetID)"
                return ParsedTweetReference(tweetID: tweetID, username: username, originalURL: URL(string: canonical)!)
            }
        }

        throw TweetURLParserError.invalidInput
    }

    public static func containsTweetURL(_ text: String) -> Bool {
        (try? parse(text)) != nil
    }

    private static func extractURLs(from text: String) -> [URL] {
        var results: [URL] = []
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            let matches = detector.matches(in: text, options: [], range: range)
            for match in matches {
                if let url = match.url {
                    results.append(url)
                }
            }
        }
        if results.isEmpty, let direct = URL(string: text), direct.scheme != nil {
            results.append(direct)
        }
        return results
    }

    private static func parseURL(_ url: URL) -> ParsedTweetReference? {
        guard let host = url.host?.lowercased() else { return nil }
        let isKnownHost = supportedHostSuffixes.contains { suffix in
            host == suffix || host.hasSuffix(".\(suffix)")
        }

        let pathComponents = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        // Support custom self-hosted FxEmbed domains if they follow /<user>/status/<id> or /status/<id>
        for (idx, part) in pathComponents.enumerated() {
            let lower = part.lowercased()
            if (lower == "status" || lower == "statuses"), idx + 1 < pathComponents.count {
                let idCandidate = pathComponents[idx + 1]
                guard idCandidate.range(of: #"^\d{1,22}$"#, options: .regularExpression) != nil else {
                    continue
                }
                // Only accept non-standard host if path clearly looks like a status endpoint
                if !isKnownHost && idx > 2 {
                    continue
                }
                var username: String?
                if idx > 0 {
                    let prev = pathComponents[idx - 1]
                    let prevLower = prev.lowercased()
                    if prevLower != "i" && prevLower != "web" && prevLower != "2" {
                        username = prev
                    }
                }
                return ParsedTweetReference(tweetID: idCandidate, username: username, originalURL: url)
            }
        }
        return nil
    }

    /// Upgrades pbs.twimg.com image URLs to original lossless resolution (`name=orig`).
    public static func upgradedOriginalPhotoURL(_ url: URL) -> URL {
        guard let host = url.host?.lowercased(), host.contains("twimg.com") else {
            return url
        }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        var items = components.queryItems ?? []
        if let existingIndex = items.firstIndex(where: { $0.name == "name" }) {
            items[existingIndex].value = "orig"
        } else {
            items.append(URLQueryItem(name: "name", value: "orig"))
        }
        components.queryItems = items
        return components.url ?? url
    }
}
