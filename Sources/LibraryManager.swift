import Foundation
import AVFoundation
import AppKit
import ImageIO
import CoreImage

// MARK: - Isolated High-Frequency Scan & Analysis Progress State

final class ScanProgressState: ObservableObject {
    @Published var isScanning: Bool = false
    @Published var scanPhase: String = ""
    @Published var scanStatus: String = ""
    @Published var scanCurrentItem: String = ""
    @Published var scanDiscoveredCount: Int = 0
    @Published var scanProcessedCount: Int = 0
    @Published var scanTotalCount: Int = 0
    @Published var scanProgress: Double? = nil
    @Published var scanCompletedBanner: String = ""
    @Published var batchAnalysisStatus: String = ""
    @Published var isBatchAnalyzing: Bool = false
}

// MARK: - Pre-Indexed Directory Tree for O(1) Folder Browsing (10,000+ tracks)

struct FolderTreeIndex {
    var directTracks: [String: [Track]] = [:]
    var childDirs: [String: [String]] = [:]
    var subtreeTrackCount: [String: Int] = [:]
    var subtreeLatestAddedAt: [String: Date] = [:]
    var sampleTrack: [String: Track] = [:]

    static func build(from localTracks: [Track], roots: [String]) -> FolderTreeIndex {
        var idx = FolderTreeIndex()
        var childSets: [String: Set<String>] = [:]

        func norm(_ raw: String) -> String {
            var p = raw
            while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
            return p
        }

        let normRoots = roots.map(norm)

        for track in localTracks {
            let parent = norm((track.path as NSString).deletingLastPathComponent)
            idx.directTracks[parent, default: []].append(track)

            // Walk upward from parent to matching root (or 4 levels max if unrooted)
            let matchedRoot = normRoots
                .filter { parent == $0 || parent.hasPrefix($0 + "/") }
                .max(by: { $0.count < $1.count })

            var cur = parent
            var hops = 0
            while !cur.isEmpty && hops < 16 {
                idx.subtreeTrackCount[cur, default: 0] += 1
                if let prev = idx.subtreeLatestAddedAt[cur] {
                    if track.addedAt > prev { idx.subtreeLatestAddedAt[cur] = track.addedAt }
                } else {
                    idx.subtreeLatestAddedAt[cur] = track.addedAt
                }
                if idx.sampleTrack[cur] == nil {
                    idx.sampleTrack[cur] = track
                }
                if let r = matchedRoot, cur == r { break }
                let up = norm((cur as NSString).deletingLastPathComponent)
                if up == cur || up.isEmpty { break }
                if let r = matchedRoot, !up.hasPrefix(r) { break }
                childSets[up, default: []].insert(cur)
                if matchedRoot == nil { break }
                cur = up
                hops += 1
            }
        }

        for (dir, set) in childSets {
            idx.childDirs[dir] = set.sorted {
                URL(fileURLWithPath: $0).lastPathComponent.localizedStandardCompare(URL(fileURLWithPath: $1).lastPathComponent) == .orderedAscending
            }
        }
        return idx
    }
}

/// Isolated listening history store so periodic 15s listening logs never invalidate 18,000-track library views.
final class ListeningStatsStore: ObservableObject {
    @Published var events: [ListeningEvent] = []
}

/// Isolated artwork store so 50+ visible ArtworkView cells never re-render when unrelated LibraryManager state (config, favorites, playlists) changes.
final class ArtworkStore: ObservableObject {
    @Published var revision: Int = 0
    weak var library: LibraryManager?

    func cachedArtwork(for track: Track, maxPixel: Int) -> NSImage? {
        library?.cachedArtwork(for: track, maxPixel: maxPixel)
    }

    func loadArtworkAsync(for track: Track, maxPixel: Int, completion: @escaping (NSImage?) -> Void) {
        library?.loadArtworkAsync(for: track, maxPixel: maxPixel, completion: completion)
    }

    func cachedFolderArtwork(forDirectoryPath dirPath: String) -> NSImage? {
        library?.cachedFolderArtwork(forDirectoryPath: dirPath)
    }

    func loadFolderArtworkAsync(forDirectoryPath dirPath: String, completion: @escaping (NSImage?) -> Void) {
        library?.loadFolderArtworkAsync(forDirectoryPath: dirPath, completion: completion)
    }

    func loadBlurredBackdrop(for track: Track, completion: @escaping (NSImage?) -> Void) {
        library?.loadBlurredBackdrop(for: track, completion: completion)
    }

    func makeBlurredBackdropImage(from source: NSImage, completion: @escaping (NSImage?) -> Void) {
        library?.makeBlurredBackdropImage(from: source, completion: completion)
    }
}

// MARK: - Unified Local + DSD + Drive Library, Custom Mixes, Stats, ReplayGain & Backup

final class LibraryManager: ObservableObject {
    static let supportedExtensions: Set<String> = [
        "mp3", "flac", "m4a", "alac", "wav", "aiff", "aif", "aac", "caf", "mp4", "opus", "ogg", "dsf", "dff"
    ]

    @Published var localTracks: [Track] = [] {
        didSet { rebuildVisibleTracks() }
    }
    @Published var driveTracks: [Track] = [] {
        didSet { rebuildVisibleTracks() }
    }
    @Published var folders: [String] = [] {
        didSet { cachedFolderIndex = nil }
    }
    @Published var favorites: Set<String> = [] {
        didSet { cachedFavoriteTracks = nil }
    }
    @Published var hiddenPaths: Set<String> = [] {
        didSet { rebuildVisibleTracks() }
    }
    @Published var playlists: [Playlist] = []
    @Published var customMixes: [CustomMixRule] = []
    @Published var bookmarks: [Bookmark] = []
    /// Isolated listening history store observed only by ListeningStatsView.
    let statsStore = ListeningStatsStore()
    var listeningEvents: [ListeningEvent] {
        get { statsStore.events }
        set {
            statsStore.events = newValue
            heardTrackPaths = Set(newValue.map(\.trackPath))
            cachedUnheardTracks = nil
            cachedLongTimeUnheardTracks = nil
        }
    }
    private var heardTrackPaths: Set<String> = []
    @Published var config: AudioConfig = AudioConfig() {
        didSet {
            scheduleConfigSave()
            onConfigChanged?(config)
        }
    }
    @Published var fontScale: FontScaleOption = .large {
        didSet { UserDefaults.standard.set(fontScale.rawValue, forKey: "aura.ui.fontScale") }
    }
    @Published var trackGains: [String: MeasuredGain] = [:]
    @Published var albumGains: [String: MeasuredGain] = [:]
    @Published var lyricOffsets: [String: Double] = [:]

    /// Isolated progress publisher so 8Hz scan updates never invalidate 10,000-track library views.
    let scanState = ScanProgressState()

    var isScanning: Bool { get { scanState.isScanning } set { scanState.isScanning = newValue } }
    var scanPhase: String { get { scanState.scanPhase } set { scanState.scanPhase = newValue } }
    var scanStatus: String { get { scanState.scanStatus } set { scanState.scanStatus = newValue } }
    var scanCurrentItem: String { get { scanState.scanCurrentItem } set { scanState.scanCurrentItem = newValue } }
    var scanDiscoveredCount: Int { get { scanState.scanDiscoveredCount } set { scanState.scanDiscoveredCount = newValue } }
    var scanProcessedCount: Int { get { scanState.scanProcessedCount } set { scanState.scanProcessedCount = newValue } }
    var scanTotalCount: Int { get { scanState.scanTotalCount } set { scanState.scanTotalCount = newValue } }
    var scanProgress: Double? { get { scanState.scanProgress } set { scanState.scanProgress = newValue } }
    var scanCompletedBanner: String { get { scanState.scanCompletedBanner } set { scanState.scanCompletedBanner = newValue } }
    var batchAnalysisStatus: String { get { scanState.batchAnalysisStatus } set { scanState.batchAnalysisStatus = newValue } }
    var isBatchAnalyzing: Bool { get { scanState.isBatchAnalyzing } set { scanState.isBatchAnalyzing = newValue } }

    var onConfigChanged: ((AudioConfig) -> Void)?

