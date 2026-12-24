@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import XDCCore

// MARK: - Mock Fetcher

private struct MockFetcher: NetworkDataFetching {
    let handler: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await handler(request)
    }
}

private func httpResponse(url: URL, statusCode: Int) -> HTTPURLResponse {
    HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
}

// MARK: - URL Parser Tests

@Suite("TweetURLParser Tests")
struct TweetURLParserTests {
    @Test("Extracts tweet ID and username from x.com, twitter.com, fxtwitter, and mixed Chinese share text")
    func parseVariousInputs() throws {
        let cases: [(String, String, String?)] = [
            ("https://x.com/elonmusk/status/1847291047123456789?s=46&t=abc", "1847291047123456789", "elonmusk"),
            ("https://twitter.com/jack/status/20", "20", "jack"),
            ("快看这个超好笑动图 https://fxtwitter.com/cats/status/1234567890123456 哈哈", "1234567890123456", "cats"),
            ("https://vxtwitter.com/i/status/9876543210987654", "9876543210987654", nil),
            ("https://fixupx.com/meme_account/statuses/1122334455667788", "1122334455667788", "meme_account"),
            ("https://fx.mycustomdomain.dev/demo/status/5566778899001122", "5566778899001122", "demo"),
            ("1847291047123456789", "1847291047123456789", nil)
        ]

        for (input, expectedID, expectedUser) in cases {
            let parsed = try TweetURLParser.parse(input)
            #expect(parsed.tweetID == expectedID)
            #expect(parsed.username == expectedUser)
        }
    }

    @Test("Rejects non-tweet inputs")
    func rejectInvalidInputs() {
        #expect(throws: TweetURLParserError.self) {
            _ = try TweetURLParser.parse("https://example.com/hello")
        }
        #expect(throws: TweetURLParserError.self) {
            _ = try TweetURLParser.parse("   ")
        }
    }

    @Test("Upgrades pbs.twimg.com photos to name=orig")
    func upgradePhotoToOrig() {
        let largeURL = URL(string: "https://pbs.twimg.com/media/AbCdEf.jpg?format=jpg&name=large")!
        let upgraded = TweetURLParser.upgradedOriginalPhotoURL(largeURL)
        #expect(upgraded.absoluteString.contains("name=orig"))
        #expect(!upgraded.absoluteString.contains("name=large"))

        let bareURL = URL(string: "https://pbs.twimg.com/media/AbCdEf.png")!
        let upgradedBare = TweetURLParser.upgradedOriginalPhotoURL(bareURL)
        #expect(upgradedBare.absoluteString.contains("name=orig"))
    }
}

// MARK: - Resolver Tests

