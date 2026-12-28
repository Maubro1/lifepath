import AuthenticationServices
import Core
import CryptoKit
import Foundation
import Observation
import UIKit

/// A second copy of every new backup in the owner's own Google Drive, in a folder "LifePath". Google asks the owner to sign in on its own page;
/// LifePath never sees the password, and may only touch files it made itself (scope `drive.file`). Uploads wait for Wi-Fi.
@MainActor @Observable final class DriveStore: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = DriveStore()
    enum Problem: Error { case signedOut, answer(Int) }

    private(set) var account: String?   // the email address; nil: not connected
    private(set) var busy = false
    private(set) var last: Date?        // the newest backup that is in Drive
    var problem: String?

    /// Not a secret, but only the owner can make it (Google Cloud, once). Without it the whole choice stays hidden.
    private static let client = Bundle.main.infoDictionary?["GoogleClientID"] as? String ?? ""
    var available: Bool { !Self.client.isEmpty || DemoData.active }
    private static let scope = "https://www.googleapis.com/auth/drive.file"
    private static let api = "https://www.googleapis.com/drive/v3/"
    private static let folderType = "application/vnd.google-apps.folder"

    @ObservationIgnored private let settings = UserDefaults.standard
    @ObservationIgnored private var access: (token: String, until: Date)?
    @ObservationIgnored private var signIn: ASWebAuthenticationSession?
    @ObservationIgnored private let net: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpAdditionalHeaders = ["User-Agent": "LifePath"]
        c.timeoutIntervalForRequest = 60
        return URLSession(configuration: c)
    }()

    private override init() {
        super.init()
        if DemoData.active {
            if DemoData.argument("-drive") == "on" { account = "you@gmail.com"; last = Date() }
        } else {
            account = Self.token == nil ? nil : settings.string(forKey: "driveAccount")
            last = (settings.object(forKey: "driveLast") as? Double).map(Date.init(timeIntervalSince1970:))
        }
    }

    // MARK: The account

    func connect() async {
        guard !Self.client.isEmpty, !busy else { return }
        busy = true; problem = nil
        do {
            let scheme = Self.client.split(separator: ".").reversed().joined(separator: "."), back = scheme + ":/oauth2redirect"
            let verifier = Self.random(), state = Self.random()
            let challenge = Self.base64url(Data(SHA256.hash(data: Data(verifier.utf8))))
            var page = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
            page.queryItems = ["client_id": Self.client, "redirect_uri": back, "response_type": "code", "scope": Self.scope, "state": state,
                               "code_challenge": challenge, "code_challenge_method": "S256"].map { URLQueryItem(name: $0.key, value: $0.value) }
            let answer = try await ask(page.url!, scheme)
            let items = URLComponents(url: answer, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard items.first(where: { $0.name == "state" })?.value == state, let code = items.first(where: { $0.name == "code" })?.value else { throw Problem.signedOut }
            let t = try await tokens(["code": code, "code_verifier": verifier, "grant_type": "authorization_code", "redirect_uri": back])
            // On Google's page the owner can leave the box for Drive unticked.
            guard let refresh = t.refresh_token, t.scope?.contains(Self.scope) == true else { throw Problem.signedOut }
            Self.token = refresh
            struct About: Decodable { struct User: Decodable { let emailAddress: String? }; let user: User }
            let about = try? JSONDecoder().decode(About.self, from: await call("GET", "about?fields=user"))
            account = about?.user.emailAddress ?? "Connected"
            settings.set(account, forKey: "driveAccount")
            busy = false
            await upload()
        } catch {
            busy = false
            if (error as? ASWebAuthenticationSessionError)?.code != .canceledLogin { problem = "Signing in didn't work. Try again, and allow LifePath to use Google Drive." }
        }
    }

    /// What is in Drive stays there.
    func disconnect() {
        if let token = Self.token {
            var r = URLRequest(url: URL(string: "https://oauth2.googleapis.com/revoke")!)
            r.httpMethod = "POST"; r.httpBody = Self.form(["token": token])
            net.dataTask(with: r).resume()
        }
        Self.token = nil; access = nil; account = nil; last = nil; problem = nil
        for key in ["driveAccount", "driveLast", "driveFolder", "driveChanges"] { settings.removeObject(forKey: key) }
    }

    // MARK: Uploading

    /// A backup deleted or put back on the iPhone: its copy in Drive follows, now or as soon as there is Wi-Fi.
    func follow(_ file: String, trashed: Bool) {
        guard account != nil, !DemoData.active else { return }
        changes[file] = trashed
        Task { await upload() }
    }
    private var changes: [String: Bool] {
        get { settings.dictionary(forKey: "driveChanges") as? [String: Bool] ?? [:] }
        set { settings.set(newValue, forKey: "driveChanges") }
    }

    /// Everything newer than the last backup in Drive, oldest first, so a run cut short goes on where it was.
    func upload() async {
        guard account != nil, !busy, !DemoData.active else { return }
        busy = true
        defer { busy = false }
        do {
            let folder = BackupFolder.current(), store = BackupStore.shared
            let waiting = store.items.filter { $0.name.date > last ?? .distantPast }.reversed()
            // The first time only the newest one goes up.
            for item in last == nil ? Array(waiting.suffix(1)) : Array(waiting) {
                try await send(item.url, in: folder, to: home())
                last = item.name.date
                settings.set(item.name.date.timeIntervalSince1970, forKey: "driveLast")
            }
            var all = try await files(in: home())
            for (name, trashed) in changes {
                for i in all.indices where all[i].name == name && all[i].trashed != trashed { try await trash(all[i], trashed); all[i].trashed = trashed }
                if changes[name] == trashed { changes[name] = nil }   // changed again meanwhile: next time
            }
            let there = all.filter { $0.trashed != true }
            if settings.object(forKey: "backupApp") as? Bool ?? true {
                let own = (try? folder.open { BackupFolder.files($0).filter { AppCopy.isOurs($0.lastPathComponent) } }) ?? []
                for file in own where !there.contains(where: { $0.name == file.lastPathComponent }) { try await send(file, in: folder, to: home()) }
                if !own.isEmpty { for old in there where AppCopy.isOurs(old.name) && !own.contains(where: { $0.lastPathComponent == old.name }) { try await trash(old) } }
            }
            // As many automatic ones as on the iPhone. The others go to Drive's own trashcan, which keeps them for 30 days.
            let names = there.compactMap { f in Backups.parse(f.name).map { (f, $0) } }
            let surplus = Backups.surplus(names.map(\.1), keep: settings.object(forKey: "autoBackupKeep") as? Int ?? 8)
            for (file, name) in names where surplus.contains(name) { try await trash(file) }
            problem = nil
        } catch Problem.signedOut {
            disconnect()
            problem = "You were signed out of Google Drive. Sign in again."
        } catch let e as URLError where [.notConnectedToInternet, .dataNotAllowed, .networkConnectionLost].contains(e.code) {
            problem = "Waits for Wi-Fi."
        } catch Problem.answer(403) {
            problem = "Google Drive refused the backup. Your Drive may be full."
        } catch {
            problem = "Google Drive didn't answer. LifePath tries again the next time you open it."
        }
    }

    private struct File: Decodable { let id: String, name: String; var trashed: Bool? }

    private func files(in folder: String) async throws -> [File] {
        struct Page: Decodable { let files: [File]; let nextPageToken: String? }
        var all: [File] = [], next: String?
        repeat {
            let page = try JSONDecoder().decode(Page.self, from: await call("GET", Self.query("files", ["q": "'\(folder)' in parents",
                "fields": "nextPageToken,files(id,name,trashed)", "pageSize": "200", "pageToken": next])))
            all += page.files; next = page.nextPageToken
        } while next != nil
        return all
    }

    /// The folder "LifePath" in Drive: the one used before, one found there (connected again, or a new iPhone), or a new one.
    private func home() async throws -> String {
        struct Folder: Decodable { let id: String, trashed: Bool }
        if let id = settings.string(forKey: "driveFolder") {
            do { if try !JSONDecoder().decode(Folder.self, from: await call("GET", "files/\(id)?fields=id,trashed")).trashed { return id } }
            catch Problem.answer(404) {}
        }
        struct Page: Decodable { let files: [File] }
        let found = try JSONDecoder().decode(Page.self, from: await call("GET", Self.query("files",
            ["q": "name = 'LifePath' and mimeType = '\(Self.folderType)' and trashed = false", "fields": "files(id,name)"]))).files.first
        let id: String
        if let found { id = found.id } else {
            id = try JSONDecoder().decode(File.self, from: await call("POST", "files?fields=id,name", ["name": "LifePath", "mimeType": Self.folderType])).id
        }
        settings.set(id, forKey: "driveFolder")
        return id
    }

    /// Drive's own trashcan, which empties itself after 30 days.
    private func trash(_ file: File, _ trashed: Bool = true) async throws { _ = try await call("PATCH", "files/\(file.id)", ["trashed": trashed]) }

    private func send(_ url: URL, in folder: BackupFolder, to parent: String) async throws {
        // A copy of our own: access to the owner's folder doesn't last through an upload.
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("drive-" + url.lastPathComponent)
        try await Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: copy)
            try folder.open { _ in try FileManager.default.copyItem(at: url, to: copy) }
        }.value
        defer { try? FileManager.default.removeItem(at: copy) }
        var start = try await request("POST", "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable")
        start.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        start.httpBody = try JSONSerialization.data(withJSONObject: ["name": url.lastPathComponent, "parents": [parent], "mimeType": "application/octet-stream"])
        let (_, answer) = try await net.data(for: start)
        guard let http = answer as? HTTPURLResponse, http.statusCode == 200, let place = http.value(forHTTPHeaderField: "Location").flatMap(URL.init(string:))
        else { throw Problem.answer((answer as? HTTPURLResponse)?.statusCode ?? 0) }
        var put = try await request("PUT", place.absoluteString)
        put.timeoutInterval = 300
        let (_, done) = try await net.upload(for: put, fromFile: copy)   // Drive shows the file only once all of it is in
        guard let code = (done as? HTTPURLResponse)?.statusCode, (200...201).contains(code) else { throw Problem.answer((done as? HTTPURLResponse)?.statusCode ?? 0) }
    }

    // MARK: Asking Google

    private func call(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> Data {
        var r = try await request(method, Self.api + path)
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, answer) = try await net.data(for: r)
        let code = (answer as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw code == 401 ? Problem.signedOut : Problem.answer(code) }
        return data
    }

    private func request(_ method: String, _ url: String) async throws -> URLRequest {
        if access == nil || access!.until < Date() {
            guard let refresh = Self.token else { throw Problem.signedOut }
            _ = try await tokens(["refresh_token": refresh, "grant_type": "refresh_token"])
        }
        guard let access, let url = URL(string: url) else { throw Problem.signedOut }
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.allowsExpensiveNetworkAccess = false; r.allowsConstrainedNetworkAccess = false   // Wi-Fi
        r.setValue("Bearer \(access.token)", forHTTPHeaderField: "Authorization")
        return r
    }

    private struct Tokens: Decodable { let access_token: String, expires_in: Double, refresh_token: String?, scope: String? }

    private func tokens(_ fields: [String: String]) async throws -> Tokens {
        var r = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = Self.form(fields.merging(["client_id": Self.client]) { a, _ in a })
        let (data, answer) = try await net.data(for: r)
        let code = (answer as? HTTPURLResponse)?.statusCode ?? 0
        // 400 "invalid_grant": the owner took the permission back, or it ran out. Anything else may pass by itself.
        guard code == 200 else { throw (400...401).contains(code) ? Problem.signedOut : Problem.answer(code) }
        let t = try JSONDecoder().decode(Tokens.self, from: data)
        access = (t.access_token, Date().addingTimeInterval(t.expires_in - 120))
        return t
    }

    private func ask(_ page: URL, _ scheme: String) async throws -> URL {
        defer { signIn = nil }
        return try await withCheckedThrowingContinuation { done in
            let session = ASWebAuthenticationSession(url: page, callback: .customScheme(scheme)) { @Sendable url, error in
                if let url { done.resume(returning: url) } else { done.resume(throwing: error ?? Problem.signedOut) }
            }
            session.presentationContextProvider = self
            signIn = session
            session.start()   // when it can't start, it calls back with the error
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
    }

    private static func query(_ path: String, _ items: [String: String?]) -> String {
        var c = URLComponents()
        c.queryItems = items.compactMap { k, v in v.map { URLQueryItem(name: k, value: $0) } }
        return path + "?" + (c.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
    }
    private static func form(_ fields: [String: String]) -> Data {
        var plain = CharacterSet.alphanumerics; plain.insert(charactersIn: "-._~")
        return Data(fields.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: plain) ?? "")" }.joined(separator: "&").utf8)
    }
    private static func base64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    private static func random() -> String { base64url(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }) }

    /// Google's permission, kept in the phone's keychain, never in a backup.
    private static var token: String? {
        get {
            var out: CFTypeRef?
            let q = item.merging([kSecReturnData as String: true]) { a, _ in a }
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
            return String(decoding: d, as: UTF8.self)
        }
        set {
            SecItemDelete(item as CFDictionary)
            guard let newValue else { return }
            let new: [String: Any] = [kSecValueData as String: Data(newValue.utf8), kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
            SecItemAdd(item.merging(new) { a, _ in a } as CFDictionary, nil)
        }
    }
    private static var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "LifePath Google Drive", kSecAttrAccount as String: "refresh"]
    }
}
