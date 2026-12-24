import SwiftUI
import UIKit
import UniformTypeIdentifiers
import XDCCore

@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private let viewModel = WorkspaceViewModel(
        settings: .shared,
        history: .shared,
        isAppExtension: true
    )

    override func viewDidLoad() {
        super.viewDidLoad()

        let rootView = ShareExtensionRootView(
            viewModel: viewModel,
            onDismiss: { [weak self] in
                self?.extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
            }
        )

        let hosting = UIHostingController(rootView: rootView)
        addChild(hosting)
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hosting.view)
        NSLayoutConstraint.activate([
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        hosting.didMove(toParent: self)

        extractSharedTextAndResolve()
    }

    private func extractSharedTextAndResolve() {
        guard let inputItems = extensionContext?.inputItems as? [NSExtensionItem] else {
            viewModel.errorMessage = "未读取到分享内容"
            return
        }

        let providers = inputItems.flatMap { $0.attachments ?? [] }.map(SendableItemProvider.init)
        Task { @MainActor in
            if let extracted = await Self.extractFirstTweetString(from: providers) {
                await viewModel.resolve(rawInput: extracted)
            } else {
                viewModel.errorMessage = "未在分享内容中检测到 X (Twitter) 推文链接"
            }
        }
    }

    private struct SendableItemProvider: @unchecked Sendable {
        let value: NSItemProvider
    }

    private nonisolated static func extractFirstTweetString(from providers: [SendableItemProvider]) async -> String? {
        for wrapped in providers {
            let provider = wrapped.value
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
               let url = await loadURL(from: wrapped) {
                if TweetURLParser.containsTweetURL(url.absoluteString) {
                    return url.absoluteString
                }
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
               let text = await loadText(from: wrapped) {
                if TweetURLParser.containsTweetURL(text) {
                    return text
                }
            }
        }
        // Fallback: return first URL or text even if host is custom self-hosted FxEmbed
        for wrapped in providers {
            let provider = wrapped.value
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
               let url = await loadURL(from: wrapped) {
                return url.absoluteString
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
               let text = await loadText(from: wrapped) {
                return text
            }
        }
        return nil
    }

    private nonisolated static func loadURL(from wrapped: SendableItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            wrapped.value.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let str = item as? String, let url = URL(string: str) {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private nonisolated static func loadText(from wrapped: SendableItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            wrapped.value.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                continuation.resume(returning: item as? String)
            }
        }
    }
}

private struct ShareExtensionRootView: View {
    @ObservedObject var viewModel: WorkspaceViewModel
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                ScrollView {
                    VStack(spacing: 12) {
                        if viewModel.isResolving {
                            VStack(spacing: 12) {
                                ProgressView()
                                    .controlSize(.large)
                                Text("正在解析推文并准备微信表情…")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 48)
                        } else if let error = viewModel.errorMessage {
                            VStack(spacing: 10) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.largeTitle)
                                    .foregroundStyle(.red)
                                Text(error)
                                    .font(.subheadline)
                                    .multilineTextAlignment(.center)
                                Button("重试") {
                                    Task { await viewModel.resolveCurrentInput() }
                                }
                                .buttonStyle(.borderedProminent)
                            }
                            .padding(24)
                        } else if let tweet = viewModel.resolvedTweet {
                            ResolvedTweetHeaderView(tweet: tweet)
                            ForEach(tweet.media) { item in
                                MediaItemCardView(tweet: tweet, item: item, viewModel: viewModel, compact: true)
                            }
                        }
                    }
                    .padding(14)
                }

                ToastBannerView(message: viewModel.toastMessage)
                    .animation(.spring(duration: 0.25), value: viewModel.toastMessage)
            }
            .navigationTitle("XDC 快捷保存")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        onDismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }
}
