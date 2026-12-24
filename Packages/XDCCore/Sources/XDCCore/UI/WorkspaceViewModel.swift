import Foundation
import Combine
import SwiftUI

public enum MediaTaskState: Equatable, Sendable {
    case idle
    case working(progress: Double, stage: String)
    case ready(HistoryRecord)
    case failed(String)

    public var isWorking: Bool {
        if case .working = self { return true }
        return false
    }

    public var readyRecord: HistoryRecord? {
        if case .ready(let rec) = self { return rec }
        return nil
    }
}

@MainActor
public final class WorkspaceViewModel: ObservableObject {
    @Published public var inputText: String = ""
    @Published public var isResolving: Bool = false
    @Published public var resolvedTweet: ResolvedTweet?
    @Published public var errorMessage: String?
    @Published public var toastMessage: String?

    /// Primary processed record per `TweetMediaItem.id` (e.g. GIF for animatedGIF, MP4 for video, photo for photo).
    @Published public var mediaStates: [String: MediaTaskState] = [:]
    /// Secondary converted GIF state for standard `.video` items when user requests "转成微信 GIF 表情".
    @Published public var videoToGIFStates: [String: MediaTaskState] = [:]
    /// Cached local MP4 temp/history URLs so re-converting with a different FPS doesn't re-download.
    private var localVideoURLs: [String: URL] = [:]
    private var ownedTempVideoURLs: [URL] = []

    /// Detected clipboard URL hint (used by MenuBar / Main Window quick banner).
    @Published public var detectedClipboardURL: String?

    public let settings: SettingsStore
    public let history: HistoryStore
    public let isAppExtension: Bool

    private let resolver: TweetResolver
    private let downloader: MediaDownloader
    private let gifConverter: GIFConverter
    private var toastDismissTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    public init(
        settings: SettingsStore = .shared,
        history: HistoryStore = .shared,
        resolver: TweetResolver = TweetResolver(),
        downloader: MediaDownloader = MediaDownloader(),
        gifConverter: GIFConverter = GIFConverter(),
        isAppExtension: Bool = false
    ) {
        self.settings = settings
        self.history = history
        self.resolver = resolver
        self.downloader = downloader
        self.gifConverter = gifConverter
        self.isAppExtension = isAppExtension

        history.$records
            .dropFirst()
            .sink { [weak self] currentRecords in
                self?.syncMediaStates(with: currentRecords)
            }
            .store(in: &cancellables)
    }

    public func refreshSharedState() {
        settings.reloadFromStorage()
        history.reload()
        syncMediaStates(with: history.records)
        refreshClipboardHint()
    }

    private func syncMediaStates(with currentRecords: [HistoryRecord]) {
        guard !mediaStates.isEmpty || !videoToGIFStates.isEmpty else { return }

        let validIDs = Set(currentRecords.map(\.id))
        var invalidatedAny = false

        for (itemID, state) in mediaStates {
            if case .ready(let record) = state, !validIDs.contains(record.id) {
                mediaStates[itemID] = .idle
                if localVideoURLs[itemID] == history.fileURL(for: record) {
                    localVideoURLs.removeValue(forKey: itemID)
                }
                invalidatedAny = true
            }
        }

        for (itemID, state) in videoToGIFStates {
            if case .ready(let record) = state, !validIDs.contains(record.id) {
                videoToGIFStates[itemID] = .idle
                invalidatedAny = true
            }
        }

        if invalidatedAny {
            let hasActiveMedia = mediaStates.values.contains { $0.readyRecord != nil || $0.isWorking }
                || videoToGIFStates.values.contains { $0.readyRecord != nil || $0.isWorking }
            if !hasActiveMedia {
                resolvedTweet = nil
                mediaStates = [:]
                videoToGIFStates = [:]
                cleanupOwnedTempVideos()
                localVideoURLs = [:]
            }
        }
    }

