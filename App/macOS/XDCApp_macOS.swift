import SwiftUI
import AppKit
import Combine
import XDCCore

@MainActor
final class XDCAppDelegate: NSObject, NSApplicationDelegate {
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        updateActivationPolicy(keepWindowsVisible: false)

        SettingsStore.shared.$hideDockIcon
            .removeDuplicates()
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateActivationPolicy(keepWindowsVisible: true)
            }
            .store(in: &cancellables)

        let center = NotificationCenter.default
        center.publisher(for: NSWindow.didBecomeKeyNotification)
            .merge(with: center.publisher(for: NSWindow.didDeminiaturizeNotification))
            .receive(on: RunLoop.main)
            .sink { [weak self] notification in
                guard let self,
                      let window = notification.object as? NSWindow,
                      self.isRegularAppWindow(window) else { return }
                self.updateActivationPolicy(keepWindowsVisible: false)
            }
            .store(in: &cancellables)

        center.publisher(for: NSWindow.willCloseNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] notification in
                guard let self,
                      let closingWindow = notification.object as? NSWindow,
                      self.isRegularAppWindow(closingWindow) else { return }
                DispatchQueue.main.async {
                    self.updateActivationPolicy(excluding: closingWindow, keepWindowsVisible: false)
                }
            }
            .store(in: &cancellables)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    private func isRegularAppWindow(_ window: NSWindow) -> Bool {
        guard !(window is NSPanel) else { return false }
        guard window.level == .normal else { return false }
        guard window.styleMask.contains(.titled) else { return false }
        guard window.sheetParent == nil else { return false }
        let className = NSStringFromClass(type(of: window))
        if className.contains("StatusBar") || className.contains("MenuBarExtra") {
            return false
        }
        return true
    }

    private func hasOpenRegularWindow(excluding closingWindow: NSWindow? = nil) -> Bool {
        NSApp.windows.contains { window in
            window !== closingWindow
                && isRegularAppWindow(window)
                && (window.isVisible || window.isMiniaturized)
        }
    }

    func updateActivationPolicy(excluding closingWindow: NSWindow? = nil, keepWindowsVisible: Bool) {
        let shouldShowDock = !SettingsStore.shared.hideDockIcon || hasOpenRegularWindow(excluding: closingWindow)
        let targetPolicy: NSApplication.ActivationPolicy = shouldShowDock ? .regular : .accessory
        let visibleWindows = keepWindowsVisible ? NSApp.windows.filter { isRegularAppWindow($0) && $0.isVisible && !$0.isMiniaturized } : []

        if NSApp.activationPolicy() != targetPolicy {
            NSApp.setActivationPolicy(targetPolicy)
        }
        if keepWindowsVisible && !visibleWindows.isEmpty {
            DispatchQueue.main.async {
                NSApp.activate(ignoringOtherApps: true)
                for window in visibleWindows {
                    window.orderFront(nil)
                }
            }
        }
    }
}

@main
struct XDCApp_macOS: App {
    @NSApplicationDelegateAdaptor(XDCAppDelegate.self) private var appDelegate
    @StateObject private var viewModel = WorkspaceViewModel(
        settings: .shared,
        history: .shared,
        isAppExtension: false
    )

    var body: some Scene {
        Window("XDC", id: "main") {
            MacMainWindowView(viewModel: viewModel)
                .frame(minWidth: 780, minHeight: 560)
        }
        .windowStyle(.automatic)
        .defaultSize(width: 960, height: 680)

        MenuBarExtra("XDC", systemImage: "sparkles.tv") {
            MacMenuBarPopoverView(viewModel: viewModel)
                .frame(width: 390, height: 520)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsPanelView(settings: viewModel.settings, history: viewModel.history)
                .frame(width: 520, height: 420)
        }
    }
}

private enum MacSidebarTab: String, CaseIterable, Identifiable {
    case workspace = "下载与转换"
    case history = "历史表情库"
    case settings = "设置"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .workspace: return "arrow.down.circle"
        case .history: return "clock.arrow.circlepath"
        case .settings: return "gearshape"
        }
    }
}

private struct MacMainWindowView: View {
    @ObservedObject var viewModel: WorkspaceViewModel
    @State private var selectedTab: MacSidebarTab = .workspace

