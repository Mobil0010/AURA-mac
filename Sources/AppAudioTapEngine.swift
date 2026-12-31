import Foundation
import CoreAudio
import AudioToolbox
import AppKit

// MARK: - External App Audio Model

struct TappableAudioApp: Identifiable, Hashable {
    let id: String
    let name: String
    let bundleID: String
    let pids: [pid_t]
    let audioObjectIDs: [AudioObjectID]
    let isPlayingAudio: Bool
    let isRunning: Bool
    let isPresetMusicApp: Bool

    static let appleMusicBundleID = "com.apple.Music"
    static let spotifyBundleID = "com.spotify.client"

    var isAppleMusic: Bool { bundleID == Self.appleMusicBundleID }
    var isSpotify: Bool { bundleID == Self.spotifyBundleID }
}

struct ExternalNowPlaying: Equatable {
    let appName: String
    let bundleID: String
    let title: String
    let artist: String
    let album: String
    let genre: String
    let year: Int
    let duration: Double
    let position: Double
    let isPlaying: Bool
    let shuffle: Bool
    let repeatMode: RepeatMode
    let bitRate: Int
    let sampleRate: Int
    let artworkURL: String

    var trackSignature: String {
        "\(bundleID)|\(title)|\(artist)|\(album)"
    }

    /// Compares all UI-visible metadata except live playback position (which lives in isolated PlaybackClock).
    func isVisuallyEqual(to other: ExternalNowPlaying) -> Bool {
        appName == other.appName
            && bundleID == other.bundleID
            && title == other.title
            && artist == other.artist
            && album == other.album
            && genre == other.genre
            && year == other.year
            && abs(duration - other.duration) < 0.25
            && isPlaying == other.isPlaying
            && shuffle == other.shuffle
            && repeatMode == other.repeatMode
            && bitRate == other.bitRate
            && sampleRate == other.sampleRate
            && artworkURL == other.artworkURL
    }

    var syntheticTrack: Track {
        Track(
            path: "external://\(bundleID)/\(trackSignature)",
            title: title,
            artist: artist.isEmpty ? appName : artist,
            album: album,
            genre: genre,
            folder: appName,
            duration: duration,
            trackNumber: 0,
            discNumber: 0,
            sampleRate: sampleRate,
            bitDepth: 0,
            channels: 2,
            codec: appName,
            fileSize: 0,
            addedAt: Date()
        )
    }

