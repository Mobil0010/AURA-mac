import CryptoKit
import Security
import Foundation
import AppKit
import UserNotifications

// MARK: - GitHub Release Model

struct GitHubReleaseInfo: Identifiable, Equatable {
    var id: String { tagName }
    let tagName: String
    let version: String
    let name: String
    let notes: String
    let htmlURL: URL
    let dmgDownloadURL: URL?
    let dmgAssetName: String?
    let dmgSizeBytes: Int64
    let digest: String?
    let sumsDownloadURL: URL?
    let publishedAt: String
}

// MARK: - Automatic GitHub Release Update Manager

final class UpdateManager: NSObject, ObservableObject {
    static let repoSlug = "Mobil0010/AURA-mac"
    static let releasesAPIURL = URL(string: "https://api.github.com/repos/\(repoSlug)/releases?per_page=100")!

    static var currentVersion: String {
        if let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String, !v.isEmpty {
            return v
        }
        return "0.1.0"
    }

    private enum PrefKeys {
        static let autoCheck = "aura.update.autoCheck"
        static let skippedVersion = "aura.update.skippedVersion"
        static let lastChecked = "aura.update.lastChecked"
    }

    @Published var autoCheckEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoCheckEnabled, forKey: PrefKeys.autoCheck)
            if autoCheckEnabled {
                schedulePeriodicTimer()
            } else {
                periodicTimer?.invalidate()
                periodicTimer = nil
            }
        }
    }
    @Published var skippedVersion: String {
        didSet { UserDefaults.standard.set(skippedVersion, forKey: PrefKeys.skippedVersion) }
    }
    @Published var availableUpdate: GitHubReleaseInfo?
    @Published var showUpdateSheet: Bool = false
    @Published var isChecking: Bool = false
    @Published var statusMessage: String = ""
    @Published var lastCheckedDate: Date?

    // Direct DMG Download state
    @Published var isDownloadingDmg: Bool = false
    @Published var downloadProgress: Double = 0
    @Published var downloadStatus: String = ""
    @Published var downloadedDmgURL: URL?

    private var periodicTimer: Timer?
    private var hasStartedAuto = false
    private var downloadSession: URLSession?
    private var activeDownloadTask: URLSessionDownloadTask?
    private var expected: GitHubReleaseInfo?
    private var activeDownloadFilename: String = "AURA-macOS.dmg"

    override init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: PrefKeys.autoCheck) == nil {
            self.autoCheckEnabled = true
        } else {
            self.autoCheckEnabled = defaults.bool(forKey: PrefKeys.autoCheck)
        }
        self.skippedVersion = defaults.string(forKey: PrefKeys.skippedVersion) ?? ""
        if let ts = defaults.object(forKey: PrefKeys.lastChecked) as? TimeInterval, ts > 0 {
            self.lastCheckedDate = Date(timeIntervalSince1970: ts)
        }
        super.init()
    }

    deinit {
        periodicTimer?.invalidate()
        activeDownloadTask?.cancel()
    }

    // MARK: - Automatic Launch & Periodic Checks

    func startAutomaticChecks() {
        guard !hasStartedAuto else { return }
        hasStartedAuto = true
        guard autoCheckEnabled else { return }

        // Check gently 3 seconds after launch so startup remains instant
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            guard let self, self.autoCheckEnabled else { return }
            self.checkForUpdates(manual: false)
        }
        schedulePeriodicTimer()
    }

    private func schedulePeriodicTimer() {
        periodicTimer?.invalidate()
        guard autoCheckEnabled else { return }
        // Poll GitHub every 6 hours while the app remains running
        let timer = Timer(timeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            guard let self, self.autoCheckEnabled else { return }
            self.checkForUpdates(manual: false)
        }
        RunLoop.main.add(timer, forMode: .common)
        periodicTimer = timer
    }

    // MARK: - GitHub Releases API Query

    func checkForUpdates(manual: Bool) {
        guard !isChecking else { return }
        isChecking = true
        if manual {
            statusMessage = "GitHub(\(Self.repoSlug))에서 최신 릴리스를 확인하고 있습니다…"
        }

        var req = URLRequest(url: Self.releasesAPIURL, timeoutInterval: 12)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("AURA-macOS/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
        req.cachePolicy = .reloadIgnoringLocalCacheData

        URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isChecking = false

                guard err == nil,
                      let http = resp as? HTTPURLResponse,
                      (200...299).contains(http.statusCode),
                      let data else {
                    if manual {
                        self.statusMessage = "GitHub 최신 릴리스 정보를 확인하지 못했습니다. 네트워크 연결을 확인해 주세요."
                    }
                    return
                }

                let now = Date()
                self.lastCheckedDate = now
                UserDefaults.standard.set(now.timeIntervalSince1970, forKey: PrefKeys.lastChecked)

                guard let parsed = Self.parseBestRelease(fromJSONData: data, currentVersion: Self.currentVersion) else {
                    if manual {
                        self.statusMessage = "공개된 macOS 설치 이미지를 찾지 못했습니다. (현재 \(Self.currentVersion))"
                    }
                    return
                }

                if parsed.isNewer {
                    let previouslyKnown = self.availableUpdate?.version
                    self.availableUpdate = parsed.release
                    self.statusMessage = "새 버전 \(parsed.release.version) 업데이트가 있습니다. (현재 \(Self.currentVersion))"

                    let shouldNotify = manual || (parsed.release.version != self.skippedVersion)
                    if shouldNotify {
                        self.showUpdateSheet = true
                        if !manual && previouslyKnown != parsed.release.version {
                            self.postSystemNotification(for: parsed.release)
                        }
                    }
                } else {
                    self.availableUpdate = nil
                    self.statusMessage = "현재 최신 버전(\(Self.currentVersion))을 사용 중입니다. (GitHub 최신: \(parsed.release.tagName))"
                }
            }
        }.resume()
    }

    func skipCurrentUpdate() {
        if let v = availableUpdate?.version {
            skippedVersion = v
        }
        showUpdateSheet = false
    }

    func clearSkippedVersion() {
        skippedVersion = ""
    }

    func openReleasePage() {
        let target = availableUpdate?.htmlURL ?? URL(string: "https://github.com/\(Self.repoSlug)/releases")!
        NSWorkspace.shared.open(target)
    }

    // MARK: - Direct DMG Download into ~/Downloads

    func downloadDmgAndOpen() {
        guard let release = availableUpdate, let url = release.dmgDownloadURL else {
            openReleasePage()
            return
        }
        guard !isDownloadingDmg else { return }

        let allowedPrefix = "https://github.com/\(Self.repoSlug)/releases/download/"
        guard url.absoluteString.hasPrefix(allowedPrefix), release.dmgSizeBytes > 0 else {
            downloadStatus = "검증 정보가 없어 다운로드를 중단했습니다. 릴리스 페이지를 확인해 주세요."
            return
        }
        if release.digest?.hasPrefix("sha256:") == true {
            beginVerifiedDownload(release: release, digest: release.digest!, url: url)
            return
        }
        guard let sumsURL = release.sumsDownloadURL,
              sumsURL.absoluteString.hasPrefix(allowedPrefix),
              let assetName = release.dmgAssetName else {
            downloadStatus = "검증 정보(SHA-256)가 없어 다운로드를 중단했습니다. 릴리스 페이지를 확인해 주세요."
            return
        }
        isDownloadingDmg = true
        downloadProgress = 0
        downloadedDmgURL = nil
        downloadStatus = "SHA256SUMS.txt 검증 정보를 확인하고 있습니다…"
        var req = URLRequest(url: sumsURL, timeoutInterval: 15)
        req.setValue("AURA-macOS/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
            DispatchQueue.main.async {
                guard let self else { return }
                guard err == nil,
                      let http = resp as? HTTPURLResponse,
                      (200...299).contains(http.statusCode),
                      let data,
                      let text = String(data: data, encoding: .utf8),
                      let resolvedDigest = Self.parseSha256Sum(from: text, assetName: assetName) else {
                    self.isDownloadingDmg = false
                    self.downloadStatus = "SHA-256 체크섬을 확인하지 못해 다운로드를 중단했습니다. 릴리스 페이지를 확인해 주세요."
                    return
                }
                self.beginVerifiedDownload(release: release, digest: resolvedDigest, url: url)
            }
        }.resume()
    }

    private func beginVerifiedDownload(release: GitHubReleaseInfo, digest: String, url: URL) {
        expected = GitHubReleaseInfo(
            tagName: release.tagName,
            version: release.version,
            name: release.name,
            notes: release.notes,
            htmlURL: release.htmlURL,
            dmgDownloadURL: release.dmgDownloadURL,
            dmgAssetName: release.dmgAssetName,
            dmgSizeBytes: release.dmgSizeBytes,
            digest: digest,
            sumsDownloadURL: release.sumsDownloadURL,
            publishedAt: release.publishedAt
        )
        isDownloadingDmg = true
        downloadProgress = 0
        downloadedDmgURL = nil
        activeDownloadFilename = release.dmgAssetName ?? "AURA-macOS-\(release.version).dmg"
        downloadStatus = "\(activeDownloadFilename) 다운로드 중…"

        let cfg = URLSessionConfiguration.default
        cfg.waitsForConnectivity = true
        let session = URLSession(configuration: cfg, delegate: self, delegateQueue: .main)
        downloadSession = session
        var req = URLRequest(url: url, timeoutInterval: 120)
        req.setValue("AURA-macOS/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
        let task = session.downloadTask(with: req)
        activeDownloadTask = task
        task.resume()
    }

    static func parseSha256Sum(from text: String, assetName: String) -> String? {
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 2 else { continue }
            let hash = String(parts[0]).lowercased()
            let file = String(parts.last!).trimmingCharacters(in: CharacterSet(charactersIn: "*"))
            if file == assetName && hash.count == 64 && hash.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) {
                return "sha256:" + hash
            }
        }
        return nil
    }

    func cancelDownload() {
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        downloadSession?.invalidateAndCancel()
        downloadSession = nil
        isDownloadingDmg = false
        downloadProgress = 0
        downloadStatus = "다운로드가 취소되었습니다."
    }

    // MARK: - Optional macOS System Banner Notification (safe inside .app bundle only)

    private func postSystemNotification(for release: GitHubReleaseInfo) {
        guard Bundle.main.bundleURL.pathExtension == "app",
              Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "AURA \(release.version) 업데이트 가능"
            content.body = "GitHub에 새 버전(\(release.tagName))이 공개되었습니다. 클릭하여 업데이트를 확인해 주세요."
            content.sound = .default
            let req = UNNotificationRequest(
                identifier: "aura-update-\(release.version)",
                content: content,
                trigger: nil
            )
            center.add(req, withCompletionHandler: nil)
        }
    }

    // MARK: - Pure Parsing & SemVer Comparison (Unit Tested)

    static func extractVersion(fromTag tag: String) -> String {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let regex = try? NSRegularExpression(pattern: #"(\d+(?:\.\d+){1,3})"#) else {
            return trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        }
        let ns = trimmed as NSString
        if let m = regex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)) {
            return ns.substring(with: m.range(at: 1))
        }
        return trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
    }

    /// Returns 1 if lhs > rhs, -1 if lhs < rhs, 0 if equal.
    static func compareSemVer(_ lhs: String, _ rhs: String) -> Int {
        let lParts = extractVersion(fromTag: lhs).split(separator: ".").map { Int($0) ?? 0 }
        let rParts = extractVersion(fromTag: rhs).split(separator: ".").map { Int($0) ?? 0 }
        let count = max(lParts.count, rParts.count)
        for i in 0..<count {
            let lv = i < lParts.count ? lParts[i] : 0
            let rv = i < rParts.count ? rParts[i] : 0
            if lv != rv { return lv > rv ? 1 : -1 }
        }
        return 0
    }

    static func parseBestRelease(fromJSONData data: Data, currentVersion: String) -> (release: GitHubReleaseInfo, isNewer: Bool)? {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let rawList: [[String: Any]]
        if let arr = json as? [[String: Any]] {
            rawList = arr
        } else if let obj = json as? [String: Any] {
            rawList = [obj]
        } else {
            return nil
        }

        var parsedReleases: [GitHubReleaseInfo] = []
        for obj in rawList {
            if (obj["draft"] as? Bool) == true { continue }
            if (obj["prerelease"] as? Bool) == true { continue }
            guard let tag = obj["tag_name"] as? String, !tag.isEmpty,
                  let htmlStr = obj["html_url"] as? String,
                  let htmlURL = URL(string: htmlStr) else { continue }

            let version = extractVersion(fromTag: tag)
            guard !version.isEmpty else { continue }
            let name = (obj["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? tag
            let body = (obj["body"] as? String) ?? ""
            let published = (obj["published_at"] as? String) ?? ""

            var digest: String?
            var dmgURL: URL?
            var dmgName: String?
            var dmgSize: Int64 = 0
            var sumsURL: URL?
            if let assets = obj["assets"] as? [[String: Any]] {
                for asset in assets {
                    let assetName = (asset["name"] as? String) ?? ""
                    guard let dlStr = asset["browser_download_url"] as? String,
                          let dlURL = URL(string: dlStr) else { continue }
                    if dmgURL == nil && assetName.lowercased().hasSuffix(".dmg") {
                        digest = asset["digest"] as? String
                        dmgURL = dlURL
                        dmgName = assetName
                        dmgSize = (asset["size"] as? NSNumber)?.int64Value ?? 0
                    } else if sumsURL == nil && assetName.uppercased() == "SHA256SUMS.TXT" {
                        sumsURL = dlURL
                    }
                }
            }

            parsedReleases.append(GitHubReleaseInfo(
                tagName: tag,
                version: version,
                name: name,
                notes: body,
                htmlURL: htmlURL,
                dmgDownloadURL: dmgURL,
                dmgAssetName: dmgName,
                dmgSizeBytes: dmgSize,
                digest: digest,
                sumsDownloadURL: sumsURL,
                publishedAt: published
            ))
        }

        guard !parsedReleases.isEmpty else { return nil }

        // Android-only tags share this repository.
        let pool = parsedReleases.filter { $0.dmgDownloadURL != nil }
        guard let best = pool.max(by: { compareSemVer($0.version, $1.version) < 0 }) else { return nil }
        let isNewer = compareSemVer(best.version, currentVersion) > 0
        return (best, isNewer)
    }
}

// MARK: - URLSessionDownloadDelegate

extension UpdateManager: URLSessionDownloadDelegate {
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard downloadTask === activeDownloadTask else { return }
        if totalBytesExpectedToWrite > 0 {
            downloadProgress = max(0, min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
            let doneStr = ByteCountFormatter.string(fromByteCount: totalBytesWritten, countStyle: .file)
            let totStr = ByteCountFormatter.string(fromByteCount: totalBytesExpectedToWrite, countStyle: .file)
            downloadStatus = "\(activeDownloadFilename) 다운로드 중… (\(doneStr) / \(totStr))"
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard downloadTask === activeDownloadTask, let release = expected else { return }
        let fm = FileManager.default
        let dir = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let temp = dir.appendingPathComponent(".aura-" + UUID().uuidString + ".dmg")
        guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200,
              downloadTask.response?.url?.scheme == "https",
              (try? fm.moveItem(at: location, to: temp)) != nil else {
            self.urlSession(session, task: downloadTask, didCompleteWithError: URLError(.badServerResponse))
            return
        }
        downloadStatus = "설치 이미지의 크기와 서명을 확인하고 있습니다."
        DispatchQueue.global(qos: .utility).async {
            let valid = Self.matches(temp, size: release.dmgSizeBytes, digest: release.digest)
            let trusted = valid && Self.signedByCurrentTeam(temp)
            DispatchQueue.main.async {
                let fm = FileManager.default
                defer { try? fm.removeItem(at: temp) }
                guard downloadTask === self.activeDownloadTask else { return }
                self.isDownloadingDmg = false
                session.finishTasksAndInvalidate()
                self.downloadSession = nil
                self.activeDownloadTask = nil
                guard valid else {
                    self.downloadStatus = "파일 크기 또는 SHA-256이 일치하지 않아 설치 이미지를 삭제했습니다."
                    return
                }
                let name = URL(fileURLWithPath: self.activeDownloadFilename).lastPathComponent
                var dest = dir.appendingPathComponent(name)
                if fm.fileExists(atPath: dest.path) {
                    dest = dir.appendingPathComponent("AURA-" + UUID().uuidString + ".dmg")
                }
                do {
                    try fm.moveItem(at: temp, to: dest)
                    self.downloadProgress = 1
                    self.downloadedDmgURL = dest
                    guard trusted else {
                        self.downloadStatus = "SHA-256이 일치합니다. 개발자 서명을 확인할 수 없어 자동으로 열지 않았습니다."
                        return
                    }
                    self.downloadStatus = NSWorkspace.shared.open(dest) ? "설치 이미지를 열었습니다." : "설치 이미지를 열지 못했습니다."
                } catch { self.downloadStatus = "저장하지 못했습니다. " + error.localizedDescription }
            }
        }
    }

    static func matches(_ url: URL, size: Int64, digest: String?) -> Bool {
        guard size > 0, let bytes = try? Data(contentsOf: url, options: .mappedIfSafe),
              bytes.count == size else { return false }
        return digest == "sha256:" + SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private static func signedByCurrentTeam(_ url: URL) -> Bool {
        var app: SecStaticCode?, dmg: SecStaticCode?, info: CFDictionary?, requirement: SecRequirement?
        let flags = SecCSFlags()
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, flags, &app) == errSecSuccess,
              let app, SecCodeCopySigningInformation(app, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
              !team.isEmpty, team.allSatisfy({ $0.isLetter || $0.isNumber }),
              SecStaticCodeCreateWithPath(url as CFURL, flags, &dmg) == errSecSuccess, let dmg,
              SecRequirementCreateWithString("anchor apple generic and certificate leaf[subject.OU] = \"\(team)\"" as CFString, flags, &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecStaticCodeCheckValidity(dmg, flags, requirement) == errSecSuccess
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard task === activeDownloadTask, let error else { return }
        if (error as NSError).code == NSURLErrorCancelled { return }
        isDownloadingDmg = false
        downloadStatus = "다운로드 실패: \(error.localizedDescription)"
        downloadSession?.finishTasksAndInvalidate()
        downloadSession = nil
        activeDownloadTask = nil
    }
}
