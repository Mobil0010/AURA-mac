import Foundation
import Combine

// MARK: - App Navigation Sections & Unified Back/Forward History

enum SidebarSection: Hashable {
    case home
    case songs
    case albums
    case artists
    case folders
    case favorites
    // Google Drive 기능 보류 (임시 주석 처리)
    // case drive
    case appAudio
    case network
    case queue
    case equalizer
    case sox
    case effects
    case output
    case stats
    case settings
    case playlist(UUID)
}

struct NavLocation: Equatable {
    var section: SidebarSection
    var folderPath: String? = nil
    var selectedAlbum: String? = nil
    var selectedArtist: String? = nil
}

final class AppNavigationHistory: ObservableObject {
    @Published var selection: SidebarSection? = .home
    @Published var folderPath: String? = nil
    @Published var selectedAlbum: String? = nil
    @Published var selectedArtist: String? = nil
    @Published var showExpandedPlayer: Bool = false {
        didSet { syncFlags() }
    }
    @Published private(set) var canGoBack: Bool = false
    @Published private(set) var canGoForward: Bool = false

    private var stack: [NavLocation] = [NavLocation(section: .home)]
    private var cursor: Int = 0
    private var isApplyingHistory = false
    var rootFoldersProvider: (() -> [String])?

    var activeSection: SidebarSection { selection ?? .home }

    static func normalizeFolderPath(_ raw: String) -> String {
        var p = raw
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }

    static func parentLocation(of loc: NavLocation, rootFolders: [String]) -> NavLocation? {
        switch loc.section {
        case .albums:
            guard loc.selectedAlbum != nil else { return nil }
            return NavLocation(section: .albums, selectedAlbum: nil)
        case .artists:
            guard loc.selectedArtist != nil else { return nil }
            return NavLocation(section: .artists, selectedArtist: nil)
        case .folders:
            guard let path = loc.folderPath else { return nil }
            let norm = normalizeFolderPath(path)
            let normRoots = rootFolders.map(normalizeFolderPath)
            guard let root = normRoots
                .filter({ norm == $0 || norm.hasPrefix($0 + "/") })
                .max(by: { $0.count < $1.count }) else {
                return nil
            }
            if norm == root {
                return normRoots.count > 1 ? NavLocation(section: .folders, folderPath: nil) : nil
            }
            let parent = normalizeFolderPath((norm as NSString).deletingLastPathComponent)
            if parent.isEmpty || parent == norm || !parent.hasPrefix(root) {
                return nil
            }
            return NavLocation(section: .folders, folderPath: parent)
        default:
            return nil
        }
    }

    private func currentLocation() -> NavLocation {
        NavLocation(
            section: activeSection,
            folderPath: activeSection == .folders ? folderPath : nil,
            selectedAlbum: activeSection == .albums ? selectedAlbum : nil,
            selectedArtist: activeSection == .artists ? selectedArtist : nil
        )
    }

    private func syncFlags() {
        let hasParent = Self.parentLocation(of: currentLocation(), rootFolders: rootFoldersProvider?() ?? []) != nil
        let back = cursor > 0 || showExpandedPlayer || hasParent
        let fwd = !showExpandedPlayer && (cursor + 1 < stack.count)
        if canGoBack != back { canGoBack = back }
        if canGoForward != fwd { canGoForward = fwd }
    }

    func recordCurrentIfNeeded() {
        guard !isApplyingHistory else { return }
        let loc = currentLocation()
        if stack[cursor] == loc {
            syncFlags()
            return
        }
        if cursor + 1 < stack.count {
            stack.removeSubrange((cursor + 1)..<stack.count)
        }
        stack.append(loc)
        if stack.count > 100 {
            let overflow = stack.count - 100
            stack.removeFirst(overflow)
        }
        cursor = stack.count - 1
        syncFlags()
    }

    func selectSection(_ sec: SidebarSection) {
        selection = sec
        recordCurrentIfNeeded()
    }

    func openFolder(_ path: String?) {
        folderPath = path
        if activeSection == .folders {
            recordCurrentIfNeeded()
        }
    }

    func setInitialFolderIfUnset(_ path: String) {
        guard folderPath == nil else { return }
        isApplyingHistory = true
        folderPath = path
        if stack[cursor].section == .folders && stack[cursor].folderPath == nil {
            stack[cursor].folderPath = path
        }
        isApplyingHistory = false
        syncFlags()
    }

