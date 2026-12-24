import Foundation

public enum TweetMediaKind: String, Codable, Sendable, Hashable, CaseIterable {
    case animatedGIF = "gif"
    case video = "video"
    case photo = "photo"

    public var displayName: String {
        switch self {
        case .animatedGIF: return "GIF 动图"
        case .video: return "视频"
        case .photo: return "图片"
        }
    }
}

public struct TweetMediaVariant: Codable, Sendable, Hashable {
    public let url: URL
    public let contentType: String
    public let bitrate: Int?

    public init(url: URL, contentType: String, bitrate: Int? = nil) {
        self.url = url
        self.contentType = contentType
        self.bitrate = bitrate
    }
}

public struct TweetMediaItem: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let index: Int
    public let kind: TweetMediaKind
    public let sourceURL: URL
    public let thumbnailURL: URL?
    public let width: Int?
    public let height: Int?
    public let duration: Double?
    public let altText: String?

    public init(
        id: String,
        index: Int,
        kind: TweetMediaKind,
        sourceURL: URL,
        thumbnailURL: URL? = nil,
        width: Int? = nil,
        height: Int? = nil,
        duration: Double? = nil,
        altText: String? = nil
    ) {
        self.id = id
        self.index = index
        self.kind = kind
        self.sourceURL = sourceURL
        self.thumbnailURL = thumbnailURL
        self.width = width
        self.height = height
        self.duration = duration
        self.altText = altText
    }

    public var aspectRatio: Double? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return Double(width) / Double(height)
    }
}

public struct TweetAuthor: Codable, Sendable, Hashable {
    public let name: String
    public let screenName: String
    public let avatarURL: URL?

    public init(name: String, screenName: String, avatarURL: URL? = nil) {
        self.name = name
        self.screenName = screenName
        self.avatarURL = avatarURL
    }
}

public enum ResolverSource: String, Codable, Sendable, Hashable {
    case fxEmbed = "FxEmbed"
    case syndication = "X Syndication"
}

public struct ResolvedTweet: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let canonicalURL: URL
    public let text: String
    public let author: TweetAuthor
    public let createdAt: Date?
    public let media: [TweetMediaItem]
    public let resolverSource: ResolverSource
    public let isFromQuotedTweet: Bool

    public init(
        id: String,
        canonicalURL: URL,
        text: String,
        author: TweetAuthor,
        createdAt: Date? = nil,
        media: [TweetMediaItem],
        resolverSource: ResolverSource,
        isFromQuotedTweet: Bool = false
    ) {
        self.id = id
        self.canonicalURL = canonicalURL
        self.text = text
        self.author = author
        self.createdAt = createdAt
        self.media = media
        self.resolverSource = resolverSource
        self.isFromQuotedTweet = isFromQuotedTweet
    }
}

public enum HistoryAssetKind: String, Codable, Sendable, Hashable, CaseIterable {
    case gif
    case video
    case photo

    public var displayName: String {
        switch self {
        case .gif: return "GIF 表情"
        case .video: return "视频"
        case .photo: return "原图"
        }
    }
}

public struct HistoryRecord: Codable, Sendable, Hashable, Identifiable {
    public let id: UUID
    public let tweetID: String
    public let mediaIndex: Int
    public let tweetURL: URL
    public let authorName: String
    public let authorScreenName: String
    public let tweetText: String
    public let originalMediaKind: TweetMediaKind
    public let assetKind: HistoryAssetKind
    /// Relative path inside HistoryStore files root, e.g. "<uuid>/sticker.gif"
    public let relativeFilePath: String
    /// Optional relative path to a static preview image (used for videos or quick thumbnails)
    public let relativeThumbnailPath: String?
    public let fileSizeBytes: Int64
    public let pixelWidth: Int?
    public let pixelHeight: Int?
    public let durationSeconds: Double?
    public let frameCount: Int?
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        tweetID: String,
        mediaIndex: Int,
        tweetURL: URL,
        authorName: String,
        authorScreenName: String,
        tweetText: String,
        originalMediaKind: TweetMediaKind,
        assetKind: HistoryAssetKind,
        relativeFilePath: String,
        relativeThumbnailPath: String? = nil,
        fileSizeBytes: Int64,
        pixelWidth: Int? = nil,
        pixelHeight: Int? = nil,
        durationSeconds: Double? = nil,
        frameCount: Int? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.tweetID = tweetID
        self.mediaIndex = mediaIndex
        self.tweetURL = tweetURL
        self.authorName = authorName
        self.authorScreenName = authorScreenName
        self.tweetText = tweetText
        self.originalMediaKind = originalMediaKind
        self.assetKind = assetKind
        self.relativeFilePath = relativeFilePath
        self.relativeThumbnailPath = relativeThumbnailPath
        self.fileSizeBytes = fileSizeBytes
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.durationSeconds = durationSeconds
        self.frameCount = frameCount
        self.createdAt = createdAt
    }

    public var dedupKey: String {
        "\(tweetID)#\(mediaIndex)#\(assetKind.rawValue)"
    }

    public var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }

    public var dimensionsDescription: String? {
        guard let pixelWidth, let pixelHeight, pixelWidth > 0, pixelHeight > 0 else { return nil }
        return "\(pixelWidth)×\(pixelHeight)"
    }
}
