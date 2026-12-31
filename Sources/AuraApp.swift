import SwiftUI
import AppKit
import Darwin

@main
struct AuraMacApp: App {
    @StateObject private var library = LibraryManager()
    @StateObject private var player = AudioPlayer()
    @StateObject private var lyrics = LyricsStore()
    // Google Drive 기능 보류 (임시 주석 처리)
    // @StateObject private var drive = DriveManager()
    @StateObject private var remote = RemoteControlServer()
    @StateObject private var dlna = DlnaManager()
    @StateObject private var updater = UpdateManager()
    @StateObject private var nav = AppNavigationHistory()
    @StateObject private var appTap = AppAudioTapEngine()
    @State private var didWireServices = false

    init() {
        signal(SIGPIPE, SIG_IGN)
    }

    var body: some Scene {
        WindowGroup("AURA") {
            MainContentView()
                .environmentObject(library)
                .environmentObject(library.artworkStore)
                .environmentObject(player)
                .environmentObject(lyrics)
                // .environmentObject(drive)
                .environmentObject(remote)
                .environmentObject(dlna)
                .environmentObject(updater)
                .environmentObject(nav)
                .environmentObject(appTap)
                .environment(\.auraFontScale, library.fontScale.factor)
                .dynamicTypeSize(library.fontScale.dynamicTypeSize)
                .font(.system(size: 13.5 * library.fontScale.factor))
                .frame(minWidth: 980, minHeight: 640)
                .background(AuraWindowFramePersistence())
                .preferredColorScheme(preferredScheme)
                .onAppear {
                    wireServices()
                }
        }
        .defaultSize(width: 1360, height: 860)
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            CommandGroup(after: .appInfo) {
                Button("업데이트 확인…") {
                    updater.checkForUpdates(manual: true)
                }
            }

            CommandGroup(after: .newItem) {
                Button("음악 폴더 추가…") {
                    library.addFolderViaPanel()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Button("오디오 파일 열기…") {
                    library.importFilesViaPanel { imported in
                        if let first = imported.first {
                            player.play(track: first, in: imported)
                        }
                    }
                }
                .keyboardShortcut("o", modifiers: .command)
            }

            CommandMenu("재생") {
                let extActive = appTap.isExternalControlActive
                let playingNow = extActive ? (appTap.nowPlaying?.isPlaying == true) : player.isPlaying
                Button(playingNow ? "일시정지" : "재생") {
                    if extActive { appTap.togglePlayPause() } else { player.togglePlayPause() }
                }
                .keyboardShortcut("p", modifiers: [.command])

                Button("다음 곡") {
                    if extActive { appTap.nextTrack() } else { player.nextTrack() }
                }
                .keyboardShortcut(.rightArrow, modifiers: .command)

                Button("이전 곡") {
                    if extActive { appTap.previousTrack() } else { player.previousTrack() }
                }
                .keyboardShortcut(.leftArrow, modifiers: .command)

                Divider()

                Button("음량 높이기") {
                    player.volume = min(1.0, player.volume + 0.05)
                }
                .keyboardShortcut(.upArrow, modifiers: .command)

                Button("음량 낮추기") {
                    player.volume = max(0.0, player.volume - 0.05)
                }
                .keyboardShortcut(.downArrow, modifiers: .command)
            }

            CommandMenu("이동") {
                Button("뒤로 가기") {
                    nav.goBack()
                }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!nav.canGoBack)

                Button("앞으로 가기") {
                    nav.goForward()
                }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(!nav.canGoForward)
            }
        }