    func openAlbum(_ key: String?) {
        selectedAlbum = key
        if activeSection == .albums {
            recordCurrentIfNeeded()
        }
    }

    func openArtist(_ key: String?) {
        selectedArtist = key
        if activeSection == .artists {
            recordCurrentIfNeeded()
        }
    }

    @discardableResult
    func goBack() -> Bool {
        if showExpandedPlayer {
            showExpandedPlayer = false
            return true
        }

        let current = currentLocation()
        let prevSameSection = (cursor > 0 && stack[cursor - 1].section == current.section)
        if !prevSameSection, let parent = Self.parentLocation(of: current, rootFolders: rootFoldersProvider?() ?? []) {
            if stack[cursor] != current {
                stack[cursor] = current
            }
            stack.insert(parent, at: cursor)
            if stack.count > 120 {
                let overflow = stack.count - 120
                stack.removeFirst(overflow)
                cursor = max(0, cursor - overflow)
            }
            apply(parent)
            return true
        }

        guard cursor > 0 else { return false }
        cursor -= 1
        apply(stack[cursor])
        return true
    }

    @discardableResult
    func goForward() -> Bool {
        guard !showExpandedPlayer, cursor + 1 < stack.count else { return false }
        cursor += 1
        apply(stack[cursor])
        return true
    }

    private func apply(_ loc: NavLocation) {
        isApplyingHistory = true
        selection = loc.section
        switch loc.section {
        case .folders:
            folderPath = loc.folderPath
        case .albums:
            selectedAlbum = loc.selectedAlbum
        case .artists:
            selectedArtist = loc.selectedArtist
        default:
            break
        }
        isApplyingHistory = false
        syncFlags()
    }

    func pruneDeletedPlaylists(validIDs: Set<UUID>) {
        var newStack: [NavLocation] = []
        var newCursor = 0
        for (idx, item) in stack.enumerated() {
            if case .playlist(let id) = item.section, !validIDs.contains(id) { continue }
            if newStack.last != item {
                newStack.append(item)
            }
            if idx <= cursor {
                newCursor = max(0, newStack.count - 1)
            }
        }
        if newStack.isEmpty { newStack = [NavLocation(section: .home)] }
        stack = newStack
        cursor = min(newCursor, stack.count - 1)
        if case .playlist(let id) = activeSection, !validIDs.contains(id) {
            apply(stack[cursor])
        }
        syncFlags()
    }
}

// MARK: - Track & Library Models

struct Track: Identifiable, Codable, Hashable {
    var id: String { path }
    let path: String // Local file path OR "drive://<fileId>"
    var title: String
    var artist: String
    var album: String
    var genre: String
    var folder: String
    var duration: Double // seconds
    var trackNumber: Int
    var discNumber: Int
    var sampleRate: Int
    var bitDepth: Int
    var channels: Int
    var codec: String
    var fileSize: Int64
    var addedAt: Date
    var lrcPath: String?
    var isDrive: Bool = false
    var driveFileId: String? = nil
    var mimeType: String = ""

    var url: URL { URL(fileURLWithPath: path) }
    var isDsd: Bool { codec.lowercased() == "dsf" || codec.lowercased() == "dff" }

    var albumKey: String {
        let a = album.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty else { return "" }
        let ar = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(a)\u{0}\(ar)"
    }

    var formatBadge: String {
        var parts: [String] = []
        if isDrive { parts.append("Drive") }
        if !codec.isEmpty { parts.append(codec.uppercased()) }
        if isDsd && sampleRate > 0 {
            let mult = max(1, sampleRate / 44100)
            parts.append("DSD\(mult)")
        } else if bitDepth > 0 && sampleRate > 0 {
            let khz = sampleRate % 1000 == 0
                ? "\(sampleRate / 1000)kHz"
                : String(format: "%.1fkHz", Double(sampleRate) / 1000.0)
            parts.append("\(bitDepth)bit/\(khz)")
        } else if sampleRate > 0 {
            let khz = sampleRate % 1000 == 0
                ? "\(sampleRate / 1000)kHz"
                : String(format: "%.1fkHz", Double(sampleRate) / 1000.0)
            parts.append(khz)
        }
        return parts.joined(separator: " · ")
    }

    var isHiRes: Bool {
        isDsd || bitDepth >= 24 || sampleRate > 48000
    }
}

struct Playlist: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var trackPaths: [String]
    var createdAt: Date = Date()
}

