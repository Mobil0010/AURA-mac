import SwiftUI
import AppKit

// MARK: - Google Drive & Offline Vault View (기능 보류 - 임시 주석 처리)
/*
struct GoogleDriveView: View {
    @EnvironmentObject var drive: DriveManager
    @EnvironmentObject var library: LibraryManager
    @EnvironmentObject var player: AudioPlayer
    @Environment(\.colorScheme) var scheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Google Drive · 오프라인 보관")
                    .auraFont(.largeTitle, weight: .bold)

                // Account & OAuth2 card
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Image(systemName: drive.isConnected ? "checkmark.icloud.fill" : "icloud")
                            .foregroundColor(drive.isConnected ? AuraPalette.mint(scheme) : .secondary)
                        Text(drive.isConnected ? "연결됨 · \(drive.accountEmail.isEmpty ? "Google 계정" : drive.accountEmail)" : "Google 계정 미연결")
                            .auraFont(.headline)
                        Spacer()
                        if drive.isConnected {
                            Button("연결 해제") { drive.disconnect() }
                                .foregroundColor(AuraPalette.danger(scheme))
                        }
                    }

                    Text("Google Drive 읽기 전용(drive.readonly) 권한으로 음악을 스트리밍하거나 오프라인 보관합니다. 액세스 토큰은 메모리에만 유지하고 로그인 갱신 토큰과 클라이언트 시크릿은 macOS 키체인에 저장합니다.")
                        .auraFont(.caption)
                        .foregroundColor(.secondary)

                    if !drive.isConnected {
                        TextField("Google Cloud 데스크톱 OAuth 클라이언트 ID", text: $drive.clientId)
                            .textFieldStyle(.roundedBorder)
                        SecureField("클라이언트 시크릿 (Google 데스크톱 클라이언트 요구 시)", text: $drive.clientSecret)
                            .textFieldStyle(.roundedBorder)
                        Button {
                            drive.connectWithBrowser()
                        } label: {
                            Label("브라우저로 Google 계정 연결", systemImage: "safari")
                        }
                        .auraGlassProminentButton()
                        .disabled(drive.isBusy)
                    }

                    if !drive.statusMessage.isEmpty {
                        Text(drive.statusMessage)
                            .auraFont(.caption)
                            .foregroundColor(AuraPalette.accent(scheme))
                    }
                }
                .padding(16)
                .auraContentCard(cornerRadius: 18)

                // Drive Folder Selection
                if drive.isConnected {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Drive 음악 폴더 선택 (\(drive.selectedFolders.count)개 선택)")
                                .auraFont(.headline)
                            Spacer()
                            Button("폴더 새로고침") { drive.loadRootFolders() }
                                .disabled(drive.isBusy)
                            Button("선택 폴더 검색") { drive.scanSelectedFolders() }
                                .auraGlassProminentButton()
                                .disabled(drive.isBusy || drive.selectedFolders.isEmpty)
                        }

                        if drive.availableFolders.isEmpty {
                            Text("폴더를 불러오려면 '폴더 새로고침'을 눌러 주세요.")
                                .auraFont(.caption)
                                .foregroundColor(.secondary)
                        } else {
                            ForEach(drive.availableFolders) { folder in
                                let selected = drive.selectedFolders.contains(where: { $0.id == folder.id })
                                Button {
                                    drive.toggleFolderSelection(folder)
                                } label: {
                                    HStack {
                                        Image(systemName: selected ? "checkmark.square.fill" : "square")
                                            .foregroundColor(selected ? AuraPalette.accent(scheme) : .secondary)
                                        Text(folder.name)
                                        Spacer()
                                    }
                                    .padding(.vertical, 4)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(16)
                    .background(AuraPalette.surface(scheme))
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                }

                // Offline Vault Settings & Management
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("오프라인 보관함")
                            .auraFont(.headline)
                        Spacer()
                        Text("사용 중: \(ByteCountFormatter.string(fromByteCount: drive.offlineUsedBytes, countStyle: .file)) / \(library.config.offlineQuotaMB) MB")
                            .auraFont(.caption, monospacedDigit: true)
                            .foregroundColor(.secondary)
                    }
                    Text("오프라인 사본을 삭제해도 Google Drive 원본 파일은 삭제하지 않습니다.")
                        .auraFont(.caption)
                        .foregroundColor(.secondary)

                    HStack {
                        Text("보관 용량 한도").frame(width: 110, alignment: .leading)
                        Picker("", selection: $library.config.offlineQuotaMB) {
                            Text("512 MB").tag(512)
                            Text("1 GB").tag(1024)
                            Text("2 GB").tag(2048)
                            Text("5 GB").tag(5120)
                            Text("10 GB").tag(10240)
                        }
                        .frame(width: 140)
                        Spacer()
                        Toggle("한도 초과 시 오래된 사본 자동 정리", isOn: $library.config.offlineAutoClean)
                    }

                    HStack {
                        if !drive.driveTracks.isEmpty {
                            Button("Drive 검색곡 전체 오프라인 보관") {
                                drive.downloadOffline(
                                    tracks: drive.driveTracks,
                                    quotaMB: library.config.offlineQuotaMB,
                                    autoClean: library.config.offlineAutoClean
                                )
                            }
                            .disabled(drive.isDownloadingOffline)
                        }
                        if drive.isDownloadingOffline {
                            Button("다운로드 취소") { drive.cancelOfflineDownloads() }
                        }
                        Spacer()
                        if !drive.offlinePaths.isEmpty {
                            Button("오프라인 사본 모두 지우기", role: .destructive) {
                                drive.clearAllOfflineCopies()
                            }
                        }
                    }

                    if !drive.downloadProgress.isEmpty {
                        Text(drive.downloadProgress)
                            .auraFont(.caption)
                            .foregroundColor(AuraPalette.mint(scheme))
                    }
                }
                .padding(16)
                .auraContentCard(cornerRadius: 18)
            }
            .padding(24)
        }
        .auraSoftScrollEdges()
    }
}
*/