    var body: some View {
        NavigationSplitView {
            List(MacSidebarTab.allCases, selection: $selectedTab) { tab in
                HStack {
                    Label(tab.rawValue, systemImage: tab.icon)
                    if tab == .history && !viewModel.history.records.isEmpty {
                        Spacer()
                        Text("\(viewModel.history.records.count)")
                            .font(.caption2.monospacedDigit())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.18), in: Capsule())
                    }
                }
                .tag(tab)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 170, ideal: 195, max: 230)
        } detail: {
            ZStack(alignment: .bottom) {
                switch selectedTab {
                case .workspace:
                    MacDownloadWorkspaceView(viewModel: viewModel)
                case .history:
                    HistoryLibraryView(history: viewModel.history, viewModel: viewModel)
                        .padding(.top, 12)
                case .settings:
                    SettingsPanelView(settings: viewModel.settings, history: viewModel.history)
                }

                ToastBannerView(message: viewModel.toastMessage)
                    .animation(.spring(duration: 0.25), value: viewModel.toastMessage)
            }
        }
        .onAppear {
            viewModel.refreshSharedState()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            viewModel.refreshSharedState()
        }
    }
}

private struct MacDownloadWorkspaceView: View {
    @ObservedObject var viewModel: WorkspaceViewModel

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    TextField("粘贴 X (Twitter) 推文链接，例如 https://x.com/user/status/…", text: $viewModel.inputText)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            Task { await viewModel.resolveCurrentInput() }
                        }

                    Button {
                        Task { await viewModel.pasteAndResolve() }
                    } label: {
                        Label("粘贴并解析", systemImage: "doc.on.clipboard")
                    }
                    .buttonStyle(.bordered)

                    Button {
                        Task { await viewModel.resolveCurrentInput() }
                    } label: {
                        if viewModel.isResolving {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("解析", systemImage: "magnifyingglass")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(XDCTheme.xBlue)
                    .disabled(viewModel.isResolving || viewModel.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if let clipURL = viewModel.detectedClipboardURL {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(XDCTheme.wechatGreen)
                        Text("检测到剪贴板中有 X 链接：\(clipURL)")
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("立即转换") {
                            Task { await viewModel.resolve(rawInput: clipURL) }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .tint(XDCTheme.wechatGreen)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(XDCTheme.wechatGreen.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)

            if let error = viewModel.errorMessage {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(error)
                        .font(.callout)
                        .textSelection(.enabled)
                    Spacer()
                }
                .padding(12)
                .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal, 16)
            }

            if let tweet = viewModel.resolvedTweet {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ResolvedTweetHeaderView(tweet: tweet)

                        let photoCount = tweet.media.filter { $0.kind == .photo }.count
                        if photoCount > 1 {
                            HStack {
                                Text("共检测到 \(tweet.media.count) 项媒体")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button {
                                    Task { await viewModel.downloadAllPhotos() }
                                } label: {
                                    Label("一键下载全部 \(photoCount) 张原图", systemImage: "photo.stack")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }

                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 290, maximum: 460), spacing: 14)],
                            spacing: 14
                        ) {
                            ForEach(tweet.media) { item in
                                MediaItemCardView(tweet: tweet, item: item, viewModel: viewModel)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 20)
                }
            } else if viewModel.isResolving {
                VStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.large)
                    Text("正在通过 \(viewModel.settings.snapshot.normalizedFxEmbedBaseURL.host ?? "FxEmbed") 解析推文媒体…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(
                    "粘贴 X 推文链接开始下载与转换",
                    systemImage: "sparkles.tv",
                    description: Text("X 自带伪 GIF 将自动转换为 ≤ \(viewModel.settings.wechatSizePreset.shortTitle) 的真 .gif；支持一键保存文件、在访达中定位或直接拖拽到其他窗口。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

private struct MacMenuBarPopoverView: View {
    @ObservedObject var viewModel: WorkspaceViewModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    private var recentGIFs: [HistoryRecord] {
        Array(viewModel.history.records.filter { $0.assetKind == .gif }.prefix(6))
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 10) {
                HStack {
                    Label("XDC 快捷转换", systemImage: "sparkles.tv")
                        .font(.headline)
                    Spacer()
                    Button {
                        openMainWindow()
                    } label: {
                        Label("主窗口", systemImage: "macwindow")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        NSApplication.shared.terminate(nil)
                    } label: {
                        Image(systemName: "power")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("退出 XDC")
                }
                .padding(.horizontal, 12)
                .padding(.top, 12)

                HStack(spacing: 6) {
                    TextField("粘贴 x.com 链接…", text: $viewModel.inputText)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            Task { await viewModel.resolveCurrentInput() }
                        }

                    Button {
                        Task { await viewModel.pasteAndResolve() }
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(XDCTheme.xBlue)
                    .help("粘贴剪贴板链接并立即解析")
                }
                .padding(.horizontal, 12)

                if let clipURL = viewModel.detectedClipboardURL {
                    Button {
                        Task { await viewModel.resolve(rawInput: clipURL) }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "bolt.fill")
                            Text("一键转换剪贴板中的 X 链接")
                                .font(.caption.weight(.semibold))
                            Spacer()
                            Image(systemName: "arrow.right.circle.fill")
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity)
                        .background(XDCTheme.wechatGreen.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
                        .foregroundStyle(XDCTheme.wechatGreen)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 12)
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if let error = viewModel.errorMessage {
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                        }

                        if viewModel.isResolving {
                            HStack {
                                Spacer()
                                ProgressView("解析中…")
                                Spacer()
                            }
                            .padding(.vertical, 20)
                        } else if let tweet = viewModel.resolvedTweet {
                            ForEach(tweet.media) { item in
                                MediaItemCardView(tweet: tweet, item: item, viewModel: viewModel, compact: true)
                            }
                        }

                        if !recentGIFs.isEmpty {
                            Divider()
                                .padding(.vertical, 2)

                            HStack {
                                Text("最近 GIF 动图（点击保存文件 / 可直接拖拽）")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }

                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), spacing: 8)], spacing: 8) {
                                ForEach(recentGIFs) { rec in
                                    let fileURL = viewModel.history.fileURL(for: rec)
                                    Button {
                                        Task { await viewModel.exportRecord(rec) }
                                    } label: {
                                        VStack(spacing: 4) {
                                            AnimatedGIFView(url: fileURL)
                                                .frame(height: 76)
                                                .frame(maxWidth: .infinity)
                                                .background(Color.secondary.opacity(0.1))
                                                .clipShape(RoundedRectangle(cornerRadius: 7))
                                                .onDrag {
                                                    NSItemProvider(contentsOf: fileURL) ?? NSItemProvider()
                                                }
                                            Text(rec.formattedFileSize)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        .padding(5)
                                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 16)
                }
            }

            ToastBannerView(message: viewModel.toastMessage)
                .animation(.spring(duration: 0.25), value: viewModel.toastMessage)
        }
        .onAppear {
            viewModel.refreshSharedState()
        }
    }

    private func openMainWindow() {
        let wasAccessory = NSApp.activationPolicy() != .regular
        dismiss()
        if wasAccessory {
            NSApp.setActivationPolicy(.regular)
        }

        // Wait briefly for the MenuBarExtra popover to dismiss and for WindowServer
        // to finish promoting the app from `.accessory` to `.regular` before opening
        // and activating the main window, otherwise macOS can leave the window inactive.
        let delay: TimeInterval = wasAccessory ? 0.08 : 0.02
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            openWindow(id: "main")
            activateMainWindow()

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                if !NSApp.isActive || findMainWindow()?.isKeyWindow != true {
                    activateMainWindow()
                }
            }
        }
    }

    private func activateMainWindow() {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        NSRunningApplication.current.activate(options: [.activateAllWindows])

        if let mainWindow = findMainWindow() {
            if mainWindow.isMiniaturized {
                mainWindow.deminiaturize(nil)
            }
            mainWindow.makeKeyAndOrderFront(nil)
        }
    }

    private func findMainWindow() -> NSWindow? {
        if let matched = NSApp.windows.first(where: { window in
            guard let id = window.identifier?.rawValue else { return false }
            return id == "main" || id.hasPrefix("main-")
        }) {
            return matched
        }
        return NSApp.windows.first { window in
            !(window is NSPanel)
                && window.level == .normal
                && window.styleMask.contains(.titled)
                && window.sheetParent == nil
                && !NSStringFromClass(type(of: window)).contains("StatusBar")
                && !NSStringFromClass(type(of: window)).contains("MenuBarExtra")
        }
    }
}