    public func refreshClipboardHint() {
        guard let clip = WeChatStickerBridge.readClipboardString(),
              TweetURLParser.containsTweetURL(clip) else {
            detectedClipboardURL = nil
            return
        }
        let cleaned = clip.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned != inputText.trimmingCharacters(in: .whitespacesAndNewlines) {
            detectedClipboardURL = cleaned
        } else {
            detectedClipboardURL = nil
        }
    }

    public func pasteAndResolve() async {
        guard let clip = WeChatStickerBridge.readClipboardString(),
              !clip.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showToast("剪贴板里没有内容")
            return
        }
        inputText = clip.trimmingCharacters(in: .whitespacesAndNewlines)
        detectedClipboardURL = nil
        await resolveCurrentInput()
    }

    public func resolve(rawInput: String) async {
        inputText = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        detectedClipboardURL = nil
        await resolveCurrentInput()
    }

    public func resolveCurrentInput() async {
        let query = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            errorMessage = "请先粘贴一条 X (Twitter) 推文链接"
            return
        }

        isResolving = true
        errorMessage = nil
        resolvedTweet = nil
        mediaStates = [:]
        videoToGIFStates = [:]
        cleanupOwnedTempVideos()
        localVideoURLs = [:]

        let snapshot = settings.snapshot
        do {
            let tweet = try await resolver.resolve(input: query, settings: snapshot)
            resolvedTweet = tweet
            isResolving = false

            // Hydrate existing history hits and auto-process X animated GIFs
            for item in tweet.media {
                let primaryAssetKind: HistoryAssetKind
                switch item.kind {
                case .animatedGIF: primaryAssetKind = .gif
                case .video: primaryAssetKind = .video
                case .photo: primaryAssetKind = .photo
                }

                if let cached = history.existingRecord(tweetID: tweet.id, mediaIndex: item.index, assetKind: primaryAssetKind) {
                    mediaStates[item.id] = .ready(cached)
                    if primaryAssetKind == .video {
                        localVideoURLs[item.id] = history.fileURL(for: cached)
                    }
                } else {
                    mediaStates[item.id] = .idle
                }

                if item.kind == .video,
                   let cachedGIF = history.existingRecord(tweetID: tweet.id, mediaIndex: item.index, assetKind: .gif) {
                    videoToGIFStates[item.id] = .ready(cachedGIF)
                }
            }

            // Auto-convert X native pseudo-GIFs right away when enabled
            if snapshot.autoConvertTwitterGIF {
                for item in tweet.media where item.kind == .animatedGIF {
                    if mediaStates[item.id]?.readyRecord == nil {
                        await processPrimaryMedia(item, in: tweet)
                    }
                }
            }
        } catch {
            isResolving = false
            errorMessage = error.localizedDescription
        }
    }

    /// Downloads (and for `.animatedGIF`, converts to WeChat-ready `.gif`) a media item and saves it to HistoryStore.
    public func processPrimaryMedia(_ item: TweetMediaItem, in tweet: ResolvedTweet) async {
        if case .working = mediaStates[item.id] { return }

        switch item.kind {
        case .animatedGIF:
            await downloadAndConvertToGIF(item: item, tweet: tweet, timeRange: nil, isSecondaryVideoConversion: false)
        case .video:
            await downloadVideo(item: item, tweet: tweet)
        case .photo:
            await downloadPhoto(item: item, tweet: tweet)
        }
    }

    /// Downloads all photos in the current tweet in sequence.
    public func downloadAllPhotos() async {
        guard let tweet = resolvedTweet else { return }
        let photos = tweet.media.filter { $0.kind == .photo }
        for photo in photos {
            if mediaStates[photo.id]?.readyRecord == nil {
                await downloadPhoto(item: photo, tweet: tweet)
            }
        }
        showToast("已完成 \(photos.count) 张无损原图下载并存入历史")
    }

    /// Converts a standard `.video` item (optionally trimmed to `timeRange`) into a WeChat-ready `.gif`.
    public func convertVideoItemToGIF(
        _ item: TweetMediaItem,
        in tweet: ResolvedTweet,
        timeRange: ClosedRange<Double>? = nil,
        frameRateOverride: GIFFrameRatePreset? = nil
    ) async {
        if case .working = videoToGIFStates[item.id] { return }
        await downloadAndConvertToGIF(
            item: item,
            tweet: tweet,
            timeRange: timeRange,
            frameRateOverride: frameRateOverride,
            isSecondaryVideoConversion: true
        )
    }

    /// Re-converts an animated GIF or video item with a newly selected FPS preset using cached local MP4 when available.
    public func reconvertGIFWithFPS(
        _ item: TweetMediaItem,
        in tweet: ResolvedTweet,
        frameRatePreset: GIFFrameRatePreset,
        timeRange: ClosedRange<Double>? = nil,
        isSecondaryVideoConversion: Bool = false
    ) async {
        if isSecondaryVideoConversion {
            if case .working = videoToGIFStates[item.id] { return }
        } else {
            if case .working = mediaStates[item.id] { return }
        }
        await downloadAndConvertToGIF(
            item: item,
            tweet: tweet,
            timeRange: timeRange,
            frameRateOverride: frameRatePreset,
            isSecondaryVideoConversion: isSecondaryVideoConversion
        )
    }

    private func downloadPhoto(item: TweetMediaItem, tweet: ResolvedTweet) async {
        mediaStates[item.id] = .working(progress: 0.1, stage: "正在下载无损原图…")
        do {
            let ext = inferPhotoExtension(from: item.sourceURL)
            let tempURL = try await downloader.downloadToTemporaryFile(from: item.sourceURL, preferredExtension: ext) { [weak self] progress in
                Task { @MainActor in
                    self?.mediaStates[item.id] = .working(progress: max(0.1, progress), stage: "正在下载无损原图…")
                }
            }
            defer { try? FileManager.default.removeItem(at: tempURL) }

            let record = try history.saveAsset(
                tweet: tweet,
                media: item,
                assetKind: .photo,
                sourceFileURL: tempURL,
                fileExtension: ext,
                pixelWidth: item.width,
                pixelHeight: item.height
            )
            mediaStates[item.id] = .ready(record)
        } catch {
            mediaStates[item.id] = .failed(error.localizedDescription)
        }
    }

    private func downloadVideo(item: TweetMediaItem, tweet: ResolvedTweet) async {
        mediaStates[item.id] = .working(progress: 0.05, stage: "正在下载高清 MP4…")
        do {
            let tempURL = try await downloader.downloadToTemporaryFile(from: item.sourceURL, preferredExtension: "mp4") { [weak self] progress in
                Task { @MainActor in
                    self?.mediaStates[item.id] = .working(progress: max(0.05, progress * 0.9), stage: "正在下载高清 MP4…")
                }
            }
            defer { try? FileManager.default.removeItem(at: tempURL) }

            mediaStates[item.id] = .working(progress: 0.95, stage: "生成封面并归档…")
            let thumbData = await gifConverter.generateVideoThumbnailJPEG(videoURL: tempURL)
            let meta = try? await gifConverter.inspectVideo(url: tempURL)

            let record = try history.saveAsset(
                tweet: tweet,
                media: item,
                assetKind: .video,
                sourceFileURL: tempURL,
                fileExtension: "mp4",
                thumbnailData: thumbData,
                pixelWidth: meta?.width ?? item.width,
                pixelHeight: meta?.height ?? item.height,
                durationSeconds: meta?.duration ?? item.duration
            )
            localVideoURLs[item.id] = history.fileURL(for: record)
            mediaStates[item.id] = .ready(record)
            showToast("高清视频已保存到历史记录")
        } catch {
            mediaStates[item.id] = .failed(error.localizedDescription)
        }
    }

    private func downloadAndConvertToGIF(
        item: TweetMediaItem,
        tweet: ResolvedTweet,
        timeRange: ClosedRange<Double>?,
        frameRateOverride: GIFFrameRatePreset? = nil,
        isSecondaryVideoConversion: Bool
    ) async {
        let updateState: @MainActor (MediaTaskState) -> Void = { [weak self] state in
            if isSecondaryVideoConversion {
                self?.videoToGIFStates[item.id] = state
            } else {
                self?.mediaStates[item.id] = state
            }
        }

        updateState(.working(progress: 0.05, stage: "正在拉取 MP4 源文件…"))

        do {
            let sourceVideoURL: URL
            if let existingLocal = localVideoURLs[item.id],
               FileManager.default.fileExists(atPath: existingLocal.path) {
                sourceVideoURL = existingLocal
            } else {
                let downloaded = try await downloader.downloadToTemporaryFile(from: item.sourceURL, preferredExtension: "mp4") { progress in
                    Task { @MainActor in
                        updateState(.working(progress: 0.05 + progress * 0.35, stage: "正在拉取 MP4 源文件…"))
                    }
                }
                ownedTempVideoURLs.append(downloaded)
                localVideoURLs[item.id] = downloaded
                sourceVideoURL = downloaded
            }

            let preset = settings.wechatSizePreset
            let effectiveFPS = frameRateOverride ?? settings.gifFrameRatePreset
            let options = GIFConversionOptions.forPreset(
                preset,
                frameRatePreset: effectiveFPS,
                timeRange: timeRange,
                maxDurationSeconds: item.kind == .animatedGIF ? 20.0 : 12.0
            )

            let result = try await gifConverter.convertVideoToGIF(videoURL: sourceVideoURL, options: options) { progress, stage in
                Task { @MainActor in
                    updateState(.working(progress: 0.4 + progress * 0.55, stage: stage))
                }
            }

            let record = try history.saveAsset(
                tweet: tweet,
                media: item,
                assetKind: .gif,
                data: result.data,
                fileExtension: "gif",
                pixelWidth: result.pixelWidth,
                pixelHeight: result.pixelHeight,
                durationSeconds: result.durationSeconds,
                frameCount: result.frameCount
            )
            updateState(.ready(record))
            if frameRateOverride != nil {
                showToast(String(format: "已按 %.0f fps 重转完成 (%@)", result.fps, record.formattedFileSize))
            }
        } catch {
            updateState(.failed(error.localizedDescription))
        }
    }

    private func cleanupOwnedTempVideos() {
        for url in ownedTempVideoURLs {
            try? FileManager.default.removeItem(at: url)
        }
        ownedTempVideoURLs.removeAll()
    }

    // MARK: - Actions (Export / Save)

    public func exportRecord(_ record: HistoryRecord) async {
        let url = history.fileURL(for: record)
        do {
            let msg = try await WeChatStickerBridge.exportMedia(fileURL: url, kind: record.assetKind)
            showToast(msg)
        } catch {
            showToast(error.localizedDescription)
        }
    }

    public func makeExportDocument(for record: HistoryRecord) -> (document: ExportableMediaDocument, filename: String)? {
        let url = history.fileURL(for: record)
        guard FileManager.default.fileExists(atPath: url.path) else {
            showToast(PlatformActionError.fileMissing.localizedDescription)
            return nil
        }
        return (ExportableMediaDocument(fileURL: url, kind: record.assetKind), url.lastPathComponent)
    }

    public func showToast(_ message: String) {
        toastDismissTask?.cancel()
        toastMessage = message
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.2))
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }

    private func inferPhotoExtension(from url: URL) -> String {
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let fmt = components.queryItems?.first(where: { $0.name == "format" })?.value?.lowercased(),
           ["jpg", "jpeg", "png", "webp"].contains(fmt) {
            return fmt == "jpeg" ? "jpg" : fmt
        }
        let ext = url.pathExtension.lowercased()
        if ["jpg", "jpeg", "png", "webp"].contains(ext) {
            return ext == "jpeg" ? "jpg" : ext
        }
        return "jpg"
    }
}