    private let appDir: URL
    private let artDir: URL
    private let artCache = NSCache<NSString, NSImage>()
    private let folderArtImageCache = NSCache<NSString, NSImage>()
    private let backdropCache = NSCache<NSString, NSImage>()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var missingArtKeys: Set<String> = []
    private var folderArtURLCache: [String: URL?] = [:]
    private var inFlightTrackArt: [String: [(NSImage?) -> Void]] = [:]
    private var inFlightFolderArt: [String: [(NSImage?) -> Void]] = [:]
    private let artLock = NSLock()
    let artworkStore = ArtworkStore()
    var artworkRevision: Int {
        get { artworkStore.revision }
        set { artworkStore.revision = newValue }
    }
    private let ioQueue = DispatchQueue(label: "dev.aura.macos.library.io", qos: .utility)
    private let artworkOpQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "dev.aura.macos.library.art"
        q.qualityOfService = .userInitiated
        q.maxConcurrentOperationCount = 3
        return q
    }()
    private let scanStateLock = NSLock()
    private var scanCancelled = false
    private var configSaveWorkItem: DispatchWorkItem?
    private var listeningSaveWorkItem: DispatchWorkItem?
    private var hasUnsavedListening = false
    private var batchCancelled = false

    // Pre-computed O(1) caches (invalidated only when tracks/favorites/listening change)
    private(set) var visibleTracksCache: [Track] = []
    private var cachedSortedAll: [SortOrder: [Track]] = [:]
    private var cachedRecentTracks: [Track]?
    private var cachedFavoriteTracks: [Track]?
    private var cachedUnheardTracks: [Track]?
    private var cachedLongTimeUnheardTracks: [Track]?
    private var cachedAlbumGroups: [(key: String, tracks: [Track])]?
    private var cachedArtistGroups: [(key: String, tracks: [Track])]?
    private var cachedFolderIndex: FolderTreeIndex?

    /// All visible tracks (local + Drive, excluding hidden tracks).
    var tracks: [Track] {
        visibleTracksCache
    }

    var hiddenTracks: [Track] {
        if hiddenPaths.isEmpty { return [] }
        return (localTracks + driveTracks).filter { hiddenPaths.contains($0.path) }
    }

    private func rebuildVisibleTracks() {
        let all = localTracks + driveTracks
        if hiddenPaths.isEmpty {
            visibleTracksCache = all
        } else {
            visibleTracksCache = all.filter { !hiddenPaths.contains($0.path) }
        }
        cachedSortedAll.removeAll(keepingCapacity: true)
        cachedRecentTracks = nil
        cachedFavoriteTracks = nil
        cachedUnheardTracks = nil
        cachedLongTimeUnheardTracks = nil
        cachedAlbumGroups = nil
        cachedArtistGroups = nil
        cachedFolderIndex = nil
    }

    var folderIndex: FolderTreeIndex {
        if let idx = cachedFolderIndex { return idx }
        let built = FolderTreeIndex.build(from: tracks.filter { !$0.isDrive }, roots: folders)
        cachedFolderIndex = built
        return built
    }

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        appDir = base.appendingPathComponent("AURA", isDirectory: true)
        artDir = appDir.appendingPathComponent("Artwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: artDir, withIntermediateDirectories: true)
        if let rawScale = UserDefaults.standard.string(forKey: "aura.ui.fontScale"),
           let opt = FontScaleOption(rawValue: rawScale) {
            fontScale = opt
        }
        artCache.countLimit = 220
        artCache.totalCostLimit = 40 * 1024 * 1024
        folderArtImageCache.countLimit = 120
        folderArtImageCache.totalCostLimit = 24 * 1024 * 1024
        backdropCache.countLimit = 12
        artworkStore.library = self
        loadAll()
        rebuildVisibleTracks()
        let savedSchema = UserDefaults.standard.integer(forKey: "aura.library.metadataSchema")
        if savedSchema < 2 && !localTracks.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.refreshAllMetadata(markSchema: 2)
            }
        } else {
            if savedSchema < 2 {
                UserDefaults.standard.set(2, forKey: "aura.library.metadataSchema")
            }
            if config.scanOnLaunch && !folders.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                    self?.rescanAll()
                }
            }
        }
    }

    // MARK: - Persistence

    private func fileURL(_ name: String) -> URL {
        appDir.appendingPathComponent(name)
    }

    private func loadAll() {
        if let c: AudioConfig = readJSON("config.json") { config = c }
        if let f: [String] = readJSON("folders.json") { folders = f }
        if let t: [Track] = readJSON("library.json") { localTracks = t }
        if let fav: [String] = readJSON("favorites.json") { favorites = Set(fav) }
        if let hid: [String] = readJSON("hidden.json") { hiddenPaths = Set(hid) }
        if let pl: [Playlist] = readJSON("playlists.json") { playlists = pl }
        if let cm: [CustomMixRule] = readJSON("custom_mixes.json") { customMixes = cm }
        if let bm: [Bookmark] = readJSON("bookmarks.json") { bookmarks = bm }
        if let ev: [ListeningEvent] = readJSON("listening.json") { listeningEvents = ev }
        if let tg: [String: MeasuredGain] = readJSON("track_gains.json") { trackGains = tg }
        if let ag: [String: MeasuredGain] = readJSON("album_gains.json") { albumGains = ag }
        if let lo: [String: Double] = readJSON("lyric_offsets.json") { lyricOffsets = lo }
    }

    private func readJSON<T: Decodable>(_ name: String) -> T? {
        guard let data = try? Data(contentsOf: fileURL(name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func writeJSON<T: Encodable>(_ value: T, name: String) {
        let url = fileURL(name)
        ioQueue.async {
            if let data = try? JSONEncoder().encode(value) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private func scheduleConfigSave() {
        configSaveWorkItem?.cancel()
        let snapshot = config
        let work = DispatchWorkItem { [weak self] in
            self?.writeJSON(snapshot, name: "config.json")
        }
        configSaveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func saveConfig() { writeJSON(config, name: "config.json") }
    private func saveFolders() { writeJSON(folders, name: "folders.json") }
    private func saveTracks() { writeJSON(localTracks, name: "library.json") }
    private func saveFavorites() { writeJSON(Array(favorites), name: "favorites.json") }
    private func saveHidden() { writeJSON(Array(hiddenPaths), name: "hidden.json") }
    private func savePlaylists() { writeJSON(playlists, name: "playlists.json") }
    private func saveCustomMixes() { writeJSON(customMixes, name: "custom_mixes.json") }
    private func saveBookmarks() { writeJSON(bookmarks, name: "bookmarks.json") }
    private func saveListening() {
        listeningSaveWorkItem?.cancel()
        listeningSaveWorkItem = nil
        hasUnsavedListening = false
        writeJSON(listeningEvents, name: "listening.json")
    }

    private func scheduleListeningSave() {
        hasUnsavedListening = true
        guard listeningSaveWorkItem == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.listeningSaveWorkItem = nil
            if self.hasUnsavedListening {
                self.hasUnsavedListening = false
                self.writeJSON(self.listeningEvents, name: "listening.json")
            }
        }
        listeningSaveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 45.0, execute: work)
    }

    func flushPendingSaves() {
        if let work = configSaveWorkItem {
            work.cancel()
            configSaveWorkItem = nil
            let url = fileURL("config.json")
            if let data = try? JSONEncoder().encode(config) {
                try? data.write(to: url, options: .atomic)
            }
        }
        if hasUnsavedListening {
            listeningSaveWorkItem?.cancel()
            listeningSaveWorkItem = nil
            hasUnsavedListening = false
            let url = fileURL("listening.json")
            if let data = try? JSONEncoder().encode(listeningEvents) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }
    private func saveGains() {
        writeJSON(trackGains, name: "track_gains.json")
        writeJSON(albumGains, name: "album_gains.json")
    }
    private func saveLyricOffsets() { writeJSON(lyricOffsets, name: "lyric_offsets.json") }

    func updateDriveTracks(_ incoming: [Track]) {
        driveTracks = incoming
    }

    // MARK: - Folder Management & Scanning

    func addFolderViaPanel() {
        let panel = NSOpenPanel()
        panel.title = "음악 폴더 선택"
        panel.message = "라이브러리에 추가할 음악 폴더를 선택해 주세요."
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            var added = false
            for url in panel.urls {
                let p = url.path
                if !folders.contains(p) {
                    folders.append(p)
                    added = true
                }
            }
            if added {
                saveFolders()
                rescanAll()
            }
        }
    }

    func importFilesViaPanel(onComplete: @escaping ([Track]) -> Void) {
        let panel = NSOpenPanel()
        panel.title = "음악 파일 열기"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            let urls = panel.urls
            DispatchQueue.global(qos: .userInitiated).async {
                var imported: [Track] = []
                for url in urls where Self.supportedExtensions.contains(url.pathExtension.lowercased()) {
                    if let t = self.extractTrack(url: url, rootFolder: url.deletingLastPathComponent().path) {
                        imported.append(t)
                    }
                }
                DispatchQueue.main.async {
                    for t in imported where !self.localTracks.contains(where: { $0.path == t.path }) {
                        self.localTracks.append(t)
                    }
                    self.saveTracks()
                    onComplete(imported)
                }
            }
        }
    }

    func removeFolder(_ path: String) {
        folders.removeAll { $0 == path }
        saveFolders()
        localTracks.removeAll { $0.path.hasPrefix(path) }
        saveTracks()
    }

    func cancelScan() {
        scanStateLock.lock()
        scanCancelled = true
        scanStateLock.unlock()
        scanPhase = "탐색 중단 중…"
        scanStatus = "폴더 탐색을 중단하고 있습니다…"
    }

    private func isScanCancelled() -> Bool {
        scanStateLock.lock()
        let cancelled = scanCancelled
        scanStateLock.unlock()
        return cancelled
    }

    private func beginScanState(phase: String, status: String, currentItem: String) {
        scanStateLock.lock()
        scanCancelled = false
        scanStateLock.unlock()
        clearArtworkNegativeCaches()
        isScanning = true
        scanPhase = phase
        scanStatus = status
        scanCurrentItem = currentItem
        scanDiscoveredCount = 0
        scanProcessedCount = 0
        scanTotalCount = 0
        scanProgress = nil
        scanCompletedBanner = ""
    }

    private func finishScanBanner(_ message: String) {
        scanStatus = message
        scanCompletedBanner = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self] in
            if self?.scanCompletedBanner == message {
                self?.scanCompletedBanner = ""
            }
        }
    }

    func rescanFolder(_ folderPath: String) {
        guard !isScanning else { return }
        let folderName = URL(fileURLWithPath: folderPath).lastPathComponent
        beginScanState(
            phase: "폴더 탐색 중",
            status: "'\(folderName)' 폴더에서 오디오 파일을 찾는 중…",
            currentItem: folderName
        )
        let existingMap = Dictionary(uniqueKeysWithValues: localTracks.map { ($0.path, $0) })

        DispatchQueue.global(qos: .userInitiated).async {
            let scanned = self.scanPaths([folderPath], existingMap: existingMap, streamIncremental: false)
            let cancelled = self.isScanCancelled()
            DispatchQueue.main.async {
                if !cancelled {
                    var merged = self.localTracks.filter { !$0.path.hasPrefix(folderPath) }
                    merged.append(contentsOf: scanned)
                    merged.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
                    self.localTracks = merged
                    self.saveTracks()
                }
                self.isScanning = false
                self.scanProgress = nil
                self.scanCurrentItem = ""
                if cancelled {
                    self.finishScanBanner("폴더 탐색이 취소되었습니다.")
                } else {
                    self.finishScanBanner("'\(folderName)' 폴더 탐색 완료 (\(scanned.count)곡)")
                }
            }
        }
    }

    func refreshAllMetadata(markSchema: Int? = nil) {
        guard !isScanning else { return }
        let snapshot = localTracks
        guard !snapshot.isEmpty else {
            if let markSchema { UserDefaults.standard.set(markSchema, forKey: "aura.library.metadataSchema") }
            return
        }
        let targetFolders = folders
        beginScanState(
            phase: "메타데이터 다시 읽는 중",
            status: "0 / \(snapshot.count)곡 태그 분석 중…",
            currentItem: ""
        )
        scanTotalCount = snapshot.count
        scanProgress = 0.0

        DispatchQueue.global(qos: .userInitiated).async {
            let total = snapshot.count
            let lock = NSLock()
            var updated = snapshot
            var processed = 0
            var lastUi = ProcessInfo.processInfo.systemUptime
            let workerLimit = max(2, min(6, ProcessInfo.processInfo.activeProcessorCount))
            let semaphore = DispatchSemaphore(value: workerLimit)
            let group = DispatchGroup()
            let queue = DispatchQueue(label: "dev.aura.macos.meta.workers", qos: .userInitiated, attributes: .concurrent)

            for idx in 0..<total {
                if self.isScanCancelled() { break }
                semaphore.wait()
                if self.isScanCancelled() {
                    semaphore.signal()
                    break
                }
                group.enter()
                let old = snapshot[idx]
                queue.async {
                    defer {
                        semaphore.signal()
                        group.leave()
                    }
                    if self.isScanCancelled() { return }
                    let url = old.url
                    let root = targetFolders.first(where: { old.path.hasPrefix($0) }) ?? url.deletingLastPathComponent().path
                    let refreshed = self.extractTrack(url: url, rootFolder: root) ?? old

                    lock.lock()
                    var merged = refreshed
                    merged.addedAt = old.addedAt
                    updated[idx] = merged
                    processed += 1
                    let done = processed
                    let now = ProcessInfo.processInfo.systemUptime
                    let shouldUi = (now - lastUi >= 0.12) || done == total
                    if shouldUi { lastUi = now }
                    lock.unlock()

                    if shouldUi {
                        let frac = Double(done) / Double(max(1, total))
                        let pct = Int((frac * 100.0).rounded())
                        let name = url.lastPathComponent
                        DispatchQueue.main.async {
                            self.scanProcessedCount = done
                            self.scanTotalCount = total
                            self.scanProgress = frac
                            self.scanCurrentItem = name
                            self.scanStatus = "\(done) / \(total)곡 메타데이터 업데이트 중 (\(pct)%)"
                        }
                    }
                }
            }
            group.wait()

            let cancelled = self.isScanCancelled()
            if !cancelled {
                updated.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            }
            DispatchQueue.main.async {
                self.localTracks = updated
                self.saveTracks()
                self.artworkRevision += 1
                if !cancelled, let markSchema {
                    UserDefaults.standard.set(markSchema, forKey: "aura.library.metadataSchema")
                }
                self.isScanning = false
                self.scanProgress = nil
                self.scanCurrentItem = ""
                if cancelled {
                    self.finishScanBanner("메타데이터 갱신 중단됨 (\(processed)곡 반영)")
                } else {
                    self.finishScanBanner("\(updated.count)곡의 메타데이터·비트깊이·앨범아트를 갱신했습니다.")
                }
            }
        }
    }

    func rescanAll() {
        guard !isScanning else { return }
        let targetFolders = folders
        if targetFolders.isEmpty {
            localTracks = []
            saveTracks()
            return
        }
        let firstName = URL(fileURLWithPath: targetFolders[0]).lastPathComponent
        beginScanState(
            phase: "폴더 탐색 중",
            status: "음악 폴더에서 오디오 파일을 찾는 중…",
            currentItem: firstName
        )
        let existingMap = Dictionary(uniqueKeysWithValues: localTracks.map { ($0.path, $0) })
        let wasEmpty = localTracks.isEmpty

        DispatchQueue.global(qos: .userInitiated).async {
            let updated = self.scanPaths(targetFolders, existingMap: existingMap, streamIncremental: wasEmpty)
            let cancelled = self.isScanCancelled()
            DispatchQueue.main.async {
                if !cancelled || !updated.isEmpty {
                    self.localTracks = updated
                    self.saveTracks()
                }
                self.isScanning = false
                self.scanProgress = nil
                self.scanCurrentItem = ""
                if cancelled {
                    self.finishScanBanner("탐색 중단됨 · 현재까지 \(updated.count)곡 반영")
                } else if updated.isEmpty {
                    self.finishScanBanner("지원되는 오디오 파일을 찾지 못했습니다.")
                } else {
                    self.finishScanBanner("\(updated.count)곡을 라이브러리에 불러왔습니다.")
                }
            }
        }
    }

    private func scanPaths(_ targetFolders: [String], existingMap: [String: Track], streamIncremental: Bool) -> [Track] {
        var discovered: [URL] = []
        let fm = FileManager.default
        var lastUiUpdate = ProcessInfo.processInfo.systemUptime

        // Phase 1: Enumerate audio files with live folder/count feedback
        for folder in targetFolders {
            if isScanCancelled() { break }
            let rootURL = URL(fileURLWithPath: folder)
            let rootName = rootURL.lastPathComponent
            DispatchQueue.main.async {
                self.scanPhase = "폴더 탐색 중"
                self.scanCurrentItem = rootName
                self.scanStatus = "'\(rootName)' 폴더를 탐색하고 있습니다… (\(discovered.count)개 발견)"
            }
            if let enumerator = fm.enumerator(
                at: rootURL,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) {
                for case let url as URL in enumerator {
                    if isScanCancelled() { break }
                    if Self.supportedExtensions.contains(url.pathExtension.lowercased()) {
                        discovered.append(url)
                        let now = ProcessInfo.processInfo.systemUptime
                        if now - lastUiUpdate >= 0.12 {
                            lastUiUpdate = now
                            let foundCount = discovered.count
                            let dirName = url.deletingLastPathComponent().lastPathComponent
                            DispatchQueue.main.async {
                                self.scanDiscoveredCount = foundCount
                                self.scanCurrentItem = dirName
                                self.scanStatus = "오디오 파일 탐색 중… \(foundCount)개 발견"
                            }
                        }
                    }
                }
            }
        }

        let total = discovered.count
        DispatchQueue.main.async {
            self.scanDiscoveredCount = total
            self.scanTotalCount = total
            self.scanProcessedCount = 0
            self.scanPhase = total > 0 ? "메타데이터 분석 중" : "탐색 마무리 중"
            self.scanProgress = total > 0 ? 0.0 : nil
            self.scanStatus = total > 0 ? "0 / \(total)곡 읽는 중…" : "지원되는 오디오 파일이 없습니다."
        }
        if total == 0 || isScanCancelled() { return [] }

        // Phase 2: Bounded concurrent metadata extraction (4 workers) with throttled UI progress
        let lock = NSLock()
        var results = [Track?](repeating: nil, count: total)
        var processed = 0
        var lastStreamCount = 0
        lastUiUpdate = ProcessInfo.processInfo.systemUptime

        let workerLimit = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount))
        let semaphore = DispatchSemaphore(value: workerLimit)
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "dev.aura.macos.scan.workers", qos: .userInitiated, attributes: .concurrent)

        for idx in 0..<total {
            if isScanCancelled() { break }
            semaphore.wait()
            if isScanCancelled() {
                semaphore.signal()
                break
            }
            group.enter()
            let url = discovered[idx]
            queue.async {
                defer {
                    semaphore.signal()
                    group.leave()
                }
                if self.isScanCancelled() { return }
                let root = targetFolders.first(where: { url.path.hasPrefix($0) }) ?? url.deletingLastPathComponent().path
                let track: Track?
                if let old = existingMap[url.path],
                   let vals = try? url.resourceValues(forKeys: [.fileSizeKey]),
                   let size = vals.fileSize,
                   Int64(size) == old.fileSize,
                   !(old.codec.lowercased() == "flac" && (old.bitDepth == 0 || old.artist == "알 수 없는 아티스트")) {
                    var kept = old
                    kept.lrcPath = self.findLocalLrc(for: url)
                    // Backfill missing artwork (e.g. FLAC embedded art or newly added folder cover)
                    if !FileManager.default.fileExists(atPath: self.artworkFileURL(forPath: url.path).path) {
                        self.extractArtworkOnly(url: url)
                    }
                    track = kept
                } else {
                    track = self.extractTrack(url: url, rootFolder: root)
                }

                lock.lock()
                results[idx] = track
                processed += 1
                let currentDone = processed
                let now = ProcessInfo.processInfo.systemUptime
                let shouldUpdateUi = (now - lastUiUpdate >= 0.12) || currentDone == total
                var streamedSnapshot: [Track]? = nil
                if shouldUpdateUi {
                    lastUiUpdate = now
                    if streamIncremental && (currentDone - lastStreamCount >= 80) && currentDone < total {
                        lastStreamCount = currentDone
                        streamedSnapshot = results.compactMap { $0 }
                    }
                }
                lock.unlock()

                if shouldUpdateUi {
                    let frac = Double(currentDone) / Double(total)
                    let pct = Int((frac * 100.0).rounded())
                    let itemName = url.lastPathComponent
                    DispatchQueue.main.async {
                        self.scanProcessedCount = currentDone
                        self.scanTotalCount = total
                        self.scanProgress = frac
                        self.scanCurrentItem = itemName
                        self.scanStatus = "\(currentDone) / \(total)곡 분석 중 (\(pct)%)"
                        if let snap = streamedSnapshot {
                            self.localTracks = snap
                        }
                    }
                }
            }
        }
        group.wait()

        var updated = results.compactMap { $0 }
        updated.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        return updated
    }

    private func findLocalLrc(for audioURL: URL) -> String? {
        let exact = audioURL.deletingPathExtension().appendingPathExtension("lrc")
        if FileManager.default.fileExists(atPath: exact.path) { return exact.path }
        let stemLower = audioURL.deletingPathExtension().lastPathComponent.precomposedStringWithCompatibilityMapping.lowercased()
        let dir = audioURL.deletingLastPathComponent()
        if let entries = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            if let hit = entries.first(where: {
                $0.pathExtension.lowercased() == "lrc"
                    && $0.deletingPathExtension().lastPathComponent.precomposedStringWithCompatibilityMapping.lowercased() == stemLower
            }) {
                return hit.path
            }
        }
        return nil
    }

    private func extractTrack(url: URL, rootFolder: String) -> Track? {
        let fm = FileManager.default
        let fileSize = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        let ext = url.pathExtension.lowercased()

        let relFolder = url.deletingLastPathComponent().path
            .replacingOccurrences(of: rootFolder, with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let folderName = relFolder.isEmpty ? URL(fileURLWithPath: rootFolder).lastPathComponent : relFolder

        // Handle DSF / DFF (DSD) files directly (including DSF ID3v2 tags & embedded artwork)
        if ext == "dsf" || ext == "dff" {
            let header = try? DsdDecoder.parseHeader(url: url)
            var dsdTitle = url.deletingPathExtension().lastPathComponent
            var dsdArtist = "알 수 없는 아티스트"
            var dsdAlbum = url.deletingLastPathComponent().lastPathComponent
            var dsdTrackNum = 0
            if ext == "dsf", let id3 = Self.extractDsfId3Info(url: url) {
                if let t = id3.title, !t.isEmpty { dsdTitle = t }
                if let a = id3.artist, !a.isEmpty { dsdArtist = a }
                if let al = id3.album, !al.isEmpty { dsdAlbum = al }
                if let tn = id3.trackNumber { dsdTrackNum = tn }
                if let art = id3.artworkData {
                    saveArtwork(data: art, forPath: url.path)
                } else {
                    cacheFolderArtworkIfPresent(near: url)
                }
            } else {
                cacheFolderArtworkIfPresent(near: url)
            }
            return Track(
                path: url.path,
                title: dsdTitle,
                artist: dsdArtist,
                album: dsdAlbum,
                genre: "",
                folder: folderName,
                duration: header?.durationSeconds ?? 0,
                trackNumber: dsdTrackNum,
                discNumber: 0,
                sampleRate: header?.sampleRate ?? 2822400,
                bitDepth: 1,
                channels: header?.channels ?? 2,
                codec: ext,
                fileSize: fileSize,
                addedAt: Date(),
                lrcPath: findLocalLrc(for: url)
            )
        }

        // Native fast FLAC parser: reads STREAMINFO (bitDepth/rate/duration), VORBIS_COMMENT (tags), and PICTURE in 1 pass
        if ext == "flac", let flac = Self.extractFlacMetadata(url: url) {
            let title = flac.title.flatMap { $0.isEmpty ? nil : $0 } ?? url.deletingPathExtension().lastPathComponent
            let artist = flac.artist.flatMap { $0.isEmpty ? nil : $0 }
                ?? flac.albumArtist.flatMap { $0.isEmpty ? nil : $0 }
                ?? "알 수 없는 아티스트"
            let album = flac.album.flatMap { $0.isEmpty ? nil : $0 } ?? url.deletingLastPathComponent().lastPathComponent
            let genre = flac.genre ?? ""
            let trackNum = flac.trackNumber ?? 0
            let discNum = flac.discNumber ?? 0
            var duration = flac.duration
            var sampleRate = flac.sampleRate
            let bitDepth = flac.bitDepth
            var channels = flac.channels > 0 ? flac.channels : 2

            if duration <= 0 || sampleRate <= 0 {
                if let file = try? AVAudioFile(forReading: url) {
                    if sampleRate <= 0 { sampleRate = Int(file.fileFormat.sampleRate.rounded()) }
                    if channels <= 0 { channels = Int(file.fileFormat.channelCount) }
                    if duration <= 0 && file.fileFormat.sampleRate > 0 {
                        duration = Double(file.length) / file.fileFormat.sampleRate
                    }
                }
            }

            if let art = flac.artworkData {
                saveArtwork(data: art, forPath: url.path)
            } else {
                cacheFolderArtworkIfPresent(near: url)
            }

            return Track(
                path: url.path,
                title: title,
                artist: artist,
                album: album,
                genre: genre,
                folder: folderName,
                duration: duration,
                trackNumber: trackNum,
                discNumber: discNum,
                sampleRate: sampleRate,
                bitDepth: bitDepth,
                channels: channels,
                codec: ext,
                fileSize: fileSize,
                addedAt: Date(),
                lrcPath: findLocalLrc(for: url)
            )
        }

        let asset = AVURLAsset(url: url)
        var title = url.deletingPathExtension().lastPathComponent
        var artist = "알 수 없는 아티스트"
        var album = url.deletingLastPathComponent().lastPathComponent
        var genre = ""
        var trackNum = 0
        var discNum = 0
        var artworkData: Data?

        let loaded = Self.loadOnScanWorker {
            var title = url.deletingPathExtension().lastPathComponent
            var artist = "알 수 없는 아티스트"
            var album = url.deletingLastPathComponent().lastPathComponent
            var genre = ""
            var trackNum = 0, discNum = 0
            var artworkData: Data?
            for item in (try? await asset.load(.commonMetadata)) ?? [] {
                guard let key = item.commonKey else { continue }
                switch key {
                case .commonKeyTitle:
                    if let v = (try? await item.load(.stringValue)), !v.isEmpty { title = v }
                case .commonKeyArtist:
                    if let v = (try? await item.load(.stringValue)), !v.isEmpty { artist = v }
                case .commonKeyAlbumName:
                    if let v = (try? await item.load(.stringValue)), !v.isEmpty { album = v }
                case .commonKeyType:
                    if let v = (try? await item.load(.stringValue)), !v.isEmpty { genre = v }
                case .commonKeyArtwork:
                    if let d = await Self.metadataImageData(from: item) { artworkData = d }
                default:
                    break
                }
            }

            for item in (try? await asset.load(.metadata)) ?? [] {
                if artworkData == nil {
                    let idLower = (item.identifier?.rawValue ?? "").lowercased()
                    let keyLower = (item.key as? String ?? "").lowercased()
                    if idLower.contains("apic") || idLower.contains("covr") || idLower.contains("artwork") || idLower.contains("picture")
                        || keyLower.contains("apic") || keyLower.contains("covr") || keyLower.contains("pic") {
                        if let d = await Self.metadataImageData(from: item) { artworkData = d }
                    }
                }
                if let keyStr = item.identifier?.rawValue.lowercased() {
                    if keyStr.contains("trkn") || keyStr.contains("tracknumber") {
                        if let n = (try? await item.load(.numberValue))?.intValue { trackNum = n }
                        else if let s = (try? await item.load(.stringValue)), let n = Int(s.split(separator: "/").first.map(String.init) ?? "") {
                            trackNum = n
                        }
                    } else if keyStr.contains("disk") || keyStr.contains("discnumber") {
                        if let n = (try? await item.load(.numberValue))?.intValue { discNum = n }
                    } else if genre.isEmpty && keyStr.contains("genre") {
                        if let s = (try? await item.load(.stringValue)), !s.isEmpty { genre = s }
                    }
                }
            }

            let time = (try? await asset.load(.duration)) ?? .zero
            return (title, artist, album, genre, trackNum, discNum, artworkData, time)
        }
        (title, artist, album, genre, trackNum, discNum, artworkData, _) = loaded

        // Native binary fallbacks when AVFoundation misses embedded FLAC PICTURE or ID3v2 tags/APIC
        if ext == "mp3", (artist == "알 수 없는 아티스트" || artworkData == nil || trackNum == 0 || genre.isEmpty) {
            if let id3 = Self.extractId3v2Info(url: url, offset: 0) {
                if title == url.deletingPathExtension().lastPathComponent, let t = id3.title, !t.isEmpty { title = t }
                if artist == "알 수 없는 아티스트", let a = id3.artist, !a.isEmpty { artist = a }
                if album == url.deletingLastPathComponent().lastPathComponent, let al = id3.album, !al.isEmpty { album = al }
                if genre.isEmpty, let g = id3.genre, !g.isEmpty { genre = g }
                if trackNum == 0, let tn = id3.trackNumber { trackNum = tn }
                if discNum == 0, let dn = id3.discNumber { discNum = dn }
                if artworkData == nil, let art = id3.artworkData { artworkData = art }
            }
        }
        if artworkData == nil {
            artworkData = Self.extractNativeEmbeddedArtwork(url: url)
        }

        var duration = CMTimeGetSeconds(loaded.7)
        if !duration.isFinite || duration < 0 { duration = 0 }

        var sampleRate = 0
        var bitDepth = 0
        var channels = 2
        if let file = try? AVAudioFile(forReading: url) {
            sampleRate = Int(file.fileFormat.sampleRate.rounded())
            channels = Int(file.fileFormat.channelCount)
            if duration <= 0 && file.fileFormat.sampleRate > 0 {
                duration = Double(file.length) / file.fileFormat.sampleRate
            }
            if let bits = file.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int {
                bitDepth = bits
            } else {
                let bpc = file.fileFormat.streamDescription.pointee.mBitsPerChannel
                if bpc > 0 { bitDepth = Int(bpc) }
            }
        }

        if let data = artworkData {
            saveArtwork(data: data, forPath: url.path)
        } else {
            cacheFolderArtworkIfPresent(near: url)
        }

        return Track(
            path: url.path,
            title: title,
            artist: artist,
            album: album,
            genre: genre,
            folder: folderName,
            duration: duration,
            trackNumber: trackNum,
            discNumber: discNum,
            sampleRate: sampleRate,
            bitDepth: bitDepth,
            channels: channels,
            codec: ext,
            fileSize: fileSize,
            addedAt: Date(),
            lrcPath: findLocalLrc(for: url)
        )
    }

    // MARK: - Artwork Cache

    private func artworkFileURL(forPath path: String) -> URL {
        var hash: UInt64 = 14695981039346656037
        for byte in path.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return artDir.appendingPathComponent(String(format: "%016llx.jpg", hash))
    }

    private func saveArtwork(data: Data, forPath path: String) {
        let dest = artworkFileURL(forPath: path)
        // Fast ImageIO downsampled thumbnail (max 480px) -> low RAM, fast scan, crisp Retina artwork
        if let src = CGImageSourceCreateWithData(data as CFData, nil) {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 480
            ]
            if let cgImg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
                let rep = NSBitmapImageRep(cgImage: cgImg)
                if let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82]) {
                    try? jpg.write(to: dest, options: .atomic)
                    artLock.lock()
                    missingArtKeys.remove(path)
                    artLock.unlock()
                    return
                }
            }
        }
        guard let image = NSImage(data: data),
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82]) else { return }
        try? jpg.write(to: dest, options: .atomic)
        artLock.lock()
        missingArtKeys.remove(path)
        artLock.unlock()
    }

    private static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "webp", "heic", "bmp", "tif", "tiff", "gif"
    ]

    private static let artSubfolderNames: Set<String> = [
        "cover", "covers", "artwork", "art", "scans", "scan", "booklet"
    ]

    func clearArtworkNegativeCaches() {
        artLock.lock()
        missingArtKeys.removeAll()
        folderArtURLCache.removeAll()
        artLock.unlock()
        folderArtImageCache.removeAllObjects()
    }

    func refreshAllArtwork() {
        clearArtworkNegativeCaches()
        artCache.removeAllObjects()
        backdropCache.removeAllObjects()
        let snapshot = localTracks
        ioQueue.async { [weak self] in
            guard let self else { return }
            for track in snapshot {
                let url = track.url
                if !FileManager.default.fileExists(atPath: self.artworkFileURL(forPath: track.path).path) {
                    self.extractArtworkOnly(url: url)
                }
            }
            DispatchQueue.main.async {
                self.artworkRevision += 1
            }
        }
        artworkRevision += 1
    }

    private func extractArtworkOnly(url: URL) {
        if let native = Self.extractNativeEmbeddedArtwork(url: url) {
            saveArtwork(data: native, forPath: url.path)
            return
        }
        let ext = url.pathExtension.lowercased()
        if ext != "dsf" && ext != "dff" {
            let asset = AVURLAsset(url: url)
            let image: Data? = Self.loadOnScanWorker {
                for item in (try? await asset.load(.commonMetadata)) ?? [] where item.commonKey == .commonKeyArtwork {
                    if let d = await Self.metadataImageData(from: item) { return d }
                }
                return nil
            }
            if let image {
                saveArtwork(data: image, forPath: url.path)
                return
            }
        }
        cacheFolderArtworkIfPresent(near: url)
    }

    // Existing bounded scan workers consume a complete record at a time.
    private final class ScanResult<T>: @unchecked Sendable { var value: T? }
    private static func loadOnScanWorker<T>(_ work: @escaping () async -> T) -> T {
        let result = ScanResult<T>()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            result.value = await work()
            done.signal()
        }
        done.wait()
        return result.value!
    }

    private static func metadataImageData(from item: AVMetadataItem) async -> Data? {
        if let d = try? await item.load(.dataValue), !d.isEmpty { return d }
        let value = try? await item.load(.value)
        if let d = value as? Data, !d.isEmpty { return d }
        if let dict = value as? [String: Any], let d = dict["data"] as? Data, !d.isEmpty { return d }
        return nil
    }

    /// Native binary embedded artwork extractor for FLAC (METADATA_BLOCK_PICTURE), MP3 (ID3v2 APIC), and DSF (ID3v2 APIC).
    static func extractNativeEmbeddedArtwork(url: URL) -> Data? {
        let ext = url.pathExtension.lowercased()
        if ext == "flac" {
            return extractFlacPicture(url: url)
        }
        if ext == "dsf" {
            return extractDsfId3Info(url: url)?.artworkData
        }
        if ext == "mp3" {
            return extractId3v2Info(url: url, offset: 0)?.artworkData
        }
        return nil
    }

    struct FlacMetadata {
        var sampleRate: Int = 0
        var channels: Int = 0
        var bitDepth: Int = 0
        var duration: Double = 0
        var title: String?
        var artist: String?
        var albumArtist: String?
        var album: String?
        var genre: String?
        var trackNumber: Int?
        var discNumber: Int?
        var artworkData: Data?
    }

    /// Parses FLAC header blocks: STREAMINFO (0), VORBIS_COMMENT (4), and PICTURE (6) in a single fast file read.
    static func extractFlacMetadata(url: URL) -> FlacMetadata? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        guard var magic = try? fh.read(upToCount: 4), magic.count == 4 else { return nil }

        // Skip optional prepended ID3v2 tag if present before "fLaC"
        if magic[0] == 0x49 && magic[1] == 0x44 && magic[2] == 0x33 {
            guard let restHdr = try? fh.read(upToCount: 6), restHdr.count == 6 else { return nil }
            let id3Size = (Int(restHdr[2] & 0x7F) << 21)
                | (Int(restHdr[3] & 0x7F) << 14)
                | (Int(restHdr[4] & 0x7F) << 7)
                | Int(restHdr[5] & 0x7F)
            try? fh.seek(toOffset: UInt64(10 + id3Size))
            guard let nextMagic = try? fh.read(upToCount: 4), nextMagic.count == 4 else { return nil }
            magic = nextMagic
        }

        guard magic[0] == 0x66, magic[1] == 0x4C, magic[2] == 0x61, magic[3] == 0x43 else { return nil }

        var meta = FlacMetadata()
        var fallbackPicture: Data?

        for _ in 0..<64 {
            guard let hdr = try? fh.read(upToCount: 4), hdr.count == 4 else { break }
            let isLast = (hdr[0] & 0x80) != 0
            let blockType = hdr[0] & 0x7F
            let blockLen = (Int(hdr[1]) << 16) | (Int(hdr[2]) << 8) | Int(hdr[3])

            if blockType == 0 && blockLen >= 18 {
                // STREAMINFO
                guard let si = try? fh.read(upToCount: blockLen), si.count >= 18 else { break }
                var packed: UInt64 = 0
                for i in 10..<18 {
                    packed = (packed << 8) | UInt64(si[i])
                }
                let sr = Int((packed >> 44) & 0xFFFFF)
                let ch = Int((packed >> 41) & 0x7) + 1
                let bps = Int((packed >> 36) & 0x1F) + 1
                let totalSamples = packed & 0xFFFFFFFFF
                meta.sampleRate = sr
                meta.channels = ch
                meta.bitDepth = bps
                if sr > 0 && totalSamples > 0 {
                    meta.duration = Double(totalSamples) / Double(sr)
                }
            } else if blockType == 4 && blockLen >= 8 && blockLen < 4_000_000 {
                // VORBIS_COMMENT (little-endian lengths, UTF-8 KEY=VALUE pairs)
                guard let vc = try? fh.read(upToCount: blockLen), vc.count == blockLen else { break }
                parseVorbisComment(vc, into: &meta)
            } else if blockType == 6 && blockLen > 32 && blockLen < 25_000_000 {
                // METADATA_BLOCK_PICTURE
                guard let payload = try? fh.read(upToCount: blockLen), payload.count == blockLen else { break }
                if let (picType, imgData) = parseFlacPictureBlock(payload) {
                    if picType == 3 { meta.artworkData = imgData }
                    else if fallbackPicture == nil { fallbackPicture = imgData }
                }
            } else {
                let cur = (try? fh.offset()) ?? 0
                try? fh.seek(toOffset: cur + UInt64(blockLen))
            }

            if isLast { break }
        }

        if meta.artworkData == nil {
            meta.artworkData = fallbackPicture
        }
        return meta
    }

    private static func parseVorbisComment(_ data: Data, into meta: inout FlacMetadata) {
        func readLE32(_ offset: Int) -> Int? {
            guard offset >= 0 && offset + 4 <= data.count else { return nil }
            let v = UInt32(data[offset])
                | (UInt32(data[offset + 1]) << 8)
                | (UInt32(data[offset + 2]) << 16)
                | (UInt32(data[offset + 3]) << 24)
            return Int(v)
        }
        guard let vendorLen = readLE32(0), vendorLen >= 0 else { return }
        var pos = 4 + vendorLen
        guard let count = readLE32(pos), count >= 0, count < 4096 else { return }
        pos += 4

        for _ in 0..<count {
            guard let len = readLE32(pos), len >= 0, pos + 4 + len <= data.count else { break }
            pos += 4
            let raw = data.subdata(in: pos..<(pos + len))
            pos += len
            guard let entry = String(data: raw, encoding: .utf8),
                  let eq = entry.firstIndex(of: "=") else { continue }
            let key = entry[..<eq].trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let val = entry[entry.index(after: eq)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if val.isEmpty { continue }

            switch key {
            case "TITLE":
                if meta.title == nil { meta.title = val }
            case "ARTIST":
                if meta.artist == nil { meta.artist = val }
            case "ALBUMARTIST", "ALBUM ARTIST":
                if meta.albumArtist == nil { meta.albumArtist = val }
            case "ALBUM":
                if meta.album == nil { meta.album = val }
            case "GENRE":
                if meta.genre == nil { meta.genre = val }
            case "TRACKNUMBER", "TRACK":
                if meta.trackNumber == nil, let n = Int(val.split(separator: "/").first.map(String.init) ?? "") {
                    meta.trackNumber = n
                }
            case "DISCNUMBER", "DISC":
                if meta.discNumber == nil, let n = Int(val.split(separator: "/").first.map(String.init) ?? "") {
                    meta.discNumber = n
                }
            default:
                break
            }
        }
    }

    /// Parses FLAC header metadata blocks for METADATA_BLOCK_PICTURE (type 6).
    static func extractFlacPicture(url: URL) -> Data? {
        extractFlacMetadata(url: url)?.artworkData
    }

    private static func parseFlacPictureBlock(_ data: Data) -> (UInt32, Data)? {
        func readBE32(_ offset: Int) -> UInt32? {
            guard offset >= 0 && offset + 4 <= data.count else { return nil }
            return (UInt32(data[offset]) << 24)
                | (UInt32(data[offset + 1]) << 16)
                | (UInt32(data[offset + 2]) << 8)
                | UInt32(data[offset + 3])
        }
        guard let picType = readBE32(0), let mimeLen = readBE32(4) else { return nil }
        var pos = 8 + Int(mimeLen)
        guard let descLen = readBE32(pos) else { return nil }
        pos += 4 + Int(descLen) + 16 // skip width, height, depth, indexed colors
        guard let imgLen = readBE32(pos) else { return nil }
        pos += 4
        guard imgLen > 0 && pos + Int(imgLen) <= data.count else { return nil }
        return (picType, data.subdata(in: pos..<(pos + Int(imgLen))))
    }

    struct Id3TagInfo {
        var title: String?
        var artist: String?
        var album: String?
        var genre: String?
        var trackNumber: Int?
        var discNumber: Int?
        var artworkData: Data?
    }

    static func extractDsfId3Info(url: URL) -> Id3TagInfo? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        guard let hdr = try? fh.read(upToCount: 28), hdr.count == 28,
              hdr[0] == 0x44, hdr[1] == 0x53, hdr[2] == 0x44, hdr[3] == 0x20 else { return nil }
        var metaOffset: UInt64 = 0
        for i in 0..<8 {
            metaOffset |= UInt64(hdr[20 + i]) << UInt64(i * 8)
        }
        guard metaOffset > 28 else { return nil }
        return extractId3v2Info(url: url, offset: metaOffset)
    }

    static func extractId3v2Info(url: URL, offset: UInt64) -> Id3TagInfo? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        try? fh.seek(toOffset: offset)
        guard let hdr = try? fh.read(upToCount: 10), hdr.count == 10,
              hdr[0] == 0x49, hdr[1] == 0x44, hdr[2] == 0x33 else { return nil }
        let version = hdr[3]
        guard version == 3 || version == 4 else { return nil }
        let tagSize = (Int(hdr[6] & 0x7F) << 21) | (Int(hdr[7] & 0x7F) << 14) | (Int(hdr[8] & 0x7F) << 7) | Int(hdr[9] & 0x7F)
        guard tagSize > 0 && tagSize < 25_000_000 else { return nil }
        guard let body = try? fh.read(upToCount: tagSize), body.count >= 10 else { return nil }

        var info = Id3TagInfo()
        var pos = 0
        if (hdr[5] & 0x40) != 0 && body.count >= 4 {
            let extSize = version == 4
                ? ((Int(body[0] & 0x7F) << 21) | (Int(body[1] & 0x7F) << 14) | (Int(body[2] & 0x7F) << 7) | Int(body[3] & 0x7F))
                : ((Int(body[0]) << 24) | (Int(body[1]) << 16) | (Int(body[2]) << 8) | Int(body[3]) + 4)
            if extSize > 0 && extSize < body.count { pos = extSize }
        }

        while pos + 10 <= body.count {
            if body[pos] == 0 { break }
            guard let frameID = String(bytes: body[pos..<(pos + 4)], encoding: .ascii) else { break }
            let frameSize: Int
            if version == 4 {
                frameSize = (Int(body[pos + 4] & 0x7F) << 21) | (Int(body[pos + 5] & 0x7F) << 14) | (Int(body[pos + 6] & 0x7F) << 7) | Int(body[pos + 7] & 0x7F)
            } else {
                frameSize = (Int(body[pos + 4]) << 24) | (Int(body[pos + 5]) << 16) | (Int(body[pos + 6]) << 8) | Int(body[pos + 7])
            }
            pos += 10
            guard frameSize > 0 && pos + frameSize <= body.count else { break }
            let frameData = body.subdata(in: pos..<(pos + frameSize))
            pos += frameSize

            switch frameID {
            case "TIT2": info.title = decodeId3Text(frameData)
            case "TPE1": info.artist = decodeId3Text(frameData)
            case "TPE2":
                if info.artist == nil { info.artist = decodeId3Text(frameData) }
            case "TALB": info.album = decodeId3Text(frameData)
            case "TCON": info.genre = decodeId3Text(frameData)
            case "TRCK":
                if let s = decodeId3Text(frameData), let n = Int(s.split(separator: "/").first.map(String.init) ?? "") {
                    info.trackNumber = n
                }
            case "TPOS":
                if let s = decodeId3Text(frameData), let n = Int(s.split(separator: "/").first.map(String.init) ?? "") {
                    info.discNumber = n
                }
            case "APIC":
                if let img = parseId3Apic(frameData) {
                    if info.artworkData == nil || img.0 == 3 {
                        info.artworkData = img.1
                    }
                }
            default:
                break
            }
        }
        return info
    }

    private static func decodeId3Text(_ data: Data) -> String? {
        guard data.count >= 2 else { return nil }
        let enc = data[0]
        let payload = data.subdata(in: 1..<data.count)
        let str: String?
        switch enc {
        case 0: str = String(data: payload, encoding: .isoLatin1)
        case 1: str = String(data: payload, encoding: .utf16)
        case 2: str = String(data: payload, encoding: .utf16BigEndian)
        case 3: str = String(data: payload, encoding: .utf8)
        default: str = String(data: payload, encoding: .utf8)
        }
        return str?.trimmingCharacters(in: CharacterSet(charactersIn: "\0 \r\n\t"))
    }

    private static func parseId3Apic(_ data: Data) -> (UInt8, Data)? {
        guard data.count > 4 else { return nil }
        let enc = data[0]
        var idx = 1
        while idx < data.count && data[idx] != 0 { idx += 1 }
        idx += 1 // skip null terminator of MIME
        guard idx < data.count else { return nil }
        let picType = data[idx]
        idx += 1
        if enc == 1 || enc == 2 {
            while idx + 1 < data.count {
                if data[idx] == 0 && data[idx + 1] == 0 {
                    idx += 2
                    break
                }
                idx += 2
            }
        } else {
            while idx < data.count && data[idx] != 0 { idx += 1 }
            idx += 1
        }
        guard idx < data.count else { return nil }
        let img = data.subdata(in: idx..<data.count)
        return img.isEmpty ? nil : (picType, img)
    }

    /// Automatically locates album art image files inside a folder, common Cover/Artwork subfolders, or parent folder (multi-disc).
    func findFolderArtworkURL(forDirectory dir: URL) -> URL? {
        let dirPath = dir.path
        artLock.lock()
        if let cached = folderArtURLCache[dirPath] {
            artLock.unlock()
            return cached
        }
        artLock.unlock()

        let found = Self.scanFolderForArtwork(dir: dir, rootFolders: folders)

        artLock.lock()
        if folderArtURLCache.count > 5000 { folderArtURLCache.removeAll(keepingCapacity: true) }
        folderArtURLCache[dirPath] = found
        artLock.unlock()
        return found
    }

    static func scanFolderForArtwork(dir: URL, rootFolders: [String]) -> URL? {
        if let best = bestImageInDirectory(dir) {
            return best
        }
        let fm = FileManager.default
        if let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for entry in entries {
                if (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                   artSubfolderNames.contains(entry.lastPathComponent.lowercased()),
                   let subBest = bestImageInDirectory(entry) {
                    return subBest
                }
            }
        }
        // Check parent folder (e.g. Album/CD1/01.flac with Album/cover.jpg), bounded by registered roots
        let parent = dir.deletingLastPathComponent()
        let parentPath = parent.path
        let folderNameLower = dir.lastPathComponent.lowercased()
        let looksLikeDiscSubfolder = folderNameLower.hasPrefix("cd") || folderNameLower.hasPrefix("disc") || folderNameLower.hasPrefix("disk") || folderNameLower.contains("bonus")
        let insideRoot = rootFolders.contains(where: { parentPath == $0 || parentPath.hasPrefix($0 + "/") })
        if parentPath != dir.path && (looksLikeDiscSubfolder || insideRoot) {
            if let parentBest = bestImageInDirectory(parent) {
                return parentBest
            }
        }
        return nil
    }

    private static func bestImageInDirectory(_ dir: URL) -> URL? {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        let exactPriority: Set<String> = [
            "cover", "folder", "front", "album", "albumart", "artwork", "jacket",
            "front_cover", "cover_front", "albumartlarge", "folder_cover", "booklet"
        ]
        let preferredKeywords = ["cover", "front", "folder", "jacket", "artwork", "album"]
        let secondaryKeywords = ["back", "rear", "inlay", "tray", "matrix", "obi"]

        var bestURL: URL?
        var bestScore = -1
        var bestSize: Int = -1

        for url in entries {
            let name = url.lastPathComponent
            if name.hasPrefix("._") || name.hasPrefix(".") { continue }
            let ext = url.pathExtension.lowercased()
            guard imageExtensions.contains(ext) else { continue }
            let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if vals?.isRegularFile == false { continue }
            let size = vals?.fileSize ?? 0
            if size <= 0 { continue }

            let stem = url.deletingPathExtension().lastPathComponent.lowercased()
            let score: Int
            if exactPriority.contains(stem) {
                score = 100
            } else if preferredKeywords.contains(where: { stem.contains($0) }) {
                score = 80
            } else if secondaryKeywords.contains(where: { stem.contains($0) }) {
                score = 20
            } else {
                score = 50
            }

            if score > bestScore || (score == bestScore && size > bestSize) {
                bestScore = score
                bestSize = size
                bestURL = url
            }
        }
        return bestURL
    }

    private func cacheFolderArtworkIfPresent(near audioURL: URL) {
        let dir = audioURL.deletingLastPathComponent()
        if let artURL = findFolderArtworkURL(forDirectory: dir),
           let data = try? Data(contentsOf: artURL) {
            saveArtwork(data: data, forPath: audioURL.path)
        }
    }

    private func loadDownsampledImage(from url: URL, maxPixel: Int = 480) -> NSImage? {
        if let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
        }
        return NSImage(contentsOf: url)
    }

    private func artCacheKey(path: String, bucket: Int) -> NSString {
        "\(bucket)|\(path)" as NSString
    }

    private func pixelBucket(for requestedMaxPixel: Int) -> Int {
        requestedMaxPixel <= 120 ? 120 : 360
    }

    /// Pure in-memory lookup (zero main-thread disk I/O).
    func cachedArtwork(for track: Track, maxPixel: Int = 360) -> NSImage? {
        let b = pixelBucket(for: maxPixel)
        if let img = artCache.object(forKey: artCacheKey(path: track.path, bucket: b)) {
            return img
        }
        if b < 360, let big = artCache.object(forKey: artCacheKey(path: track.path, bucket: 360)) {
            return big
        }
        return nil
    }

    /// Non-blocking async artwork loader for smooth 60-120fps scrolling on 10,000+ tracks.
    func loadArtworkAsync(for track: Track, maxPixel: Int = 360, completion: @escaping (NSImage?) -> Void) {
        if let hit = cachedArtwork(for: track, maxPixel: maxPixel) {
            completion(hit)
            return
        }
        artLock.lock()
        let knownMissing = missingArtKeys.contains(track.path)
        artLock.unlock()
        if knownMissing {
            completion(nil)
            return
        }

        let bucket = pixelBucket(for: maxPixel)
        let path = track.path
        let isDrive = track.isDrive
        let trackURL = track.url
        let cacheKey = artCacheKey(path: path, bucket: bucket)
        let inFlightKey = cacheKey as String
        let cachedFile = artworkFileURL(forPath: path)

        // Coalesce concurrent requests for the exact same track+bucket so fast scrolling never decodes duplicates
        artLock.lock()
        if var waiters = inFlightTrackArt[inFlightKey] {
            waiters.append(completion)
            inFlightTrackArt[inFlightKey] = waiters
            artLock.unlock()
            return
        }
        inFlightTrackArt[inFlightKey] = [completion]
        artLock.unlock()

        artworkOpQueue.addOperation { [weak self] in
            guard let self else { return }
            var loaded: NSImage?
            if FileManager.default.fileExists(atPath: cachedFile.path) {
                loaded = self.loadDownsampledImage(from: cachedFile, maxPixel: bucket)
            } else if !isDrive {
                let dir = trackURL.deletingLastPathComponent()
                if let artURL = self.findFolderArtworkURL(forDirectory: dir) {
                    loaded = self.loadDownsampledImage(from: artURL, maxPixel: bucket)
                }
            }

            if let img = loaded {
                let cost = bucket * bucket * 4
                self.artCache.setObject(img, forKey: cacheKey, cost: cost)
            } else {
                self.artLock.lock()
                if self.missingArtKeys.count > 15000 { self.missingArtKeys.removeAll(keepingCapacity: true) }
                self.missingArtKeys.insert(path)
                self.artLock.unlock()
            }

            self.artLock.lock()
            let callbacks = self.inFlightTrackArt.removeValue(forKey: inFlightKey) ?? []
            self.artLock.unlock()

            DispatchQueue.main.async {
                for cb in callbacks { cb(loaded) }
            }
        }
    }

    func cachedFolderArtwork(forDirectoryPath dirPath: String) -> NSImage? {
        folderArtImageCache.object(forKey: dirPath as NSString)
    }

    func loadFolderArtworkAsync(forDirectoryPath dirPath: String, completion: @escaping (NSImage?) -> Void) {
        let key = dirPath as NSString
        if let cached = folderArtImageCache.object(forKey: key) {
            completion(cached)
            return
        }

        artLock.lock()
        if var waiters = inFlightFolderArt[dirPath] {
            waiters.append(completion)
            inFlightFolderArt[dirPath] = waiters
            artLock.unlock()
            return
        }
        inFlightFolderArt[dirPath] = [completion]
        artLock.unlock()

        artworkOpQueue.addOperation { [weak self] in
            guard let self else { return }
            let img: NSImage?
            if let artURL = self.findFolderArtworkURL(forDirectory: URL(fileURLWithPath: dirPath)),
               let loaded = self.loadDownsampledImage(from: artURL, maxPixel: 320) {
                self.folderArtImageCache.setObject(loaded, forKey: key, cost: 320 * 320 * 4)
                img = loaded
            } else {
                img = nil
            }

            self.artLock.lock()
            let callbacks = self.inFlightFolderArt.removeValue(forKey: dirPath) ?? []
            self.artLock.unlock()

            DispatchQueue.main.async {
                for cb in callbacks { cb(img) }
            }
        }
    }

    func folderArtwork(forDirectoryPath dirPath: String) -> NSImage? {
        let key = dirPath as NSString
        if let cached = folderArtImageCache.object(forKey: key) { return cached }
        guard let artURL = findFolderArtworkURL(forDirectory: URL(fileURLWithPath: dirPath)),
              let img = loadDownsampledImage(from: artURL, maxPixel: 320) else { return nil }
        folderArtImageCache.setObject(img, forKey: key, cost: 320 * 320 * 4)
        return img
    }

    func artwork(for track: Track) -> NSImage? {
        if let cached = cachedArtwork(for: track, maxPixel: 360) { return cached }
        artLock.lock()
        let knownMissing = missingArtKeys.contains(track.path)
        artLock.unlock()
        if knownMissing { return nil }

        let file = artworkFileURL(forPath: track.path)
        if let img = loadDownsampledImage(from: file, maxPixel: 360) {
            artCache.setObject(img, forKey: artCacheKey(path: track.path, bucket: 360), cost: 360 * 360 * 4)
            return img
        }

        if !track.isDrive {
            let dir = track.url.deletingLastPathComponent()
            if let folderImg = folderArtwork(forDirectoryPath: dir.path) {
                artCache.setObject(folderImg, forKey: artCacheKey(path: track.path, bucket: 360), cost: 360 * 360 * 4)
                return folderImg
            }
        }

        artLock.lock()
        missingArtKeys.insert(track.path)
        artLock.unlock()
        return nil
    }

    /// Generates and caches a tiny pre-blurred artwork backdrop off the main thread (eliminates live GPU blur lag).
    func loadBlurredBackdrop(for track: Track, completion: @escaping (NSImage?) -> Void) {
        let key = track.path as NSString
        if let cached = backdropCache.object(forKey: key) {
            completion(cached)
            return
        }
        let cachedFile = artworkFileURL(forPath: track.path)
        let dir = track.url.deletingLastPathComponent()
        let isDrive = track.isDrive
        ioQueue.async { [weak self] in
            guard let self else { return }
            let sourceURL: URL?
            if FileManager.default.fileExists(atPath: cachedFile.path) {
                sourceURL = cachedFile
            } else if !isDrive {
                sourceURL = self.findFolderArtworkURL(forDirectory: dir)
            } else {
                sourceURL = nil
            }
            guard let artSource = sourceURL,
                  let src = CGImageSourceCreateWithURL(artSource as CFURL, nil) else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 96
            ]
            guard let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            let ciInput = CIImage(cgImage: thumb)
            let clamped = ciInput.clampedToExtent()
            let satFilter = CIFilter(name: "CIColorControls")
            satFilter?.setValue(clamped, forKey: kCIInputImageKey)
            satFilter?.setValue(1.35, forKey: kCIInputSaturationKey)
            let blurred = (satFilter?.outputImage ?? clamped)
                .applyingGaussianBlur(sigma: 10.0)
                .cropped(to: ciInput.extent)
            let result: NSImage?
            if let outCg = self.ciContext.createCGImage(blurred, from: ciInput.extent) {
                let img = NSImage(cgImage: outCg, size: NSSize(width: outCg.width, height: outCg.height))
                self.backdropCache.setObject(img, forKey: key)
                result = img
            } else {
                result = nil
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// Thread-safe CIContext blur for external artwork (never touches AppKit lockFocus off the main thread).
    func makeBlurredBackdropImage(from source: NSImage, completion: @escaping (NSImage?) -> Void) {
        guard let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            completion(nil)
            return
        }
        ioQueue.async { [weak self] in
            guard let self else { return }
            let targetDim: CGFloat = 120
            let scaleX = targetDim / max(1, CGFloat(cg.width))
            let scaleY = targetDim / max(1, CGFloat(cg.height))
            let scaled = CIImage(cgImage: cg).transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
            let extent = CGRect(x: 0, y: 0, width: targetDim, height: targetDim)
            let blurred = scaled.clampedToExtent()
                .applyingGaussianBlur(sigma: 14.0)
                .cropped(to: extent)
            let result: NSImage?
            if let outCg = self.ciContext.createCGImage(blurred, from: extent) {
                result = NSImage(cgImage: outCg, size: NSSize(width: outCg.width, height: outCg.height))
            } else {
                result = nil
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    // MARK: - Favorites, Hidden Tracks, Playlists, Custom Mixes, Bookmarks, Stats

    func toggleFavorite(_ track: Track) {
        if favorites.contains(track.path) { favorites.remove(track.path) }
        else { favorites.insert(track.path) }
        saveFavorites()
    }

    func isFavorite(_ track: Track) -> Bool {
        favorites.contains(track.path)
    }

    func hideTrack(_ track: Track) {
        hiddenPaths.insert(track.path)
        saveHidden()
    }

    func unhideTrack(_ track: Track) {
        hiddenPaths.remove(track.path)
        saveHidden()
    }

    func createPlaylist(name: String, tracks initial: [Track] = []) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        playlists.append(Playlist(name: trimmed, trackPaths: initial.map(\.path)))
        savePlaylists()
    }

    func addTrack(_ track: Track, to playlist: Playlist) {
        guard let idx = playlists.firstIndex(where: { $0.id == playlist.id }) else { return }
        if !playlists[idx].trackPaths.contains(track.path) {
            playlists[idx].trackPaths.append(track.path)
            savePlaylists()
        }
    }

    func removeTrack(at offset: Int, from playlist: Playlist) {
        guard let idx = playlists.firstIndex(where: { $0.id == playlist.id }),
              offset >= 0, offset < playlists[idx].trackPaths.count else { return }
        playlists[idx].trackPaths.remove(at: offset)
        savePlaylists()
    }

    func deletePlaylist(_ playlist: Playlist) {
        playlists.removeAll { $0.id == playlist.id }
        savePlaylists()
    }

    func tracks(in playlist: Playlist) -> [Track] {
        let map = Dictionary(uniqueKeysWithValues: tracks.map { ($0.path, $0) })
        return playlist.trackPaths.compactMap { map[$0] }
    }

    func addCustomMix(_ rule: CustomMixRule) {
        customMixes.append(rule)
        saveCustomMixes()
    }

    func deleteCustomMix(_ rule: CustomMixRule) {
        customMixes.removeAll { $0.id == rule.id }
        saveCustomMixes()
    }

    func tracks(for rule: CustomMixRule) -> [Track] {
        let heard = Set(listeningEvents.map(\.trackPath))
        let genreFilter = rule.genre.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matched = tracks.filter { t in
            if rule.favoriteOnly && !favorites.contains(t.path) { return false }
            if rule.unheardOnly && heard.contains(t.path) { return false }
            if rule.hiResOnly && !t.isHiRes { return false }
            if !genreFilter.isEmpty && !t.genre.lowercased().contains(genreFilter) { return false }
            return true
        }
        return Array(matched.prefix(max(1, min(500, rule.limit))))
    }

    func addBookmark(track: Track, position: Double, note: String) {
        bookmarks.insert(
            Bookmark(trackPath: track.path, trackTitle: track.title, position: position, note: note),
            at: 0
        )
        saveBookmarks()
    }

    func removeBookmark(_ bookmark: Bookmark) {
        bookmarks.removeAll { $0.id == bookmark.id }
        saveBookmarks()
    }

    func recordListening(track: Track, seconds: Double) {
        statsStore.events.append(
            ListeningEvent(
                trackPath: track.path,
                title: track.title,
                artist: track.artist,
                album: track.album,
                genre: track.genre,
                seconds: seconds,
                timestamp: Date()
            )
        )
        if statsStore.events.count > 10000 {
            statsStore.events.removeFirst(statsStore.events.count - 10000)
        }
        if heardTrackPaths.insert(track.path).inserted {
            cachedUnheardTracks = nil
            cachedLongTimeUnheardTracks = nil
        }
        scheduleListeningSave()
    }

    func setLyricOffset(for track: Track, offset: Double) {
        lyricOffsets[track.path] = offset
        saveLyricOffsets()
    }

    func lyricOffset(for track: Track) -> Double {
        lyricOffsets[track.path] ?? 0.0
    }

    // MARK: - ReplayGain Analysis (Single & Batch Album)

    func resolveReplayGain(for track: Track, mode: ReplayGainMode) -> (gainDb: Double, status: String) {
        if mode == .off { return (0, "ReplayGain 꺼짐") }
        let selected: (MeasuredGain, String)?
        if mode == .album, !track.albumKey.isEmpty, let albumGain = albumGains[track.albumKey] {
            selected = (albumGain, "앨범 분석")
        } else if let trackGain = trackGains[track.path] {
            selected = (trackGain, "곡 분석")
        } else {
            selected = nil
        }
        guard let (m, label) = selected else {
            return (0, "분석값 없음 · 음량 유지")
        }
        var gain = max(-30.0, min(18.0, m.gainDb))
        if m.peak > 0 { gain = min(gain, -20.0 * log10(m.peak)) }
        else { gain = min(0.0, gain) }
        return (gain, String(format: "%@ 기준 · %+.1f dB", label, gain))
    }

    func analyzeReplayGain(tracks targetTracks: [Track], drive: DriveManager? = nil, completion: @escaping (String) -> Void) {
        guard !targetTracks.isEmpty, !isBatchAnalyzing else { return }
        isBatchAnalyzing = true
        batchCancelled = false
        batchAnalysisStatus = "0 / \(targetTracks.count)곡 분석 중…"

        DispatchQueue.global(qos: .utility).async {
            var done = 0
            var skipped = 0
            var commonAlbumKey: String?
            var singleAlbum = true
            let albumAcc = AlbumLoudnessAccumulator()
            var newTrackGains: [String: MeasuredGain] = [:]

            for (i, t) in targetTracks.enumerated() {
                if self.batchCancelled { break }
                DispatchQueue.main.async {
                    self.batchAnalysisStatus = "\(i + 1) / \(targetTracks.count)곡 분석 중 · \(t.title)"
                }
                let fileURL: URL
                if t.isDrive {
                    guard let local = drive?.offlineFileURL(for: t) else {
                        skipped += 1
                        continue
                    }
                    fileURL = local
                } else if t.isDsd {
                    skipped += 1
                    continue
                } else {
                    fileURL = t.url
                }
                do {
                    let meter = try LoudnessMeter.measureFile(url: fileURL)
                    guard let res = meter.result() else {
                        skipped += 1
                        continue
                    }
                    newTrackGains[t.path] = res
                    let ak = t.albumKey
                    if ak.isEmpty { singleAlbum = false }
                    else if commonAlbumKey == nil { commonAlbumKey = ak }
                    else if commonAlbumKey != ak { singleAlbum = false }
                    if singleAlbum { albumAcc.add(meter) }
                    done += 1
                } catch {
                    skipped += 1
                }
            }

            let albumResult: MeasuredGain? = (singleAlbum && commonAlbumKey != nil && done > 0 && !self.batchCancelled)
                ? albumAcc.result()
                : nil

            DispatchQueue.main.async {
                for (k, v) in newTrackGains { self.trackGains[k] = v }
                if let ak = commonAlbumKey, let ar = albumResult {
                    self.albumGains[ak] = ar
                }
                self.saveGains()
                self.isBatchAnalyzing = false
                if self.batchCancelled {
                    self.batchAnalysisStatus = "분석이 취소되었습니다."
                    completion("음량 분석이 취소되었습니다.")
                } else if done == 0 {
                    self.batchAnalysisStatus = "분석 가능한 음원이 없습니다."
                    completion("분석할 수 있는 0.4초 이상의 로컬·오프라인 모노/스테레오 음원이 없습니다.")
                } else {
                    var msg = "\(done)곡의 음량을 분석해 저장했습니다."
                    if skipped > 0 { msg += " (건너뜀 \(skipped)곡)" }
                    if let ar = albumResult {
                        msg += String(format: "\n앨범 통합: %.1f LUFS · 보정 %+.1f dB", ar.lufs, ar.gainDb)
                    }
                    self.batchAnalysisStatus = msg
                    completion(msg)
                }
            }
        }
    }

    func cancelBatchAnalysis() {
        batchCancelled = true
    }

    // MARK: - JSON Backup & Restore

    func exportBackup() -> String? {
        let panel = NSSavePanel()
        panel.title = "AURA 백업 내보내기"
        panel.nameFieldStringValue = "AURA-backup.json"
        if panel.runModal() == .OK, let url = panel.url {
            let backup = AuraBackup(
                config: config,
                favorites: Array(favorites),
                hiddenPaths: Array(hiddenPaths),
                playlists: playlists,
                customMixes: customMixes,
                bookmarks: bookmarks,
                listening: listeningEvents,
                lyricOffsets: lyricOffsets,
                trackGains: trackGains,
                albumGains: albumGains
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(backup) {
                try? data.write(to: url, options: .atomic)
                return "백업 파일을 저장했습니다: \(url.lastPathComponent)"
            }
        }
        return nil
    }

    func importBackup() -> String? {
        let panel = NSOpenPanel()
        panel.title = "AURA 백업 복원"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let data = try Data(contentsOf: url)
                let backup = try JSONDecoder().decode(AuraBackup.self, from: data)
                config = backup.config
                favorites = Set(backup.favorites)
                hiddenPaths = Set(backup.hiddenPaths)
                playlists = backup.playlists
                customMixes = backup.customMixes
                bookmarks = backup.bookmarks
                listeningEvents = backup.listening
                lyricOffsets = backup.lyricOffsets
                trackGains = backup.trackGains
                albumGains = backup.albumGains
                saveFavorites()
                saveHidden()
                savePlaylists()
                saveCustomMixes()
                saveBookmarks()
                saveListening()
                saveLyricOffsets()
                saveGains()
                return "설정을 복원했습니다. (플레이리스트 \(playlists.count)개 · 맞춤 모음 \(customMixes.count)개 · 청취 기록 \(listeningEvents.count)건)"
            } catch {
                return "백업 파일을 읽을 수 없습니다: \(error.localizedDescription)"
            }
        }
        return nil
    }

    // MARK: - Sorting & Cached Derived Collections (O(1) on repeat SwiftUI renders)

    func sortedAllTracks(by order: SortOrder) -> [Track] {
        if let cached = cachedSortedAll[order] { return cached }
        let res = sorted(tracks, by: order)
        cachedSortedAll[order] = res
        return res
    }

    func groupedAlbums() -> [(key: String, tracks: [Track])] {
        if let cached = cachedAlbumGroups { return cached }
        let dict = Dictionary(grouping: tracks) { $0.album.isEmpty ? "알 수 없는 앨범" : $0.album }
        let res = dict
            .sorted { $0.key.lowercased() < $1.key.lowercased() }
            .map { (key: $0.key, tracks: sorted($0.value, by: .trackNumber)) }
        cachedAlbumGroups = res
        return res
    }

    func groupedArtists() -> [(key: String, tracks: [Track])] {
        if let cached = cachedArtistGroups { return cached }
        let dict = Dictionary(grouping: tracks) { $0.artist.isEmpty ? "알 수 없는 아티스트" : $0.artist }
        let res = dict
            .sorted { $0.key.lowercased() < $1.key.lowercased() }
            .map { (key: $0.key, tracks: sorted($0.value, by: .trackNumber)) }
        cachedArtistGroups = res
        return res
    }

    func sorted(_ list: [Track], by order: SortOrder) -> [Track] {
        // Fast case-folded sort keys (10-15x faster than repeated ICU localizedCaseInsensitiveCompare on 10,000+ tracks)
        switch order {
        case .trackNumber:
            let keyed = list.map { (t: $0, alb: $0.album.lowercased(), ttl: $0.title.lowercased()) }
            return keyed.sorted {
                if $0.alb != $1.alb { return $0.alb < $1.alb }
                if $0.t.discNumber != $1.t.discNumber { return $0.t.discNumber < $1.t.discNumber }
                if $0.t.trackNumber != $1.t.trackNumber { return $0.t.trackNumber < $1.t.trackNumber }
                return $0.ttl < $1.ttl
            }.map(\.t)
        case .title:
            return list.map { ($0, $0.title.lowercased()) }.sorted { $0.1 < $1.1 }.map(\.0)
        case .titleDesc:
            return list.map { ($0, $0.title.lowercased()) }.sorted { $0.1 > $1.1 }.map(\.0)
        case .artist:
            return list.map { ($0, $0.artist.lowercased(), $0.title.lowercased()) }.sorted {
                $0.1 != $1.1 ? $0.1 < $1.1 : $0.2 < $1.2
            }.map(\.0)
        case .artistDesc:
            return list.map { ($0, $0.artist.lowercased(), $0.title.lowercased()) }.sorted {
                $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 > $1.2
            }.map(\.0)
        case .album:
            return list.map { ($0, $0.album.lowercased(), $0.title.lowercased()) }.sorted {
                $0.1 != $1.1 ? $0.1 < $1.1 : $0.2 < $1.2
            }.map(\.0)
        case .albumDesc:
            return list.map { ($0, $0.album.lowercased(), $0.title.lowercased()) }.sorted {
                $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 > $1.2
            }.map(\.0)
        case .recent:
            return list.sorted { $0.addedAt > $1.addedAt }
        case .oldest:
            return list.sorted { $0.addedAt < $1.addedAt }
        case .durationDesc:
            return list.sorted { $0.duration > $1.duration }
        case .durationAsc:
            return list.sorted { $0.duration < $1.duration }
        }
    }

    var favoriteTracks: [Track] {
        if let cached = cachedFavoriteTracks { return cached }
        let res = tracks.filter { favorites.contains($0.path) }
        cachedFavoriteTracks = res
        return res
    }

    var unheardTracks: [Track] {
        if let cached = cachedUnheardTracks { return cached }
        let heard = Set(listeningEvents.map(\.trackPath))
        let res = Array(tracks.lazy.filter { !heard.contains($0.path) }.prefix(24))
        cachedUnheardTracks = res
        return res
    }

    var longTimeUnheardTracks: [Track] {
        if let cached = cachedLongTimeUnheardTracks { return cached }
        var lastHeard: [String: Date] = [:]
        for e in listeningEvents {
            if let old = lastHeard[e.trackPath] {
                if e.timestamp > old { lastHeard[e.trackPath] = e.timestamp }
            } else {
                lastHeard[e.trackPath] = e.timestamp
            }
        }
        let cutoff = Date().addingTimeInterval(-30 * 86400)
        let res = Array(
            tracks
                .filter { if let d = lastHeard[$0.path] { return d < cutoff } else { return false } }
                .sorted { (lastHeard[$0.path] ?? .distantPast) < (lastHeard[$1.path] ?? .distantPast) }
                .prefix(24)
        )
        cachedLongTimeUnheardTracks = res
        return res
    }

    var recentTracks: [Track] {
        if let cached = cachedRecentTracks { return cached }
        let res = Array(tracks.sorted { $0.addedAt > $1.addedAt }.prefix(24))
        cachedRecentTracks = res
        return res
    }
}
