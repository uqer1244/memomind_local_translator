import Foundation

enum CoreMLDownloadError: LocalizedError {
    case badStatusCode(label: String, statusCode: Int)
    case missingFileLocation(label: String)
    case emptyDownload(label: String)

    var errorDescription: String? {
        switch self {
        case .badStatusCode(let label, let code):
            return "다운로드 실패 (\(code)): \(label)"
        case .missingFileLocation(let label):
            return "임시 다운로드 파일 누락: \(label)"
        case .emptyDownload(let label):
            return "다운로드된 파일이 비어 있습니다: \(label)"
        }
    }
}

/// Reusable Foundation-only streaming download helper with live byte-level progress.
/// Safe for large CoreML weight files (e.g., 1.8 GB+ `weight.bin`) without holding data in RAM.
enum CoreMLDownloadHelper {
    typealias ProgressHandler = @Sendable (_ fraction: Double, _ bytesWritten: Int64, _ totalBytesExpected: Int64) -> Void

    static func downloadFile(
        from url: URL,
        to destination: URL,
        label: String,
        progress: @escaping ProgressHandler
    ) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

        let tempLocation = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            let delegate = DownloadSessionDelegate(
                label: label,
                progress: progress,
                continuation: continuation
            )
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 60
            config.timeoutIntervalForResource = 1800
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            delegate.session = session
            let task = session.downloadTask(with: url)
            task.resume()
        }

        defer {
            try? fm.removeItem(at: tempLocation)
        }

        guard let attrs = try? fm.attributesOfItem(atPath: tempLocation.path),
              let size = attrs[.size] as? NSNumber,
              size.int64Value > 0 else {
            throw CoreMLDownloadError.emptyDownload(label: label)
        }

        let stagingURL = destination.appendingPathExtension("download.tmp")
        if fm.fileExists(atPath: stagingURL.path) {
            try? fm.removeItem(at: stagingURL)
        }
        try fm.moveItem(at: tempLocation, to: stagingURL)

        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: stagingURL)
        } else {
            try fm.moveItem(at: stagingURL, to: destination)
        }
    }

    static func formatMB(_ bytes: Int64) -> String {
        let mb = Double(bytes) / (1024.0 * 1024.0)
        return String(format: "%.1f MB", mb)
    }

    private final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let label: String
        private let progress: ProgressHandler
        private var continuation: CheckedContinuation<URL, Error>?
        private let lock = NSLock()
        private var lastReportedTime: CFAbsoluteTime = 0
        private var retainedTempURL: URL?
        private var storedError: Error?
        var session: URLSession?

        init(
            label: String,
            progress: @escaping ProgressHandler,
            continuation: CheckedContinuation<URL, Error>
        ) {
            self.label = label
            self.progress = progress
            self.continuation = continuation
        }

        private func finish(with result: Result<URL, Error>) {
            lock.lock()
            guard let cont = continuation else {
                lock.unlock()
                return
            }
            continuation = nil
            let s = session
            session = nil
            lock.unlock()

            s?.finishTasksAndInvalidate()
            cont.resume(with: result)
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didWriteData bytesWritten: Int64,
            totalBytesWritten: Int64,
            totalBytesExpectedToWrite: Int64
        ) {
            let now = CFAbsoluteTimeGetCurrent()
            let done = totalBytesExpectedToWrite > 0 && totalBytesWritten >= totalBytesExpectedToWrite
            lock.lock()
            let shouldReport = done || (now - lastReportedTime) >= 0.12
            if shouldReport {
                lastReportedTime = now
            }
            lock.unlock()

            if shouldReport {
                let fraction: Double
                if totalBytesExpectedToWrite > 0 {
                    fraction = min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
                } else {
                    fraction = 0
                }
                progress(fraction, totalBytesWritten, totalBytesExpectedToWrite)
            }
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didFinishDownloadingTo location: URL
        ) {
            if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                storedError = CoreMLDownloadError.badStatusCode(label: label, statusCode: http.statusCode)
                return
            }

            let fm = FileManager.default
            let copiedTemp = fm.temporaryDirectory.appendingPathComponent("coreml-dl-\(UUID().uuidString).tmp")
            do {
                try fm.moveItem(at: location, to: copiedTemp)
                retainedTempURL = copiedTemp
            } catch {
                storedError = error
            }
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            didCompleteWithError error: Error?
        ) {
            if let error {
                if let retainedTempURL {
                    try? FileManager.default.removeItem(at: retainedTempURL)
                }
                finish(with: .failure(error))
                return
            }
            if let storedError {
                if let retainedTempURL {
                    try? FileManager.default.removeItem(at: retainedTempURL)
                }
                finish(with: .failure(storedError))
                return
            }
            if let http = task.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                if let retainedTempURL {
                    try? FileManager.default.removeItem(at: retainedTempURL)
                }
                finish(with: .failure(CoreMLDownloadError.badStatusCode(label: label, statusCode: http.statusCode)))
                return
            }
            guard let retainedTempURL else {
                finish(with: .failure(CoreMLDownloadError.missingFileLocation(label: label)))
                return
            }
            finish(with: .success(retainedTempURL))
        }
    }
}
