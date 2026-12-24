@preconcurrency import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct GIFConversionOptions: Sendable, Equatable {
    public var maxBytes: Int?
    public var maxDimension: Int
    public var preferredFPS: Double?
    public var timeRange: ClosedRange<Double>?
    public var maxDurationSeconds: Double

    public init(
        maxBytes: Int? = WeChatSizePreset.recommended28MB.maxBytes,
        maxDimension: Int = WeChatSizePreset.recommended28MB.defaultMaxDimension,
        preferredFPS: Double? = nil,
        timeRange: ClosedRange<Double>? = nil,
        maxDurationSeconds: Double = 15.0
    ) {
        self.maxBytes = maxBytes
        self.maxDimension = maxDimension
        self.preferredFPS = preferredFPS
        self.timeRange = timeRange
        self.maxDurationSeconds = maxDurationSeconds
    }

    public static func forPreset(
        _ preset: WeChatSizePreset,
        frameRatePreset: GIFFrameRatePreset = .auto,
        timeRange: ClosedRange<Double>? = nil,
        maxDurationSeconds: Double = 15.0
    ) -> GIFConversionOptions {
        GIFConversionOptions(
            maxBytes: preset.maxBytes,
            maxDimension: preset.defaultMaxDimension,
            preferredFPS: frameRatePreset.targetFPS,
            timeRange: timeRange,
            maxDurationSeconds: maxDurationSeconds
        )
    }
}

public struct GIFConversionResult: Sendable {
    public let data: Data
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let frameCount: Int
    public let durationSeconds: Double
    public let fps: Double
    public let passesUsed: Int

    public init(
        data: Data,
        pixelWidth: Int,
        pixelHeight: Int,
        frameCount: Int,
        durationSeconds: Double,
        fps: Double,
        passesUsed: Int
    ) {
        self.data = data
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.frameCount = frameCount
        self.durationSeconds = durationSeconds
        self.fps = fps
        self.passesUsed = passesUsed
    }
}

public enum GIFConverterError: LocalizedError, Sendable {
    case noVideoTrack
    case invalidDuration
    case readerFailed(String)
    case noFramesExtracted
    case encodingFailed

    public var errorDescription: String? {
        switch self {
        case .noVideoTrack:
            return "视频中未检测到画面轨道"
        case .invalidDuration:
            return "视频时长无效，无法转换"
        case .readerFailed(let reason):
            return "视频硬件解码失败：\(reason)"
        case .noFramesExtracted:
            return "未能从视频中提取到有效画面帧"
        case .encodingFailed:
            return "GIF 编码失败"
        }
    }
}

public struct GIFConverter: Sendable {
    public init() {}

