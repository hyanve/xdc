import Foundation
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
import Photos
#endif

/// Native `FileDocument` wrapper for SwiftUI `.fileExporter` so iOS can save GIF / MP4 / photos
/// directly into the Files app without going through the system Share Sheet.
public struct ExportableMediaDocument: FileDocument {
    public static var readableContentTypes: [UTType] {
        [.gif, .mpeg4Movie, .jpeg, .png, .webP, .data]
    }

    public let fileURL: URL
    public let contentType: UTType

    public init(fileURL: URL, kind: HistoryAssetKind) {
        self.fileURL = fileURL
        switch kind {
        case .gif:
            self.contentType = .gif
        case .video:
            self.contentType = .mpeg4Movie
        case .photo:
            let ext = fileURL.pathExtension.lowercased()
            if ext == "png" {
                self.contentType = .png
            } else if ext == "webp" {
                self.contentType = .webP
            } else {
                self.contentType = .jpeg
            }
        }
    }

    public init(configuration: ReadConfiguration) throws {
        throw CocoaError(.fileReadUnsupportedScheme)
    }

    public func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try FileWrapper(url: fileURL, options: .immediate)
    }
}

public enum PlatformActionError: LocalizedError, Sendable {
    case fileMissing
    case photoLibraryDenied
    case saveFailed(String)

    public var errorDescription: String? {
        switch self {
        case .fileMissing:
            return "本地缓存文件不存在，请重新下载"
        case .photoLibraryDenied:
            return "没有系统相册写入权限，请在系统设置中允许 XDC 添加照片"
        case .saveFailed(let reason):
            return "保存失败：\(reason)"
        }
    }
}

@MainActor
public enum WeChatStickerBridge {
    /// Reads plain string or URL text currently on the system clipboard (used for pasting X links).
    public static func readClipboardString() -> String? {
        #if os(macOS)
        return NSPasteboard.general.string(forType: .string)
        #elseif os(iOS)
        if let url = UIPasteboard.general.url {
            return url.absoluteString
        }
        return UIPasteboard.general.string
        #else
        return nil
        #endif
    }

    /// Exports the local file:
    /// - macOS: Presents `NSSavePanel` to save directly to disk.
    /// - iOS: Saves directly into Apple Photos preserving animated GIF / video / lossless image bytes.
    public static func exportMedia(fileURL: URL, kind: HistoryAssetKind) async throws -> String {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw PlatformActionError.fileMissing
        }

        #if os(macOS)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = fileURL.lastPathComponent
        panel.canCreateDirectories = true
        switch kind {
        case .gif:
            panel.allowedContentTypes = [.gif]
        case .video:
            panel.allowedContentTypes = [.mpeg4Movie]
        case .photo:
            panel.allowedContentTypes = [.jpeg, .png, .webP]
        }
        let response = panel.runModal()
        guard response == .OK, let dest = panel.url else {
            return "已取消保存"
        }
        if FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.copyItem(at: fileURL, to: dest)
        return "已保存到 \(dest.lastPathComponent)"

        #elseif os(iOS)
        let status = await Self.requestPhotoAddAuthorization()
        guard status == .authorized || status == .limited else {
            throw PlatformActionError.photoLibraryDenied
        }

        try await Self.saveAssetToPhotoLibrary(fileURL: fileURL, kind: kind)

        switch kind {
        case .gif: return "已将动图 GIF 存入系统相册"
        case .video: return "已将原清视频存入系统相册"
        case .photo: return "已将无损原图存入系统相册"
        }
        #endif
    }

    #if os(iOS)
    private nonisolated static func requestPhotoAddAuthorization() async -> PHAuthorizationStatus {
        await PHPhotoLibrary.requestAuthorization(for: .addOnly)
    }

    /// MUST be `nonisolated`: PhotoKit executes `performChanges` on a private background XPC thread.
    private nonisolated static func saveAssetToPhotoLibrary(fileURL: URL, kind: HistoryAssetKind) async throws {
        let gifData: Data? = (kind == .gif) ? try Data(contentsOf: fileURL) : nil
        let filename = fileURL.lastPathComponent

        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = filename
            options.shouldMoveFile = false

            switch kind {
            case .gif:
                options.uniformTypeIdentifier = UTType.gif.identifier
                if let gifData {
                    request.addResource(with: .photo, data: gifData, options: options)
                } else {
                    request.addResource(with: .photo, fileURL: fileURL, options: options)
                }
            case .photo:
                request.addResource(with: .photo, fileURL: fileURL, options: options)
            case .video:
                request.addResource(with: .video, fileURL: fileURL, options: options)
            }
        }
    }
    #endif

    #if os(macOS)
    public static func revealInFinder(fileURL: URL) {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }

        if let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first {
            NSApp.yieldActivation(to: finder)
            finder.activate(options: [.activateAllWindows])
        }
        NSWorkspace.shared.activateFileViewerSelecting([fileURL])

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            if let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first {
                NSApp.yieldActivation(to: finder)
                finder.activate(options: [.activateAllWindows])
            }
        }
    }
    #endif
}
