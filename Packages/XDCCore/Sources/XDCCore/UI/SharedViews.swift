import AVKit
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
#endif

// MARK: - Brand Colors

public enum XDCTheme {
    public static let wechatGreen = Color(red: 0.03, green: 0.76, blue: 0.38)
    public static let xBlue = Color(red: 0.11, green: 0.61, blue: 0.94)
}

// MARK: - Toast Overlay

public struct ToastBannerView: View {
    public let message: String?

    public init(message: String?) {
        self.message = message
    }

    public var body: some View {
        if let message {
            Text(message)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.black.opacity(0.84), in: Capsule())
                .shadow(color: .black.opacity(0.2), radius: 8, y: 4)
                .padding(.bottom, 14)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

// MARK: - Tweet Header Card

public struct ResolvedTweetHeaderView: View {
    public let tweet: ResolvedTweet

    public init(tweet: ResolvedTweet) {
        self.tweet = tweet
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(tweet.author.name)
                        .font(.headline)
                        .lineLimit(1)
                    Text("@\(tweet.author.screenName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HStack(spacing: 6) {
                    if tweet.isFromQuotedTweet {
                        Label("引用推文媒体", systemImage: "quote.bubble")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.orange.opacity(0.15), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                    Text(tweet.resolverSource.rawValue)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                        .foregroundStyle(.secondary)
                }
            }

            if !tweet.text.isEmpty {
                Text(tweet.text)
                    .font(.subheadline)
                    .foregroundStyle(.primary.opacity(0.9))
                    .lineLimit(3)
                    .textSelection(.enabled)
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Media Item Action Card

public struct MediaItemCardView: View {
    public let tweet: ResolvedTweet
    public let item: TweetMediaItem
    @ObservedObject public var viewModel: WorkspaceViewModel
    public var compact: Bool

    @State private var trimStart: Double = 0
    @State private var trimLength: Double = 6
    @State private var showVideoTrimControls: Bool = false
    @State private var previewingRecord: HistoryRecord?
    #if os(iOS)
    @State private var exportDocument: ExportableMediaDocument?
    @State private var exportFilename: String = ""
    @State private var isExportingFile: Bool = false
    #endif

    public init(
        tweet: ResolvedTweet,
        item: TweetMediaItem,
        viewModel: WorkspaceViewModel,
        compact: Bool = false
    ) {
        self.tweet = tweet
        self.item = item
        self.viewModel = viewModel
        self.compact = compact
    }

    private var primaryState: MediaTaskState {
        viewModel.mediaStates[item.id] ?? .idle
    }

    private var videoGIFState: MediaTaskState {
        viewModel.videoToGIFStates[item.id] ?? .idle
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(item.kind.displayName, systemImage: iconName(for: item.kind))
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(badgeColor(for: item.kind).opacity(0.16), in: Capsule())
                    .foregroundStyle(badgeColor(for: item.kind))

                if let dims = dimensionTag {
                    Text(dims)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if let dur = item.duration, dur > 0 {
                    Text(String(format: "%.1fs", dur))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let record = primaryState.readyRecord {
                    Text(record.formattedFileSize)
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }

            previewRegion
                .frame(maxWidth: .infinity)
                .frame(height: compact ? 150 : 210)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contentShape(Rectangle())
                .onTapGesture {
                    if let ready = activeGIFRecord ?? primaryState.readyRecord {
                        previewingRecord = ready
                    }
                }

            actionSection

            if item.kind == .video {
                videoToGIFSection
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
        .sheet(item: $previewingRecord) { record in
            HistoryDetailPreviewSheet(record: record, history: viewModel.history, viewModel: viewModel)
        }
        #if os(iOS)
        .fileExporter(
            isPresented: $isExportingFile,
            document: exportDocument,
            contentType: exportDocument?.contentType ?? .data,
            defaultFilename: exportFilename
        ) { result in
            switch result {
            case .success(let savedURL):
                viewModel.showToast("已保存文件：\(savedURL.lastPathComponent)")
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError {
                    viewModel.showToast("保存文件失败：\(error.localizedDescription)")
                }
            }
        }
        #endif
    }

    @ViewBuilder
    private var previewRegion: some View {
        if let gifRecord = activeGIFRecord {
            let gifURL = viewModel.history.fileURL(for: gifRecord)
            AnimatedGIFView(url: gifURL)
                .overlay(alignment: .bottomTrailing) {
                    #if os(macOS)
                    Label("可拖拽到微信", systemImage: "hand.draw")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(6)
                    #endif
                }
                .onDrag {
                    NSItemProvider(contentsOf: gifURL) ?? NSItemProvider()
                }
        } else if let record = primaryState.readyRecord, record.assetKind == .photo {
            let fileURL = viewModel.history.fileURL(for: record)
            LocalImageView(url: fileURL)
                .onDrag {
                    NSItemProvider(contentsOf: fileURL) ?? NSItemProvider()
                }
        } else if let record = primaryState.readyRecord,
                  record.assetKind == .video,
                  let thumbURL = viewModel.history.thumbnailURL(for: record) {
            ZStack {
                LocalImageView(url: thumbURL)
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(.white.opacity(0.92))
                    .shadow(radius: 4)
            }
            .onDrag {
                NSItemProvider(contentsOf: viewModel.history.fileURL(for: record)) ?? NSItemProvider()
            }
        } else if let thumbURL = item.thumbnailURL {
            AsyncImage(url: thumbURL) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFit()
                case .failure:
                    Image(systemName: iconName(for: item.kind))
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                default:
                    ProgressView()
                }
            }
        } else {
            Image(systemName: iconName(for: item.kind))
                .font(.largeTitle)
                .foregroundStyle(.secondary)
        }
    }

    private var activeGIFRecord: HistoryRecord? {
        if let rec = primaryState.readyRecord, rec.assetKind == .gif {
            return rec
        }
        if let rec = videoGIFState.readyRecord, rec.assetKind == .gif {
            return rec
        }
        return nil
    }

    @ViewBuilder
    private var actionSection: some View {
        switch primaryState {
        case .idle:
            Button {
                Task { await viewModel.processPrimaryMedia(item, in: tweet) }
            } label: {
                Label(primaryIdleButtonTitle, systemImage: item.kind == .animatedGIF ? "wand.and.stars" : "arrow.down.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(item.kind == .animatedGIF ? XDCTheme.wechatGreen : XDCTheme.xBlue)

        case .working(let progress, let stage):
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: progress, total: 1.0)
                    .tint(item.kind == .animatedGIF ? XDCTheme.wechatGreen : XDCTheme.xBlue)
                Text(stage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

        case .ready(let record):
            if record.assetKind == .gif {
                let gifURL = viewModel.history.fileURL(for: record)
                VStack(spacing: 6) {
                    #if os(macOS)
                    HStack(spacing: 8) {
                        Button {
                            Task { await viewModel.exportRecord(record) }
                        } label: {
                            Label("保存 GIF 文件", systemImage: "square.and.arrow.down")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(XDCTheme.wechatGreen)

                        Button {
                            WeChatStickerBridge.revealInFinder(fileURL: gifURL)
                        } label: {
                            Label("访达", systemImage: "folder")
                        }
                        .buttonStyle(.bordered)

                        Menu {
                            ForEach(GIFFrameRatePreset.allCases) { fpsPreset in
                                Button {
                                    Task {
                                        await viewModel.reconvertGIFWithFPS(
                                            item,
                                            in: tweet,
                                            frameRatePreset: fpsPreset,
                                            isSecondaryVideoConversion: false
                                        )
                                    }
                                } label: {
                                    Text(fpsPreset.title)
                                }
                            }
                        } label: {
                            Label(fpsBadgeLabel(for: record), systemImage: "gauge.with.dots.needle.67percent")
                        }
                        .buttonStyle(.bordered)
                        .help("调整帧率并重新生成 GIF")
                    }
                    #else
                    HStack(spacing: 8) {
                        Button {
                            Task { await viewModel.exportRecord(record) }
                        } label: {
                            Label("存相册", systemImage: "photo.badge.plus")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(XDCTheme.wechatGreen)

                        Button {
                            presentFileExporter(for: record)
                        } label: {
                            Label("存文件", systemImage: "folder.badge.plus")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(XDCTheme.xBlue)
                    }

                    HStack(spacing: 8) {
                        Menu {
                            ForEach(GIFFrameRatePreset.allCases) { fpsPreset in
                                Button {
                                    Task {
                                        await viewModel.reconvertGIFWithFPS(
                                            item,
                                            in: tweet,
                                            frameRatePreset: fpsPreset,
                                            isSecondaryVideoConversion: false
                                        )
                                    }
                                } label: {
                                    Text(fpsPreset.title)
                                }
                            }
                        } label: {
                            Label("帧率 \(fpsBadgeLabel(for: record))", systemImage: "gauge.with.dots.needle.67percent")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    #endif

                    if let summary = gifMetricsSummary(for: record) {
                        Text(summary)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    Button {
                        Task { await viewModel.exportRecord(record) }
                    } label: {
                        #if os(macOS)
                        Label("保存文件", systemImage: "square.and.arrow.down")
                            .frame(maxWidth: .infinity)
                        #else
                        Label("存相册", systemImage: "photo.badge.plus")
                            .frame(maxWidth: .infinity)
                        #endif
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(XDCTheme.xBlue)

                    #if os(macOS)
                    Button {
                        WeChatStickerBridge.revealInFinder(fileURL: viewModel.history.fileURL(for: record))
                    } label: {
                        Label("访达", systemImage: "folder")
                    }
                    .buttonStyle(.bordered)
                    #else
                    Button {
                        presentFileExporter(for: record)
                    } label: {
                        Label("存文件", systemImage: "folder.badge.plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    #endif
                }
            }

        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                Button("重试") {
                    Task { await viewModel.processPrimaryMedia(item, in: tweet) }
                }
                .buttonStyle(.bordered)
            }
        }
    }

    @ViewBuilder
    private var videoToGIFSection: some View {
        Divider()
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("普通视频转微信 GIF 表情", systemImage: "sparkles")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let dur = item.duration, dur > 3 {
                    Button(showVideoTrimControls ? "收起截取" : "选片段") {
                        withAnimation {
                            showVideoTrimControls.toggle()
                            trimLength = min(6.0, max(1.0, dur))
                        }
                    }
                    .font(.caption)
                    .buttonStyle(.plain)
                    .foregroundStyle(XDCTheme.xBlue)
                }
            }

            if showVideoTrimControls, let dur = item.duration, dur > 1 {
                let maxStart = max(0, dur - 1.0)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(String(format: "起点: %.1fs", trimStart))
                        Spacer()
                        Text(String(format: "时长: %.1fs (上限 12s)", min(trimLength, dur - trimStart)))
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)

                    Slider(value: $trimStart, in: 0...maxStart)
                    Slider(value: $trimLength, in: 1...min(12.0, max(1.0, dur)))
                }
            }

            switch videoGIFState {
            case .idle:
                Button {
                    let range = selectedVideoTrimRange
                    Task { await viewModel.convertVideoItemToGIF(item, in: tweet, timeRange: range) }
                } label: {
                    Label(
                        "转成微信 GIF 表情 (\(viewModel.settings.wechatSizePreset.shortTitle) · \(viewModel.settings.gifFrameRatePreset.shortTitle))",
                        systemImage: "wand.and.stars"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(XDCTheme.wechatGreen)

            case .working(let progress, let stage):
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: progress, total: 1.0)
                        .tint(XDCTheme.wechatGreen)
                    Text(stage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

            case .ready(let gifRecord):
                VStack(spacing: 6) {
                    HStack(spacing: 8) {
                        Button {
                            Task { await viewModel.exportRecord(gifRecord) }
                        } label: {
                            #if os(macOS)
                            Label("保存 GIF (\(gifRecord.formattedFileSize))", systemImage: "square.and.arrow.down")
                                .frame(maxWidth: .infinity)
                            #else
                            Label("存相册 (\(gifRecord.formattedFileSize))", systemImage: "photo.badge.plus")
                                .frame(maxWidth: .infinity)
                            #endif
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(XDCTheme.wechatGreen)

                        #if os(iOS)
                        Button {
                            presentFileExporter(for: gifRecord)
                        } label: {
                            Label("存文件", systemImage: "folder.badge.plus")
                        }
                        .buttonStyle(.bordered)
                        #else
                        Button {
                            WeChatStickerBridge.revealInFinder(fileURL: viewModel.history.fileURL(for: gifRecord))
                        } label: {
                            Image(systemName: "folder")
                        }
                        .buttonStyle(.bordered)
                        #endif

                        Menu {
                            ForEach(GIFFrameRatePreset.allCases) { fpsPreset in
                                Button {
                                    let range = selectedVideoTrimRange
                                    Task {
                                        await viewModel.reconvertGIFWithFPS(
                                            item,
                                            in: tweet,
                                            frameRatePreset: fpsPreset,
                                            timeRange: range,
                                            isSecondaryVideoConversion: true
                                        )
                                    }
                                } label: {
                                    Text(fpsPreset.title)
                                }
                            }
                        } label: {
                            Label(fpsBadgeLabel(for: gifRecord), systemImage: "gauge.with.dots.needle.67percent")
                        }
                        .buttonStyle(.bordered)
                    }

                    if let summary = gifMetricsSummary(for: gifRecord) {
                        Text(summary)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

            case .failed(let msg):
                VStack(alignment: .leading, spacing: 4) {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(.red)
                    Button("重新转换 GIF") {
                        Task { await viewModel.convertVideoItemToGIF(item, in: tweet, timeRange: nil) }
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    #if os(iOS)
    private func presentFileExporter(for record: HistoryRecord) {
        if let payload = viewModel.makeExportDocument(for: record) {
            exportDocument = payload.document
            exportFilename = payload.filename
            isExportingFile = true
        }
    }
    #endif

    private var selectedVideoTrimRange: ClosedRange<Double>? {
        guard showVideoTrimControls, let dur = item.duration, dur > 1 else {
            return nil
        }
        let upper = min(dur, trimStart + min(12.0, trimLength))
        return trimStart...max(trimStart + 0.5, upper)
    }

    private func fpsBadgeLabel(for record: HistoryRecord) -> String {
        if let frames = record.frameCount, let dur = record.durationSeconds, dur > 0.05 {
            let approxFPS = max(1, Int(round(Double(frames) / dur)))
            return "\(approxFPS) fps"
        }
        return "调帧率"
    }

    private func gifMetricsSummary(for record: HistoryRecord) -> String? {
        var parts: [String] = []
        if let frames = record.frameCount {
            parts.append("共 \(frames) 帧")
        }
        if let frames = record.frameCount, let dur = record.durationSeconds, dur > 0.05 {
            let approxFPS = max(1, Int(round(Double(frames) / dur)))
            parts.append("约 \(approxFPS) fps")
        }
        parts.append("点右侧帧率按钮可秒速重转")
        return parts.joined(separator: " · ")
    }

    private var primaryIdleButtonTitle: String {
        switch item.kind {
        case .animatedGIF: return "下载并转为微信 GIF 表情"
        case .video: return "下载最高清 MP4 视频"
        case .photo: return "下载无损原图 (:orig)"
        }
    }

    private var dimensionTag: String? {
        if let rec = primaryState.readyRecord, let desc = rec.dimensionsDescription {
            return desc
        }
        if let w = item.width, let h = item.height, w > 0, h > 0 {
            return "\(w)×\(h)"
        }
        return nil
    }

    private func iconName(for kind: TweetMediaKind) -> String {
        switch kind {
        case .animatedGIF: return "face.smiling"
        case .video: return "film"
        case .photo: return "photo"
        }
    }

    private func badgeColor(for kind: TweetMediaKind) -> Color {
        switch kind {
        case .animatedGIF: return XDCTheme.wechatGreen
        case .video: return .purple
        case .photo: return XDCTheme.xBlue
        }
    }
}

// MARK: - History Library View

public enum HistoryFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case gif = "GIF 表情"
    case video = "视频"
    case photo = "原图"

    public var id: String { rawValue }
}

public struct HistoryLibraryView: View {
    @ObservedObject public var history: HistoryStore
    @ObservedObject public var viewModel: WorkspaceViewModel

    @State private var selectedFilter: HistoryFilter = .all
    @State private var searchText: String = ""
    @State private var previewingRecord: HistoryRecord?
    @State private var isSelecting: Bool = false
    @State private var selectedIDs: Set<UUID> = []
    @State private var showBatchDeleteAlert: Bool = false
    @FocusState private var isSearchFocused: Bool
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    public init(history: HistoryStore, viewModel: WorkspaceViewModel) {
        self.history = history
        self.viewModel = viewModel
    }

    private var gridColumns: [GridItem] {
        #if os(iOS)
        if horizontalSizeClass == .compact {
            return [
                GridItem(.flexible(), spacing: 10),
                GridItem(.flexible(), spacing: 10)
            ]
        }
        #endif
        return [GridItem(.adaptive(minimum: 185, maximum: 240), spacing: 12)]
    }

    private var gridSpacing: CGFloat {
        #if os(iOS)
        return horizontalSizeClass == .compact ? 10 : 12
        #else
        return 12
        #endif
    }

    private var gridHorizontalPadding: CGFloat {
        #if os(iOS)
        return horizontalSizeClass == .compact ? 12 : 16
        #else
        return 16
        #endif
    }

    private var filteredRecords: [HistoryRecord] {
        history.records.filter { record in
            let matchesKind: Bool
            switch selectedFilter {
            case .all: matchesKind = true
            case .gif: matchesKind = record.assetKind == .gif
            case .video: matchesKind = record.assetKind == .video
            case .photo: matchesKind = record.assetKind == .photo
            }
            guard matchesKind else { return false }
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !q.isEmpty else { return true }
            return record.authorName.lowercased().contains(q)
                || record.authorScreenName.lowercased().contains(q)
                || record.tweetText.lowercased().contains(q)
                || record.tweetID.contains(q)
        }
    }

    private var allFilteredSelected: Bool {
        !filteredRecords.isEmpty && filteredRecords.allSatisfy { selectedIDs.contains($0.id) }
    }

    public var body: some View {
        VStack(spacing: 12) {
            #if os(macOS)
            HStack(spacing: 8) {
                Picker("筛选", selection: $selectedFilter) {
                    ForEach(HistoryFilter.allCases) { filter in
                        Text(filter.rawValue).tag(filter)
                    }
                }
                .pickerStyle(.segmented)

                TextField("搜索作者或文案…", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 220)

                if isSelecting {
                    Button(allFilteredSelected ? "取消全选" : "全选") {
                        toggleSelectAllFiltered()
                    }
                    .buttonStyle(.bordered)
                    .disabled(filteredRecords.isEmpty)

                    Button(role: .destructive) {
                        showBatchDeleteAlert = true
                    } label: {
                        Label("删除 (\(selectedIDs.count))", systemImage: "trash")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(selectedIDs.isEmpty)

                    Button("完成") {
                        exitSelectionMode()
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button {
                        isSelecting = true
                    } label: {
                        Label("批量删除", systemImage: "checklist")
                    }
                    .buttonStyle(.bordered)
                    .disabled(filteredRecords.isEmpty)
                }
            }
            .padding(.horizontal)
            #else
            VStack(spacing: 8) {
                Picker("筛选", selection: $selectedFilter) {
                    ForEach(HistoryFilter.allCases) { filter in
                        Text(filter.rawValue).tag(filter)
                    }
                }
                .pickerStyle(.segmented)

                HStack(spacing: 8) {
                    TextField("搜索作者、推文 ID 或文案…", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                        .focused($isSearchFocused)
                        .submitLabel(.search)
                        .onSubmit {
                            isSearchFocused = false
                        }

                    if isSelecting {
                        Button("完成") {
                            exitSelectionMode()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    } else {
                        Button("批量删除") {
                            isSearchFocused = false
                            isSelecting = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(filteredRecords.isEmpty)
                    }
                }

                if isSelecting {
                    HStack(spacing: 10) {
                        Button(allFilteredSelected ? "取消全选" : "全选") {
                            toggleSelectAllFiltered()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(filteredRecords.isEmpty)

                        Spacer()

                        Button(role: .destructive) {
                            showBatchDeleteAlert = true
                        } label: {
                            Label("删除 (\(selectedIDs.count))", systemImage: "trash")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .controlSize(.small)
                        .disabled(selectedIDs.isEmpty)
                    }
                }
            }
            .padding(.horizontal)
            #endif

            if filteredRecords.isEmpty {
                ContentUnavailableView(
                    history.records.isEmpty ? "暂无转换或下载记录" : "没有匹配的记录",
                    systemImage: "clock.arrow.circlepath",
                    description: Text(history.records.isEmpty ? "转换后的微信 GIF 表情和下载的媒体都会自动保存在这里，随时可再次一键发送。" : "请尝试切换筛选分类或搜索词。")
                )
                .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(
                        columns: gridColumns,
                        spacing: gridSpacing
                    ) {
                        ForEach(filteredRecords) { record in
                            HistoryCardView(
                                record: record,
                                history: history,
                                viewModel: viewModel,
                                isSelecting: isSelecting,
                                isSelected: selectedIDs.contains(record.id),
                                onToggleSelect: {
                                    toggleSelection(for: record.id)
                                },
                                onPreview: {
                                    isSearchFocused = false
                                    previewingRecord = record
                                }
                            )
                        }
                    }
                    .padding(.horizontal, gridHorizontalPadding)
                    .padding(.bottom, 16)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .onAppear {
            history.reload()
        }
        .onChange(of: history.records) { _, newRecords in
            let validIDs = Set(newRecords.map(\.id))
            selectedIDs.formIntersection(validIDs)
            if newRecords.isEmpty {
                isSelecting = false
            }
        }
        .alert("确认删除选中的 \(selectedIDs.count) 条记录？", isPresented: $showBatchDeleteAlert) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                let count = selectedIDs.count
                history.delete(ids: selectedIDs)
                selectedIDs.removeAll()
                if history.records.isEmpty {
                    isSelecting = false
                }
                viewModel.showToast("已删除 \(count) 条历史记录")
            }
        } message: {
            Text("这将同时删除本地缓存文件，操作不可撤销。")
        }
        .sheet(item: $previewingRecord) { record in
            HistoryDetailPreviewSheet(record: record, history: history, viewModel: viewModel)
        }
    }

    private func toggleSelection(for id: UUID) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    private func toggleSelectAllFiltered() {
        let filteredIDs = Set(filteredRecords.map(\.id))
        if allFilteredSelected {
            selectedIDs.subtract(filteredIDs)
        } else {
            selectedIDs.formUnion(filteredIDs)
        }
    }

    private func exitSelectionMode() {
        isSelecting = false
        selectedIDs.removeAll()
    }
}

private struct HistoryCardView: View {
    let record: HistoryRecord
    @ObservedObject var history: HistoryStore
    @ObservedObject var viewModel: WorkspaceViewModel
    let isSelecting: Bool
    let isSelected: Bool
    let onToggleSelect: () -> Void
    let onPreview: () -> Void

    #if os(iOS)
    @State private var exportDocument: ExportableMediaDocument?
    @State private var exportFilename: String = ""
    @State private var isExportingFile: Bool = false
    #endif

    private var fileURL: URL {
        history.fileURL(for: record)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .topLeading) {
                mediaPreview
                    .frame(maxWidth: .infinity)
                    .frame(height: 132)
                    .background(Color.secondary.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .onDrag {
                        NSItemProvider(contentsOf: fileURL) ?? NSItemProvider()
                    }

                HStack(alignment: .top) {
                    Text(record.assetKind.displayName)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.ultraThinMaterial, in: Capsule())

                    Spacer()

                    if isSelecting {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(isSelected ? .white : .white.opacity(0.9), isSelected ? Color.accentColor : .black.opacity(0.45))
                    }
                }
                .padding(6)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if isSelecting {
                    onToggleSelect()
                } else {
                    onPreview()
                }
            }

            HStack(alignment: .center, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("@\(record.authorScreenName)")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Text(record.formattedFileSize)
                        if let dims = record.dimensionsDescription {
                            Text("· \(dims)")
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                Spacer(minLength: 4)

                if !isSelecting {
                    Menu {
                        #if os(macOS)
                        Button {
                            WeChatStickerBridge.revealInFinder(fileURL: fileURL)
                        } label: {
                            Label("在访达中显示", systemImage: "folder")
                        }
                        #endif
                        Link(destination: record.tweetURL) {
                            Label("打开原推文", systemImage: "safari")
                        }
                        Divider()
                        Button(role: .destructive) {
                            history.delete(record)
                        } label: {
                            Label("删除此记录", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.body)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 5) {
                Button {
                    Task { await viewModel.exportRecord(record) }
                } label: {
                    #if os(macOS)
                    Label("保存文件", systemImage: "square.and.arrow.down")
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                    #else
                    Label("存相册", systemImage: "photo.badge.plus")
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                        .frame(maxWidth: .infinity)
                    #endif
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .tint(record.assetKind == .gif ? XDCTheme.wechatGreen : XDCTheme.xBlue)

                #if os(iOS)
                Button {
                    if let payload = viewModel.makeExportDocument(for: record) {
                        exportDocument = payload.document
                        exportFilename = payload.filename
                        isExportingFile = true
                    }
                } label: {
                    Label("存文件", systemImage: "folder.badge.plus")
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                #endif
            }
            .disabled(isSelecting)
            .opacity(isSelecting ? 0.45 : 1.0)
        }
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isSelecting && isSelected ? Color.accentColor : Color.clear, lineWidth: 2)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            if isSelecting {
                onToggleSelect()
            }
        }
        #if os(iOS)
        .fileExporter(
            isPresented: $isExportingFile,
            document: exportDocument,
            contentType: exportDocument?.contentType ?? .data,
            defaultFilename: exportFilename
        ) { result in
            switch result {
            case .success(let savedURL):
                viewModel.showToast("已保存文件：\(savedURL.lastPathComponent)")
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError {
                    viewModel.showToast("保存文件失败：\(error.localizedDescription)")
                }
            }
        }
        #endif
    }

    @ViewBuilder
    private var mediaPreview: some View {
        switch record.assetKind {
        case .gif:
            AnimatedGIFView(url: fileURL)
        case .photo:
            LocalImageView(url: fileURL)
        case .video:
            if let thumbURL = history.thumbnailURL(for: record) {
                ZStack {
                    LocalImageView(url: thumbURL)
                    Image(systemName: "play.circle.fill")
                        .font(.title)
                        .foregroundStyle(.white.opacity(0.9))
                }
            } else {
                Image(systemName: "film")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Full-Size Media Preview Sheet

private struct HistoryDetailPreviewSheet: View {
    let record: HistoryRecord
    @ObservedObject var history: HistoryStore
    @ObservedObject var viewModel: WorkspaceViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var videoPlayer: AVPlayer?
    #if os(iOS)
    @State private var exportDocument: ExportableMediaDocument?
    @State private var exportFilename: String = ""
    @State private var isExportingFile: Bool = false
    #endif

    private var fileURL: URL {
        history.fileURL(for: record)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                GeometryReader { geo in
                    ZStack {
                        Color.black.opacity(0.92)
                        previewContent
                            .frame(maxWidth: geo.size.width, maxHeight: geo.size.height)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("@\(record.authorScreenName)")
                                .font(.subheadline.weight(.semibold))
                            Text(metadataSummary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Link(destination: record.tweetURL) {
                            Label("原推文", systemImage: "safari")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if !record.tweetText.isEmpty {
                        Text(record.tweetText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .textSelection(.enabled)
                    }

                    HStack(spacing: 10) {
                        Button {
                            Task { await viewModel.exportRecord(record) }
                        } label: {
                            #if os(macOS)
                            Label("保存文件", systemImage: "square.and.arrow.down")
                                .frame(maxWidth: .infinity)
                            #else
                            Label("存相册", systemImage: "photo.badge.plus")
                                .frame(maxWidth: .infinity)
                            #endif
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(record.assetKind == .gif ? XDCTheme.wechatGreen : XDCTheme.xBlue)

                        #if os(macOS)
                        Button {
                            WeChatStickerBridge.revealInFinder(fileURL: fileURL)
                        } label: {
                            Label("在访达中显示", systemImage: "folder")
                        }
                        .buttonStyle(.bordered)
                        #else
                        Button {
                            if let payload = viewModel.makeExportDocument(for: record) {
                                exportDocument = payload.document
                                exportFilename = payload.filename
                                isExportingFile = true
                            }
                        } label: {
                            Label("存文件", systemImage: "folder.badge.plus")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        #endif
                    }
                }
                .padding(14)
                .background(.regularMaterial)
            }
            .navigationTitle(record.assetKind.displayName)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 560, idealWidth: 680, minHeight: 520, idealHeight: 620)
        #endif
        .onAppear {
            if record.assetKind == .video {
                let player = AVPlayer(url: fileURL)
                videoPlayer = player
                player.play()
            }
        }
        .onDisappear {
            videoPlayer?.pause()
            videoPlayer = nil
        }
        #if os(iOS)
        .fileExporter(
            isPresented: $isExportingFile,
            document: exportDocument,
            contentType: exportDocument?.contentType ?? .data,
            defaultFilename: exportFilename
        ) { result in
            switch result {
            case .success(let savedURL):
                viewModel.showToast("已保存文件：\(savedURL.lastPathComponent)")
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError {
                    viewModel.showToast("保存文件失败：\(error.localizedDescription)")
                }
            }
        }
        #endif
    }

    @ViewBuilder
    private var previewContent: some View {
        switch record.assetKind {
        case .gif:
            AnimatedGIFView(url: fileURL)
                .scaleEffect(zoomScale)
                .gesture(magnificationGesture)
                .onTapGesture(count: 2) { toggleDoubleTapZoom() }
                .padding(12)
        case .photo:
            LocalImageView(url: fileURL)
                .scaleEffect(zoomScale)
                .gesture(magnificationGesture)
                .onTapGesture(count: 2) { toggleDoubleTapZoom() }
                .padding(8)
        case .video:
            if let videoPlayer {
                VideoPlayer(player: videoPlayer)
            } else {
                ProgressView()
                    .tint(.white)
            }
        }
    }

    private var magnificationGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                zoomScale = min(max(1.0, lastZoomScale * value), 4.0)
            }
            .onEnded { _ in
                lastZoomScale = zoomScale
            }
    }

    private func toggleDoubleTapZoom() {
        withAnimation(.spring(duration: 0.25)) {
            if zoomScale > 1.05 {
                zoomScale = 1.0
                lastZoomScale = 1.0
            } else {
                zoomScale = 2.0
                lastZoomScale = 2.0
            }
        }
    }

    private var metadataSummary: String {
        var parts = [record.formattedFileSize]
        if let dims = record.dimensionsDescription {
            parts.append(dims)
        }
        if let frames = record.frameCount {
            parts.append("\(frames) 帧")
            if let dur = record.durationSeconds, dur > 0.05 {
                let approxFPS = max(1, Int(round(Double(frames) / dur)))
                parts.append("约 \(approxFPS) fps")
            }
        } else if let dur = record.durationSeconds, dur > 0.1 {
            parts.append(String(format: "%.1fs", dur))
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Settings View

public struct SettingsPanelView: View {
    @ObservedObject public var settings: SettingsStore
    @ObservedObject public var history: HistoryStore

    @State private var isTestingEndpoint = false
    @State private var endpointTestStatus: String?
    @State private var endpointTestSucceeded = false
    @State private var showClearAlert = false
    @FocusState private var isEndpointFocused: Bool

    private let resolver = TweetResolver()

    public init(settings: SettingsStore, history: HistoryStore) {
        self.settings = settings
        self.history = history
    }

    public var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("FxEmbed API 地址")
                        .font(.subheadline.weight(.medium))
                    TextField("https://api.fxtwitter.com", text: $settings.fxEmbedBaseURL)
                        .textFieldStyle(.roundedBorder)
                        .focused($isEndpointFocused)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .submitLabel(.done)
                        #endif
                        .autocorrectionDisabled()
                        .onSubmit {
                            isEndpointFocused = false
                        }
                }

                HStack(spacing: 10) {
                    Button {
                        isEndpointFocused = false
                        Task { await runEndpointTest() }
                    } label: {
                        if isTestingEndpoint {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("测试连接", systemImage: "bolt.horizontal.circle")
                        }
                    }
                    .disabled(isTestingEndpoint)

                    Button("恢复公开默认") {
                        isEndpointFocused = false
                        settings.resetFxEmbedToPublicDefault()
                        endpointTestStatus = nil
                    }
                }

                if let status = endpointTestStatus {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(endpointTestSucceeded ? XDCTheme.wechatGreen : .red)
                }

                Toggle("主接口异常时自动回退到 X 官方 Syndication 接口", isOn: $settings.enableSyndicationFallback)
            } header: {
                Text("推文解析服务 (支持自建 FxEmbed)")
            } footer: {
                Text(verbatim: "默认使用公开的 https://api.fxtwitter.com。自建 FxEmbed（Cloudflare Worker）后，填入你的 API 域名（如 https://api.fx.yourdomain.com）即可直接生效。")
            }

            Section {
                Picker("GIF 转换帧率", selection: $settings.gifFrameRatePreset) {
                    ForEach(GIFFrameRatePreset.allCases) { fpsPreset in
                        Text(fpsPreset.title).tag(fpsPreset)
                    }
                }

                Picker("GIF 体积压缩目标", selection: $settings.wechatSizePreset) {
                    ForEach(WeChatSizePreset.allCases) { preset in
                        Text(preset.title).tag(preset)
                    }
                }

                Toggle("识别到 X 自带伪 GIF 时自动下载并转为真 .gif", isOn: $settings.autoConvertTwitterGIF)
            } header: {
                Text("微信表情包转换规则")
            } footer: {
                Text("帧率越高动图越丝滑（25 fps 为 GIF 规范通用安全上限）。若体积超过微信限制，会优先适度缩放分辨率以保持画面流畅不卡顿。")
            }

            #if os(macOS)
            Section {
                Toggle("关闭主窗口时隐藏 Dock 栏图标（驻留顶部菜单栏）", isOn: $settings.hideDockIcon)
            } header: {
                Text("外观与运行方式")
            } footer: {
                Text("开启后，关闭主窗口时 XDC 会自动隐藏 Dock 图标并驻留在顶部菜单栏；打开主窗口时会自动恢复 Dock 图标，方便使用 ⌘Tab 切换窗口。")
            }
            #endif

            Section("本地历史记录与缓存") {
                LabeledContent("已保留记录", value: "\(history.records.count) 条")
                LabeledContent("本地缓存占用", value: history.formattedTotalCacheSize)

                Button(role: .destructive) {
                    showClearAlert = true
                } label: {
                    Label("清空全部历史记录与缓存文件", systemImage: "trash")
                }
                .disabled(history.records.isEmpty)
            }
        }
        .formStyle(.grouped)
        .scrollDismissesKeyboard(.interactively)
        .alert("确认清空全部历史记录？", isPresented: $showClearAlert) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) {
                history.clearAll()
            }
        } message: {
            Text("这将删除本地保存的所有历史 GIF 表情、视频与原图缓存，操作不可撤销。")
        }
    }

    private func runEndpointTest() async {
        isTestingEndpoint = true
        endpointTestStatus = nil
        do {
            let latency = try await resolver.testFxEmbedEndpoint(baseURL: settings.fxEmbedBaseURL)
            endpointTestSucceeded = true
            endpointTestStatus = String(format: "连接成功！响应延迟 %.0f ms", latency * 1000)
        } catch {
            endpointTestSucceeded = false
            endpointTestStatus = error.localizedDescription
        }
        isTestingEndpoint = false
    }
}