    /// Converts a local MP4/MOV video file into an infinite-loop WeChat-compatible GIF.
    /// Automatically adapts resolution and frame rate so output stays under `options.maxBytes`.
    public func convertVideoToGIF(
        videoURL: URL,
        options: GIFConversionOptions = GIFConversionOptions(),
        onProgress: (@Sendable (Double, String) -> Void)? = nil
    ) async throws -> GIFConversionResult {
        try await Task.detached(priority: .userInitiated) {
            let asset = AVURLAsset(url: videoURL)
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            guard let videoTrack = videoTracks.first else {
                throw GIFConverterError.noVideoTrack
            }

            let assetDuration = try await asset.load(.duration).seconds
            guard assetDuration.isFinite, assetDuration > 0.01 else {
                throw GIFConverterError.invalidDuration
            }

            let naturalSize = try await videoTrack.load(.naturalSize)
            let preferredTransform = try await videoTrack.load(.preferredTransform)
            let nominalFPS = Double(try await videoTrack.load(.nominalFrameRate))

            let orientation = Self.orientation(from: preferredTransform)
            let orientedSize: CGSize
            switch orientation {
            case .left, .right, .leftMirrored, .rightMirrored:
                orientedSize = CGSize(width: abs(naturalSize.height), height: abs(naturalSize.width))
            default:
                orientedSize = CGSize(width: abs(naturalSize.width), height: abs(naturalSize.height))
            }

            let startTime: Double
            let endTime: Double
            if let requestedRange = options.timeRange {
                startTime = max(0, min(requestedRange.lowerBound, assetDuration - 0.05))
                let cappedEnd = min(requestedRange.upperBound, startTime + options.maxDurationSeconds)
                endTime = max(startTime + 0.05, min(cappedEnd, assetDuration))
            } else {
                startTime = 0
                endTime = min(assetDuration, options.maxDurationSeconds)
            }
            let clipDuration = max(0.05, endTime - startTime)

            // Initial smart parameters based on clip duration & user FPS preference
            var targetMaxDim = options.maxDimension
            var targetFPS: Double
            let hasExplicitFPS = options.preferredFPS != nil
            if let preferredFPS = options.preferredFPS {
                targetFPS = min(max(preferredFPS, 5), 25)
            } else if clipDuration <= 4.0 {
                targetFPS = 20
            } else if clipDuration <= 8.0 {
                targetMaxDim = min(targetMaxDim, 420)
                targetFPS = 16
            } else {
                targetMaxDim = min(targetMaxDim, 360)
                targetFPS = 12
            }

            if nominalFPS > 1 {
                targetFPS = min(targetFPS, nominalFPS)
            }

            // Keep total frame count bounded for fast encoding & iOS Share Extension memory safety
            let maxAllowedFrames = 220.0
            if clipDuration * targetFPS > maxAllowedFrames {
                targetFPS = max(8.0, maxAllowedFrames / clipDuration)
            }

            onProgress?(0.1, "硬件解码视频帧…")

            let initialTargetSize = Self.scaledSize(from: orientedSize, maxDimension: targetMaxDim)

            let decodedFrames = try Self.extractFrames(
                asset: asset,
                videoTrack: videoTrack,
                orientation: orientation,
                targetSize: initialTargetSize,
                startTime: startTime,
                endTime: endTime,
                targetFPS: targetFPS
            ) { fraction in
                onProgress?(0.1 + fraction * 0.45, "硬件解码视频帧…")
            }

            guard !decodedFrames.isEmpty else {
                throw GIFConverterError.noFramesExtracted
            }

            // Encode & adaptively shrink until within maxBytes budget (up to 4 passes).
            // Prioritize shrinking resolution first so motion stays smooth instead of turning into a slideshow.
            var currentFrames = decodedFrames
            var currentSize = initialTargetSize
            let maxPasses = 4

            for pass in 1...maxPasses {
                let stageLabel = pass == 1 ? "编码 GIF 表情…" : "优化体积适配微信 (第 \(pass) 轮)…"
                onProgress?(0.55 + Double(pass - 1) * 0.1, stageLabel)

                let data = try Self.encodeGIF(frames: currentFrames)

                let withinBudget: Bool
                if let maxBytes = options.maxBytes {
                    withinBudget = data.count <= maxBytes
                } else {
                    withinBudget = true
                }

                if withinBudget || pass == maxPasses {
                    onProgress?(1.0, "转换完成")
                    let totalDur = max(0.05, currentFrames.reduce(0.0) { $0 + $1.delay })
                    let effectiveFPS = Double(currentFrames.count) / totalDur
                    let width = currentFrames.first?.image.width ?? Int(currentSize.width)
                    let height = currentFrames.first?.image.height ?? Int(currentSize.height)
                    return GIFConversionResult(
                        data: data,
                        pixelWidth: width,
                        pixelHeight: height,
                        frameCount: currentFrames.count,
                        durationSeconds: totalDur,
                        fps: effectiveFPS,
                        passesUsed: pass
                    )
                }

                // Oversized: compute adaptive shrink factor based on ratio of actual/budget
                let maxBytes = Double(options.maxBytes ?? data.count)
                let ratio = maxBytes / Double(max(data.count, 1))
                // Area scales roughly quadratically with linear dimension; shrink resolution first to preserve FPS
                let scaleFactor = min(0.84, max(0.56, sqrt(ratio) * 0.94))
                let nextMaxDim = max(160, Int(round(max(currentSize.width, currentSize.height) * scaleFactor)))
                let nextSize = Self.scaledSize(from: currentSize, maxDimension: nextMaxDim)

                // Only gently thin frames as a late fallback (never brutally halve FPS on Pass 2!)
                var workingFrames = currentFrames
                let alreadySmall = max(nextSize.width, nextSize.height) <= 240
                let shouldGentlyThin = (pass >= 3 || alreadySmall) && ratio < 0.72 && workingFrames.count > 24
                if shouldGentlyThin {
                    let keepFraction = hasExplicitFPS ? 0.80 : 0.75
                    workingFrames = Self.resampleFramesGently(workingFrames, keepFraction: keepFraction)
                }

                currentFrames = Self.resizeFrames(workingFrames, to: nextSize)
                currentSize = nextSize
            }

            throw GIFConverterError.encodingFailed
        }.value
    }

