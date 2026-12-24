import SwiftUI
import UIKit
import XDCCore

@main
struct XDCApp_iOS: App {
    @StateObject private var viewModel = WorkspaceViewModel(
        settings: .shared,
        history: .shared,
        isAppExtension: false
    )
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            IOSRootTabView(viewModel: viewModel)
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        viewModel.refreshSharedState()
                    }
                }
        }
    }
}

private struct IOSRootTabView: View {
    @ObservedObject var viewModel: WorkspaceViewModel

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView {
                NavigationStack {
                    IOSDownloadWorkspaceView(viewModel: viewModel)
                        .navigationTitle("XDC 下载与转换")
                }
                .tabItem {
                    Label("下载转换", systemImage: "sparkles.tv")
                }

                NavigationStack {
                    HistoryLibraryView(history: viewModel.history, viewModel: viewModel)
                        .navigationTitle("历史表情库")
                }
                .tabItem {
                    Label("历史记录", systemImage: "clock.arrow.circlepath")
                }

                NavigationStack {
                    SettingsPanelView(settings: viewModel.settings, history: viewModel.history)
                        .navigationTitle("设置")
                }
                .tabItem {
                    Label("设置", systemImage: "gearshape")
                }
            }

            ToastBannerView(message: viewModel.toastMessage)
                .padding(.bottom, 54)
                .animation(.spring(duration: 0.25), value: viewModel.toastMessage)
        }
    }
}

private struct IOSDownloadWorkspaceView: View {
    @ObservedObject var viewModel: WorkspaceViewModel
    @FocusState private var isInputFocused: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                VStack(spacing: 10) {
                    HStack(spacing: 6) {
                        TextField("粘贴 X (Twitter) 推文链接…", text: $viewModel.inputText)
                            .textFieldStyle(.roundedBorder)
                            .focused($isInputFocused)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                            .onSubmit {
                                dismissKeyboard()
                                Task { await viewModel.resolveCurrentInput() }
                            }

                        if !viewModel.inputText.isEmpty {
                            Button {
                                viewModel.inputText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    HStack(spacing: 10) {
                        Button {
                            dismissKeyboard()
                            Task { await viewModel.pasteAndResolve() }
                        } label: {
                            Label("粘贴并解析", systemImage: "doc.on.clipboard")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)

                        Button {
                            dismissKeyboard()
                            Task { await viewModel.resolveCurrentInput() }
                        } label: {
                            if viewModel.isResolving {
                                ProgressView()
                                    .frame(maxWidth: .infinity)
                            } else {
                                Label("解析下载", systemImage: "arrow.down.circle.fill")
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(XDCTheme.xBlue)
                        .disabled(viewModel.isResolving || viewModel.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                if let error = viewModel.errorMessage {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Text(error)
                            .font(.subheadline)
                        Spacer()
                    }
                    .padding(12)
                    .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                }

                if let tweet = viewModel.resolvedTweet {
                    ResolvedTweetHeaderView(tweet: tweet)

                    let photoCount = tweet.media.filter { $0.kind == .photo }.count
                    if photoCount > 1 {
                        Button {
                            Task { await viewModel.downloadAllPhotos() }
                        } label: {
                            Label("一键下载全部 \(photoCount) 张无损原图", systemImage: "photo.stack")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }

                    ForEach(tweet.media) { item in
                        MediaItemCardView(tweet: tweet, item: item, viewModel: viewModel)
                    }
                } else if !viewModel.isResolving {
                    VStack(spacing: 10) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 34))
                            .foregroundStyle(XDCTheme.wechatGreen)
                        Text("小技巧：在 X App 中直接点「分享」")
                            .font(.headline)
                        Text("选择系统分享菜单中的 XDC，即可就地将动图转成微信表情包并自动记录到历史库。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") {
                    dismissKeyboard()
                }
            }
        }
    }

    private func dismissKeyboard() {
        isInputFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}