    var detailSubtitle: String {
        var parts: [String] = []
        if !genre.isEmpty { parts.append(genre) }
        if year > 0 { parts.append("\(year)") }
        if sampleRate > 0 { parts.append(SignalInfo.formatRate(sampleRate)) }
        if bitRate > 0 { parts.append("\(bitRate) kbps") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - CoreAudio Process Tap Engine (macOS 14.2+, zero external driver required)

final class AppAudioTapEngine: ObservableObject {
    @Published var availableApps: [TappableAudioApp] = []
    @Published var activeApp: TappableAudioApp?
    @Published var linkedControlApp: TappableAudioApp?
    @Published var isRunning: Bool = false
    @Published var muteSourceApp: Bool = true
    @Published var preferredSampleRate: Int = 0
    @Published var supportedOutputSampleRates: [Int] = [44100, 48000, 96000]
    @Published var outputDeviceName: String = ""
    @Published var activeSampleRate: Int = 0
    @Published var statusMessage: String = ""
    @Published var errorMessage: String = ""
    @Published var nowPlaying: ExternalNowPlaying?
    @Published var externalArtwork: NSImage?

    /// Isolated live peak meter & playback clock so high-frequency updates never re-render unrelated views.
    let meter = PlaybackMeter()
    let clock = PlaybackClock()

    var onTapStarted: (() -> Void)?
    var onExternalTrackChanged: ((Track?) -> Void)?

    /// True whenever Apple Music or Spotify is linked (either full DSP tap or metadata/control-only mode).
    var isExternalControlActive: Bool {
        if let app = controllableApp {
            return app.isAppleMusic || app.isSpotify
        }
        return false
    }

    var controllableApp: TappableAudioApp? {
        if isRunning, let active = activeApp, active.isAppleMusic || active.isSpotify {
            return active
        }
        return linkedControlApp
    }

    var externalAppName: String {
        controllableApp?.name ?? activeApp?.name ?? ""
    }

    var externalCompactBadge: String {
        let name = externalAppName.isEmpty ? "외부 앱" : externalAppName
        if isRunning && activeSampleRate > 0 {
            return "\(name) · \(SignalInfo.formatRate(activeSampleRate)) · DSP"
        }
        return "\(name) 연동"
    }

    private let dsp = DspChain()
    private var activeConfig = AudioConfig()
    private var masterVolume: Double = 1.0

    // CoreAudio resources (cleaned up strictly on stop / deinit)
    private var tapObjectID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateDeviceID: AudioDeviceID = AudioDeviceID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var scratchL: UnsafeMutablePointer<Float>?
    private var scratchR: UnsafeMutablePointer<Float>?
    private let scratchCapacityFrames: Int = 16384

    private var meterTimer: Timer?
    private var metadataTimer: Timer?
    private var clockTickTimer: Timer?
    private var lastClockTickUptime: TimeInterval = 0
    private var lastTrackSignature: String = ""
    private var artworkCache: [String: NSImage] = [:]
    private var processListListener: AudioObjectPropertyListenerBlock?
    private var defaultDeviceListener: AudioObjectPropertyListenerBlock?
    private var processRefreshWorkItem: DispatchWorkItem?
    private var activeOutputDeviceID: AudioDeviceID = 0
    private var activeTargetBundleID: String?
    private let stateLock = NSLock()

    static var isSupportedOnThisMac: Bool {
        if #available(macOS 14.2, *) { return true }
        return false
    }

    private static let sampleRatePrefKey = "aura.appTap.preferredSampleRate"

    init() {
        let savedRate = UserDefaults.standard.integer(forKey: Self.sampleRatePrefKey)
        if savedRate > 0 { preferredSampleRate = savedRate }
        #if !AURA_CORE_TEST
        refreshOutputDeviceRates()
        refreshApps()
        installCoreAudioListeners()
        #endif
    }

    deinit {
        #if !AURA_CORE_TEST
        removeCoreAudioListeners()
        #endif
        stop(silent: true)
    }

    // MARK: - Live Config & Volume Synchronization

    func applyConfig(_ config: AudioConfig, volume: Double? = nil) {
        let outputChanged = config.preferredDeviceUID != activeConfig.preferredDeviceUID

        activeConfig = config
        if let volume { masterVolume = max(0, min(1, volume)) }
        dsp.update(config: config, replayGainDb: 0.0, volume: masterVolume)
        #if !AURA_CORE_TEST
        refreshOutputDeviceRates()
        #endif

        if isRunning && outputChanged, let app = activeApp {
            start(app: app)
        }
    }

    func selectSampleRate(_ rate: Int) {
        let normalized = max(0, rate)
        guard preferredSampleRate != normalized else { return }
        preferredSampleRate = normalized
        UserDefaults.standard.set(normalized, forKey: Self.sampleRatePrefKey)
        if isRunning, let app = activeApp {
            start(app: app)
        }
    }

    static func selectableSampleRates(deviceRates: [Int]) -> [Int] {
        let standard = [44100, 48000, 88200, 96000, 176400, 192000]
        let filtered = standard.filter { deviceRates.contains($0) }
        return [0] + (filtered.isEmpty ? [44100, 48000, 96000] : filtered)
    }

    static func sampleRateLabel(_ rate: Int) -> String {
        if rate <= 0 { return "장치 유지" }
        return SignalInfo.formatRate(rate)
    }

    func refreshOutputDeviceRates() {
        let devices = CoreAudioDevices.outputDevices()
        let outDeviceID: AudioDeviceID
        if !activeConfig.preferredDeviceUID.isEmpty,
           let matched = devices.first(where: { $0.uid == activeConfig.preferredDeviceUID }) {
            outDeviceID = matched.deviceID
        } else {
            outDeviceID = CoreAudioDevices.defaultOutputDeviceID()
        }
        guard outDeviceID != 0 else { return }
        let rates = CoreAudioDevices.supportedSampleRates(deviceID: outDeviceID)
        let selectable = Self.selectableSampleRates(deviceRates: rates).filter { $0 > 0 }
        if supportedOutputSampleRates != selectable {
            supportedOutputSampleRates = selectable
        }
    }

    func updateVolume(_ volume: Double) {
        masterVolume = max(0, min(1, volume))
        dsp.update(config: activeConfig, replayGainDb: 0.0, volume: masterVolume)
    }

    // MARK: - Process Discovery (Apple Music, Spotify & all running audio apps)

    func refreshApps() {
        let myPID = getpid()
        let processIDs = CoreAudioProcessQuery.allProcessObjectIDs()
        var groupedByKey: [String: (name: String, bundleID: String, pids: [pid_t], objs: [AudioObjectID], playing: Bool)] = [:]

        for objID in processIDs {
            guard let pid = CoreAudioProcessQuery.pid(of: objID), pid > 0, pid != myPID else { continue }
            let runningApp = NSRunningApplication(processIdentifier: pid)
            let rawBundle = CoreAudioProcessQuery.bundleID(of: objID) ?? runningApp?.bundleIdentifier ?? ""
            let bundleID = rawBundle.trimmingCharacters(in: .whitespacesAndNewlines)
            if bundleID == Bundle.main.bundleIdentifier { continue }

            let isPlayingOut = CoreAudioProcessQuery.isRunningOutput(of: objID)
            let isPreset = (bundleID == TappableAudioApp.appleMusicBundleID || bundleID == TappableAudioApp.spotifyBundleID)
            // Keep regular GUI apps, preset music apps, or any helper currently outputting audio
            let isGUI = (runningApp?.activationPolicy == .regular)
            if !isPreset && !isGUI && !isPlayingOut { continue }

            let key = bundleID.isEmpty ? "pid-\(pid)" : bundleID
            let displayName: String
            if bundleID == TappableAudioApp.appleMusicBundleID {
                displayName = "Apple Music"
            } else if bundleID == TappableAudioApp.spotifyBundleID {
                displayName = "Spotify"
            } else {
                displayName = runningApp?.localizedName ?? (bundleID.isEmpty ? "PID \(pid)" : bundleID)
            }

            if var existing = groupedByKey[key] {
                if !existing.pids.contains(pid) { existing.pids.append(pid) }
                if !existing.objs.contains(objID) { existing.objs.append(objID) }
                existing.playing = existing.playing || isPlayingOut
                groupedByKey[key] = existing
            } else {
                groupedByKey[key] = (displayName, bundleID, [pid], [objID], isPlayingOut)
            }
        }

        // Also detect Apple Music / Spotify via NSWorkspace even if they haven't opened a CoreAudio stream yet
        let presets: [(bundleID: String, name: String)] = [
            (TappableAudioApp.appleMusicBundleID, "Apple Music"),
            (TappableAudioApp.spotifyBundleID, "Spotify")
        ]

        var results: [TappableAudioApp] = []
        for preset in presets {
            if let entry = groupedByKey.removeValue(forKey: preset.bundleID) {
                results.append(TappableAudioApp(
                    id: preset.bundleID,
                    name: preset.name,
                    bundleID: preset.bundleID,
                    pids: entry.pids,
                    audioObjectIDs: entry.objs,
                    isPlayingAudio: entry.playing,
                    isRunning: true,
                    isPresetMusicApp: true
                ))
            } else {
                let runningInstances = NSRunningApplication.runningApplications(withBundleIdentifier: preset.bundleID)
                let pids = runningInstances.map(\.processIdentifier)
                let objs = pids.compactMap { CoreAudioProcessQuery.translatePIDToProcessObject($0) }
                results.append(TappableAudioApp(
                    id: preset.bundleID,
                    name: preset.name,
                    bundleID: preset.bundleID,
                    pids: pids,
                    audioObjectIDs: objs,
                    isPlayingAudio: false,
                    isRunning: !runningInstances.isEmpty,
                    isPresetMusicApp: true
                ))
            }
        }

        let others = groupedByKey.map { key, entry in
            TappableAudioApp(
                id: key,
                name: entry.name,
                bundleID: entry.bundleID,
                pids: entry.pids,
                audioObjectIDs: entry.objs,
                isPlayingAudio: entry.playing,
                isRunning: true,
                isPresetMusicApp: false
            )
        }.sorted { lhs, rhs in
            if lhs.isPlayingAudio != rhs.isPlayingAudio { return lhs.isPlayingAudio }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }

        results.append(contentsOf: others)
        if availableApps != results {
            availableApps = results
        }

        // Keep activeApp & linkedControlApp metadata refreshed only when changed
        if let activeID = activeApp?.id, let updated = results.first(where: { $0.id == activeID }), activeApp != updated {
            activeApp = updated
        }
        if let linkedID = linkedControlApp?.id, let updated = results.first(where: { $0.id == linkedID }), linkedControlApp != updated {
            linkedControlApp = updated
        }
    }

    /// Connects metadata, artwork, lyrics & full playback controls for Apple Music / Spotify without Process Tap audio capture.
    func connectControlOnly(app: TappableAudioApp) {
        guard app.isAppleMusic || app.isSpotify else { return }
        errorMessage = ""
        refreshApps()
        let resolved = availableApps.first(where: { $0.id == app.id }) ?? app
        guard resolved.isRunning else {
            errorMessage = "\(resolved.name) 앱이 실행 중이 아닙니다. 먼저 앱을 열어 주세요."
            return
        }
        if isRunning { stop(silent: true) }
        linkedControlApp = resolved
        statusMessage = "\(resolved.name) 메타데이터 및 재생 제어를 연동했습니다."
        onTapStarted?()
        startExternalControlTimers()
        pollExternalMetadata()
    }

    func disconnectControlOnly() {
        guard linkedControlApp != nil else { return }
        linkedControlApp = nil
        if !isRunning {
            stopExternalControlTimers()
            clearExternalNowPlaying()
            statusMessage = "외부 앱 제어 연동을 해제했습니다."
        }
    }

    func disconnectAll() {
        linkedControlApp = nil
        stop(silent: false)
    }

    /// Automatically pauses running Spotify / Apple Music apps if they are currently playing when AURA starts local playback.
    func pauseExternalMusicAppsIfPlaying() {
        let spotifyRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: TappableAudioApp.spotifyBundleID).isEmpty
        let musicRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: TappableAudioApp.appleMusicBundleID).isEmpty
        guard spotifyRunning || musicRunning else { return }

        DispatchQueue.global(qos: .userInitiated).async {
            if spotifyRunning {
                _ = Self.runAppleScript("""
                if application "Spotify" is running then
                    tell application "Spotify"
                        if (player state as string) is "playing" then pause
                    end tell
                end if
                """)
            }
            if musicRunning {
                _ = Self.runAppleScript("""
                if application "Music" is running then
                    tell application "Music"
                        if (player state as string) is "playing" then pause
                    end tell
                end if
                """)
            }
        }
    }

    func launchApp(bundleID: String) {
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: cfg) { [weak self] _, _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    self?.refreshApps()
                }
            }
        } else {
            errorMessage = "이 Mac에 해당 앱(\(bundleID))이 설치되어 있지 않습니다."
        }
    }

    func openSystemAudioCaptureSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func openAutomationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Start / Stop CoreAudio Process Tap

    func start(app: TappableAudioApp) {
        guard #available(macOS 14.2, *) else {
            errorMessage = "외부 앱 오디오 캡처는 macOS 14.2 이상에서 지원됩니다."
            return
        }

        errorMessage = ""
        stop(silent: true)
        refreshApps()

        let resolvedApp = availableApps.first(where: { $0.id == app.id }) ?? app
        var processObjects = resolvedApp.audioObjectIDs
        if processObjects.isEmpty && !resolvedApp.pids.isEmpty {
            processObjects = resolvedApp.pids.compactMap { CoreAudioProcessQuery.translatePIDToProcessObject($0) }
        }
        guard resolvedApp.isRunning else {
            errorMessage = "\(resolvedApp.name) 앱이 실행 중이 아닙니다. 먼저 앱을 열어 주세요."
            return
        }
        guard !processObjects.isEmpty else {
            errorMessage = "\(resolvedApp.name)의 오디오 세션을 찾지 못했습니다. \(resolvedApp.name)에서 음악을 잠깐 재생한 뒤 다시 연결해 주세요."
            return
        }

        // Resolve target hardware output device
        let devices = CoreAudioDevices.outputDevices()
        let outDeviceID: AudioDeviceID
        if !activeConfig.preferredDeviceUID.isEmpty,
           let matched = devices.first(where: { $0.uid == activeConfig.preferredDeviceUID }) {
            outDeviceID = matched.deviceID
        } else {
            outDeviceID = CoreAudioDevices.defaultOutputDeviceID()
        }
        guard outDeviceID != 0,
              let outDeviceUID = CoreAudioProcessQuery.deviceUID(of: outDeviceID) else {
            errorMessage = "출력 오디오 장치를 찾지 못했습니다."
            return
        }

        refreshOutputDeviceRates()

        // Apply user-selected external app sample rate (0 keeps the output device's current rate)
        if preferredSampleRate > 0,
           let bestRate = CoreAudioDevices.bestSupportedRate(deviceID: outDeviceID, desired: preferredSampleRate),
           CoreAudioDevices.sampleRate(deviceID: outDeviceID) != bestRate {
            if CoreAudioDevices.setSampleRate(deviceID: outDeviceID, rate: bestRate) {
                let deadline = ProcessInfo.processInfo.systemUptime + 0.20
                while ProcessInfo.processInfo.systemUptime < deadline {
                    if CoreAudioDevices.sampleRate(deviceID: outDeviceID) == bestRate { break }
                    Thread.sleep(forTimeInterval: 0.015)
                }
            }
        }

        // 1. Create private stereo Process Tap for the selected app's process objects
        let tapDesc = CATapDescription(stereoMixdownOfProcesses: processObjects)
        tapDesc.name = "AURA-\(resolvedApp.name)"
        tapDesc.isPrivate = true
        tapDesc.muteBehavior = muteSourceApp ? .mutedWhenTapped : .unmuted

        var newTapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(tapDesc, &newTapID)
        guard tapStatus == noErr, newTapID != AudioObjectID(kAudioObjectUnknown) else {
            errorMessage = Self.describeTapError(status: tapStatus, appName: resolvedApp.name)
            return
        }
        tapObjectID = newTapID

        let tapUID = CoreAudioProcessQuery.tapUID(of: newTapID) ?? tapDesc.uuid.uuidString

        // 2. Create private Aggregate Device combining target hardware output + our Process Tap
        let aggUID = "dev.aura.macos.tap-agg.\(UUID().uuidString)"
        let aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AURA DSP Tap",
            kAudioAggregateDeviceUIDKey: aggUID,
            kAudioAggregateDeviceMainSubDeviceKey: outDeviceUID,
            kAudioAggregateDeviceClockDeviceKey: outDeviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: outDeviceUID]
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: tapUID
                ]
            ]
        ]

        var newAggID = AudioDeviceID(kAudioObjectUnknown)
        let aggStatus = AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &newAggID)
        guard aggStatus == noErr, newAggID != AudioDeviceID(kAudioObjectUnknown) else {
            stop(silent: true)
            errorMessage = "가상 오디오 집계 장치를 만들지 못했습니다 (OSStatus \(aggStatus))."
            return
        }
        aggregateDeviceID = newAggID

        // Determine actual stream rate & input buffer offset (so combo mic+headphone devices never read the mic)
        let aggRate = Double(max(44100, CoreAudioDevices.sampleRate(deviceID: newAggID)))
        let subDevInputBufs = CoreAudioProcessQuery.streamBufferCount(of: outDeviceID, scope: kAudioDevicePropertyScopeInput)

        dsp.configureStream(sampleRate: aggRate, channels: 2)
        dsp.update(config: activeConfig, replayGainDb: 0.0, volume: masterVolume)

        // Pre-allocate real-time scratch buffers (zero heap allocations inside audio callback!)
        let bufL = UnsafeMutablePointer<Float>.allocate(capacity: scratchCapacityFrames)
        let bufR = UnsafeMutablePointer<Float>.allocate(capacity: scratchCapacityFrames)
        bufL.initialize(repeating: 0, count: scratchCapacityFrames)
        bufR.initialize(repeating: 0, count: scratchCapacityFrames)
        scratchL = bufL
        scratchR = bufR

        let dspRef = self.dsp
        let cap = self.scratchCapacityFrames
        let tapOffset = subDevInputBufs

        // 3. Attach real-time IOProc: Tap Input -> 64-bit AURA DSP -> Selected Hardware Output
        var newIOProcID: AudioDeviceIOProcID?
        let ioStatus = AudioDeviceCreateIOProcIDWithBlock(&newIOProcID, newAggID, nil) { _, inInputData, _, outOutputData, _ in
            let frames = Self.extractStereo(
                from: inInputData,
                tapBufferOffset: tapOffset,
                left: bufL,
                right: bufR,
                maxFrames: cap
            )
            if frames > 0 {
                dspRef.process(buffers: [bufL, bufR], frameCount: frames)
                Self.writeStereo(left: bufL, right: bufR, frames: frames, to: outOutputData)
            } else {
                Self.zeroOutput(outOutputData)
            }
        }

        guard ioStatus == noErr, let procID = newIOProcID else {
            stop(silent: true)
            errorMessage = "오디오 캡처 콜백을 연결하지 못했습니다 (OSStatus \(ioStatus))."
            return
        }
        ioProcID = procID

        let startStatus = AudioDeviceStart(newAggID, procID)
        guard startStatus == noErr else {
            stop(silent: true)
            errorMessage = Self.describeTapError(status: startStatus, appName: resolvedApp.name)
            return
        }

        activeOutputDeviceID = outDeviceID
        activeTargetBundleID = resolvedApp.bundleID
        activeApp = resolvedApp
        linkedControlApp = (resolvedApp.isAppleMusic || resolvedApp.isSpotify) ? resolvedApp : nil
        outputDeviceName = CoreAudioDevices.deviceName(deviceID: outDeviceID)
        activeSampleRate = Int(aggRate.rounded())
        isRunning = true
        statusMessage = "\(resolvedApp.name) 오디오를 AURA 64-bit DSP로 처리 중입니다."
        onTapStarted?()
        startTimers()
        if resolvedApp.isAppleMusic || resolvedApp.isSpotify {
            startExternalControlTimers()
            pollExternalMetadata()
        }
    }

    func stop(silent: Bool = false) {
        stopTimers()
        if linkedControlApp == nil {
            stopExternalControlTimers()
        }

        let agg = aggregateDeviceID
        let proc = ioProcID
        let tap = tapObjectID
        aggregateDeviceID = AudioDeviceID(kAudioObjectUnknown)
        ioProcID = nil
        tapObjectID = AudioObjectID(kAudioObjectUnknown)

        if agg != AudioDeviceID(kAudioObjectUnknown) {
            if let proc {
                AudioDeviceStop(agg, proc)
                AudioDeviceDestroyIOProcID(agg, proc)
            }
            AudioHardwareDestroyAggregateDevice(agg)
        }
        if tap != AudioObjectID(kAudioObjectUnknown) {
            if #available(macOS 14.2, *) {
                AudioHardwareDestroyProcessTap(tap)
            }
        }

        if let l = scratchL {
            l.deallocate()
            scratchL = nil
        }
        if let r = scratchR {
            r.deallocate()
            scratchR = nil
        }

        activeOutputDeviceID = 0
        activeTargetBundleID = nil
        let wasRunning = isRunning
        isRunning = false
        activeApp = nil
        if !silent { linkedControlApp = nil }
        activeSampleRate = 0
        meter.peakDb = -96.0
        meter.isClipping = false
        if linkedControlApp == nil {
            stopExternalControlTimers()
            clearExternalNowPlaying()
        }
        if !silent && wasRunning {
            statusMessage = "외부 앱 오디오 캡처를 중지했습니다."
        }
    }

    private func clearExternalNowPlaying() {
        nowPlaying = nil
        externalArtwork = nil
        lastTrackSignature = ""
        clock.currentTime = 0
        clock.duration = 0
    }

    // MARK: - Apple Music / Spotify Full Metadata, Artwork & Transport Controls

    /// If neither local playback nor an external link is active, auto-links a running Spotify or Apple Music app for remote control.
    @discardableResult
    func autoLinkRunningMusicAppIfNeeded() -> Bool {
        if isExternalControlActive { return true }
        refreshApps()
        if let playing = availableApps.first(where: { $0.isPresetMusicApp && $0.isRunning && $0.isPlayingAudio }) {
            connectControlOnly(app: playing)
            return true
        }
        if let running = availableApps.first(where: { $0.isPresetMusicApp && $0.isRunning }) {
            connectControlOnly(app: running)
            return true
        }
        return false
    }

    func playExternal() {
        guard let app = controllableApp, app.isAppleMusic || app.isSpotify else { return }
        if let cur = nowPlaying, !cur.isPlaying {
            nowPlaying = ExternalNowPlaying(
                appName: cur.appName, bundleID: cur.bundleID, title: cur.title, artist: cur.artist,
                album: cur.album, genre: cur.genre, year: cur.year, duration: cur.duration,
                position: clock.currentTime, isPlaying: true, shuffle: cur.shuffle,
                repeatMode: cur.repeatMode, bitRate: cur.bitRate, sampleRate: cur.sampleRate,
                artworkURL: cur.artworkURL
            )
        }
        sendExternalTransport("play")
    }

    func pauseExternal() {
        guard let app = controllableApp, app.isAppleMusic || app.isSpotify else { return }
        if let cur = nowPlaying, cur.isPlaying {
            nowPlaying = ExternalNowPlaying(
                appName: cur.appName, bundleID: cur.bundleID, title: cur.title, artist: cur.artist,
                album: cur.album, genre: cur.genre, year: cur.year, duration: cur.duration,
                position: clock.currentTime, isPlaying: false, shuffle: cur.shuffle,
                repeatMode: cur.repeatMode, bitRate: cur.bitRate, sampleRate: cur.sampleRate,
                artworkURL: cur.artworkURL
            )
        }
        sendExternalTransport("pause")
    }

    func togglePlayPause() {
        guard let app = controllableApp, app.isAppleMusic || app.isSpotify else { return }
        if let cur = nowPlaying {
            let flipped = ExternalNowPlaying(
                appName: cur.appName, bundleID: cur.bundleID, title: cur.title, artist: cur.artist,
                album: cur.album, genre: cur.genre, year: cur.year, duration: cur.duration,
                position: clock.currentTime, isPlaying: !cur.isPlaying, shuffle: cur.shuffle,
                repeatMode: cur.repeatMode, bitRate: cur.bitRate, sampleRate: cur.sampleRate,
                artworkURL: cur.artworkURL
            )
            nowPlaying = flipped
        }
        sendExternalTransport("playpause")
    }

    func nextTrack() {
        sendExternalTransport("next track")
    }

    func previousTrack() {
        guard let app = controllableApp, app.isAppleMusic || app.isSpotify else { return }
        if clock.currentTime > 3.0 {
            seek(to: 0)
            return
        }
        sendExternalTransport(app.isAppleMusic ? "back track" : "previous track")
    }

    func seek(to seconds: Double) {
        guard let app = controllableApp, app.isAppleMusic || app.isSpotify else { return }
        let maxDur = max(0, nowPlaying?.duration ?? clock.duration)
        let clamped = max(0, maxDur > 0 ? min(maxDur, seconds) : seconds)
        clock.currentTime = clamped
        let scriptApp = app.isAppleMusic ? "Music" : "Spotify"
        let posStr = String(format: "%.2f", clamped)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            _ = Self.runAppleScript("tell application \"\(scriptApp)\" to set player position to \(posStr)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                self?.pollExternalMetadata()
            }
        }
    }

    func toggleShuffle() {
        guard let app = controllableApp, app.isAppleMusic || app.isSpotify else { return }
        let nextVal = !(nowPlaying?.shuffle ?? false)
        let script = app.isAppleMusic
            ? "tell application \"Music\" to set shuffle enabled to \(nextVal ? "true" : "false")"
            : "tell application \"Spotify\" to set shuffling to \(nextVal ? "true" : "false")"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            _ = Self.runAppleScript(script)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                self?.pollExternalMetadata()
            }
        }
    }

    func cycleRepeat() {
        guard let app = controllableApp, app.isAppleMusic || app.isSpotify else { return }
        let current = nowPlaying?.repeatMode ?? .off
        let script: String
        if app.isAppleMusic {
            let nextMode: String
            switch current {
            case .off: nextMode = "all"
            case .all: nextMode = "one"
            case .one: nextMode = "off"
            }
            script = "tell application \"Music\" to set song repeat to \(nextMode)"
        } else {
            let nextBool = (current == .off)
            script = "tell application \"Spotify\" to set repeating to \(nextBool ? "true" : "false")"
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            _ = Self.runAppleScript(script)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                self?.pollExternalMetadata()
            }
        }
    }

    func sendExternalTransport(_ command: String) {
        guard let app = controllableApp, app.isAppleMusic || app.isSpotify else { return }
        let scriptApp = app.isAppleMusic ? "Music" : "Spotify"
        let allowedCommands: Set<String> = ["play", "pause", "playpause", "next track", "previous track", "back track"]
        guard allowedCommands.contains(command) else { return }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            _ = Self.runAppleScript("tell application \"\(scriptApp)\" to \(command)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                self?.pollExternalMetadata()
            }
        }
    }

    func pollExternalMetadata() {
        guard let app = controllableApp, app.isAppleMusic || app.isSpotify else {
            if nowPlaying != nil { clearExternalNowPlaying() }
            return
        }
        let appDisplay = app.name
        let bundleID = app.bundleID
        let script: String
        if app.isAppleMusic {
            script = """
            if application "Music" is running then
                tell application "Music"
                    set pState to (player state as string)
                    if pState is "playing" or pState is "paused" then
                        set tName to name of current track
                        set tArtist to ""
                        try
                            set tArtist to artist of current track
                        end try
                        set tAlbum to ""
                        try
                            set tAlbum to album of current track
                        end try
                        set tGenre to ""
                        try
                            set tGenre to genre of current track
                        end try
                        set tYear to 0
                        try
                            set tYear to year of current track
                        end try
                        set tDur to 0
                        try
                            set tDur to duration of current track
                        end try
                        set tPos to 0
                        try
                            set tPos to player position
                        end try
                        set tShuf to false
                        try
                            set tShuf to shuffle enabled
                        end try
                        set tRep to "off"
                        try
                            set tRep to song repeat as string
                        end try
                        set tBit to 0
                        try
                            set tBit to bit rate of current track
                        end try
                        set tRate to 0
                        try
                            set tRate to sample rate of current track
                        end try
                        return pState & tab & tName & tab & tArtist & tab & tAlbum & tab & tGenre & tab & (tYear as string) & tab & (tDur as string) & tab & (tPos as string) & tab & (tShuf as string) & tab & tRep & tab & (tBit as string) & tab & (tRate as string) & tab
                    end if
                end tell
            end if
            return ""
            """
        } else {
            script = """
            if application "Spotify" is running then
                tell application "Spotify"
                    set pState to (player state as string)
                    if pState is "playing" or pState is "paused" then
                        set tName to name of current track
                        set tArtist to ""
                        try
                            set tArtist to artist of current track
                        end try
                        set tAlbum to ""
                        try
                            set tAlbum to album of current track
                        end try
                        set tDur to 0
                        try
                            set tDur to (duration of current track) / 1000
                        end try
                        set tPos to 0
                        try
                            set tPos to player position
                        end try
                        set tShuf to false
                        try
                            set tShuf to shuffling
                        end try
                        set tRep to false
                        try
                            set tRep to repeating
                        end try
                        set tArt to ""
                        try
                            set tArt to artwork url of current track
                        end try
                        return pState & tab & tName & tab & tArtist & tab & tAlbum & tab & tab & "0" & tab & (tDur as string) & tab & (tPos as string) & tab & (tShuf as string) & tab & (tRep as string) & tab & "0" & tab & "0" & tab & tArt
                    end if
                end tell
            end if
            return ""
            """
        }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            let res = Self.runAppleScriptDetailed(script)
            let output = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            let parsed = Self.parseExternalPollOutput(output, appName: appDisplay, bundleID: bundleID)
            DispatchQueue.main.async {
                guard let self, self.controllableApp?.id == app.id else { return }
                if res.stderr.contains("-1743") || res.stderr.lowercased().contains("not authorized to send apple events") {
                    self.errorMessage = "\(appDisplay) 자동화 권한이 필요합니다. 아래 '자동화 권한 설정 열기'에서 AURA의 \(appDisplay) 제어를 허용해 주세요."
                    return
                }
                guard let np = parsed else {
                    if self.nowPlaying != nil {
                        self.nowPlaying = nil
                        self.clock.currentTime = 0
                        self.clock.duration = 0
                    }
                    return
                }
                if self.errorMessage.contains("자동화 권한") {
                    self.errorMessage = ""
                }
                if self.nowPlaying?.isVisuallyEqual(to: np) != true {
                    self.nowPlaying = np
                }
                if abs(self.clock.duration - max(0, np.duration)) >= 0.1 {
                    self.clock.duration = max(0, np.duration)
                }
                if abs(self.clock.currentTime - np.position) >= 0.45 || !np.isPlaying {
                    self.clock.currentTime = max(0, np.position)
                }
                self.lastClockTickUptime = ProcessInfo.processInfo.systemUptime

                if np.trackSignature != self.lastTrackSignature {
                    self.lastTrackSignature = np.trackSignature
                    self.clock.currentTime = max(0, np.position)
                    self.fetchArtwork(for: np)
                    self.onExternalTrackChanged?(np.syntheticTrack)
                }
            }
        }
    }

    static func parseExternalPollOutput(_ raw: String, appName: String, bundleID: String) -> ExternalNowPlaying? {
        guard !raw.isEmpty else { return nil }
        let parts = raw.components(separatedBy: "\t")
        guard parts.count >= 4 else { return nil }
        let state = parts[0].lowercased()
        let title = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }

        func field(_ idx: Int) -> String { idx < parts.count ? parts[idx].trimmingCharacters(in: .whitespacesAndNewlines) : "" }
        func parseDouble(_ s: String) -> Double {
            Double(s.replacingOccurrences(of: ",", with: ".")) ?? 0
        }

        let artist = field(2)
        let album = field(3)
        let genre = field(4)
        let year = Int(field(5)) ?? 0
        let duration = max(0, parseDouble(field(6)))
        let position = max(0, parseDouble(field(7)))
        let shuffleStr = field(8).lowercased()
        let shuffle = (shuffleStr == "true" || shuffleStr == "1")
        let repStr = field(9).lowercased()
        let repeatMode: RepeatMode
        if repStr == "one" { repeatMode = .one }
        else if repStr == "all" || repStr == "true" || repStr == "1" { repeatMode = .all }
        else { repeatMode = .off }
        let bitRate = Int(parseDouble(field(10)).rounded())
        let sampleRate = Int(parseDouble(field(11)).rounded())
        let artURL = field(12)

        return ExternalNowPlaying(
            appName: appName,
            bundleID: bundleID,
            title: title,
            artist: artist,
            album: album,
            genre: genre,
            year: year,
            duration: duration,
            position: duration > 0 ? min(duration, position) : position,
            isPlaying: state == "playing",
            shuffle: shuffle,
            repeatMode: repeatMode,
            bitRate: bitRate,
            sampleRate: sampleRate,
            artworkURL: artURL
        )
    }

    private func fetchArtwork(for np: ExternalNowPlaying) {
        let sig = np.trackSignature
        if let cached = artworkCache[sig] {
            externalArtwork = cached
            return
        }
        externalArtwork = nil

        if np.bundleID == TappableAudioApp.spotifyBundleID {
            guard np.artworkURL.hasPrefix("https://"), let url = URL(string: np.artworkURL) else { return }
            URLSession.shared.dataTask(with: URLRequest(url: url, timeoutInterval: 10)) { [weak self] data, _, _ in
                guard let data, let img = NSImage(data: data) else { return }
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.storeArtwork(img, for: sig)
                }
            }.resume()
        } else if np.bundleID == TappableAudioApp.appleMusicBundleID {
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
                    .appendingPathComponent("AURA-ExternalArt", isDirectory: true)
                try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
                let outFile = cacheDir.appendingPathComponent("music-\(UUID().uuidString).img")
                defer { try? FileManager.default.removeItem(at: outFile) }
                let escapedPath = outFile.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                let script = """
                if application "Music" is running then
                    tell application "Music"
                        if (count of artworks of current track) > 0 then
                            set artData to raw data of artwork 1 of current track
                            set fRef to open for access POSIX file "\(escapedPath)" with write permission
                            try
                                set eof of fRef to 0
                                write artData to fRef
                            end try
                            close access fRef
                            return "ok"
                        end if
                    end tell
                end if
                return ""
                """
                let res = Self.runAppleScript(script)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard res == "ok", let data = try? Data(contentsOf: outFile), let img = NSImage(data: data) else { return }
                DispatchQueue.main.async {
                    self?.storeArtwork(img, for: sig)
                }
            }
        }
    }

    private func storeArtwork(_ img: NSImage, for sig: String) {
        if artworkCache.count > 24 { artworkCache.removeAll() }
        artworkCache[sig] = img
        if lastTrackSignature == sig {
            externalArtwork = img
        }
    }

    private static func runAppleScript(_ source: String) -> String? {
        let res = runAppleScriptDetailed(source)
        return res.exitCode == 0 ? res.stdout : nil
    }

    private static func runAppleScriptDetailed(_ source: String) -> (stdout: String, stderr: String, exitCode: Int32) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", source]
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        defer {
            try? outPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForReading.close()
        }
        do {
            try proc.run()
        } catch {
            return ("", error.localizedDescription, -1)
        }
        let deadline = Date().addingTimeInterval(2.5)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if proc.isRunning {
            proc.terminate()
            return ("", "timeout", -2)
        }
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        return (
            String(data: outData, encoding: .utf8) ?? "",
            String(data: errData, encoding: .utf8) ?? "",
            proc.terminationStatus
        )
    }

    // MARK: - Timers & Hardware Listeners

    private func startTimers() {
        stopTimers()
        let mt = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self, self.isRunning else { return }
            let peak = self.dsp.peakDb
            let clip = self.dsp.isClippingRecently
            let cnt = self.dsp.clipCount
            if abs(self.meter.peakDb - peak) >= 0.4 { self.meter.peakDb = peak }
            if self.meter.isClipping != clip { self.meter.isClipping = clip }
            if self.meter.clipCount != cnt { self.meter.clipCount = cnt }
        }
        RunLoop.main.add(mt, forMode: .common)
        meterTimer = mt
    }

    private func stopTimers() {
        meterTimer?.invalidate()
        meterTimer = nil
    }

    private func startExternalControlTimers() {
        stopExternalControlTimers()
        lastClockTickUptime = ProcessInfo.processInfo.systemUptime

        let ct = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self, self.isExternalControlActive else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let dt = max(0, min(0.5, now - self.lastClockTickUptime))
            self.lastClockTickUptime = now
            if self.nowPlaying?.isPlaying == true {
                let dur = self.clock.duration
                let next = self.clock.currentTime + dt
                self.clock.currentTime = dur > 0 ? min(dur, next) : next
            }
        }
        RunLoop.main.add(ct, forMode: .common)
        clockTickTimer = ct

        let md = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.pollExternalMetadata()
        }
        RunLoop.main.add(md, forMode: .common)
        metadataTimer = md
    }

    private func stopExternalControlTimers() {
        clockTickTimer?.invalidate()
        clockTickTimer = nil
        metadataTimer?.invalidate()
        metadataTimer = nil
    }

    private func installCoreAudioListeners() {
        let sysObj = AudioObjectID(kAudioObjectSystemObject)
        var procAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let pBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.processRefreshWorkItem?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.refreshApps()
                    if self.isRunning, let target = self.activeApp, !target.isRunning {
                        self.stop()
                        self.statusMessage = "\(target.name) 앱이 종료되어 오디오 캡처를 중지했습니다."
                    } else if let linked = self.linkedControlApp, !linked.isRunning {
                        self.disconnectControlOnly()
                        self.statusMessage = "\(linked.name) 앱이 종료되어 제어 연동을 해제했습니다."
                    }
                }
                self.processRefreshWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
            }
        }
        if AudioObjectAddPropertyListenerBlock(sysObj, &procAddr, DispatchQueue.main, pBlock) == noErr {
            processListListener = pBlock
        }

        var defAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let dBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.refreshOutputDeviceRates()
                guard self.isRunning, self.activeConfig.preferredDeviceUID.isEmpty,
                      let app = self.activeApp else { return }
                let newDef = CoreAudioDevices.defaultOutputDeviceID()
                if newDef != 0 && newDef != self.activeOutputDeviceID {
                    self.start(app: app)
                }
            }
        }
        if AudioObjectAddPropertyListenerBlock(sysObj, &defAddr, DispatchQueue.main, dBlock) == noErr {
            defaultDeviceListener = dBlock
        }
    }

    private func removeCoreAudioListeners() {
        let sysObj = AudioObjectID(kAudioObjectSystemObject)
        if let pBlock = processListListener {
            var procAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyProcessObjectList,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(sysObj, &procAddr, DispatchQueue.main, pBlock)
            processListListener = nil
        }
        if let dBlock = defaultDeviceListener {
            var defAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(sysObj, &defAddr, DispatchQueue.main, dBlock)
            defaultDeviceListener = nil
        }
    }

    // MARK: - Lock-Free AudioBufferList Stereo Helpers (Unit Tested)

    static func extractStereo(
        from inputList: UnsafePointer<AudioBufferList>,
        tapBufferOffset: Int,
        left dstL: UnsafeMutablePointer<Float>,
        right dstR: UnsafeMutablePointer<Float>,
        maxFrames: Int
    ) -> Int {
        let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputList))
        guard !abl.isEmpty, maxFrames > 0 else { return 0 }
        let idx = min(max(0, tapBufferOffset), abl.count - 1)
        let firstBuf = abl[idx]
        guard let rawPtr = firstBuf.mData, firstBuf.mDataByteSize > 0 else { return 0 }
        let ch = Int(firstBuf.mNumberChannels)

        if ch >= 2 {
            // Interleaved stereo (or multi-channel) Float32
            let frames = min(maxFrames, Int(firstBuf.mDataByteSize) / (ch * MemoryLayout<Float>.size))
            let src = rawPtr.assumingMemoryBound(to: Float.self)
            for f in 0..<frames {
                dstL[f] = src[f * ch]
                dstR[f] = src[f * ch + 1]
            }
            return frames
        } else if ch == 1 {
            // Planar Float32 (separate L / R buffers or mono)
            let frames = min(maxFrames, Int(firstBuf.mDataByteSize) / MemoryLayout<Float>.size)
            let srcL = rawPtr.assumingMemoryBound(to: Float.self)
            memcpy(dstL, srcL, frames * MemoryLayout<Float>.size)
            if idx + 1 < abl.count, let rData = abl[idx + 1].mData {
                let rFrames = min(frames, Int(abl[idx + 1].mDataByteSize) / MemoryLayout<Float>.size)
                memcpy(dstR, rData.assumingMemoryBound(to: Float.self), rFrames * MemoryLayout<Float>.size)
                if rFrames < frames {
                    memset(dstR.advanced(by: rFrames), 0, (frames - rFrames) * MemoryLayout<Float>.size)
                }
            } else {
                memcpy(dstR, srcL, frames * MemoryLayout<Float>.size)
            }
            return frames
        }
        return 0
    }

    static func writeStereo(
        left srcL: UnsafePointer<Float>,
        right srcR: UnsafePointer<Float>,
        frames: Int,
        to outputList: UnsafeMutablePointer<AudioBufferList>
    ) {
        let abl = UnsafeMutableAudioBufferListPointer(outputList)
        guard !abl.isEmpty, frames > 0 else { return }

        if abl.count == 1 {
            let buf = abl[0]
            guard let rawPtr = buf.mData else { return }
            let ch = max(1, Int(buf.mNumberChannels))
            let outFrames = min(frames, Int(buf.mDataByteSize) / (ch * MemoryLayout<Float>.size))
            let dst = rawPtr.assumingMemoryBound(to: Float.self)
            if ch == 1 {
                for f in 0..<outFrames {
                    dst[f] = 0.5 * (srcL[f] + srcR[f])
                }
            } else {
                for f in 0..<outFrames {
                    dst[f * ch] = srcL[f]
                    dst[f * ch + 1] = srcR[f]
                    for extra in 2..<ch { dst[f * ch + extra] = 0 }
                }
            }
        } else {
            // Planar output buffers
            for (bIdx, buf) in abl.enumerated() {
                guard let rawPtr = buf.mData else { continue }
                let capFrames = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
                let n = min(frames, capFrames)
                let dst = rawPtr.assumingMemoryBound(to: Float.self)
                if bIdx == 0 {
                    memcpy(dst, srcL, n * MemoryLayout<Float>.size)
                    if n < capFrames { memset(dst.advanced(by: n), 0, (capFrames - n) * MemoryLayout<Float>.size) }
                } else if bIdx == 1 {
                    memcpy(dst, srcR, n * MemoryLayout<Float>.size)
                    if n < capFrames { memset(dst.advanced(by: n), 0, (capFrames - n) * MemoryLayout<Float>.size) }
                } else {
                    memset(dst, 0, Int(buf.mDataByteSize))
                }
            }
        }
    }

    private static func zeroOutput(_ outputList: UnsafeMutablePointer<AudioBufferList>) {
        let abl = UnsafeMutableAudioBufferListPointer(outputList)
        for buf in abl {
            if let p = buf.mData, buf.mDataByteSize > 0 {
                memset(p, 0, Int(buf.mDataByteSize))
            }
        }
    }

    private static func describeTapError(status: OSStatus, appName: String) -> String {
        if status == kAudioHardwareIllegalOperationError || status == -10875 || status == 2003329396 {
            return "시스템 오디오 녹음 권한이 필요합니다. 아래 '권한 설정 열기'에서 AURA의 시스템 오디오 녹음을 허용한 뒤 다시 시도해 주세요."
        }
        return "\(appName) 오디오 캡처를 시작하지 못했습니다 (OSStatus \(status)). 시스템 설정 → 개인정보 보호 및 보안 → 시스템 오디오 녹음 권한을 확인해 주세요."
    }
}

