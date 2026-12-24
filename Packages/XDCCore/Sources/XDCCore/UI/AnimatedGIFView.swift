import SwiftUI
import ImageIO

#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// Renders a local `.gif` file smoothly with real frame animation on both macOS and iOS.
public struct AnimatedGIFView: View {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public var body: some View {
        #if os(macOS)
        MacAnimatedGIFRepresentable(url: url)
        #elseif os(iOS)
        IOSAnimatedGIFRepresentable(url: url)
        #endif
    }
}

/// Renders a local static image file cleanly on both macOS and iOS.
public struct LocalImageView: View {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public var body: some View {
        #if os(macOS)
        if let nsImage = NSImage(contentsOf: url) {
            Image(nsImage: nsImage)
                .resizable()
                .scaledToFit()
        } else {
            placeholder
        }
        #elseif os(iOS)
        if let uiImage = UIImage(contentsOfFile: url.path) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFit()
        } else {
            placeholder
        }
        #endif
    }

    private var placeholder: some View {
        ZStack {
            Color.secondary.opacity(0.12)
            Image(systemName: "photo")
                .foregroundStyle(.secondary)
        }
    }
}

#if os(macOS)
private struct MacAnimatedGIFRepresentable: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSImageView {
        let imageView = NSImageView()
        imageView.animates = true
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        imageView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        imageView.image = NSImage(contentsOf: url)
        return imageView
    }

    func updateNSView(_ nsView: NSImageView, context: Context) {
        if context.coordinator.currentURL != url {
            context.coordinator.currentURL = url
            nsView.image = NSImage(contentsOf: url)
            nsView.animates = true
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url)
    }

    final class Coordinator {
        var currentURL: URL
        init(url: URL) { self.currentURL = url }
    }
}
#endif

#if os(iOS)
private struct IOSAnimatedGIFRepresentable: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> UIImageView {
        let imageView = UIImageView()
        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        imageView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        context.coordinator.load(url: url, into: imageView)
        return imageView
    }

    func updateUIView(_ uiView: UIImageView, context: Context) {
        if context.coordinator.currentURL != url {
            context.coordinator.load(url: url, into: uiView)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    @MainActor
    final class Coordinator {
        var currentURL: URL?
        private var loadTask: Task<Void, Never>?

        func load(url: URL, into imageView: UIImageView) {
            currentURL = url
            loadTask?.cancel()
            loadTask = Task {
                let animated = await Task.detached(priority: .userInitiated) {
                    Self.decodeAnimatedUIImage(from: url)
                }.value
                guard !Task.isCancelled else { return }
                imageView.image = animated
            }
        }

        private nonisolated static func decodeAnimatedUIImage(from url: URL) -> UIImage? {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                return UIImage(contentsOfFile: url.path)
            }
            let count = CGImageSourceGetCount(source)
            guard count > 1 else {
                return UIImage(contentsOfFile: url.path)
            }

            var images: [UIImage] = []
            images.reserveCapacity(count)
            var totalDuration: Double = 0

            for idx in 0..<count {
                if let cgImage = CGImageSourceCreateImageAtIndex(source, idx, nil) {
                    images.append(UIImage(cgImage: cgImage))
                }
                let delay = frameDelay(source: source, index: idx)
                totalDuration += delay
            }

            guard !images.isEmpty else { return nil }
            return UIImage.animatedImage(with: images, duration: max(0.2, totalDuration))
        }

        private nonisolated static func frameDelay(source: CGImageSource, index: Int) -> Double {
            guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let gifProps = props[kCGImagePropertyGIFDictionary] as? [CFString: Any] else {
                return 0.08
            }
            if let unclamped = gifProps[kCGImagePropertyGIFUnclampedDelayTime] as? Double, unclamped >= 0.02 {
                return unclamped
            }
            if let delay = gifProps[kCGImagePropertyGIFDelayTime] as? Double, delay >= 0.02 {
                return delay
            }
            return 0.08
        }
    }
}
#endif
