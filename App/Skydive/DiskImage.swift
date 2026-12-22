#if !targetEnvironment(simulator)
import CryptoKit
import Foundation

/// The developer disk image, which holds the services the phone is controlled through. iOS drops it on every
/// restart, so the app downloads it once and the control library loads it when it's missing
/// (Direct/src/ddi.rs). The files are a copy of Xcode's image that other tools use too, fixed to one version
/// and checked by hash.
enum DiskImage {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    private struct File {
        let name: String
        let size: Int
        let sha256: String
    }

    private static let version = "76b9671e92e25ee2edd461ddf2e16de42b5fde5a"
    private static let source = "https://raw.githubusercontent.com/doronz88/DeveloperDiskImage/\(version)/PersonalizedImages/"

    /// From iOS 26.4 the image is a cryptex.
    private static var cryptex: Bool {
        ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 26, minorVersion: 4, patchVersion: 0))
    }

    private static var kind: String { cryptex ? "Xcode_iOS_DDI_Cryptex" : "Xcode_iOS_DDI_Personalized" }

    private static var files: [File] {
        cryptex ? [
            File(name: "BuildManifest.plist", size: 804097, sha256: "82dfaea6380c3c4e4c9f2d367b0f8524d3ccf3669ad5ce7d4a4f84b9daed61cb"),
            File(name: "Image.dmg", size: 19717632, sha256: "e4b0de4bdf85edaacd01da60813e19aace08c727acb4ceb0e5309c7a3d2d8cea"),
            File(name: "Image.dmg.trustcache", size: 1983, sha256: "d679b8aba65c3b38a0effb50c6e64865bcf83501bf614e212bd1343731b540ba"),
            File(name: "Image.dmg.cryptex_info", size: 428, sha256: "d4cc2a0ac05e7df055e508a121188f046e0c811fb51df3196b47fa6d27631dfc"),
            File(name: "Image.dmg.root_hash", size: 229, sha256: "757685da3dbc0d572682359ae9fb6ddcc53bf46f9af178359d55a03c6d40f500"),
        ] : [
            File(name: "BuildManifest.plist", size: 800656, sha256: "9fee1f773fae2c81f313d4e04872a756d4cce2896354d6321e6d66fbb9b91816"),
            File(name: "Image.dmg", size: 19532800, sha256: "90e3ceb3dfb331f1336a8825a033057ca9472ed7a327bb9aedf86caf734bc51e"),
            File(name: "Image.dmg.trustcache", size: 1983, sha256: "9a37d231c13a26745a40d5f786c57dc6b7ea9de4243fd196aba02cbd576370f5"),
        ]
    }

    private static let root = URL.applicationSupportDirectory.appending(path: "DiskImage", directoryHint: .isDirectory)
    private static var folder: URL { root.appending(path: "\(kind)-\(version.prefix(7))", directoryHint: .isDirectory) }

    /// The folder with the image, if it is downloaded already.
    static var downloaded: URL? {
        let dir = folder
        return files.allSatisfy { size(dir.appending(path: $0.name)) == $0.size } ? dir : nil
    }

    private static func size(_ file: URL) -> Int? {
        try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize
    }

    /// Downloads the image, or what is missing of it, and returns its folder. A file is kept only once its hash
    /// matches.
    static func download() async throws -> URL {
        let dir = folder
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        // An image of another version is no longer used.
        for old in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] where old.lastPathComponent != dir.lastPathComponent {
            try? fm.removeItem(at: old)
        }
        for file in files {
            let target = dir.appending(path: file.name)
            if size(target) == file.size { continue }
            guard let url = URL(string: source + kind + "/" + file.name) else { continue }
            let (temp, response) = try await URLSession.shared.download(from: url)
            defer { try? fm.removeItem(at: temp) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw Failure(errorDescription: "The developer disk image couldn't be downloaded")
            }
            let hash = SHA256.hash(data: try Data(contentsOf: temp, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
            guard hash == file.sha256 else { throw Failure(errorDescription: "The downloaded developer disk image isn't the expected one") }
            try? fm.removeItem(at: target)
            try fm.moveItem(at: temp, to: target)
        }
        var excluded = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? excluded.setResourceValues(values)
        return dir
    }
}
#endif