        MenuBarExtra("AURA", systemImage: (appTap.isExternalControlActive ? (appTap.nowPlaying?.isPlaying == true) : player.isPlaying) ? "waveform" : "music.note") {
            let extActive = appTap.isExternalControlActive
            let playingNow = extActive ? (appTap.nowPlaying?.isPlaying == true) : player.isPlaying
            VStack(alignment: .leading, spacing: 6) {
                Text(extActive
                     ? (appTap.nowPlaying?.title ?? "\(appTap.externalAppName) 대기 중")
                     : (player.currentTrack?.title ?? "재생 중인 곡 없음"))
                    .font(.headline)
                if extActive, let artist = appTap.nowPlaying?.artist, !artist.isEmpty {
                    Text(artist).font(.caption).foregroundColor(.secondary)
                } else if !extActive, let artist = player.currentTrack?.artist, !artist.isEmpty {
                    Text(artist).font(.caption).foregroundColor(.secondary)
                }
                if extActive {
                    Text(appTap.externalCompactBadge).font(.caption2).foregroundColor(.secondary)
                } else if let sig = player.signalInfo {
                    Text(sig.compactBadge).font(.caption2).foregroundColor(.secondary)
                }
            }
            Divider()
            Button(playingNow ? "일시정지" : "재생") {
                if extActive { appTap.togglePlayPause() } else { player.togglePlayPause() }
            }
            Button("이전 곡") {
                if extActive { appTap.previousTrack() } else { player.previousTrack() }
            }
            Button("다음 곡") {
                if extActive { appTap.nextTrack() } else { player.nextTrack() }
            }
            Divider()
            Button("AURA 창 앞으로 가져오기") {
                NSApplication.shared.activate(ignoringOtherApps: true)
            }
            if let upd = updater.availableUpdate {
                Button("새 업데이트 확인 (v\(upd.version))…") {
                    NSApplication.shared.activate(ignoringOtherApps: true)
                    updater.showUpdateSheet = true
                }
            } else {
                Button("업데이트 확인…") {
                    NSApplication.shared.activate(ignoringOtherApps: true)
                    updater.checkForUpdates(manual: true)
                }
            }
            Button("AURA 종료") {
                NSApplication.shared.terminate(nil)
            }
        }
    }

    private func wireServices() {
        guard !didWireServices else { return }
        didWireServices = true

        let targetPlayer = player
        let targetLibrary = library
        let targetLyrics = lyrics
        // let targetDrive = drive
        let targetRemote = remote
        let targetNav = nav
        let targetTap = appTap

        // Handle Spacebar play/pause cleanly without stealing space from text fields or search bars
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak targetPlayer, weak targetTap] event in
            guard event.keyCode == 49,
                  event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                  !(NSApp.keyWindow?.firstResponder is NSText) else {
                return event
            }
            if targetTap?.isExternalControlActive == true {
                targetTap?.togglePlayPause()
            } else {
                targetPlayer?.togglePlayPause()
            }
            return nil
        }

        // Handle hardware Mouse Back (button 3) & Forward (button 4) buttons + macOS navigation swipe
        NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .otherMouseUp, .swipe]) { [weak targetNav] event in
            guard let targetNav else { return event }
            if event.type == .otherMouseDown {
                if event.buttonNumber == 3 {
                    if targetNav.goBack() { return nil }
                } else if event.buttonNumber == 4 {
                    if targetNav.goForward() { return nil }
                }
            } else if event.type == .otherMouseUp {
                if event.buttonNumber == 3 || event.buttonNumber == 4 {
                    return nil
                }
            } else if event.type == .swipe {
                if event.deltaX > 0 {
                    if targetNav.goBack() { return nil }
                } else if event.deltaX < 0 {
                    if targetNav.goForward() { return nil }
                }
            }
            return event
        }

        targetNav.rootFoldersProvider = { [weak targetLibrary] in
            targetLibrary?.folders ?? []
        }
        targetPlayer.library = targetLibrary
        // Google Drive 기능 보류 (임시 주석 처리)
        // targetPlayer.drive = targetDrive
        targetPlayer.onTrackChanged = { [weak targetLyrics, weak targetLibrary] track in
            targetLyrics?.load(for: track, allowOnline: targetLibrary?.config.lrclibEnabled ?? false)
        }
        // targetLibrary.updateDriveTracks(targetDrive.driveTracks)
        // targetDrive.onTracksUpdated = { [weak targetLibrary] tracks in
        //     targetLibrary?.updateDriveTracks(tracks)
        // }
        targetLibrary.onConfigChanged = { [weak targetPlayer, weak targetTap] cfg in
            targetPlayer?.applyConfig(cfg)
            targetTap?.applyConfig(cfg, volume: targetPlayer?.volume)
        }
        targetPlayer.onVolumeChanged = { [weak targetTap] vol in
            targetTap?.updateVolume(vol)
        }
        targetPlayer.onPlaybackStarted = { [weak targetTap] in
            if targetTap?.isRunning == true || targetTap?.isExternalControlActive == true {
                targetTap?.disconnectAll()
            }
            targetTap?.pauseExternalMusicAppsIfPlaying()
        }
        targetTap.onTapStarted = { [weak targetPlayer] in
            if targetPlayer?.isPlaying == true {
                targetPlayer?.pause()
            }
        }
        targetTap.onExternalTrackChanged = { [weak targetLyrics, weak targetLibrary] track in
            targetLyrics?.load(for: track, allowOnline: targetLibrary?.config.lrclibEnabled ?? false)
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak targetTap, weak targetPlayer, weak targetLibrary] _ in
            targetPlayer?.flushListeningLog()
            targetLibrary?.flushPendingSaves()
            targetTap?.stop(silent: true)
        }
        targetTap.applyConfig(targetLibrary.config, volume: targetPlayer.volume)
        targetRemote.statusProvider = { [weak targetPlayer, weak targetTap, weak targetLibrary] in
            guard let p = targetPlayer else { return [:] }
            if let tap = targetTap, !tap.isExternalControlActive, !p.isPlaying, p.currentTrack == nil {
                _ = tap.autoLinkRunningMusicAppIfNeeded()
            }
            if let tap = targetTap, tap.isExternalControlActive {
                let np = tap.nowPlaying
                let rep: String = {
                    switch np?.repeatMode ?? .off {
                    case .off: return "off"
                    case .all: return "all"
                    case .one: return "one"
                    }
                }()
                return [
                    "title": np?.title ?? "\(tap.externalAppName) 재생 대기 중",
                    "artist": np?.artist ?? tap.externalAppName,
                    "album": np?.album ?? "",
                    "playing": np?.isPlaying == true,
                    "position": Int64(max(0, tap.clock.currentTime) * 1000.0),
                    "duration": Int64(max(0, tap.clock.duration) * 1000.0),
                    "shuffle": np?.shuffle == true,
                    "repeat": rep,
                    "volume": p.volume,
                    "source": tap.externalAppName,
                    "badge": tap.externalCompactBadge,
                    "hasArt": tap.externalArtwork != nil,
                    "artKey": np?.trackSignature ?? "",
                    "error": tap.errorMessage
                ]
            }
            let track = p.currentTrack
            let hasLocalArt = track.flatMap { targetLibrary?.artwork(for: $0) } != nil
            let rep: String = {
                switch p.repeatMode {
                case .off: return "off"
                case .all: return "all"
                case .one: return "one"
                }
            }()
            return [
                "title": track?.title ?? "재생할 곡을 선택해 주세요.",
                "artist": track?.artist ?? "",
                "album": track?.album ?? "",
                "playing": p.isPlaying,
                "position": Int64(max(0, p.currentTime) * 1000.0),
                "duration": Int64(max(0, p.duration) * 1000.0),
                "shuffle": p.shuffle,
                "repeat": rep,
                "volume": p.volume,
                "source": "AURA",
                "badge": p.signalInfo?.compactBadge ?? "AURA macOS",
                "hasArt": hasLocalArt,
                "artKey": track?.path ?? "",
                "error": p.errorMessage
            ]
        }
        targetRemote.artworkProvider = { [weak targetPlayer, weak targetTap, weak targetLibrary] in
            let image: NSImage?
            if let tap = targetTap, tap.isExternalControlActive {
                image = tap.externalArtwork
            } else if let track = targetPlayer?.currentTrack {
                image = targetLibrary?.artwork(for: track)
            } else {
                image = nil
            }
            guard let image,
                  let tiff = image.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff),
                  let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82]) else {
                return nil
            }
            return (jpeg, "image/jpeg")
        }
        targetRemote.commandHandler = { [weak targetPlayer, weak targetTap] cmd in
            guard let p = targetPlayer else { return }
            if cmd.hasPrefix("volume:"), let pct = Double(cmd.dropFirst(7)) {
                p.volume = max(0.0, min(1.0, pct / 100.0))
                return
            }
            if let tap = targetTap, !tap.isExternalControlActive, !p.isPlaying, p.currentTrack == nil {
                _ = tap.autoLinkRunningMusicAppIfNeeded()
            }
            if let tap = targetTap, tap.isExternalControlActive {
                if cmd.hasPrefix("seek:"), let ms = Double(cmd.dropFirst(5)) {
                    tap.seek(to: ms / 1000.0)
                    return
                }
                switch cmd {
                case "play": tap.playExternal()
                case "pause": tap.pauseExternal()
                case "toggle": tap.togglePlayPause()
                case "next": tap.nextTrack()
                case "previous": tap.previousTrack()
                case "shuffle": tap.toggleShuffle()
                case "repeat": tap.cycleRepeat()
                default: break
                }
                return
            }
            if cmd.hasPrefix("seek:"), let ms = Double(cmd.dropFirst(5)) {
                p.seek(to: ms / 1000.0)
                return
            }
            switch cmd {
            case "play": p.resume()
            case "pause": p.pause()
            case "toggle": p.togglePlayPause()
            case "next": p.nextTrack()
            case "previous": p.previousTrack()
            case "shuffle": p.shuffle.toggle()
            case "repeat": p.cycleRepeat()
            default: break
            }
        }
        targetPlayer.applyConfig(targetLibrary.config)
        updater.startAutomaticChecks()
    }

    private var preferredScheme: ColorScheme? {
        switch library.config.appearance {
        case .system: return nil
        case .dark: return .dark
        case .light: return .light
        }
    }
}