struct CustomMixRule: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var genre: String = ""
    var favoriteOnly: Bool = false
    var unheardOnly: Bool = false
    var hiResOnly: Bool = false
    var limit: Int = 50
}

struct Bookmark: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var trackPath: String
    var trackTitle: String
    var position: Double
    var note: String
    var createdAt: Date = Date()
}

struct ListeningEvent: Identifiable, Codable {
    var id: UUID = UUID()
    var trackPath: String
    var title: String
    var artist: String
    var album: String
    var genre: String
    var seconds: Double
    var timestamp: Date
}

// MARK: - Audio DSP, SoX & Output Configuration

enum EqBandType: String, Codable, CaseIterable, Hashable {
    case peak
    case low
    case high
    case highpass
    case lowpass

    var displayName: String {
        switch self {
        case .peak: return "피킹 / 벨"
        case .low: return "로우 셸프"
        case .high: return "하이 셸프"
        case .highpass: return "하이패스"
        case .lowpass: return "로우패스"
        }
    }

    var apoCode: String {
        switch self {
        case .peak: return "PK"
        case .low: return "LSC"
        case .high: return "HSC"
        case .highpass: return "HPQ"
        case .lowpass: return "LPQ"
        }
    }
}

struct EqBand: Identifiable, Codable, Equatable, Hashable {
    var id: UUID = UUID()
    var frequency: Double
    var gain: Double
    var q: Double
    var type: EqBandType

    static let graphicFrequencies: [Double] = [60, 150, 400, 1000, 2500, 6000, 12000]

    static func defaultParametric() -> [EqBand] {
        graphicFrequencies.map { EqBand(frequency: $0, gain: 0, q: 1.0, type: .peak) }
    }

    static func defaultGraphicGains() -> [Double] {
        Array(repeating: 0.0, count: graphicFrequencies.count)
    }
}

enum EqMode: String, Codable, CaseIterable {
    case graphic
    case parametric
}

enum DitherMode: String, Codable, CaseIterable {
    case auto
    case off
    case tpdf
    case shaped

    var displayName: String {
        switch self {
        case .auto: return "자동 TPDF"
        case .off: return "끄기"
        case .tpdf: return "TPDF"
        case .shaped: return "1차 노이즈 셰이핑"
        }
    }
}

enum ReplayGainMode: String, Codable, CaseIterable {
    case off
    case track
    case album

    var displayName: String {
        switch self {
        case .off: return "꺼짐"
        case .track: return "곡 기준"
        case .album: return "앨범 기준"
        }
    }
}

enum FontScaleOption: String, Codable, CaseIterable {
    case small
    case normal
    case large
    case xLarge
    case xxLarge

    var displayName: String {
        switch self {
        case .small: return "작게"
        case .normal: return "보통"
        case .large: return "크게"
        case .xLarge: return "더 크게"
        case .xxLarge: return "아주 크게"
        }
    }

    var factor: CGFloat {
        switch self {
        case .small: return 0.92
        case .normal: return 1.00
        case .large: return 1.12
        case .xLarge: return 1.24
        case .xxLarge: return 1.36
        }
    }

    var percentLabel: String {
        "\(Int((factor * 100).rounded()))%"
    }
}

enum AppearanceMode: String, Codable, CaseIterable {
    case system
    case dark
    case light

    var displayName: String {
        switch self {
        case .system: return "시스템 설정"
        case .dark: return "다크"
        case .light: return "라이트"
        }
    }
}

enum RepeatMode: String, Codable, CaseIterable {
    case off
    case all
    case one
}

enum BrowserLayoutMode: String, Codable, CaseIterable {
    case grid
    case list

    var displayName: String {
        switch self {
        case .grid: return "격자형"
        case .list: return "목록형"
        }
    }

    var systemImage: String {
        switch self {
        case .grid: return "square.grid.2x2"
        case .list: return "list.bullet"
        }
    }
}

enum CollectionSortOrder: String, Codable, CaseIterable {
    case nameAsc
    case nameDesc
    case countDesc
    case countAsc
    case recentDesc
    case recentAsc

    var displayName: String {
        switch self {
        case .nameAsc: return "이름 오름차순 (A→Z)"
        case .nameDesc: return "이름 내림차순 (Z→A)"
        case .countDesc: return "곡 많은 순"
        case .countAsc: return "곡 적은 순"
        case .recentDesc: return "최근 추가순"
        case .recentAsc: return "오래된 추가순"
        }
    }
}

