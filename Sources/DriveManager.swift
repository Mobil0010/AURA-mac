import Foundation
import AppKit
import CryptoKit
import Darwin
import Security

private enum DriveVault {
    static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "dev.aura.macos.drive",
         kSecAttrAccount as String: account]
    }

    static func read(_ account: String) -> String {
        var q = query(account)
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    @discardableResult
    static func store(_ value: String, account: String) -> Bool {
        let q = query(account)
        if value.isEmpty {
            let result = SecItemDelete(q as CFDictionary)
            return result == errSecSuccess || result == errSecItemNotFound
        }
        let fields = [kSecValueData as String: Data(value.utf8)]
        let status = SecItemUpdate(q as CFDictionary, fields as CFDictionary)
        if status != errSecItemNotFound { return status == errSecSuccess }
        var entry = q
        entry[kSecValueData as String] = Data(value.utf8)
        entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(entry as CFDictionary, nil) == errSecSuccess
    }
}

// MARK: - Google Drive Read-Only Client, Streaming Preload & Explicit Offline Vault

struct DriveFolderItem: Identifiable, Hashable {
    let id: String
    let name: String
}

final class DriveManager: ObservableObject {
    static let scope = "https://www.googleapis.com/auth/drive.readonly"

    @Published var clientId: String = "" {
        didSet {
            UserDefaults.standard.set(clientId, forKey: "aura.drive.clientId")
            guard !isInitializing, !isConnected else { return }
            let trimmed = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let stored = DriveVault.read("refresh." + trimmed)
                lock.lock()
                refreshToken = stored
                lock.unlock()
            }
        }
    }
    @Published var clientSecret: String = "" {
        didSet {
            guard !isInitializing else { return }
            secretSaveWork?.cancel()
            let secretCopy = clientSecret
            let work = DispatchWorkItem { DriveVault.store(secretCopy, account: "secret") }
            secretSaveWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
        }
    }
    @Published var accountEmail: String = ""
    @Published var isConnected: Bool = false
    @Published var selectedFolders: [DriveFolderItem] = []
    @Published var availableFolders: [DriveFolderItem] = []
    @Published var driveTracks: [Track] = []
    @Published var offlinePaths: Set<String> = []
    @Published var offlineUsedBytes: Int64 = 0
    @Published var statusMessage: String = ""
    @Published var isBusy: Bool = false
    @Published var downloadProgress: String = ""
    @Published var isDownloadingOffline: Bool = false

    // Access token held in memory only (never written to disk).
    private var accessToken: String = ""
    private var tokenExpiry: Date = .distantPast
    private var refreshToken: String = ""
    private var cancelOfflineFlag = false
    private var isInitializing = true
    private var secretSaveWork: DispatchWorkItem?
    private let lock = NSLock()

    private let appDir: URL
    private let offlineDir: URL
    private let streamCacheDir: URL

    var onTracksUpdated: (([Track]) -> Void)?

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        appDir = base.appendingPathComponent("AURA/Drive", isDirectory: true)
        offlineDir = base.appendingPathComponent("AURA/OfflineMusic", isDirectory: true)
        streamCacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("AURA-DriveStream", isDirectory: true)
        try? FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: offlineDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: streamCacheDir, withIntermediateDirectories: true)

        clientId = UserDefaults.standard.string(forKey: "aura.drive.clientId") ?? ""
        clientSecret = DriveVault.read("secret")
        if let old = UserDefaults.standard.string(forKey: "aura.drive.clientSecret") {
            if clientSecret.isEmpty { clientSecret = old }
            if DriveVault.store(clientSecret, account: "secret") {
                UserDefaults.standard.removeObject(forKey: "aura.drive.clientSecret")
            }
        }
        refreshToken = DriveVault.read("refresh." + clientId)
        isConnected = !refreshToken.isEmpty
        accountEmail = UserDefaults.standard.string(forKey: "aura.drive.email") ?? ""
        isInitializing = false
        loadSavedState()
        if isConnected { fetchUserEmail(); loadRootFolders() }
    }

    private func loadSavedState() {
        if let data = try? Data(contentsOf: appDir.appendingPathComponent("drive-tracks.json")),
           let saved = try? JSONDecoder().decode([Track].self, from: data) {
            driveTracks = saved
        }
        if let raw = UserDefaults.standard.array(forKey: "aura.drive.folders") as? [[String: String]] {
            selectedFolders = raw.compactMap { dict in
                guard let id = dict["id"], let name = dict["name"] else { return nil }
                return DriveFolderItem(id: id, name: name)
            }
        }
        refreshOfflineIndex()
    }

    private func saveDriveTracks() {
        if let data = try? JSONEncoder().encode(driveTracks) {
            try? data.write(to: appDir.appendingPathComponent("drive-tracks.json"), options: .atomic)
        }
        onTracksUpdated?(driveTracks)
    }

    private func saveSelectedFolders() {
        let raw = selectedFolders.map { ["id": $0.id, "name": $0.name] }
        UserDefaults.standard.set(raw, forKey: "aura.drive.folders")
    }

    // MARK: - OAuth2 PKCE Desktop Flow (127.0.0.1 loopback callback)

    func connectWithBrowser() {
        let cid = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cid.isEmpty else {
            statusMessage = "Google Cloud 데스크톱 OAuth 클라이언트 ID를 먼저 입력해 주세요."
            return
        }
        secretSaveWork?.cancel()
        DriveVault.store(clientSecret, account: "secret")
        isBusy = true
        statusMessage = "브라우저에서 Google 계정 로그인을 기다리고 있습니다…"

        let verifierBytes = (0..<32).map { _ in UInt8.random(in: 0...255) }
        let verifier = Data(verifierBytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let challengeData = Data(SHA256.hash(data: Data(verifier.utf8)))
        let challenge = challengeData.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let state = UUID().uuidString

        DispatchQueue.global(qos: .userInitiated).async {
            let sock = socket(AF_INET, SOCK_STREAM, 0)
            guard sock >= 0 else {
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.statusMessage = "로컬 인증 포트를 열 수 없습니다."
                }
                return
            }
            defer { close(sock) }
            var yes: Int32 = 1
            setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = 0
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")

            let bindRes = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bindRes == 0, listen(sock, 4) == 0 else {
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.statusMessage = "로컬 인증 리스너를 시작할 수 없습니다."
                }
                return
            }

            var bound = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &bound) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    getsockname(sock, $0, &len)
                }
            }
            let port = UInt16(bigEndian: bound.sin_port)
            let redirectURI = "http://127.0.0.1:\(port)/callback"

            var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
            comps.queryItems = [
                URLQueryItem(name: "client_id", value: cid),
                URLQueryItem(name: "redirect_uri", value: redirectURI),
                URLQueryItem(name: "response_type", value: "code"),
                URLQueryItem(name: "scope", value: Self.scope + " email"),
                URLQueryItem(name: "code_challenge", value: challenge),
                URLQueryItem(name: "code_challenge_method", value: "S256"),
                URLQueryItem(name: "state", value: state),
                URLQueryItem(name: "access_type", value: "offline"),
                URLQueryItem(name: "prompt", value: "consent")
            ]
            if let authURL = comps.url {
                DispatchQueue.main.async { NSWorkspace.shared.open(authURL) }
            }

            // Wait up to 120s for browser /callback (ignoring unrelated prefetch/favicon sockets)
            let deadline = Date().addingTimeInterval(120)
            var matchedCode: String?
            var cancelled = false
            while Date() < deadline {
                let remain = max(1, Int(ceil(deadline.timeIntervalSinceNow)))
                var tv = timeval(tv_sec: remain, tv_usec: 0)
                setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                let client = accept(sock, nil, nil)
                if client < 0 {
                    if errno == EINTR { continue }
                    break
                }
                defer { close(client) }
                LanNetwork.configureClientSocket(client, timeoutSec: 5)
                guard let reqStr = LanNetwork.recvHeaders(client, maxBytes: 8192) else { continue }
                let firstLine = reqStr.components(separatedBy: "\r\n").first ?? ""
                let path = firstLine.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                guard path.hasPrefix("/callback") else {
                    let notFound = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    _ = LanNetwork.sendAll(client, data: Data(notFound.utf8))
                    continue
                }
                let urlComps = URLComponents(string: "http://127.0.0.1" + path)
                let retState = urlComps?.queryItems?.first(where: { $0.name == "state" })?.value
                let code = urlComps?.queryItems?.first(where: { $0.name == "code" })?.value
                if let retState, retState == state, let code, !code.isEmpty {
                    let html = "<!doctype html><html lang='ko'><meta charset='utf-8'><body style='background:#11141d;color:#f3f4fa;font:16px system-ui;padding:40px'><h2>AURA 인증이 완료되었습니다</h2><p>이 창을 닫고 AURA 앱으로 돌아가 주세요.</p></body></html>"
                    let resp = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
                    _ = LanNetwork.sendAll(client, data: Data(resp.utf8))
                    matchedCode = code
                } else {
                    let html = "<!doctype html><html lang='ko'><meta charset='utf-8'><body style='background:#11141d;color:#f3f4fa;font:16px system-ui;padding:40px'><h2>AURA 인증이 취소되었습니다</h2><p>이 창을 닫고 AURA 앱에서 다시 시도해 주세요.</p></body></html>"
                    let resp = "HTTP/1.1 400 Bad Request\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
                    _ = LanNetwork.sendAll(client, data: Data(resp.utf8))
                    cancelled = true
                }
                break
            }

            guard let code = matchedCode else {
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.statusMessage = cancelled
                        ? "Google 로그인이 취소되었거나 인증 코드가 올바르지 않습니다."
                        : "로그인 대기 시간이 초과되었습니다."
                }
                return
            }

            self.exchangeCode(code: code, verifier: verifier, redirectURI: redirectURI, clientId: cid)
        }
    }

    private func exchangeCode(code: String, verifier: String, redirectURI: String, clientId: String) {
        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var params = [
            "client_id": clientId,
            "code": code,
            "code_verifier": verifier,
            "grant_type": "authorization_code",
            "redirect_uri": redirectURI
        ]
        let sec = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sec.isEmpty { params["client_secret"] = sec }
        req.httpBody = Self.form(params)

        URLSession.shared.dataTask(with: req) { data, response, err in
            DispatchQueue.main.async {
                self.isBusy = false
                guard err == nil,
                      let data,
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let token = obj["access_token"] as? String else {
                    self.statusMessage = "액세스 토큰 교환에 실패했습니다. 클라이언트 ID 설정을 확인해 주세요."
                    return
                }
                let expires = obj["expires_in"] as? Double ?? 3600
                let newRefresh = (obj["refresh_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                self.lock.lock()
                self.accessToken = token
                self.tokenExpiry = Date().addingTimeInterval(max(1, expires - 120))
                if !newRefresh.isEmpty {
                    self.refreshToken = newRefresh
                }
                let finalRefresh = self.refreshToken
                self.sessionID = UUID().uuidString
                self.lock.unlock()
                let saved = !finalRefresh.isEmpty && DriveVault.store(finalRefresh, account: "refresh." + clientId)
                self.isConnected = true
                self.statusMessage = saved ? "Google Drive에 연결되었습니다." : "키체인에 로그인을 저장하지 못했습니다."
                self.fetchUserEmail()
                self.loadRootFolders()
            }
        }.resume()
    }

    func disconnect() {
        lock.lock()
        sessionID = UUID().uuidString
        accessToken = ""
        refreshToken = ""
        tokenExpiry = .distantPast
        lock.unlock()
        cancelOfflineFlag = true
        let removed = DriveVault.store("", account: "refresh." + clientId)
        isBusy = false
        isConnected = false
        accountEmail = ""
        UserDefaults.standard.removeObject(forKey: "aura.drive.email")
        driveTracks = []
        availableFolders = []
        selectedFolders = []
        saveSelectedFolders()
        saveDriveTracks()
        statusMessage = removed ? "Google Drive 연결을 해제했습니다." : "키체인에서 로그인 정보를 삭제하지 못했습니다."
    }

    private var sessionID = UUID().uuidString
    private let authorizationQueue = DispatchQueue(label: "aura.drive.authorization")

    private func activeSession() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return accessToken.isEmpty && refreshToken.isEmpty ? nil : sessionID
    }

    static func form(_ fields: [String: String]) -> Data {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return Data(fields.map { $0.key + "=" + ($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "") }.joined(separator: "&").utf8)
    }

    // Only the private authorization queue waits for a refresh. Concurrent
    // requests reuse its result and a late 401 cannot discard a newer token.
    static func canReuse(_ token: String, rejected: String?, expiry: Date) -> Bool {
        !token.isEmpty && token != rejected && expiry > Date()
    }

    private func credential(_ session: String, rejected: String?) throws -> String {
        lock.lock()
        let current = accessToken, expiry = tokenExpiry, refresh = refreshToken
        let valid = sessionID == session
        lock.unlock()
        guard valid else { throw URLError(.cancelled) }
        if Self.canReuse(current, rejected: rejected, expiry: expiry) { return current }
        let expired = NSError(domain: "Drive", code: 401, userInfo: [NSLocalizedDescriptionKey: "Google Drive 인증이 만료되었습니다. 다시 연결해 주세요."])
        guard !refresh.isEmpty else { throw expired }
        var fields = ["client_id": clientId, "grant_type": "refresh_token", "refresh_token": refresh]
        if !clientSecret.isEmpty { fields["client_secret"] = clientSecret }
        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Self.form(fields)
        let (body, response) = try URLSession.shared.synchronousRefresh(req)
        guard response.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              let fresh = json["access_token"] as? String, !fresh.isEmpty else {
            if response.statusCode >= 500 { throw URLError(.badServerResponse) }
            throw expired
        }
        lock.lock()
        defer { lock.unlock() }
        guard sessionID == session else { throw URLError(.cancelled) }
        accessToken = fresh
        tokenExpiry = Date().addingTimeInterval(max(1, (json["expires_in"] as? Double ?? 3600) - 120))
        return fresh
    }

    private func authorized(_ request: URLRequest, session: String, rejected: String? = nil,
                            data: ((Data?, URLResponse?, Error?) -> Void)? = nil,
                            download: ((URL?, URLResponse?, Error?) -> Void)? = nil) {
        authorizationQueue.async {
            do {
                let token = try self.credential(session, rejected: rejected)
                var req = request
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                func accepted(_ response: URLResponse?, _ error: Error?) -> Bool {
                    guard self.activeSession() == session else {
                        data?(nil, nil, URLError(.cancelled)); download?(nil, nil, URLError(.cancelled))
                        return false
                    }
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    if status == 401 && rejected == nil {
                        self.authorized(request, session: session, rejected: token, data: data, download: download)
                        return false
                    }
                    if status == 401 || error != nil {
                        DispatchQueue.main.async {
                            guard self.activeSession() == session else { return }
                            self.statusMessage = status == 401 ? "Google Drive에 다시 연결해 주세요." : "네트워크 연결을 확인해 주세요."
                        }
                    }
                    return true
                }
                if let download {
                    URLSession.shared.downloadTask(with: req) { file, response, error in
                        if accepted(response, error) { download(file, response, error) }
                    }.resume()
                } else {
                    URLSession.shared.dataTask(with: req) { body, response, error in
                        if accepted(response, error) { data?(body, response, error) }
                    }.resume()
                }
            } catch {
                data?(nil, nil, error); download?(nil, nil, error)
                DispatchQueue.main.async {
                    guard self.activeSession() == session else { return }
                    self.statusMessage = error.localizedDescription
                }
            }
        }
    }

    private func fetchUserEmail() {
        guard let session = activeSession(),
              let url = URL(string: "https://www.googleapis.com/drive/v3/about?fields=user(emailAddress)") else { return }
        let req = URLRequest(url: url, timeoutInterval: 12)
        authorized(req, session: session, data: { data, _, _ in
            guard let data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let user = obj["user"] as? [String: Any],
                  let email = user["emailAddress"] as? String else { return }
            DispatchQueue.main.async {
                guard self.activeSession() == session else { return }
                self.accountEmail = email
                UserDefaults.standard.set(email, forKey: "aura.drive.email")
            }
        })
    }

    func loadRootFolders() {
        guard let session = activeSession() else {
            statusMessage = "먼저 Google 계정을 연결해 주세요."
            return
        }
        isBusy = true
        var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        comps.queryItems = [
            URLQueryItem(name: "q", value: "mimeType='application/vnd.google-apps.folder' and trashed=false"),
            URLQueryItem(name: "fields", value: "files(id,name)"),
            URLQueryItem(name: "pageSize", value: "100"),
            URLQueryItem(name: "orderBy", value: "name")
        ]
        let req = URLRequest(url: comps.url!, timeoutInterval: 15)
        authorized(req, session: session, data: { data, _, err in
            DispatchQueue.main.async {
                guard self.activeSession() == session else { return }
                self.isBusy = false
                guard err == nil,
                      let data,
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let files = obj["files"] as? [[String: Any]] else {
                    self.statusMessage = err?.localizedDescription ?? "Drive 폴더 목록을 불러오지 못했습니다."
                    return
                }
                self.availableFolders = files.compactMap { f in
                    guard let id = f["id"] as? String, let name = f["name"] as? String else { return nil }
                    return DriveFolderItem(id: id, name: name)
                }
            }
        })
    }

    func toggleFolderSelection(_ folder: DriveFolderItem) {
        if let idx = selectedFolders.firstIndex(where: { $0.id == folder.id }) {
            selectedFolders.remove(at: idx)
        } else {
            selectedFolders.append(folder)
        }
        saveSelectedFolders()
    }

    func scanSelectedFolders() {
        guard let session = activeSession() else {
            statusMessage = "Google 계정을 먼저 연결해 주세요."
            return
        }
        guard !selectedFolders.isEmpty else {
            statusMessage = "검색할 Drive 폴더를 선택해 주세요."
            return
        }
        isBusy = true
        statusMessage = "Google Drive 음악을 검색하고 있습니다…"
        let roots = selectedFolders

        DispatchQueue.global(qos: .userInitiated).async {
            var found: [Track] = []
            do {
                for root in roots {
                    try self.walkDriveFolder(folderId: root.id, folderPath: root.name, session: session, into: &found, depth: 0)
                }
            } catch {
                DispatchQueue.main.async {
                    guard self.activeSession() == session else { return }
                    self.isBusy = false
                    self.statusMessage = "검색이 중단되어 기존 보관함을 유지했습니다. " + error.localizedDescription
                }
                return
            }
            found.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            DispatchQueue.main.async {
                guard self.activeSession() == session else { return }
                self.isBusy = false
                self.driveTracks = found
                self.saveDriveTracks()
                self.statusMessage = "Drive 음악 \(found.count)곡을 찾았습니다."
            }
        }
    }

    private func walkDriveFolder(folderId: String, folderPath: String, session: String, into out: inout [Track], depth: Int) throws {
        guard depth < 8 else { return }
        var pageToken: String? = nil
        repeat {
            var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
            var items = [
                URLQueryItem(name: "q", value: "'\(folderId)' in parents and trashed=false"),
                URLQueryItem(name: "fields", value: "nextPageToken,files(id,name,mimeType,size)"),
                URLQueryItem(name: "pageSize", value: "200")
            ]
            if let pt = pageToken { items.append(URLQueryItem(name: "pageToken", value: pt)) }
            comps.queryItems = items
            let req = URLRequest(url: comps.url!, timeoutInterval: 15)

            let sem = DispatchSemaphore(value: 0)
            var responseObj: [String: Any]?
            var failure: Error?
            authorized(req, session: session, data: { data, response, error in
                failure = error
                if (response as? HTTPURLResponse)?.statusCode == 401 {
                    failure = NSError(domain: "Drive", code: 401, userInfo: [NSLocalizedDescriptionKey: "Google Drive에 다시 연결해 주세요."])
                }
                if let data { responseObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] }
                sem.signal()
            })
            sem.wait()

            if let failure { throw failure }
            guard let obj = responseObj, let files = obj["files"] as? [[String: Any]] else { throw URLError(.badServerResponse) }
            for f in files {
                guard let id = f["id"] as? String, let name = f["name"] as? String else { continue }
                let mime = f["mimeType"] as? String ?? ""
                if mime == "application/vnd.google-apps.folder" {
                    try walkDriveFolder(folderId: id, folderPath: "\(folderPath)/\(name)", session: session, into: &out, depth: depth + 1)
                } else {
                    let ext = (name as NSString).pathExtension.lowercased()
                    if LibraryManager.supportedExtensions.contains(ext) || mime.hasPrefix("audio/") {
                        let title = (name as NSString).deletingPathExtension
                        let size = Int64(f["size"] as? String ?? "0") ?? 0
                        out.append(Track(
                            path: "drive://\(id)",
                            title: title,
                            artist: "Google Drive",
                            album: folderPath.split(separator: "/").last.map(String.init) ?? "Drive",
                            genre: "",
                            folder: "Drive/\(folderPath)",
                            duration: 0,
                            trackNumber: 0,
                            discNumber: 0,
                            sampleRate: 0,
                            bitDepth: 0,
                            channels: 2,
                            codec: ext.isEmpty ? "audio" : ext,
                            fileSize: size,
                            addedAt: Date(),
                            lrcPath: nil,
                            isDrive: true,
                            driveFileId: id,
                            mimeType: mime
                        ))
                    }
                }
            }
            pageToken = obj["nextPageToken"] as? String
        } while pageToken != nil
    }

    // MARK: - Streaming, Preloading & Offline Vault

    func offlineFileURL(for track: Track) -> URL? {
        guard let fileId = track.driveFileId else { return nil }
        let ext = track.codec.isEmpty ? "audio" : track.codec
        let f = offlineDir.appendingPathComponent("\(fileId).\(ext)")
        return FileManager.default.fileExists(atPath: f.path) ? f : nil
    }

    func isOffline(_ track: Track) -> Bool {
        offlinePaths.contains(track.path)
    }

    func refreshOfflineIndex() {
        let dir = offlineDir
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var set: Set<String> = []
            var totalBytes: Int64 = 0
            if let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey]) {
                for url in items {
                    let id = url.deletingPathExtension().lastPathComponent
                    set.insert("drive://\(id)")
                    let sz = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    totalBytes += Int64(sz)
                }
            }
            DispatchQueue.main.async {
                self?.offlinePaths = set
                self?.offlineUsedBytes = totalBytes
            }
        }
    }

    private func computeOfflineUsedBytesOnDisk() -> Int64 {
        guard let items = try? FileManager.default.contentsOfDirectory(at: offlineDir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        return items.reduce(0) { acc, url in
            let sz = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return acc + Int64(sz)
        }
    }

    func deleteOfflineCopy(for track: Track) {
        if let f = offlineFileURL(for: track) {
            try? FileManager.default.removeItem(at: f)
            refreshOfflineIndex()
            statusMessage = "오프라인 보관 사본을 삭제했습니다. Drive 원본은 유지됩니다."
        }
    }

    func clearAllOfflineCopies() {
        if let items = try? FileManager.default.contentsOfDirectory(at: offlineDir, includingPropertiesForKeys: nil) {
            for u in items { try? FileManager.default.removeItem(at: u) }
        }
        refreshOfflineIndex()
        statusMessage = "오프라인 보관함을 비웠습니다."
    }

    func downloadOffline(tracks: [Track], quotaMB: Int, autoClean: Bool) {
        let driveItems = tracks.filter { $0.isDrive && $0.driveFileId != nil }
        guard !driveItems.isEmpty, !isDownloadingOffline else { return }
        guard let session = activeSession() else {
            statusMessage = "오프라인 보관 전 Google Drive 계정을 연결해 주세요."
            return
        }
        isDownloadingOffline = true
        cancelOfflineFlag = false
        downloadProgress = "0 / \(driveItems.count)곡 다운로드 준비 중…"

        DispatchQueue.global(qos: .utility).async {
            let maxBytes = Int64(max(128, quotaMB)) * 1024 * 1024
            var done = 0
            for (idx, t) in driveItems.enumerated() {
                if self.cancelOfflineFlag { break }
                guard let fid = t.driveFileId else { continue }
                DispatchQueue.main.async {
                    self.downloadProgress = "\(idx + 1) / \(driveItems.count)곡 보관 중 · \(t.title)"
                }
                if self.offlineFileURL(for: t) != nil {
                    done += 1
                    continue
                }
                if self.computeOfflineUsedBytesOnDisk() + t.fileSize > maxBytes {
                    if autoClean {
                        self.trimOldestOffline(toFit: maxBytes - t.fileSize)
                    } else {
                        DispatchQueue.main.async {
                            self.statusMessage = "오프라인 보관 용량 한도(\(quotaMB) MB)를 초과했습니다."
                        }
                        break
                    }
                }
                let ext = t.codec.isEmpty ? "audio" : t.codec
                let dest = self.offlineDir.appendingPathComponent("\(fid).\(ext)")
                if self.fetchDriveFile(fileId: fid, session: session, to: dest) {
                    done += 1
                }
            }
            DispatchQueue.main.async {
                self.isDownloadingOffline = false
                self.refreshOfflineIndex()
                self.downloadProgress = self.cancelOfflineFlag ? "다운로드가 취소되었습니다." : "\(done)곡을 오프라인 보관했습니다."
            }
        }
    }

    func cancelOfflineDownloads() {
        cancelOfflineFlag = true
    }

    private func trimOldestOffline(toFit targetBytes: Int64) {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: offlineDir,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]
        ) else { return }
        let sorted = items.sorted {
            let d0 = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let d1 = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return d0 < d1
        }
        var used = computeOfflineUsedBytesOnDisk()
        for u in sorted where used > targetBytes {
            let sz = Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            try? FileManager.default.removeItem(at: u)
            used -= sz
        }
    }

    func preload(track: Track) {
        guard let fid = track.driveFileId, offlineFileURL(for: track) == nil,
              let session = activeSession() else { return }
        let ext = track.codec.isEmpty ? "audio" : track.codec
        let cached = streamCacheDir.appendingPathComponent("\(fid).\(ext)")
        if FileManager.default.fileExists(atPath: cached.path) { return }
        DispatchQueue.global(qos: .background).async {
            _ = self.fetchDriveFile(fileId: fid, session: session, to: cached)
        }
    }

    func resolvePlayableURL(for track: Track, completion: @escaping (Result<URL, Error>) -> Void) {
        if let local = offlineFileURL(for: track) {
            completion(.success(local))
            return
        }
        guard let fid = track.driveFileId else {
            completion(.failure(NSError(domain: "Drive", code: 1, userInfo: [NSLocalizedDescriptionKey: "잘못된 Drive 파일 ID입니다."])))
            return
        }
        let ext = track.codec.isEmpty ? "audio" : track.codec
        let cached = streamCacheDir.appendingPathComponent("\(fid).\(ext)")
        if FileManager.default.fileExists(atPath: cached.path) {
            completion(.success(cached))
            return
        }
        guard let session = activeSession() else {
            completion(.failure(NSError(domain: "Drive", code: 2, userInfo: [NSLocalizedDescriptionKey: "Google Drive 계정을 먼저 연결해 주세요."])))
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            if self.fetchDriveFile(fileId: fid, session: session, to: cached) {
                completion(.success(cached))
            } else {
                completion(.failure(NSError(domain: "Drive", code: 3, userInfo: [NSLocalizedDescriptionKey: "Drive 음원 스트리밍에 실패했습니다."])))
            }
        }
    }

    private func fetchDriveFile(fileId: String, session: String, to destination: URL) -> Bool {
        guard let url = URL(string: "https://www.googleapis.com/drive/v3/files/\(fileId)?alt=media") else { return false }
        let req = URLRequest(url: url, timeoutInterval: 60)

        let sem = DispatchSemaphore(value: 0)
        var ok = false
        authorized(req, session: session, download: { tmpURL, response, err in
            defer { sem.signal() }
            guard err == nil,
                  let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let tmpURL else { return }
            let fm = FileManager.default
            do {
                if fm.fileExists(atPath: destination.path) {
                    _ = try fm.replaceItemAt(destination, withItemAt: tmpURL)
                } else {
                    try fm.moveItem(at: tmpURL, to: destination)
                }
                ok = true
            } catch {
                try? fm.removeItem(at: destination)
                ok = (try? fm.moveItem(at: tmpURL, to: destination)) != nil
            }
        })
        sem.wait()
        return ok
    }
}

private extension URLSession {
    func synchronousRefresh(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        final class Reply: @unchecked Sendable {
            var result: Result<(Data, HTTPURLResponse), Error> = .failure(URLError(.badServerResponse))
        }
        let reply = Reply(), done = DispatchSemaphore(value: 0)
        dataTask(with: request) { data, response, error in
            if let error { reply.result = .failure(error) }
            else if let data, let response = response as? HTTPURLResponse { reply.result = .success((data, response)) }
            done.signal()
        }.resume()
        done.wait()
        return try reply.result.get()
    }
}