// MARK: - Persistent Main Window Size & Position (survives full quit & relaunch)

private struct AuraWindowFramePersistence: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowObserverView {
        WindowObserverView()
    }

    func updateNSView(_ nsView: WindowObserverView, context: Context) {}

    final class WindowObserverView: NSView {
        private static let frameKey = "aura.window.mainFrame"
        private weak var observedWindow: NSWindow?
        private var observers: [NSObjectProtocol] = []
        private var didRestore = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let win = window, win !== observedWindow else { return }
            tearDown()
            observedWindow = win
            restoreFrameIfNeeded(on: win)
            installObservers(for: win)
        }

        deinit {
            if let win = observedWindow { saveFrame(of: win) }
            tearDown()
        }

        private func tearDown() {
            for obs in observers { NotificationCenter.default.removeObserver(obs) }
            observers.removeAll()
        }

        private func restoreFrameIfNeeded(on win: NSWindow) {
            guard !didRestore else { return }
            didRestore = true

            if let saved = UserDefaults.standard.string(forKey: Self.frameKey) {
                let rect = NSRectFromString(saved)
                if rect.width >= 980 && rect.height >= 640 {
                    let clamped = Self.clampedToVisibleScreens(rect)
                    DispatchQueue.main.async {
                        win.setFrame(clamped, display: true)
                    }
                    return
                }
            }

            // Generous default window size centered on the active screen
            let screenFrame = (win.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1680, height: 1050)
            let w = max(980, min(1360, floor(screenFrame.width * 0.86)))
            let h = max(640, min(860, floor(screenFrame.height * 0.86)))
            let x = floor(screenFrame.midX - w / 2)
            let y = floor(screenFrame.midY - h / 2)
            let defaultRect = NSRect(x: x, y: y, width: w, height: h)
            DispatchQueue.main.async {
                win.setFrame(defaultRect, display: true)
            }
        }

        private func installObservers(for win: NSWindow) {
            let nc = NotificationCenter.default
            let names: [Notification.Name] = [
                NSWindow.didResizeNotification,
                NSWindow.didMoveNotification,
                NSWindow.willCloseNotification
            ]
            for name in names {
                let obs = nc.addObserver(forName: name, object: win, queue: .main) { [weak self, weak win] _ in
                    guard let self, let win else { return }
                    self.saveFrame(of: win)
                }
                observers.append(obs)
            }
            let termObs = nc.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self, weak win] _ in
                guard let self, let win else { return }
                self.saveFrame(of: win)
            }
            observers.append(termObs)
        }

        private func saveFrame(of win: NSWindow) {
            guard !win.styleMask.contains(.fullScreen), !win.isMiniaturized else { return }
            let frame = win.frame
            guard frame.width >= 980 && frame.height >= 640 else { return }
            UserDefaults.standard.set(NSStringFromRect(frame), forKey: Self.frameKey)
        }

        private static func clampedToVisibleScreens(_ rect: NSRect) -> NSRect {
            let screens = NSScreen.screens
            guard !screens.isEmpty else { return rect }
            // Keep exact frame if it overlaps any connected monitor's visible area
            if screens.contains(where: { $0.visibleFrame.intersects(rect) }) {
                return rect
            }
            // If an external display was disconnected, bring the window cleanly onto the main screen keeping its size
            let target = (NSScreen.main ?? screens[0]).visibleFrame
            let w = min(rect.width, target.width)
            let h = min(rect.height, target.height)
            let x = floor(target.midX - w / 2)
            let y = floor(target.midY - h / 2)
            return NSRect(x: x, y: y, width: w, height: h)
        }
    }
}
