import Foundation

public enum TweetResolverError: LocalizedError, Sendable {
    case invalidURL(String)
    case networkFailure(String)
    case apiError(statusCode: Int, message: String)
    case decodingFailure(String)
    case noMediaFound
    case allResolversFailed(primary: String, fallback: String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let msg):
            return msg
        case .networkFailure(let msg):
            return "网络请求失败：\(msg)"
        case .apiError(let code, let message):
            return "解析接口返回错误 (\(code))：\(message)"
        case .decodingFailure(let msg):
            return "解析响应数据失败：\(msg)"
        case .noMediaFound:
            return "该推文未包含可下载的视频、GIF 或图片"
        case .allResolversFailed(let primary, let fallback):
            return "主备解析通道均失败。\n• FxEmbed：\(primary)\n• 备用通道：\(fallback)"
        }
    }
}

public protocol NetworkDataFetching: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

extension URLSession: NetworkDataFetching {}

public actor TweetResolver {
    private let fetcher: any NetworkDataFetching

    public init(fetcher: any NetworkDataFetching = URLSession.shared) {
        self.fetcher = fetcher
    }

    public func resolve(
        input: String,
        settings: AppSettingsSnapshot
    ) async throws -> ResolvedTweet {
        let reference: ParsedTweetReference
        do {
            reference = try TweetURLParser.parse(input)
        } catch {
            throw TweetResolverError.invalidURL(error.localizedDescription)
        }

        do {
            return try await resolveViaFxEmbed(reference: reference, baseURL: settings.normalizedFxEmbedBaseURL)
        } catch let primaryError {
            guard settings.enableSyndicationFallback else {
                throw primaryError
            }
            do {
                return try await resolveViaSyndication(reference: reference)
            } catch let fallbackError {
                throw TweetResolverError.allResolversFailed(
                    primary: primaryError.localizedDescription,
                    fallback: fallbackError.localizedDescription
                )
            }
        }
    }

    /// Tests whether a user-configured FxEmbed base URL is reachable and speaks FxEmbed API JSON.
    public func testFxEmbedEndpoint(baseURL rawBaseURL: String) async throws -> TimeInterval {
        guard let baseURL = AppSettingsSnapshot.normalizeBaseURL(rawBaseURL) else {
            throw TweetResolverError.invalidURL("无效的 FxEmbed 服务器地址，请输入如 https://api.fxtwitter.com")
        }
        // Known historical public tweet (Jack's first tweet) to check API responsiveness
        let probeURL = buildFxEmbedStatusURL(baseURL: baseURL, username: "jack", tweetID: "20")
        var request = URLRequest(url: probeURL)
        request.timeoutInterval = 12
        request.setValue("XDC/1.0 (+https://github.com)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let start = Date()
        let (data, response) = try await performRequest(request)
        let latency = Date().timeIntervalSince(start)

        guard let http = response as? HTTPURLResponse else {
            throw TweetResolverError.networkFailure("服务器未返回有效的 HTTP 响应")
        }
        guard (200...299).contains(http.statusCode) else {
            throw TweetResolverError.apiError(statusCode: http.statusCode, message: "接口状态码异常，请确认填写的是 FxEmbed 的 API 地址（如 api.xxx）")
        }
        // Validate JSON structure
        let decoded = try decodeFxEmbedResponse(data: data)
        guard decoded.tweet != nil else {
            throw TweetResolverError.apiError(statusCode: decoded.code ?? http.statusCode, message: decoded.message ?? "未返回 tweet 字段")
        }
        return latency
    }

    // MARK: - FxEmbed Resolver

    internal func buildFxEmbedStatusURL(baseURL: URL, username: String?, tweetID: String) -> URL {
        var url = baseURL
        if let username, !username.isEmpty {
            url.appendPathComponent(username)
        }
        url.appendPathComponent("status")
        url.appendPathComponent(tweetID)
        return url
    }

    private func resolveViaFxEmbed(reference: ParsedTweetReference, baseURL: URL) async throws -> ResolvedTweet {
        let endpoint = buildFxEmbedStatusURL(
            baseURL: baseURL,
            username: reference.username,
            tweetID: reference.tweetID
        )
        var request = URLRequest(url: endpoint)
        request.timeoutInterval = 20
        request.setValue("XDC/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await performRequest(request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            if let errPayload = try? JSONDecoder().decode(FxEmbedAPIResponse.self, from: data),
               let msg = errPayload.message {
                throw TweetResolverError.apiError(statusCode: http.statusCode, message: msg)
            }
            throw TweetResolverError.apiError(statusCode: http.statusCode, message: HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
        }

        let payload = try decodeFxEmbedResponse(data: data)
        guard let tweet = payload.tweet else {
            throw TweetResolverError.apiError(
                statusCode: payload.code ?? -1,
                message: payload.message ?? "推文不存在、已被删除或为私密锁推"
            )
        }

        return try Self.mapFxEmbedTweet(tweet, fallbackReference: reference)
    }

    internal func decodeFxEmbedResponse(data: Data) throws -> FxEmbedAPIResponse {
        do {
            return try JSONDecoder().decode(FxEmbedAPIResponse.self, from: data)
        } catch {
            throw TweetResolverError.decodingFailure("FxEmbed 返回格式无法解析（请检查是否填写了 API 域名）：\(error.localizedDescription)")
        }
    }

    public static func mapFxEmbedTweet(
        _ tweet: FxEmbedTweet,
        fallbackReference: ParsedTweetReference
    ) throws -> ResolvedTweet {
        var mediaItems = extractFxEmbedMedia(from: tweet.media, tweetID: tweet.id ?? fallbackReference.tweetID)
        var isFromQuote = false

        if mediaItems.isEmpty, let quote = tweet.quote {
            mediaItems = extractFxEmbedMedia(from: quote.media, tweetID: quote.id ?? fallbackReference.tweetID)
            isFromQuote = !mediaItems.isEmpty
        }

        guard !mediaItems.isEmpty else {
            throw TweetResolverError.noMediaFound
        }

        let tweetID = tweet.id ?? fallbackReference.tweetID
        let screenName = tweet.author?.screenName ?? fallbackReference.username ?? "i"
        let displayName = tweet.author?.name ?? screenName
        let avatarURL = tweet.author?.avatarURL.flatMap(URL.init(string:))
        let canonicalURL = tweet.url.flatMap(URL.init(string:)) ?? fallbackReference.canonicalURL
        let createdDate = tweet.createdTimestamp.map { Date(timeIntervalSince1970: TimeInterval($0)) }

        return ResolvedTweet(
            id: tweetID,
            canonicalURL: canonicalURL,
            text: tweet.text ?? "",
            author: TweetAuthor(name: displayName, screenName: screenName, avatarURL: avatarURL),
            createdAt: createdDate,
            media: mediaItems,
            resolverSource: .fxEmbed,
            isFromQuotedTweet: isFromQuote
        )
    }

    private static func extractFxEmbedMedia(from container: FxEmbedMediaContainer?, tweetID: String) -> [TweetMediaItem] {
        guard let container else { return [] }
        var items: [TweetMediaItem] = []

        if let all = container.all, !all.isEmpty {
            for (idx, raw) in all.enumerated() {
                if let item = convertFxEmbedMediaItem(raw, index: idx, tweetID: tweetID) {
                    items.append(item)
                }
            }
            if !items.isEmpty {
                return items
            }
        }

        var nextIndex = 0
        for photo in container.photos ?? [] {
            if let item = convertFxEmbedMediaItem(photo, index: nextIndex, tweetID: tweetID) {
                items.append(item)
                nextIndex += 1
            }
        }
        for video in container.videos ?? [] {
            if let item = convertFxEmbedMediaItem(video, index: nextIndex, tweetID: tweetID) {
                items.append(item)
                nextIndex += 1
            }
        }
        return items
    }

    private static func convertFxEmbedMediaItem(_ raw: FxEmbedMediaItem, index: Int, tweetID: String) -> TweetMediaItem? {
        let lowerType = raw.type?.lowercased() ?? ""
        let kind: TweetMediaKind
        if lowerType == "gif" || lowerType == "animated_gif" {
            kind = .animatedGIF
        } else if lowerType == "video" || raw.format?.contains("video") == true || raw.variants != nil {
            kind = .video
        } else {
            kind = .photo
        }

        let resolvedURL: URL?
        switch kind {
        case .photo:
            resolvedURL = raw.url.flatMap(URL.init(string:)).map(TweetURLParser.upgradedOriginalPhotoURL)
        case .animatedGIF, .video:
            let bestMP4Variant = (raw.variants ?? [])
                .filter { ($0.contentType ?? "").lowercased().contains("mp4") }
                .sorted { ($0.bitrate ?? 0) > ($1.bitrate ?? 0) }
                .compactMap { $0.url.flatMap(URL.init(string:)) }
                .first
            resolvedURL = bestMP4Variant ?? raw.url.flatMap(URL.init(string:))
        }

        guard let sourceURL = resolvedURL else { return nil }
        let thumbURL = raw.thumbnailURL.flatMap(URL.init(string:)) ?? (kind == .photo ? sourceURL : nil)

        return TweetMediaItem(
            id: "\(tweetID)-\(index)-\(kind.rawValue)",
            index: index,
            kind: kind,
            sourceURL: sourceURL,
            thumbnailURL: thumbURL,
            width: raw.width,
            height: raw.height,
            duration: raw.duration,
            altText: raw.altText
        )
    }

    // MARK: - X Syndication Fallback Resolver

    public static func syndicationToken(for tweetID: String) -> String {
        guard let numericID = Double(tweetID) else { return "0" }
        let value = (numericID / 1e15) * Double.pi
        let base36 = formatBase36(value)
        return base36.replacingOccurrences(of: #"(0+|\.)"#, with: "", options: .regularExpression)
    }

    private static func formatBase36(_ value: Double) -> String {
        let digits = Array("0123456789abcdefghijklmnopqrstuvwxyz")
        guard value.isFinite, value >= 0 else { return "0" }

        let intPart = UInt64(value)
        var fracPart = value - Double(intPart)

        var intChars: [Character] = []
        var n = intPart
        if n == 0 {
            intChars.append("0")
        } else {
            while n > 0 {
                intChars.append(digits[Int(n % 36)])
                n /= 36
            }
            intChars.reverse()
        }

        var result = String(intChars)
        if fracPart > 0 {
            result.append(".")
            for _ in 0..<11 {
                fracPart *= 36
                let digit = Int(fracPart)
                result.append(digits[min(max(digit, 0), 35)])
                fracPart -= Double(digit)
                if fracPart <= 1e-12 { break }
            }
        }
        return result
    }

    private func resolveViaSyndication(reference: ParsedTweetReference) async throws -> ResolvedTweet {
        let token = Self.syndicationToken(for: reference.tweetID)
        var components = URLComponents(string: "https://cdn.syndication.twimg.com/tweet-result")!
        components.queryItems = [
            URLQueryItem(name: "id", value: reference.tweetID),
            URLQueryItem(name: "lang", value: "en"),
            URLQueryItem(name: "token", value: token)
        ]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 20
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await performRequest(request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw TweetResolverError.apiError(statusCode: http.statusCode, message: "Syndication 接口拒绝或推文受限")
        }

        let payload: SyndicationTweet
        do {
            payload = try JSONDecoder().decode(SyndicationTweet.self, from: data)
        } catch {
            throw TweetResolverError.decodingFailure("Syndication 数据解析失败：\(error.localizedDescription)")
        }

        return try Self.mapSyndicationTweet(payload, fallbackReference: reference)
    }

    public static func mapSyndicationTweet(
        _ tweet: SyndicationTweet,
        fallbackReference: ParsedTweetReference
    ) throws -> ResolvedTweet {
        let tweetID = tweet.idStr ?? fallbackReference.tweetID
        var mediaItems = extractSyndicationMedia(from: tweet.mediaDetails, tweetID: tweetID)
        var isFromQuote = false

        if mediaItems.isEmpty, let quoted = tweet.quotedTweet {
            mediaItems = extractSyndicationMedia(from: quoted.mediaDetails, tweetID: quoted.idStr ?? tweetID)
            isFromQuote = !mediaItems.isEmpty
        }

        guard !mediaItems.isEmpty else {
            throw TweetResolverError.noMediaFound
        }

        let screenName = tweet.user?.screenName ?? fallbackReference.username ?? "i"
        let displayName = tweet.user?.name ?? screenName
        let avatarURL = tweet.user?.profileImageURLHttps.flatMap(URL.init(string:))

        return ResolvedTweet(
            id: tweetID,
            canonicalURL: fallbackReference.canonicalURL,
            text: tweet.text ?? "",
            author: TweetAuthor(name: displayName, screenName: screenName, avatarURL: avatarURL),
            createdAt: nil,
            media: mediaItems,
            resolverSource: .syndication,
            isFromQuotedTweet: isFromQuote
        )
    }

    private static func extractSyndicationMedia(from details: [SyndicationMediaDetail]?, tweetID: String) -> [TweetMediaItem] {
        guard let details else { return [] }
        var items: [TweetMediaItem] = []

        for (idx, detail) in details.enumerated() {
            let lowerType = detail.type?.lowercased() ?? "photo"
            let kind: TweetMediaKind
            switch lowerType {
            case "animated_gif", "gif":
                kind = .animatedGIF
            case "video":
                kind = .video
            default:
                kind = .photo
            }

            let sourceURL: URL?
            let thumbURL = detail.mediaURLHttps.flatMap(URL.init(string:))

            switch kind {
            case .photo:
                sourceURL = thumbURL.map(TweetURLParser.upgradedOriginalPhotoURL)
            case .animatedGIF, .video:
                sourceURL = (detail.videoInfo?.variants ?? [])
                    .filter { ($0.contentType ?? "").lowercased().contains("mp4") }
                    .sorted { ($0.bitrate ?? 0) > ($1.bitrate ?? 0) }
                    .compactMap { $0.url.flatMap(URL.init(string:)) }
                    .first
            }

            guard let url = sourceURL else { continue }
            let durationSec = detail.videoInfo?.durationMillis.map { Double($0) / 1000.0 }

            items.append(
                TweetMediaItem(
                    id: "\(tweetID)-\(idx)-\(kind.rawValue)",
                    index: idx,
                    kind: kind,
                    sourceURL: url,
                    thumbnailURL: thumbURL,
                    width: detail.originalInfo?.width,
                    height: detail.originalInfo?.height,
                    duration: durationSec,
                    altText: detail.extAltText
                )
            )
        }
        return items
    }

    private func performRequest(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await fetcher.data(for: request)
        } catch {
            throw TweetResolverError.networkFailure(error.localizedDescription)
        }
    }
}

// MARK: - Decodable Wire Models (FxEmbed & Syndication)

public struct FxEmbedAPIResponse: Decodable, Sendable {
    public let code: Int?
    public let message: String?
    public let tweet: FxEmbedTweet?
}

public final class FxEmbedTweet: Decodable, Sendable {
    public let id: String?
    public let url: String?
    public let text: String?
    public let author: FxEmbedAuthor?
    public let createdTimestamp: Int64?
    public let media: FxEmbedMediaContainer?
    public let quote: FxEmbedTweet?

    private enum CodingKeys: String, CodingKey {
        case id, url, text, author, media, quote
        case createdTimestamp = "created_timestamp"
    }
}

public struct FxEmbedAuthor: Decodable, Sendable {
    public let name: String?
    public let screenName: String?
    public let avatarURL: String?

    private enum CodingKeys: String, CodingKey {
        case name
        case screenName = "screen_name"
        case avatarURL = "avatar_url"
    }
}

public struct FxEmbedMediaContainer: Decodable, Sendable {
    public let all: [FxEmbedMediaItem]?
    public let photos: [FxEmbedMediaItem]?
    public let videos: [FxEmbedMediaItem]?
}

public struct FxEmbedMediaVariant: Decodable, Sendable {
    public let contentType: String?
    public let bitrate: Int?
    public let url: String?

    private enum CodingKeys: String, CodingKey {
        case bitrate, url
        case contentType = "content_type"
    }
}

public struct FxEmbedMediaItem: Decodable, Sendable {
    public let type: String?
    public let url: String?
    public let thumbnailURL: String?
    public let format: String?
    public let width: Int?
    public let height: Int?
    public let duration: Double?
    public let altText: String?
    public let variants: [FxEmbedMediaVariant]?

    private enum CodingKeys: String, CodingKey {
        case type, url, format, width, height, duration, altText, variants
        case thumbnailURL = "thumbnail_url"
    }
}

public final class SyndicationTweet: Decodable, Sendable {
    public let idStr: String?
    public let text: String?
    public let user: SyndicationUser?
    public let mediaDetails: [SyndicationMediaDetail]?
    public let quotedTweet: SyndicationTweet?

    private enum CodingKeys: String, CodingKey {
        case text, user, mediaDetails
        case idStr = "id_str"
        case quotedTweet = "quoted_tweet"
    }
}

public struct SyndicationUser: Decodable, Sendable {
    public let name: String?
    public let screenName: String?
    public let profileImageURLHttps: String?

    private enum CodingKeys: String, CodingKey {
        case name
        case screenName = "screen_name"
        case profileImageURLHttps = "profile_image_url_https"
    }
}

public struct SyndicationMediaDetail: Decodable, Sendable {
    public let type: String?
    public let mediaURLHttps: String?
    public let extAltText: String?
    public let originalInfo: SyndicationOriginalInfo?
    public let videoInfo: SyndicationVideoInfo?

    private enum CodingKeys: String, CodingKey {
        case type
        case mediaURLHttps = "media_url_https"
        case extAltText = "ext_alt_text"
        case originalInfo = "original_info"
        case videoInfo = "video_info"
    }
}

public struct SyndicationOriginalInfo: Decodable, Sendable {
    public let width: Int?
    public let height: Int?
}

public struct SyndicationVideoInfo: Decodable, Sendable {
    public let durationMillis: Int?
    public let variants: [FxEmbedMediaVariant]?

    private enum CodingKeys: String, CodingKey {
        case variants
        case durationMillis = "duration_millis"
    }
}