@Suite("TweetResolver Tests")
struct TweetResolverTests {
    @Test("Uses configurable custom FxEmbed base URL and decodes GIF, photos, and best MP4 variant")
    func customFxEmbedResolution() async throws {
        let sampleJSON = """
        {
          "code": 200,
          "message": "OK",
          "tweet": {
            "id": "1888888888888888888",
            "url": "https://x.com/testuser/status/1888888888888888888",
            "text": "Test mixed media tweet",
            "author": {
              "name": "Test User",
              "screen_name": "testuser",
              "avatar_url": "https://pbs.twimg.com/profile_images/1.jpg"
            },
            "created_timestamp": 1730000000,
            "media": {
              "all": [
                {
                  "type": "gif",
                  "url": "https://video.twimg.com/tweet_video/sample_gif.mp4",
                  "thumbnail_url": "https://pbs.twimg.com/tweet_video_thumb/sample_gif.jpg",
                  "width": 498,
                  "height": 280,
                  "duration": 3.2
                },
                {
                  "type": "photo",
                  "url": "https://pbs.twimg.com/media/photo1.jpg?name=medium",
                  "width": 2048,
                  "height": 1365
                },
                {
                  "type": "video",
                  "url": "https://video.twimg.com/ext_tw_video/fallback.mp4",
                  "thumbnail_url": "https://pbs.twimg.com/ext_tw_video_thumb/v.jpg",
                  "width": 1280,
                  "height": 720,
                  "duration": 14.5,
                  "variants": [
                    { "content_type": "application/x-mpegURL", "url": "https://video.twimg.com/playlist.m3u8" },
                    { "content_type": "video/mp4", "bitrate": 832000, "url": "https://video.twimg.com/low.mp4" },
                    { "content_type": "video/mp4", "bitrate": 2176000, "url": "https://video.twimg.com/high.mp4" }
                  ]
                }
              ]
            }
          }
        }
        """

        let requestedURLBox = LockedBox<URL?>(nil)
        let fetcher = MockFetcher { request in
            requestedURLBox.set(request.url)
            return (Data(sampleJSON.utf8), httpResponse(url: request.url!, statusCode: 200))
        }

        let resolver = TweetResolver(fetcher: fetcher)
        let customSettings = AppSettingsSnapshot(
            fxEmbedBaseURL: "https://api.fx.my-self-host.dev/",
            enableSyndicationFallback: false
        )

        let resolved = try await resolver.resolve(
            input: "https://x.com/testuser/status/1888888888888888888",
            settings: customSettings
        )

        #expect(requestedURLBox.get()?.absoluteString == "https://api.fx.my-self-host.dev/testuser/status/1888888888888888888")
        #expect(resolved.resolverSource == .fxEmbed)
        #expect(resolved.media.count == 3)
        #expect(resolved.media[0].kind == .animatedGIF)
        #expect(resolved.media[1].kind == .photo)
        #expect(resolved.media[1].sourceURL.absoluteString.contains("name=orig"))
        #expect(resolved.media[2].kind == .video)
        #expect(resolved.media[2].sourceURL.absoluteString == "https://video.twimg.com/high.mp4")
    }

    @Test("Falls back to quoted tweet media when outer tweet has text only")
    func quoteTweetFallback() async throws {
        let json = """
        {
          "code": 200,
          "message": "OK",
          "tweet": {
            "id": "1001",
            "text": "哈哈哈太真实了",
            "author": { "name": "Quoter", "screen_name": "quoter" },
            "quote": {
              "id": "1000",
              "text": "original meme",
              "media": {
                "videos": [
                  {
                    "type": "gif",
                    "url": "https://video.twimg.com/tweet_video/quoted.mp4",
                    "width": 400,
                    "height": 400,
                    "duration": 2.1
                  }
                ]
              }
            }
          }
        }
        """
        let fetcher = MockFetcher { request in
            (Data(json.utf8), httpResponse(url: request.url!, statusCode: 200))
        }
        let resolver = TweetResolver(fetcher: fetcher)
        let resolved = try await resolver.resolve(input: "https://x.com/quoter/status/1001", settings: AppSettingsSnapshot())
        #expect(resolved.isFromQuotedTweet == true)
        #expect(resolved.media.count == 1)
        #expect(resolved.media[0].kind == .animatedGIF)
    }

