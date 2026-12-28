import Foundation

/// LifePath's own installer and source code, kept beside the backups: with those two and a backup, everything can be made again.
/// They come from LifePath's public page on GitHub, which learns nothing but that someone downloads them.
enum AppCopy {
    private struct Release: Decodable {
        struct Asset: Decodable { let name: String, size: Int64, browser_download_url: URL }
        let tag_name: String, assets: [Asset]
    }

    static var version: String { DemoData.argument("-selftest") != nil ? "0.9.65" : Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }
    private static func installer(_ v: String) -> String { "LifePath \(v).ipa" }
    private static func source(_ v: String) -> String { "LifePath \(v) source code.zip" }

    static func isOurs(_ file: String) -> Bool {
        file.wholeMatch(of: #/LifePath [0-9.]+(\.ipa| source code\.zip)/#) != nil
    }

    /// The version whose installer and source code are both in the folder.
    static func stored(in folder: BackupFolder) -> String? {
        let names = Set((try? folder.open { BackupFolder.files($0).map(\.lastPathComponent) }) ?? [])
        return ([version] + names.compactMap { $0.wholeMatch(of: #/LifePath ([0-9.]+)\.ipa/#).map { String($0.1) } })
            .first { names.contains(installer($0)) && names.contains(source($0)) }
    }

    /// Downloads both for the installed version unless they are there; older ones go only once the new ones are in.
    /// Only over Wi-Fi, because they are several megabytes.
    static func update(in folder: BackupFolder) async throws {
        let v = version
        guard stored(in: folder) != v else { return }
        let c = URLSessionConfiguration.ephemeral
        c.allowsExpensiveNetworkAccess = false; c.allowsConstrainedNetworkAccess = false; c.timeoutIntervalForRequest = 30
        c.httpAdditionalHeaders = ["User-Agent": "LifePath"]
        let net = URLSession(configuration: c)
        defer { net.finishTasksAndInvalidate() }
        let (list, answer) = try await net.data(from: URL(string: "https://api.github.com/repos/Maubro1/lifepath/releases?per_page=50")!)
        guard (answer as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let releases = try JSONDecoder().decode([Release].self, from: list)
        guard let release = releases.first(where: { $0.tag_name == "v\(v)" || $0.tag_name.hasPrefix("v\(v)-") }),
              let ipa = release.assets.first(where: { $0.name.hasSuffix(".ipa") }),
              let zip = URL(string: "https://github.com/Maubro1/lifepath/archive/refs/tags/\(release.tag_name).zip") else { throw URLError(.fileDoesNotExist) }
        let wanted: [(URL, String, Int64?)] = [(ipa.browser_download_url, installer(v), ipa.size), (zip, source(v), nil)]
        for (from, name, size) in wanted {
            let (file, answer) = try await net.download(from: from)
            defer { try? FileManager.default.removeItem(at: file) }
            // Whole, and a zip (an .ipa is one too): a page with an error message must never pass for the app.
            let head = try FileHandle(forReadingFrom: file).read(upToCount: 2)
            guard (answer as? HTTPURLResponse)?.statusCode == 200, head == Data("PK".utf8), size == nil || size == BackupFolder.bytes(file)
            else { throw URLError(.cannotDecodeContentData) }
            try folder.add(file, as: name)
        }
        try remove(from: folder, except: [installer(v), source(v)])
    }

    static func remove(from folder: BackupFolder, except kept: [String] = []) throws {
        try folder.open { url in
            for file in BackupFolder.files(url) where isOurs(file.lastPathComponent) && !kept.contains(file.lastPathComponent) {
                try FileManager.default.removeItem(at: file)
            }
        }
    }
}