// MARK: - CoreAudio Process & Tap Property Queries

private enum CoreAudioProcessQuery {
    static func allProcessObjectIDs() -> [AudioObjectID] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var ids = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else {
            return []
        }
        return ids
    }

    static func translatePIDToProcessObject(_ pid: pid_t) -> AudioObjectID? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var inPID = pid
        var objID = AudioObjectID(kAudioObjectUnknown)
        var outSize = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            UInt32(MemoryLayout<pid_t>.size),
            &inPID,
            &outSize,
            &objID
        )
        return (status == noErr && objID != AudioObjectID(kAudioObjectUnknown)) ? objID : nil
    }

    static func pid(of processObj: AudioObjectID) -> pid_t? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var val: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        return AudioObjectGetPropertyData(processObj, &addr, 0, nil, &size, &val) == noErr ? val : nil
    }

    static func bundleID(of processObj: AudioObjectID) -> String? {
        stringProp(obj: processObj, selector: kAudioProcessPropertyBundleID)
    }

    static func isRunningOutput(of processObj: AudioObjectID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningOutput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var val: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(processObj, &addr, 0, nil, &size, &val) == noErr && val != 0
    }

    static func tapUID(of tapID: AudioObjectID) -> String? {
        stringProp(obj: tapID, selector: kAudioTapPropertyUID)
    }

    static func deviceUID(of deviceID: AudioDeviceID) -> String? {
        stringProp(obj: deviceID, selector: kAudioDevicePropertyDeviceUID)
    }

    static func streamBufferCount(of deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &size) == noErr, size > 0 else {
            return 0
        }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, raw) == noErr else {
            return 0
        }
        let listPtr = raw.assumingMemoryBound(to: AudioBufferList.self)
        return Int(listPtr.pointee.mNumberBuffers)
    }

    private static func stringProp(obj: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        if AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &cfStr) == noErr,
           let s = cfStr?.takeRetainedValue() {
            return s as String
        }
        return nil
    }
}