    @Test("Automatically falls back to X Syndication when FxEmbed returns 502")
    func syndicationFallback() async throws {
        let syndicationJSON = """
        {
          "id_str": "1880000000000000001",
          "text": "Fallback works",
          "user": { "name": "Backup Author", "screen_name": "backup_user" },
          "mediaDetails": [
            {
              "type": "animated_gif",
              "media_url_https": "https://pbs.twimg.com/tweet_video_thumb/abc.jpg",
              "original_info": { "width": 480, "height": 360 },
              "video_info": {
                "duration_millis": 2500,
                "variants": [
                  { "bitrate": 0, "content_type": "video/mp4", "url": "https://video.twimg.com/tweet_video/abc.mp4" }
                ]
              }
            }
          ]
        }
        """

        let fetcher = MockFetcher { request in
            let host = request.url?.host ?? ""
            if host.contains("fxtwitter") {
                return (Data(#"{"code":502,"message":"Bad Gateway"}"#.utf8), httpResponse(url: request.url!, statusCode: 502))
            }
            return (Data(syndicationJSON.utf8), httpResponse(url: request.url!, statusCode: 200))
        }

        let resolver = TweetResolver(fetcher: fetcher)
        let resolved = try await resolver.resolve(
            input: "https://x.com/backup_user/status/1880000000000000001",
            settings: AppSettingsSnapshot(enableSyndicationFallback: true)
        )

        #expect(resolved.resolverSource == .syndication)
        #expect(resolved.media.count == 1)
        #expect(resolved.media[0].kind == .animatedGIF)
        #expect(resolved.media[0].sourceURL.absoluteString == "https://video.twimg.com/tweet_video/abc.mp4")
    }
}

// MARK: - GIF Converter Tests

@Suite("GIFConverter Tests")
struct GIFConverterTests {
    @Test("Converts synthetic MP4 into valid looping GIF89a and converges under strict WeChat byte budget")
    func convertSyntheticMP4AndCompress() async throws {
        let videoURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("xdc_test_\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: videoURL) }

        try createSyntheticMP4(at: videoURL, width: 640, height: 360, fps: 15, frameCount: 30)

        let converter = GIFConverter()

        // Pass A: Standard WeChat 2.8MB budget
        let normalResult = try await converter.convertVideoToGIF(
            videoURL: videoURL,
            options: GIFConversionOptions.forPreset(.recommended28MB)
        )

        #expect(normalResult.data.count > 1000)
        #expect(normalResult.data.count <= 2_800_000)
        #expect(normalResult.frameCount >= 10)
        #expect(normalResult.pixelWidth <= 480)

        // Verify GIF89a magic header
        let header = String(decoding: normalResult.data.prefix(6), as: UTF8.self)
        #expect(header == "GIF89a")

        // Verify ImageIO metadata: infinite loop count == 0 and valid frame delays >= 0.04s
        let source = try #require(CGImageSourceCreateWithData(normalResult.data as CFData, nil))
        let props = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        let gifDict = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let loopCount = gifDict?[kCGImagePropertyGIFLoopCount] as? Int
        #expect(loopCount == 0)

        let frame0Props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let frame0GIF = frame0Props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let delay = frame0GIF?[kCGImagePropertyGIFDelayTime] as? Double ?? 0
        #expect(delay >= 0.04)

        // Pass B: Tight budget to verify multi-pass adaptive shrinkage while preserving smooth FPS
        let tightBudget = max(40_000, normalResult.data.count / 2)
        let compressedResult = try await converter.convertVideoToGIF(
            videoURL: videoURL,
            options: GIFConversionOptions(maxBytes: tightBudget, maxDimension: 480)
        )
        #expect(compressedResult.data.count < normalResult.data.count)
        #expect(compressedResult.passesUsed >= 2)
        #expect(compressedResult.fps >= 10.0)
    }

    @Test("Supports explicit 25 fps high-smoothness preset on 30fps video without dropping to 15fps")
    func highFrameRateSmoothness() async throws {
        let videoURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("xdc_fps_test_\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: videoURL) }

        // 2 seconds @ 30fps = 60 frames
        try createSyntheticMP4(at: videoURL, width: 480, height: 270, fps: 30, frameCount: 60)

        let converter = GIFConverter()
        let result = try await converter.convertVideoToGIF(
            videoURL: videoURL,
            options: GIFConversionOptions.forPreset(.recommended28MB, frameRatePreset: .fps25)
        )
        #expect(result.frameCount >= 40)
        #expect(result.fps >= 20.0)
    }

    private func createSyntheticMP4(at url: URL, width: Int, height: Int, fps: Int32, frameCount: Int) throws {
        // Prefer H.264 MP4; if sandbox blocks hardware H.264 encoder XPC, fall back to software JPEG QuickTime container
        do {
            try writeSyntheticVideo(at: url, fileType: .mp4, codec: .h264, width: width, height: height, fps: fps, frameCount: frameCount)
        } catch {
            try? FileManager.default.removeItem(at: url)
            try writeSyntheticVideo(at: url, fileType: .mov, codec: .jpeg, width: width, height: height, fps: fps, frameCount: frameCount)
        }
    }

    private func writeSyntheticVideo(
        at url: URL,
        fileType: AVFileType,
        codec: AVVideoCodecType,
        width: Int,
        height: Int,
        fps: Int32,
        frameCount: Int
    ) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: fileType)
        let settings: [String: Any] = [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attrs)
        writer.add(input)
        guard writer.startWriting() else {
            throw writer.error ?? GIFConverterError.encodingFailed
        }
        writer.startSession(atSourceTime: .zero)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        for i in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                Thread.sleep(forTimeInterval: 0.005)
            }
            var pixelBuffer: CVPixelBuffer?
            let status: CVReturn
            if let pool = adaptor.pixelBufferPool {
                status = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer)
            } else {
                status = CVPixelBufferCreate(
                    kCFAllocatorDefault,
                    width,
                    height,
                    kCVPixelFormatType_32BGRA,
                    nil,
                    &pixelBuffer
                )
            }
            guard status == kCVReturnSuccess, let pb = pixelBuffer else {
                throw writer.error ?? GIFConverterError.encodingFailed
            }

            CVPixelBufferLockBaseAddress(pb, [])
            if let ctx = CGContext(
                data: CVPixelBufferGetBaseAddress(pb),
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) {
                let progress = CGFloat(i) / CGFloat(max(frameCount - 1, 1))
                ctx.setFillColor(red: 0.1 + 0.7 * progress, green: 0.25, blue: 0.9 - 0.6 * progress, alpha: 1.0)
                ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

                for stripe in 0..<12 {
                    let x = (CGFloat(stripe) * 60 + progress * 180).truncatingRemainder(dividingBy: CGFloat(width))
                    ctx.setFillColor(red: CGFloat(stripe % 3) * 0.4, green: 0.85 - progress * 0.4, blue: 0.3, alpha: 1.0)
                    ctx.fillEllipse(in: CGRect(x: x, y: CGFloat((stripe * 29) % (height - 60)), width: 64, height: 64))
                }
            }
            CVPixelBufferUnlockBaseAddress(pb, [])

            let pts = CMTime(value: CMTimeValue(i), timescale: fps)
            if !adaptor.append(pb, withPresentationTime: pts) {
                throw writer.error ?? GIFConverterError.encodingFailed
            }
        }

