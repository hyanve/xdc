import Foundation
import Combine

@MainActor
public final class HistoryStore: ObservableObject {
    public static let shared = HistoryStore()

    @Published public private(set) var records: [HistoryRecord] = []
    @Published public private(set) var totalCacheBytes: Int64 = 0

    public let rootDirectory: URL
    private let filesDirectory: URL
    private let indexFileURL: URL
    private let fileManager: FileManager

    public init(rootDirectory: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        let baseDir = rootDirectory ?? SharedContainer.containerDirectory(fileManager: fileManager)
        self.rootDirectory = baseDir
        self.filesDirectory = baseDir.appendingPathComponent("Files", isDirectory: true)
        self.indexFileURL = baseDir.appendingPathComponent("history.json", isDirectory: false)
        ensureDirectories()
        reload()
    }

    private func ensureDirectories() {
        try? fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: filesDirectory, withIntermediateDirectories: true)
    }

    public func fileURL(for record: HistoryRecord) -> URL {
        filesDirectory.appendingPathComponent(record.relativeFilePath)
    }

    public func thumbnailURL(for record: HistoryRecord) -> URL? {
        guard let rel = record.relativeThumbnailPath else { return nil }
        return filesDirectory.appendingPathComponent(rel)
    }

    public func reload() {
        ensureDirectories()
        guard fileManager.fileExists(atPath: indexFileURL.path),
              let data = try? Data(contentsOf: indexFileURL) else {
            records = []
            recalculateStorageSize()
            return
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([HistoryRecord].self, from: data) {
            // Keep only records whose underlying media file still exists on disk
            let existing = decoded.filter { fileManager.fileExists(atPath: fileURL(for: $0).path) }
            records = existing.sorted { $0.createdAt > $1.createdAt }
            if existing.count != decoded.count {
                persistIndex()
            }
        } else {
            records = []
        }
        recalculateStorageSize()
    }

    /// Saves a converted or downloaded media artifact into persistent storage and records it in history.
    @discardableResult
    public func saveAsset(
        tweet: ResolvedTweet,
        media: TweetMediaItem,
        assetKind: HistoryAssetKind,
        sourceFileURL: URL? = nil,
        data: Data? = nil,
        fileExtension: String,
        thumbnailData: Data? = nil,
        pixelWidth: Int? = nil,
        pixelHeight: Int? = nil,
        durationSeconds: Double? = nil,
        frameCount: Int? = nil
    ) throws -> HistoryRecord {
        ensureDirectories()

        let recordID = UUID()
        let folderName = recordID.uuidString
        let recordFolder = filesDirectory.appendingPathComponent(folderName, isDirectory: true)
        try fileManager.createDirectory(at: recordFolder, withIntermediateDirectories: true)

        let safeExt = fileExtension.replacingOccurrences(of: ".", with: "").lowercased()
        let fileName = "xdc_\(tweet.id)_\(media.index).\(safeExt)"
        let relativePath = "\(folderName)/\(fileName)"
        let destinationURL = filesDirectory.appendingPathComponent(relativePath)

        if let data {
            try data.write(to: destinationURL, options: .atomic)
        } else if let sourceFileURL {
            if fileManager.fileExists(atPath: destinationURL.path) {
                try fileManager.removeItem(at: destinationURL)
            }
            try fileManager.copyItem(at: sourceFileURL, to: destinationURL)
        } else {
            throw NSError(domain: "XDC.HistoryStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "缺少媒体数据或源文件"])
        }

        var relativeThumbPath: String?
        if let thumbnailData {
            let thumbRel = "\(folderName)/thumb.jpg"
            let thumbDest = filesDirectory.appendingPathComponent(thumbRel)
            try? thumbnailData.write(to: thumbDest, options: .atomic)
            relativeThumbPath = thumbRel
        }

        let attrs = try fileManager.attributesOfItem(atPath: destinationURL.path)
        let fileSize = (attrs[.size] as? Int64) ?? Int64(data?.count ?? 0)

        let record = HistoryRecord(
            id: recordID,
            tweetID: tweet.id,
            mediaIndex: media.index,
            tweetURL: tweet.canonicalURL,
            authorName: tweet.author.name,
            authorScreenName: tweet.author.screenName,
            tweetText: tweet.text,
            originalMediaKind: media.kind,
            assetKind: assetKind,
            relativeFilePath: relativePath,
            relativeThumbnailPath: relativeThumbPath,
            fileSizeBytes: fileSize,
            pixelWidth: pixelWidth ?? media.width,
            pixelHeight: pixelHeight ?? media.height,
            durationSeconds: durationSeconds ?? media.duration,
            frameCount: frameCount,
            createdAt: Date()
        )

        // Deduplicate older record with same tweetID + mediaIndex + assetKind
        let duplicates = records.filter { $0.dedupKey == record.dedupKey }
        for dup in duplicates {
            removeFolder(for: dup)
        }
        var updated = records.filter { $0.dedupKey != record.dedupKey }
        updated.insert(record, at: 0)
        records = updated

        persistIndex()
        recalculateStorageSize()
        return record
    }

    public func existingRecord(tweetID: String, mediaIndex: Int, assetKind: HistoryAssetKind) -> HistoryRecord? {
        let key = "\(tweetID)#\(mediaIndex)#\(assetKind.rawValue)"
        guard let record = records.first(where: { $0.dedupKey == key }),
              fileManager.fileExists(atPath: fileURL(for: record).path) else {
            return nil
        }
        return record
    }

    public func delete(_ record: HistoryRecord) {
        removeFolder(for: record)
        records.removeAll { $0.id == record.id }
        persistIndex()
        recalculateStorageSize()
    }

    public func delete(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let targets = records.filter { ids.contains($0.id) }
        guard !targets.isEmpty else { return }
        for record in targets {
            removeFolder(for: record)
        }
        records.removeAll { ids.contains($0.id) }
        persistIndex()
        recalculateStorageSize()
    }

    public func clearAll() {
        for record in records {
            removeFolder(for: record)
        }
        records = []
        if fileManager.fileExists(atPath: filesDirectory.path) {
            try? fileManager.removeItem(at: filesDirectory)
        }
        ensureDirectories()
        persistIndex()
        recalculateStorageSize()
    }

    public var formattedTotalCacheSize: String {
        ByteCountFormatter.string(fromByteCount: totalCacheBytes, countStyle: .file)
    }

    private func removeFolder(for record: HistoryRecord) {
        let folderURL = filesDirectory.appendingPathComponent(record.id.uuidString, isDirectory: true)
        if fileManager.fileExists(atPath: folderURL.path) {
            try? fileManager.removeItem(at: folderURL)
        } else {
            let file = fileURL(for: record)
            try? fileManager.removeItem(at: file)
        }
    }

    private func persistIndex() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(records) {
            try? data.write(to: indexFileURL, options: .atomic)
        }
    }

    private func recalculateStorageSize() {
        var total: Int64 = 0
        if let enumerator = fileManager.enumerator(
            at: filesDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let url as URL in enumerator {
                if let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                   values.isRegularFile == true {
                    total += Int64(values.fileSize ?? 0)
                }
            }
        }
        totalCacheBytes = total
    }
}