enum SortOrder: String, Codable, CaseIterable {
    case trackNumber
    case title
    case titleDesc
    case artist
    case artistDesc
    case album
    case albumDesc
    case recent
    case oldest
    case durationDesc
    case durationAsc

    var displayName: String {
        switch self {
        case .trackNumber: return "트랙 번호순"
        case .title: return "제목 오름차순"
        case .titleDesc: return "제목 내림차순"
        case .artist: return "아티스트 오름차순"
        case .artistDesc: return "아티스트 내림차순"
        case .album: return "앨범 오름차순"
        case .albumDesc: return "앨범 내림차순"
        case .recent: return "최근 추가순"
        case .oldest: return "오래된 추가순"
        case .durationDesc: return "긴 곡 순"
        case .durationAsc: return "짧은 곡 순"
        }
    }
}

enum SoxQuality: Int, Codable, CaseIterable {
    case lq = 1
    case mq = 2
    case hq = 4
    case vhq = 6

    var displayName: String {
        switch self {
        case .lq: return "LQ"
        case .mq: return "MQ"
        case .hq: return "HQ"
        case .vhq: return "VHQ"
        }
    }
}

struct DeviceSoundProfile: Codable, Equatable {
    var eqEnabled: Bool
    var eqMode: EqMode
    var parametricBands: [EqBand]
    var graphicGains: [Double]
    var autoEqPreamp: Bool
    var preampDb: Double
    var dynamicBass: Double
    var bassFrequency: Double
    var crossfeed: Double
    var balance: Double
    var limiter: Bool
    var volumeCeiling: Double
}

struct AudioConfig: Codable, Equatable {
    // Output & CoreAudio
    var bitPerfect: Bool = false
    var exclusiveHogMode: Bool = false
    var autoMatchSampleRate: Bool = false
    var bufferMs: Int = 100 // 50, 100, 200, 500
    var outputBits: Int = 0 // 0=auto, 16, 24, 32
    var preferredDeviceUID: String = ""

    // SoX (libsoxr) Resampler
    var soxEnabled: Bool = false
    var soxTargetRate: Int = 0 // 0=auto, 44100..384000
    var soxQuality: SoxQuality = .hq
    var soxPhase: Double = 50.0 // 0=min, 50=linear, 100=max
    var soxCutoff: Double = 95.0 // 80..99

    // EQ & Sound Effects
    var eqEnabled: Bool = false
    var eqMode: EqMode = .parametric
    var parametricBands: [EqBand] = EqBand.defaultParametric()
    var graphicGains: [Double] = EqBand.defaultGraphicGains()
    var autoEqPreamp: Bool = true
    var preampDb: Double = 0.0
    var replayGainMode: ReplayGainMode = .off
    var dynamicBass: Double = 0.0 // 0..100
    var bassFrequency: Double = 90.0 // 40..160
    var crossfeed: Double = 0.0 // 0..50
    var balance: Double = 0.0 // -100..100
    var limiter: Bool = false
    var dither: DitherMode = .auto
    var volumeCeiling: Double = 100.0 // 10..100
    var crossfadeSeconds: Int = 0 // 0..8

    // App & Library Preferences
    var lrclibEnabled: Bool = false
    var scanOnLaunch: Bool = false
    var sleepFadeOut: Bool = true
    var appearance: AppearanceMode = .dark

    // Offline Drive Cache Quota
    var offlineQuotaMB: Int = 1024
    var offlineAutoClean: Bool = false

    // Per-Device Sound Profiles
    var deviceProfiles: [String: DeviceSoundProfile] = [:]

    var activeBands: [EqBand] {
        switch eqMode {
        case .parametric:
            return parametricBands.isEmpty ? EqBand.defaultParametric() : parametricBands
        case .graphic:
            return EqBand.graphicFrequencies.enumerated().map { idx, freq in
                let g = idx < graphicGains.count ? graphicGains[idx] : 0.0
                return EqBand(frequency: freq, gain: min(12, max(-12, g)), q: 1.0, type: .peak)
            }
        }
    }

    var hasActiveDsp: Bool {
        !bitPerfect && (
            soxEnabled
            || eqEnabled
            || replayGainMode != .off
            || dynamicBass > 0
            || crossfeed > 0
            || abs(balance) > 0.5
            || limiter
            || volumeCeiling < 100
            || outputBits > 0
        )
    }