        input.markAsFinished()
        let semaphore = DispatchSemaphore(value: 0)
        writer.finishWriting {
            semaphore.signal()
        }
        semaphore.wait()
        if writer.status != .completed {
            throw writer.error ?? GIFConverterError.encodingFailed
        }
    }
}

// MARK: - HistoryStore Tests

@Suite("HistoryStore Tests")
struct HistoryStoreTests {
    @Test("Persists records across instances, deduplicates updates, and cleans up files")
    @MainActor
    func persistenceAndCleanup() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("xdc_history_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = HistoryStore(rootDirectory: tempRoot)
        let tweet = ResolvedTweet(
            id: "424242",
            canonicalURL: URL(string: "https://x.com/alice/status/424242")!,
            text: "Meme sticker",
            author: TweetAuthor(name: "Alice", screenName: "alice"),
            media: [
                TweetMediaItem(
                    id: "424242-0-gif",
                    index: 0,
                    kind: .animatedGIF,
                    sourceURL: URL(string: "https://video.twimg.com/tweet_video/test.mp4")!
                )
            ],
            resolverSource: .fxEmbed
        )

        let first = try store.saveAsset(
            tweet: tweet,
            media: tweet.media[0],
            assetKind: .gif,
            data: Data(repeating: 0xAB, count: 2048),
            fileExtension: "gif",
            pixelWidth: 400,
            pixelHeight: 300,
            frameCount: 24
        )
        #expect(store.records.count == 1)
        #expect(store.totalCacheBytes == 2048)
        let firstURL = store.fileURL(for: first)
        #expect(FileManager.default.fileExists(atPath: firstURL.path))

        // Saving same (tweetID, mediaIndex, assetKind) replaces older file and deduplicates
        let second = try store.saveAsset(
            tweet: tweet,
            media: tweet.media[0],
            assetKind: .gif,
            data: Data(repeating: 0xCD, count: 4096),
            fileExtension: "gif",
            pixelWidth: 480,
            pixelHeight: 360,
            frameCount: 30
        )
        #expect(store.records.count == 1)
        #expect(store.records[0].id == second.id)
        #expect(!FileManager.default.fileExists(atPath: firstURL.path))
        #expect(store.totalCacheBytes == 4096)

        // Reload in a brand-new instance simulating app relaunch / Share Extension sync
        let reloaded = HistoryStore(rootDirectory: tempRoot)
        #expect(reloaded.records.count == 1)
        #expect(reloaded.records[0].tweetID == "424242")
        #expect(reloaded.records[0].frameCount == 30)

        // Clear all deletes records and files
        reloaded.clearAll()
        #expect(reloaded.records.isEmpty)
        #expect(reloaded.totalCacheBytes == 0)
    }

