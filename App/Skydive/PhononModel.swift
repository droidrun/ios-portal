import CryptoKit
import Foundation
import os

/// The Phonon voice: downloaded once, never over cellular or in Low Data Mode, and checked against a pinned digest.
enum PhononModel {
    // One fixed revision of litert-community/phonon-31m-en (Apache-2.0).
    private static let url = URL(string:
        "https://huggingface.co/litert-community/phonon-31m-en/resolve/ee374c33f0f6f8ed1d9f761e21cdb97df6accfe8/phonon_int8.litertlm")!
    private static let size = 87_205_888
    private static let sha256 = "b33a9a0d65acec36762db38a2bff6d899f4aab34b196bb56d89fab5665eabebe"
    private static let logger = Logger(subsystem: "com.mobilerun.autopilot", category: "voice")

    static let voice = "freya"

    /// MediaPipe tells model types apart by file name, so it keeps the original one.
    static var file: URL {
        URL.applicationSupportDirectory.appending(path: "skydive/phonon_int8.litertlm")
    }

    static var ready: Bool {
        (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) == size
    }

    @MainActor private static var fetching = false

    /// Fetches the model in the background, unless it is here or already coming.
    @MainActor
    static func fetch() {
        guard !ready, !fetching else { return }
        fetching = true
        Task.detached(priority: .utility) {
            do {
                try await download()
                logger.notice("Voice model ready")
            } catch {
                logger.warning("Voice model download failed: \(error.localizedDescription, privacy: .public)")
            }
            await MainActor.run { fetching = false }
        }
    }

    private static func download() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.allowsExpensiveNetworkAccess = false
        config.allowsConstrainedNetworkAccess = false
        config.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (temp, response) = try await session.download(from: url)
        defer { try? FileManager.default.removeItem(at: temp) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure("HTTP error") }

        let handle = try FileHandle(forReadingFrom: temp)
        var digest = SHA256()
        var total = 0
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            digest.update(data: chunk)
            total += chunk.count
        }
        try handle.close()
        let hex = digest.finalize().map { String(format: "%02x", $0) }.joined()
        guard total == size, hex == sha256 else { throw Failure("Checksum mismatch") }

        var dir = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try dir.setResourceValues(values)
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: temp, to: file)
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}