    func captureProfile() -> DeviceSoundProfile {
        DeviceSoundProfile(
            eqEnabled: eqEnabled,
            eqMode: eqMode,
            parametricBands: parametricBands,
            graphicGains: graphicGains,
            autoEqPreamp: autoEqPreamp,
            preampDb: preampDb,
            dynamicBass: dynamicBass,
            bassFrequency: bassFrequency,
            crossfeed: crossfeed,
            balance: balance,
            limiter: limiter,
            volumeCeiling: volumeCeiling
        )
    }

    mutating func applyProfile(_ p: DeviceSoundProfile) {
        eqEnabled = p.eqEnabled
        eqMode = p.eqMode
        parametricBands = p.parametricBands
        graphicGains = p.graphicGains
        autoEqPreamp = p.autoEqPreamp
        preampDb = p.preampDb
        dynamicBass = p.dynamicBass
        bassFrequency = p.bassFrequency
        crossfeed = p.crossfeed
        balance = p.balance
        limiter = p.limiter
        volumeCeiling = p.volumeCeiling
    }
}

struct MeasuredGain: Codable, Equatable {
    var lufs: Double
    var peak: Double
    var gainDb: Double { -18.0 - lufs }
}

struct SignalInfo: Equatable {
    var inputRate: Int
    var inputBits: Int
    var outputRate: Int
    var outputBits: Int
    var channels: Int
    var deviceName: String
    var bitPerfect: Bool
    var attenuated = false
    var exclusiveHog: Bool
    var directHal: Bool = false
    var physicalFormatSummary: String = ""
    var soxUsed: Bool
    var dsdConverted: Bool

    var inputSummary: String {
        if dsdConverted {
            return "1 bit DSD / \(Self.formatRate(inputRate))"
        }
        let bits = inputBits > 0 ? "\(inputBits) bit" : "32 bit float"
        return "\(bits) / \(Self.formatRate(inputRate))"
    }

    var outputSummary: String {
        let bits = outputBits > 0 ? "\(outputBits) bit" : "32 bit float"
        return "\(bits) / \(Self.formatRate(outputRate))"
    }

    var compactBadge: String {
        if dsdConverted {
            return "DSD → \(Self.formatRate(outputRate)) · SoX"
        }
        if bitPerfect {
            let bits = outputBits > 0 ? "\(outputBits)bit · " : ""
            let hog = exclusiveHog ? " · Hog" : ""
            return "Bit-Perfect · \(bits)\(Self.formatRate(outputRate))\(hog)"
        }
        if attenuated {
            return "감쇠 · \(inputSummary.replacingOccurrences(of: " / ", with: " · "))"
        }
        if inputRate == outputRate {
            return inputSummary.replacingOccurrences(of: " / ", with: " · ")
        }
        return "\(inputSummary) → \(Self.formatRate(outputRate))\(soxUsed ? " · SoX" : "")"
    }

    static func formatRate(_ hz: Int) -> String {
        if hz <= 0 { return "—" }
        if hz >= 1_000_000 {
            return String(format: "%.2f MHz", Double(hz) / 1_000_000.0)
        }
        if hz % 1000 == 0 { return "\(hz / 1000) kHz" }
        return String(format: "%.1f kHz", Double(hz) / 1000.0)
    }
}

struct AudioDeviceItem: Identifiable, Hashable {
    var id: String { uid }
    let deviceID: UInt32
    let uid: String
    let name: String
    let sampleRate: Int
    let supportedRates: [Int]
    let isDefault: Bool
}

struct DlnaDevice: Identifiable, Hashable {
    var id: String { controlURL }
    let name: String
    let controlURL: String
    let serviceType: String
}

struct AuraBackup: Codable {
    var version: Int = 2
    var exportedAt: Date = Date()
    var config: AudioConfig
    var favorites: [String]
    var hiddenPaths: [String] = []
    var playlists: [Playlist]
    var customMixes: [CustomMixRule] = []
    var bookmarks: [Bookmark]
    var listening: [ListeningEvent]
    var lyricOffsets: [String: Double]
    var trackGains: [String: MeasuredGain]
    var albumGains: [String: MeasuredGain]
}

// MARK: - Formatting Helpers

enum TimeFormat {
    static func string(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    static func durationKorean(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        if h > 0 { return "\(h)시간 \(m)분" }
        if m > 0 { return "\(m)분" }
        return "\(total)초"
    }
}