// MARK: - Wi-Fi Browser Remote & UPnP/DLNA Cast View

struct NetworkCastRemoteView: View {
    @EnvironmentObject var remote: RemoteControlServer
    @EnvironmentObject var dlna: DlnaManager
    @EnvironmentObject var player: AudioPlayer
    @EnvironmentObject var library: LibraryManager
    @Environment(\.colorScheme) var scheme

    @State private var copiedToast = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("캐스트(DLNA) · Wi-Fi 리모컨")
                    .auraFont(.largeTitle, weight: .bold)

                // Wi-Fi Browser Remote Control
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("같은 Wi-Fi 브라우저 리모컨")
                                .auraFont(.headline)
                            Text("같은 네트워크의 스마트폰·PC 브라우저에서 재생, 일시정지, 곡 이동, 탐색을 제어합니다.")
                                .auraFont(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button(remote.isRunning ? "리모컨 끄기" : "리모컨 켜기") {
                            if remote.isRunning { remote.stop() } else { remote.start() }
                        }
                        .auraGlassProminentButton()
                    }

                    if remote.isRunning {
                        HStack(alignment: .top, spacing: 18) {
                            if let qr = LanNetwork.qrImage(for: remote.remoteLink, size: 150) {
                                Image(nsImage: qr)
                                    .interpolation(.none)
                                    .resizable()
                                    .frame(width: 150, height: 150)
                                    .padding(8)
                                    .background(Color.white)
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                            }
                            VStack(alignment: .leading, spacing: 8) {
                                Text("접속 주소 (세션 인증 토큰 포함)")
                                    .auraFont(.caption)
                                    .foregroundColor(.secondary)
                                Text(remote.remoteLink)
                                    .auraFont(.callout, design: .monospaced)
                                    .textSelection(.enabled)
                                HStack {
                                    Button("주소 복사") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(remote.remoteLink, forType: .string)
                                        copiedToast = "리모컨 주소를 클립보드에 복사했습니다."
                                    }
                                    Button("브라우저로 열기") {
                                        if let url = URL(string: remote.remoteLink) {
                                            NSWorkspace.shared.open(url)
                                        }
                                    }
                                }
                                Text("인증 토큰은 URL 프래그먼트(#)에만 유지되며, 신뢰하는 같은 Wi-Fi에서만 사용해 주세요.")
                                    .auraFont(.caption2)
                                    .foregroundColor(.secondary)
                                if !copiedToast.isEmpty {
                                    Text(copiedToast).auraFont(.caption).foregroundColor(AuraPalette.mint(scheme))
                                }
                            }
                        }
                    }
                }
                .padding(16)
                .auraContentCard(cornerRadius: 18)

                // UPnP / DLNA MediaRenderer Cast
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("UPnP / DLNA 네트워크 재생")
                                .auraFont(.headline)
                            Text("같은 LAN의 DLNA 스피커·네트워크 플레이어·TV로 음원을 전송합니다. EQ/SoX가 켜져 있으면 반영된 WAV로 렌더링해 전송합니다.")
                                .auraFont(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button {
                            dlna.discover()
                        } label: {
                            Label(dlna.isSearching ? "검색 중…" : "기기 검색", systemImage: "dot.radiowaves.left.and.right")
                        }
                        .disabled(dlna.isSearching)
                    }

                    if !dlna.statusMessage.isEmpty {
                        Text(dlna.statusMessage)
                            .auraFont(.caption)
                            .foregroundColor(AuraPalette.accent(scheme))
                    }

                    if let active = dlna.activeDevice {
                        HStack(spacing: 10) {
                            Text("연결됨: \(active.name)").auraFont(.callout, weight: .bold)
                            Spacer()
                            Button("재생") { dlna.sendCommand("Play") }
                            Button("일시정지") { dlna.sendCommand("Pause") }
                            Button("중지") { dlna.sendCommand("Stop") }
                        }
                        .padding(10)
                        .background(AuraPalette.accent(scheme).opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }

                    if dlna.devices.isEmpty {
                        Text("검색된 DLNA 기기가 없습니다. 수신 기기와 같은 Wi-Fi에 연결되어 있는지 확인해 주세요.")
                            .auraFont(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(dlna.devices) { dev in
                            HStack {
                                Image(systemName: "hifispeaker.2")
                                    .foregroundColor(AuraPalette.mint(scheme))
                                VStack(alignment: .leading) {
                                    Text(dev.name).auraFont(.body, weight: .medium)
                                    Text(dev.controlURL).auraFont(.caption2).foregroundColor(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Button("현재 곡 전송") {
                                    guard let track = player.currentTrack else {
                                        dlna.statusMessage = "먼저 전송할 곡을 선택해 주세요."
                                        return
                                    }
                                    player.pause()
                                    let rg = library.resolveReplayGain(for: track, mode: library.config.replayGainMode).gainDb
                                    dlna.cast(track: track, to: dev, config: library.config, replayGainDb: rg)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
                .padding(16)
                .auraContentCard(cornerRadius: 18)
            }
            .padding(24)
        }
        .auraSoftScrollEdges()
    }
}

// MARK: - GitHub Update Available Liquid Glass Sheet

struct UpdateAvailableSheet: View {
    @EnvironmentObject var updater: UpdateManager
    @Environment(\.colorScheme) var scheme
    @Environment(\.dismiss) var dismiss

    var body: some View {
        ZStack {
            AmbientArtworkBackdrop(track: nil, intensity: 0.22)
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(AuraPalette.accent(scheme).opacity(0.18))
                            .frame(width: 56, height: 56)
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 30, weight: .semibold))
                            .foregroundColor(AuraPalette.accent(scheme))
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("새로운 AURA 업데이트가 있습니다")
                            .auraFont(.title2, weight: .bold)
                        if let rel = updater.availableUpdate {
                            HStack(spacing: 8) {
                                Text("현재 \(UpdateManager.currentVersion) → 최신 \(rel.version)")
                                    .auraFont(.callout, weight: .medium, monospacedDigit: true)
                                    .foregroundColor(AuraPalette.mint(scheme))
                                Text(rel.tagName)
                                    .auraFont(.caption, monospacedDigit: true)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .auraGlassCapsule(tint: AuraPalette.accent(scheme).opacity(0.18))
                            }
                        }
                    }
                    Spacer()
                }

                if let rel = updater.availableUpdate {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(rel.name)
                                .auraFont(.headline)
                            Spacer()
                            if let dmgName = rel.dmgAssetName {
                                let sizeText = rel.dmgSizeBytes > 0
                                    ? " (\(ByteCountFormatter.string(fromByteCount: rel.dmgSizeBytes, countStyle: .file)))"
                                    : ""
                                Text("\(dmgName)\(sizeText)")
                                    .auraFont(.caption2, monospacedDigit: true)
                                    .foregroundColor(.secondary)
                            }
                        }

                        ScrollView {
                            Text(rel.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? "GitHub 릴리스 페이지에서 상세 변경 사항을 확인해 주세요."
                                : rel.notes)
                                .auraFont(.callout)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(height: 170)
                    }
                    .padding(14)
                    .auraContentCard(cornerRadius: 16)

                    if updater.isDownloadingDmg || !updater.downloadStatus.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                if updater.isDownloadingDmg {
                                    ProgressView().controlSize(.small)
                                }
                                Text(updater.downloadStatus)
                                    .auraFont(.caption)
                                    .foregroundColor(AuraPalette.mint(scheme))
                                Spacer()
                                if updater.isDownloadingDmg {
                                    Button("취소") { updater.cancelDownload() }
                                        .auraGlassButton()
                                        .controlSize(.small)
                                } else if let dmgURL = updater.downloadedDmgURL {
                                    HStack(spacing: 6) {
                                        Button("설치 이미지 열기") {
                                            NSWorkspace.shared.open(dmgURL)
                                        }
                                        .auraGlassProminentButton()
                                        .controlSize(.small)
                                        Button("Finder에서 보기") {
                                            NSWorkspace.shared.activateFileViewerSelecting([dmgURL])
                                        }
                                        .auraGlassButton()
                                        .controlSize(.small)
                                    }
                                }
                            }
                            if updater.isDownloadingDmg {
                                ProgressView(value: updater.downloadProgress)
                                    .progressViewStyle(.linear)
                            }
                        }
                        .padding(12)
                        .auraContentCard(cornerRadius: 14)
                    }

                    HStack(spacing: 10) {
                        Button("이 버전 건너뛰기") {
                            updater.skipCurrentUpdate()
                            dismiss()
                        }
                        .auraGlassButton()

                        Button("나중에") {
                            updater.showUpdateSheet = false
                            dismiss()
                        }
                        .auraGlassButton()

                        Spacer()

                        Button("GitHub 릴리스 보기") {
                            updater.openReleasePage()
                        }
                        .auraGlassButton()

                        if rel.dmgDownloadURL != nil {
                            Button {
                                updater.downloadDmgAndOpen()
                            } label: {
                                Label(updater.isDownloadingDmg ? "다운로드 중…" : "DMG 바로 다운로드", systemImage: "arrow.down.to.line")
                            }
                            .auraGlassProminentButton()
                            .disabled(updater.isDownloadingDmg)
                        } else {
                            Button {
                                updater.openReleasePage()
                            } label: {
                                Label("업데이트 페이지 열기", systemImage: "safari")
                            }
                            .auraGlassProminentButton()
                        }
                    }
                } else {
                    Text(updater.statusMessage.isEmpty ? "현재 최신 버전(\(UpdateManager.currentVersion))을 사용 중입니다." : updater.statusMessage)
                        .foregroundColor(.secondary)
                    HStack {
                        Spacer()
                        Button("닫기") { dismiss() }
                            .auraGlassProminentButton()
                    }
                }
            }
            .padding(22)
        }
        .frame(width: 560)
    }
}