    /// Generates a crisp JPEG thumbnail from the first frame of a video file.
    public func generateVideoThumbnailJPEG(videoURL: URL, maxDimension: Int = 480) async -> Data? {
        let asset = AVURLAsset(url: videoURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxDimension, height: maxDimension)
        guard let cgImage = try? await generator.image(at: .zero).image else {
            return nil
        }
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.82]
        CGImageDestinationAddImage(dest, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutableData as Data
    }

    /// Reads basic metadata (duration, oriented dimensions) of a local video file.
    public func inspectVideo(url: URL) async throws -> (duration: Double, width: Int, height: Int) {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first else {
            throw GIFConverterError.noVideoTrack
        }
        let duration = try await asset.load(.duration).seconds
        let naturalSize = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let orient = Self.orientation(from: transform)
        switch orient {
        case .left, .right, .leftMirrored, .rightMirrored:
            return (duration, Int(abs(naturalSize.height)), Int(abs(naturalSize.width)))
        default:
            return (duration, Int(abs(naturalSize.width)), Int(abs(naturalSize.height)))
        }
    }

    // MARK: - Internal Pipeline

    private struct SampledFrame: @unchecked Sendable {
        let image: CGImage
        let delay: Double
    }

    private static func extractFrames(
        asset: AVURLAsset,
        videoTrack: AVAssetTrack,
        orientation: CGImagePropertyOrientation,
        targetSize: CGSize,
        startTime: Double,
        endTime: Double,
        targetFPS: Double,
        onProgress: (Double) -> Void
    ) throws -> [SampledFrame] {
        let frameInterval = max(0.04, 1.0 / targetFPS)
        let clipDuration = max(0.05, endTime - startTime)

        // Primary path: single-pass linear AVAssetReader (O(N), blazing fast hardware decode)
        if let reader = try? AVAssetReader(asset: asset) {
            let outputSettings: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
            ]
            let output = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: outputSettings)
            output.alwaysCopiesSampleData = false
            if reader.canAdd(output) {
                reader.add(output)
                reader.timeRange = CMTimeRange(
                    start: CMTime(seconds: startTime, preferredTimescale: 600),
                    duration: CMTime(seconds: clipDuration + 0.05, preferredTimescale: 600)
                )
                if reader.startReading() {
                    let ciContext = CIContext(options: [.useSoftwareRenderer: false])
                    var frames: [SampledFrame] = []
                    var sampleIndex = 0
                    var nextTargetPTS = startTime
                    var lastCapturedPTS: Double?
                    let snapTolerance = min(0.015, frameInterval * 0.35)

                    while let sampleBuffer = output.copyNextSampleBuffer() {
                        autoreleasepool {
                            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
                            guard pts.isFinite else { return }
                            if pts < startTime - 0.005 { return }
                            if pts > endTime + 0.02 { return }

                            if pts >= nextTargetPTS - snapTolerance || frames.isEmpty {
                                guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
                                if let cgImage = Self.renderScaledCGImage(
                                    from: pixelBuffer,
                                    orientation: orientation,
                                    targetSize: targetSize,
                                    ciContext: ciContext
                                ) {
                                    if let prevPTS = lastCapturedPTS, !frames.isEmpty {
                                        let actualDelta = max(0.04, min(0.5, pts - prevPTS))
                                        frames[frames.count - 1] = SampledFrame(
                                            image: frames[frames.count - 1].image,
                                            delay: actualDelta
                                        )
                                    }
                                    frames.append(SampledFrame(image: cgImage, delay: frameInterval))
                                    lastCapturedPTS = pts
                                    // Advance strictly on a uniform timeline grid to prevent 30->15fps drift
                                    while startTime + Double(sampleIndex) * frameInterval <= pts + snapTolerance {
                                        sampleIndex += 1
                                    }
                                    nextTargetPTS = startTime + Double(sampleIndex) * frameInterval
                                    let fraction = min(1.0, max(0.0, (pts - startTime) / clipDuration))
                                    onProgress(fraction)
                                }
                            }
                        }
                    }

                    if !frames.isEmpty {
                        return frames
                    }
                }
            }
        }

        // Fallback path: AVAssetImageGenerator
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = targetSize
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.03, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.03, preferredTimescale: 600)

        var fallbackFrames: [SampledFrame] = []
        var cursor = startTime
        while cursor <= endTime {
            autoreleasepool {
                let cmTime = CMTime(seconds: cursor, preferredTimescale: 600)
                if let img = try? generator.copyCGImage(at: cmTime, actualTime: nil) {
                    fallbackFrames.append(SampledFrame(image: img, delay: frameInterval))
                }
                let fraction = min(1.0, max(0.0, (cursor - startTime) / clipDuration))
                onProgress(fraction)
            }
            cursor += frameInterval
        }
        return fallbackFrames
    }

    private static func renderScaledCGImage(
        from pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation,
        targetSize: CGSize,
        ciContext: CIContext
    ) -> CGImage? {
        var ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        if orientation != .up {
            ciImage = ciImage.oriented(orientation)
        }
        let extent = ciImage.extent
        guard extent.width > 0, extent.height > 0 else { return nil }

        let scaleX = targetSize.width / extent.width
        let scaleY = targetSize.height / extent.height
        let translated = ciImage.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
        let scaled = translated.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        let targetRect = CGRect(origin: .zero, size: targetSize)
        return ciContext.createCGImage(scaled, from: targetRect)
    }

    private static func resizeFrames(_ frames: [SampledFrame], to targetSize: CGSize) -> [SampledFrame] {
        let width = max(2, Int(round(targetSize.width)))
        let height = max(2, Int(round(targetSize.height)))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        return frames.compactMap { frame in
            autoreleasepool {
                guard let ctx = CGContext(
                    data: nil,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                ) else {
                    return frame
                }
                ctx.interpolationQuality = .high
                ctx.draw(frame.image, in: CGRect(x: 0, y: 0, width: width, height: height))
                guard let resized = ctx.makeImage() else { return frame }
                return SampledFrame(image: resized, delay: frame.delay)
            }
        }
    }

    /// Gently thins frames by keeping `keepFraction` (e.g. 0.75 = keep 3 of 4 frames) and folding dropped
    /// frame durations into adjacent kept frames so playback timing remains accurate and smooth.
    private static func resampleFramesGently(_ frames: [SampledFrame], keepFraction: Double) -> [SampledFrame] {
        guard frames.count > 4, keepFraction > 0.2, keepFraction < 0.98 else { return frames }
        let targetCount = max(4, Int(round(Double(frames.count) * keepFraction)))
        guard targetCount < frames.count else { return frames }

        var result: [SampledFrame] = []
        result.reserveCapacity(targetCount)

        for slot in 0..<targetCount {
            let startIdx = Int(floor(Double(slot) * Double(frames.count) / Double(targetCount)))
            let endIdx = Int(floor(Double(slot + 1) * Double(frames.count) / Double(targetCount)))
            let clampedStart = min(startIdx, frames.count - 1)
            let clampedEnd = max(clampedStart + 1, min(endIdx, frames.count))
            var mergedDelay = 0.0
            for idx in clampedStart..<clampedEnd {
                mergedDelay += frames[idx].delay
            }
            result.append(SampledFrame(image: frames[clampedStart].image, delay: max(0.04, mergedDelay)))
        }
        return result
    }

    private static func encodeGIF(frames: [SampledFrame]) throws -> Data {
        guard !frames.isEmpty else {
            throw GIFConverterError.noFramesExtracted
        }
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.gif.identifier as CFString,
            frames.count,
            nil
        ) else {
            throw GIFConverterError.encodingFailed
        }

        let fileProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: 0
            ]
        ]
        CGImageDestinationSetProperties(destination, fileProperties as CFDictionary)

        // Error-diffused centisecond quantization so total GIF playback speed stays 100% synced
        // with original video duration without centisecond rounding drift or stutter.
        var targetElapsed: Double = 0
        var encodedElapsed: Double = 0

        for frame in frames {
            targetElapsed += max(0.04, frame.delay)
            let rawStep = targetElapsed - encodedElapsed
            let centiseconds = max(4, Int(round(rawStep * 100.0)))
            let safeDelay = Double(centiseconds) / 100.0
            encodedElapsed += safeDelay

            let frameProperties: [CFString: Any] = [
                kCGImagePropertyGIFDictionary: [
                    kCGImagePropertyGIFDelayTime: safeDelay,
                    kCGImagePropertyGIFUnclampedDelayTime: safeDelay
                ]
            ]
            CGImageDestinationAddImage(destination, frame.image, frameProperties as CFDictionary)
        }

        guard CGImageDestinationFinalize(destination) else {
            throw GIFConverterError.encodingFailed
        }
        var output = mutableData as Data
        // Apple ImageIO may emit "GIF87a" in the 6-byte header for opaque frames even when
        // writing GIF89a animation/loop extension blocks. Normalize to spec-compliant "GIF89a"
        // for strict third-party parsers such as WeChat.
        let gif87a = Data("GIF87a".utf8)
        let gif89a = Data("GIF89a".utf8)
        if frames.count > 1, output.starts(with: gif87a) {
            output.replaceSubrange(0..<6, with: gif89a)
        }
        return output
    }

    internal static func scaledSize(from source: CGSize, maxDimension: Int) -> CGSize {
        let w = max(2.0, source.width)
        let h = max(2.0, source.height)
        let maxSide = max(w, h)
        let limit = Double(max(64, maxDimension))
        let scale = maxSide > limit ? (limit / maxSide) : 1.0
        // Keep even dimensions cleanly
        let newW = max(2, Int(round(w * scale / 2.0)) * 2)
        let newH = max(2, Int(round(h * scale / 2.0)) * 2)
        return CGSize(width: newW, height: newH)
    }

    internal static func orientation(from transform: CGAffineTransform) -> CGImagePropertyOrientation {
        let a = transform.a
        let b = transform.b
        let c = transform.c
        let d = transform.d

        if a > 0.5 && d > 0.5 { return .up }
        if a < -0.5 && d < -0.5 { return .down }
        if b > 0.5 && c < -0.5 { return .right }
        if b < -0.5 && c > 0.5 { return .left }
        if a < -0.5 && d > 0.5 { return .upMirrored }
        if a > 0.5 && d < -0.5 { return .downMirrored }
        if b > 0.5 && c > 0.5 { return .rightMirrored }
        if b < -0.5 && c < -0.5 { return .leftMirrored }
        return .up
    }
}