    @Test("Batch delete removes only selected records and files and syncs WorkspaceViewModel")
    @MainActor
    func batchDeleteAndWorkspaceSync() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("xdc_batch_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = HistoryStore(rootDirectory: tempRoot)
        let item0 = TweetMediaItem(
            id: "9001-0-photo",
            index: 0,
            kind: .photo,
            sourceURL: URL(string: "https://pbs.twimg.com/media/a.jpg?name=orig")!
        )
        let item1 = TweetMediaItem(
            id: "9001-1-photo",
            index: 1,
            kind: .photo,
            sourceURL: URL(string: "https://pbs.twimg.com/media/b.jpg?name=orig")!
        )
        let item2 = TweetMediaItem(
            id: "9001-2-photo",
            index: 2,
            kind: .photo,
            sourceURL: URL(string: "https://pbs.twimg.com/media/c.jpg?name=orig")!
        )
        let tweet = ResolvedTweet(
            id: "9001",
            canonicalURL: URL(string: "https://x.com/bob/status/9001")!,
            text: "Three photos",
            author: TweetAuthor(name: "Bob", screenName: "bob"),
            media: [item0, item1, item2],
            resolverSource: .fxEmbed
        )

        let rec0 = try store.saveAsset(tweet: tweet, media: item0, assetKind: .photo, data: Data(repeating: 1, count: 1000), fileExtension: "jpg")
        let rec1 = try store.saveAsset(tweet: tweet, media: item1, assetKind: .photo, data: Data(repeating: 2, count: 2000), fileExtension: "jpg")
        let rec2 = try store.saveAsset(tweet: tweet, media: item2, assetKind: .photo, data: Data(repeating: 3, count: 3000), fileExtension: "jpg")

        let vm = WorkspaceViewModel(history: store)
        vm.resolvedTweet = tweet
        vm.mediaStates[item0.id] = .ready(rec0)
        vm.mediaStates[item1.id] = .ready(rec1)
        vm.mediaStates[item2.id] = .ready(rec2)

        // Batch delete rec0 and rec1: rec2 remains ready, rec0/rec1 reset to idle, resolvedTweet stays
        store.delete(ids: [rec0.id, rec1.id])
        #expect(store.records.count == 1)
        #expect(store.records[0].id == rec2.id)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL(for: rec0).path))
        #expect(!FileManager.default.fileExists(atPath: store.fileURL(for: rec1).path))
        #expect(FileManager.default.fileExists(atPath: store.fileURL(for: rec2).path))
        #expect(store.totalCacheBytes == 3000)

        #expect(vm.resolvedTweet?.id == "9001")
        #expect(vm.mediaStates[item0.id] == .idle)
        #expect(vm.mediaStates[item1.id] == .idle)
        #expect(vm.mediaStates[item2.id] == .ready(rec2))

        // Deleting the last remaining ready item clears resolvedTweet so no stale broken card remains
        store.delete(rec2)
        #expect(store.records.isEmpty)
        #expect(vm.resolvedTweet == nil)
        #expect(vm.mediaStates.isEmpty)
    }
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) {
        self.value = value
    }

    func set(_ newValue: T) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func get() -> T {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
