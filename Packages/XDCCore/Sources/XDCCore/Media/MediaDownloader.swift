import Foundation

public enum MediaDownloaderError: LocalizedError, Sendable {
    case httpError(Int)
    case emptyPayload
    case networkFailure(String)

    public var errorDescription: String? {
        switch self {
        case .httpError(let code):
            return "媒体下载失败 (HTTP \(code))"
        case .emptyPayload:
            return "下载的媒体文件为空"
        case .networkFailure(let message):
            return "下载中断：\(message)"
        }
    }
}

public actor MediaDownloader {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// Downloads remote media to a temporary file URL with progress callbacks (`0.0 ... 1.0`).
    public func downloadToTemporaryFile(
        from url: URL,
        preferredExtension: String,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> URL {
        var request = URLRequest(url: url)
        request.timeoutInterval = 90
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")

        let destinationURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("xdc_dl_\(UUID().uuidString).\(preferredExtension)")

        do {
            let (asyncBytes, response) = try await session.bytes(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw MediaDownloaderError.httpError(http.statusCode)
            }

            let expectedLength = response.expectedContentLength
            FileManager.default.createFile(atPath: destinationURL.path, contents: nil)
            let handle = try FileHandle(forWritingTo: destinationURL)
            defer {
                try? handle.close()
            }

            var buffer = Data()
            buffer.reserveCapacity(65_536)
            var totalReceived: Int64 = 0
            var lastReportedProgress: Double = -1

            for try await byte in asyncBytes {
                buffer.append(byte)
                if buffer.count >= 65_536 {
                    try handle.write(contentsOf: buffer)
                    totalReceived += Int64(buffer.count)
                    buffer.removeAll(keepingCapacity: true)
                    if expectedLength > 0 {
                        let progress = min(1.0, Double(totalReceived) / Double(expectedLength))
                        if progress - lastReportedProgress >= 0.03 {
                            lastReportedProgress = progress
                            onProgress?(progress)
                        }
                    }
                }
            }

            if !buffer.isEmpty {
                try handle.write(contentsOf: buffer)
                totalReceived += Int64(buffer.count)
            }

            guard totalReceived > 0 else {
                try? FileManager.default.removeItem(at: destinationURL)
                throw MediaDownloaderError.emptyPayload
            }

            onProgress?(1.0)
            return destinationURL
        } catch let error as MediaDownloaderError {
            try? FileManager.default.removeItem(at: destinationURL)
            throw error
        } catch {
            try? FileManager.default.removeItem(at: destinationURL)
            throw MediaDownloaderError.networkFailure(error.localizedDescription)
        }
    }
}