// MARK: - External App Audio Capture View (Apple Music / Spotify -> AURA 64-bit DSP)

struct AppAudioCaptureView: View {
    @EnvironmentObject var appTap: AppAudioTapEngine
    @EnvironmentObject var library: LibraryManager
    @EnvironmentObject var nav: AppNavigationHistory
    @Environment(\.colorScheme) var scheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("외부 앱 오디오 (DSP 패스스루)")
                            .auraFont(.largeTitle, weight: .bold)
                        Text("Apple Music·Spotify 등 외부 앱에서 재생되는 소리를 별도 드라이버 없이 실시간 캡처해 AURA의 64-bit EQ와 음향 효과를 거쳐 출력합니다.")
                            .auraFont(.callout)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button {
                        appTap.refreshApps()
                    } label: {
                        Label("앱 목록 새로고침", systemImage: "arrow.clockwise")
                    }
                    .auraGlassButton()
                }

                // Active Live Session Hero Card (DSP Tap or Metadata/Control Sync)
                if let active = appTap.activeApp ?? appTap.linkedControlApp, (appTap.isRunning || appTap.isExternalControlActive) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 14) {
                            if appTap.isExternalControlActive {
                                ExternalArtworkView(image: appTap.externalArtwork, bundleID: active.bundleID, size: 54, cornerRadius: 12)
                            } else {
                                appIconView(for: active, size: 48)
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 8) {
                                    Text(active.name)
                                        .auraFont(.title3, weight: .bold)
                                    let liveColor = appTap.isRunning ? AuraPalette.mint(scheme) : AuraPalette.accent(scheme)
                                    Text(appTap.isRunning ? "LIVE DSP" : "제어 연동")
                                        .auraFont(.caption2, weight: .bold)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 2)
                                        .background(AuraPalette.badgeBg(liveColor, scheme: scheme), in: Capsule())
                                        .foregroundColor(liveColor)
                                }
                                Text(appTap.isRunning
                                     ? "\(active.name) → AURA 64-bit DSP (\(SignalInfo.formatRate(appTap.activeSampleRate))) → \(appTap.outputDeviceName)"
                                     : "\(active.name) 메타데이터 · 앨범아트 · 재생/탐색/셔플/반복 · 실시간 가사 연동 중")
                                    .auraFont(.caption, monospacedDigit: true)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            if appTap.isExternalControlActive {
                                Button {
                                    nav.showExpandedPlayer = true
                                } label: {
                                    Label("가사 · 전체 플레이어", systemImage: "quote.bubble")
                                }
                                .auraGlassButton()
                            }
                            Button {
                                appTap.disconnectAll()
                            } label: {
                                Label(appTap.isRunning ? "캡처 중지" : "연동 해제", systemImage: "stop.fill")
                            }
                            .auraGlassButton()
                        }

                        if let np = appTap.nowPlaying {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(np.title)
                                            .auraFont(.headline)
                                            .lineLimit(1)
                                        Text([np.artist, np.album].filter { !$0.isEmpty }.joined(separator: " · "))
                                            .auraFont(.callout)
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                        if !np.detailSubtitle.isEmpty {
                                            Text(np.detailSubtitle)
                                                .auraFont(.caption2, monospacedDigit: true)
                                                .foregroundColor(.secondary.opacity(0.85))
                                        }
                                    }
                                    Spacer()
                                    HStack(spacing: 6) {
                                        Button { appTap.toggleShuffle() } label: {
                                            Image(systemName: "shuffle")
                                                .foregroundColor(np.shuffle ? AuraPalette.accent(scheme) : .secondary)
                                        }
                                        .auraGlassButton()
                                        .controlSize(.small)
                                        .help("셔플")

                                        Button { appTap.previousTrack() } label: {
                                            Image(systemName: "backward.fill")
                                        }
                                        .auraGlassButton()
                                        .controlSize(.small)

                                        Button { appTap.togglePlayPause() } label: {
                                            Image(systemName: np.isPlaying ? "pause.fill" : "play.fill")
                                        }
                                        .auraGlassProminentButton()
                                        .controlSize(.small)

                                        Button { appTap.nextTrack() } label: {
                                            Image(systemName: "forward.fill")
                                        }
                                        .auraGlassButton()
                                        .controlSize(.small)

                                        Button { appTap.cycleRepeat() } label: {
                                            Image(systemName: np.repeatMode == .one ? "repeat.1" : "repeat")
                                                .foregroundColor(np.repeatMode == .off ? .secondary : AuraPalette.accent(scheme))
                                        }
                                        .auraGlassButton()
                                        .controlSize(.small)
                                        .help("반복")
                                    }
                                }

                                PlaybackSeekBar(clock: appTap.clock) { target in
                                    appTap.seek(to: target)
                                }
                            }
                            .padding(12)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }

                        if appTap.isRunning {
                            AppTapPeakMeterRow(meter: appTap.meter)
                        }
                    }
                    .padding(18)
                    .auraContentCard(cornerRadius: 20)
                }

                if !appTap.errorMessage.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(AuraPalette.danger(scheme))
                            Text(appTap.errorMessage)
                                .auraFont(.callout)
                        }
                        HStack(spacing: 8) {
                            Button("시스템 오디오 녹음 권한 설정 열기") {
                                appTap.openSystemAudioCaptureSettings()
                            }
                            .auraGlassProminentButton()
                            .controlSize(.small)

                            Button("자동화 권한 설정 열기") {
                                appTap.openAutomationSettings()
                            }
                            .auraGlassButton()
                            .controlSize(.small)

                            Button("닫기") { appTap.errorMessage = "" }
                                .auraGlassButton()
                                .controlSize(.small)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .auraContentCard(cornerRadius: 16)
                } else if !appTap.statusMessage.isEmpty && !appTap.isRunning {
                    Text(appTap.statusMessage)
                        .auraFont(.caption)
                        .foregroundColor(AuraPalette.accent(scheme))
                }

                // Quick Preset Music Apps: Apple Music & Spotify
                VStack(alignment: .leading, spacing: 12) {
                    Text("스트리밍 음악 앱 빠른 연결")
                        .auraFont(.headline)

                    let presets = appTap.availableApps.filter(\.isPresetMusicApp)
                    HStack(spacing: 14) {
                        ForEach(presets) { app in
                            let isCurrentDsp = appTap.isRunning && appTap.activeApp?.id == app.id
                            let isCurrentCtrl = !isCurrentDsp && appTap.linkedControlApp?.id == app.id
                            VStack(alignment: .leading, spacing: 12) {
                                HStack(spacing: 12) {
                                    appIconView(for: app, size: 42)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(app.name)
                                            .auraFont(.headline)
                                        if isCurrentDsp {
                                            Text("AURA DSP + 제어 연결됨")
                                                .auraFont(.caption)
                                                .foregroundColor(AuraPalette.mint(scheme))
                                        } else if isCurrentCtrl {
                                            Text("메타데이터 · 제어 연동됨")
                                                .auraFont(.caption)
                                                .foregroundColor(AuraPalette.accent(scheme))
                                        } else if app.isPlayingAudio {
                                            Text("현재 오디오 출력 중")
                                                .auraFont(.caption)
                                                .foregroundColor(AuraPalette.mint(scheme))
                                        } else if app.isRunning {
                                            Text("실행 중 · 연결 가능")
                                                .auraFont(.caption)
                                                .foregroundColor(.secondary)
                                        } else {
                                            Text("실행 중이 아님")
                                                .auraFont(.caption)
                                                .foregroundColor(.secondary)
                                        }
                                    }
                                    Spacer()
                                }

                                HStack(spacing: 8) {
                                    if isCurrentDsp {
                                        Button("중지") { appTap.disconnectAll() }
                                            .auraGlassButton()
                                    } else if isCurrentCtrl {
                                        Button {
                                            appTap.start(app: app)
                                        } label: {
                                            Label("DSP도 연결", systemImage: "waveform")
                                        }
                                        .auraGlassProminentButton()

                                        Button("연동 해제") { appTap.disconnectControlOnly() }
                                            .auraGlassButton()
                                    } else if app.isRunning {
                                        Button {
                                            appTap.start(app: app)
                                        } label: {
                                            Label("DSP + 제어 연결", systemImage: "waveform")
                                        }
                                        .auraGlassProminentButton()

                                        Button {
                                            appTap.connectControlOnly(app: app)
                                        } label: {
                                            Label("제어만 연동", systemImage: "play.circle")
                                        }
                                        .auraGlassButton()
                                    } else {
                                        Button {
                                            appTap.launchApp(bundleID: app.bundleID)
                                        } label: {
                                            Label("\(app.name) 열기", systemImage: "arrow.up.forward.app")
                                        }
                                        .auraGlassButton()
                                    }
                                    Spacer()
                                }
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .auraContentCard(cornerRadius: 18)
                        }
                    }
                }

                // Active DSP Pipeline Summary & Shortcuts
                VStack(alignment: .leading, spacing: 12) {
                    Text("적용 중인 AURA 64-bit 음향 설정")
                        .auraFont(.headline)

                    HStack(spacing: 10) {
                        dspChip(
                            title: "이퀄라이저",
                            value: library.config.eqEnabled
                                ? (library.config.eqMode == .parametric ? "파라메트릭 ON" : "7밴드 ON")
                                : "꺼짐",
                            active: library.config.eqEnabled
                        ) { nav.selectSection(.equalizer) }

                        dspChip(
                            title: "음향 효과",
                            value: (library.config.dynamicBass > 0 || library.config.crossfeed > 0 || library.config.limiter)
                                ? "적용 중"
                                : "기본값",
                            active: library.config.dynamicBass > 0 || library.config.crossfeed > 0 || library.config.limiter
                        ) { nav.selectSection(.effects) }

                        dspChip(
                            title: "출력 장치",
                            value: library.config.preferredDeviceUID.isEmpty ? "시스템 기본" : "지정 장치",
                            active: true
                        ) { nav.selectSection(.output) }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("외부 앱 출력 샘플레이트")
                                .auraFont(.callout, weight: .medium)
                            Spacer()
                            if appTap.isRunning && appTap.activeSampleRate > 0 {
                                Text("현재 출력 \(SignalInfo.formatRate(appTap.activeSampleRate))")
                                    .auraFont(.caption, weight: .semibold, monospacedDigit: true)
                                    .foregroundColor(AuraPalette.mint(scheme))
                            } else {
                                Text(AppAudioTapEngine.sampleRateLabel(appTap.preferredSampleRate))
                                    .auraFont(.caption, weight: .semibold, monospacedDigit: true)
                                    .foregroundColor(AuraPalette.accent(scheme))
                            }
                        }

                        let rateOptions = [0] + appTap.supportedOutputSampleRates
                        let effectiveSelection = rateOptions.contains(appTap.preferredSampleRate) ? appTap.preferredSampleRate : 0
                        Picker("외부 앱 출력 샘플레이트", selection: Binding(
                            get: { effectiveSelection },
                            set: { appTap.selectSampleRate($0) }
                        )) {
                            ForEach(rateOptions, id: \.self) { rate in
                                Text(AppAudioTapEngine.sampleRateLabel(rate)).tag(rate)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

                        Text("선택한 샘플레이트로 출력 하드웨어를 전환합니다. Spotify 원음은 44.1 kHz, 영상·일반 앱은 48 kHz, 고해상도는 96 kHz 이상을 권장합니다.")
                            .auraFont(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 4)

                    Toggle("원본 앱의 직접 출력 자동 음소거 (이중 소리 방지)", isOn: $appTap.muteSourceApp)
                        .onChange(of: appTap.muteSourceApp) { _, _ in
                            if appTap.isRunning, let active = appTap.activeApp {
                                appTap.start(app: active)
                            }
                        }

                    HStack {
                        Text("macOS 14.2+ 공식 CoreAudio Process Tap을 사용하므로 BlackHole 같은 별도 드라이버를 설치하지 않아도 됩니다. 처음 연결 시 '시스템 오디오 녹음' 권한을 허용해 주세요.")
                            .auraFont(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                        Button("권한 설정 열기") {
                            appTap.openSystemAudioCaptureSettings()
                        }
                        .auraGlassButton()
                        .controlSize(.small)
                    }
                }
                .padding(16)
                .auraContentCard(cornerRadius: 18)

                // Other Running Audio Apps
                let otherApps = appTap.availableApps.filter { !$0.isPresetMusicApp }
                VStack(alignment: .leading, spacing: 10) {
                    Text("기타 실행 중인 앱 (\(otherApps.count))")
                        .auraFont(.headline)

                    if otherApps.isEmpty {
                        Text("오디오를 출력 중인 다른 앱이 감지되지 않았습니다. 브라우저나 플레이어에서 재생을 시작한 뒤 새로고침을 눌러 주세요.")
                            .auraFont(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        LazyVStack(spacing: 4) {
                            ForEach(otherApps) { app in
                                let isCurrent = appTap.isRunning && appTap.activeApp?.id == app.id
                                HStack(spacing: 12) {
                                    appIconView(for: app, size: 32)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(app.name)
                                            .auraFont(.body, weight: .medium)
                                            .lineLimit(1)
                                        Text(app.isPlayingAudio ? "오디오 출력 중" : app.bundleID)
                                            .auraFont(.caption)
                                            .foregroundColor(app.isPlayingAudio ? AuraPalette.mint(scheme) : .secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    if isCurrent {
                                        Button("중지") { appTap.stop() }
                                            .auraGlassButton()
                                            .controlSize(.small)
                                    } else {
                                        Button("DSP 연결") { appTap.start(app: app) }
                                            .auraGlassProminentButton()
                                            .controlSize(.small)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                            }
                        }
                    }
                }
                .padding(16)
                .auraContentCard(cornerRadius: 18)
            }
            .padding(24)
        }
        .auraSoftScrollEdges()
        .onAppear {
            appTap.refreshOutputDeviceRates()
            appTap.refreshApps()
        }
    }

    @ViewBuilder
    private func appIconView(for app: TappableAudioApp, size: CGFloat) -> some View {
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: appURL.path))
                .resizable()
                .frame(width: size, height: size)
        } else if let pid = app.pids.first, let icon = NSRunningApplication(processIdentifier: pid)?.icon {
            Image(nsImage: icon)
                .resizable()
                .frame(width: size, height: size)
        } else {
            Image(systemName: app.isAppleMusic ? "music.note" : "waveform.circle.fill")
                .font(.system(size: size * 0.6))
                .foregroundColor(AuraPalette.accent(scheme))
                .frame(width: size, height: size)
                .background(AuraPalette.accent(scheme).opacity(0.15), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private func dspChip(title: String, value: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .auraFont(.caption2)
                    .foregroundColor(.secondary)
                Text(value)
                    .auraFont(.callout, weight: .semibold)
                    .foregroundColor(active ? AuraPalette.accent(scheme) : .secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

private struct AppTapPeakMeterRow: View {
    @ObservedObject var meter: PlaybackMeter
    @Environment(\.colorScheme) var scheme

    var body: some View {
        let normalized = max(0.0, min(1.0, (meter.peakDb + 60.0) / 60.0))
        HStack(spacing: 10) {
            Text("실시간 레벨")
                .auraFont(.caption2)
                .foregroundColor(.secondary)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.10))
                    Capsule()
                        .fill(meter.isClipping ? AuraPalette.danger(scheme) : AuraPalette.mint(scheme))
                        .frame(width: max(4, geo.size.width * normalized))
                }
            }
            .frame(height: 7)
            Text(String(format: "%.1f dBFS", meter.peakDb))
                .auraFont(.caption2, monospacedDigit: true)
                .foregroundColor(meter.isClipping ? AuraPalette.danger(scheme) : .secondary)
                .frame(width: 68, alignment: .trailing)
        }
    }
}
