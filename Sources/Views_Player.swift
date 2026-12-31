import SwiftUI

// MARK: - Floating Liquid Glass Bottom Player Dock

struct BottomPlayerBar: View {
    @EnvironmentObject var player: AudioPlayer
    @EnvironmentObject var library: LibraryManager
    @EnvironmentObject var lyrics: LyricsStore
    @EnvironmentObject var appTap: AppAudioTapEngine
    @EnvironmentObject var nav: AppNavigationHistory
    @Environment(\.colorScheme) var scheme
    @Environment(\.auraFontScale) var fontScale

    @Binding var showExpandedPlayer: Bool
    @State private var showSignalPath = false
    @State private var showTools = false

    private var isExternal: Bool { appTap.isExternalControlActive }
    private var effectivePlaying: Bool { isExternal ? (appTap.nowPlaying?.isPlaying == true) : player.isPlaying }
    private var effectiveShuffle: Bool { isExternal ? (appTap.nowPlaying?.shuffle == true) : player.shuffle }
    private var effectiveRepeat: RepeatMode { isExternal ? (appTap.nowPlaying?.repeatMode ?? .off) : player.repeatMode }

    var body: some View {
        HStack(spacing: 14) {
            // Left: Artwork + Track Meta + Signal Badge
            HStack(spacing: 10) {
                Group {
                    if isExternal {
                        ExternalArtworkView(image: appTap.externalArtwork, bundleID: appTap.controllableApp?.bundleID ?? "", size: 48, cornerRadius: 10)
                    } else {
                        ArtworkView(track: player.currentTrack, size: 48, cornerRadius: 10)
                    }
                }
                .shadow(color: .black.opacity(0.22), radius: 5, y: 2)
                .onTapGesture { showExpandedPlayer.toggle() }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(isExternal
                             ? (appTap.nowPlaying?.title ?? "\(appTap.externalAppName) 재생 대기 중")
                             : (player.currentTrack?.title ?? "재생할 곡을 선택해 주세요"))
                            .font(.system(size: 13 * fontScale, weight: .semibold))
                            .lineLimit(1)
                        if !isExternal, let track = player.currentTrack {
                            Button {
                                library.toggleFavorite(track)
                            } label: {
                                Image(systemName: library.isFavorite(track) ? "heart.fill" : "heart")
                                    .font(.system(size: 11.5 * fontScale))
                                    .foregroundColor(library.isFavorite(track) ? AuraPalette.danger(scheme) : .secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Text(isExternal
                         ? (appTap.nowPlaying?.artist.isEmpty == false ? appTap.nowPlaying!.artist : appTap.externalAppName)
                         : (player.currentTrack?.artist ?? "AURA Audio Player"))
                        .font(.system(size: 11.5 * fontScale))
                        .foregroundColor(.secondary)
                        .lineLimit(1)

                    if isExternal {
                        Button {
                            nav.selectSection(.appAudio)
                            showExpandedPlayer = false
                        } label: {
                            let badgeTint = AuraPalette.mint(scheme)
                            Text(appTap.externalCompactBadge)
                                .auraFont(.caption2, weight: .medium, monospacedDigit: true)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 1.5)
                                .foregroundColor(badgeTint)
                                .background(
                                    Capsule()
                                        .fill(AuraPalette.badgeBg(badgeTint, scheme: scheme))
                                        .overlay(Capsule().strokeBorder(badgeTint.opacity(0.28), lineWidth: 0.7))
                                )
                        }
                        .buttonStyle(.plain)
                        .help("외부 앱 오디오 제어 화면 열기")
                        .padding(.top, 1)
                    } else if let sig = player.signalInfo {
                        Button {
                            showSignalPath = true
                        } label: {
                            let badgeTint = sig.bitPerfect
                                ? AuraPalette.mint(scheme)
                                : (sig.attenuated ? AuraPalette.warning(scheme) : AuraPalette.accent(scheme))
                            Text(sig.compactBadge)
                                .auraFont(.caption2, weight: .medium, monospacedDigit: true)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 1.5)
                                .foregroundColor(badgeTint)
                                .background(
                                    Capsule()
                                        .fill(AuraPalette.badgeBg(badgeTint, scheme: scheme))
                                        .overlay(Capsule().strokeBorder(badgeTint.opacity(0.28), lineWidth: 0.7))
                                )
                        }
                        .buttonStyle(.plain)
                        .help("오디오 신호 경로 보기")
                        .padding(.top, 1)
                    }
                }
            }
            .frame(minWidth: 145, idealWidth: 225, maxWidth: 270, alignment: .leading)

            // Center: Liquid Glass Transport & Isolated Seek Bar
            VStack(spacing: 5) {
                HStack(spacing: 8) {
                    Button {
                        if isExternal { appTap.toggleShuffle() } else { player.shuffle.toggle() }
                    } label: {
                        ZStack {
                            Circle()
                                .fill(effectiveShuffle ? AuraPalette.accent(scheme).opacity(0.22) : Color.primary.opacity(0.06))
                            Image(systemName: "shuffle")
                                .auraFont(.caption, weight: .semibold)
                                .foregroundColor(effectiveShuffle ? AuraPalette.accent(scheme) : .secondary)
                        }
                        .frame(width: 28, height: 28)
                        .contentShape(Circle())
                    }
                    .buttonStyle(AuraCirclePressButtonStyle())
                    .help("셔플 재생")

                    Button {
                        if isExternal { appTap.previousTrack() } else { player.previousTrack() }
                    } label: {
                        ZStack {
                            Circle()
                                .fill(Color.primary.opacity(0.07))
                            Image(systemName: "backward.fill")
                                .auraFont(.callout)
                        }
                        .frame(width: 32, height: 32)
                        .contentShape(Circle())
                    }
                    .buttonStyle(AuraCirclePressButtonStyle())
                    .help("이전 곡")

                    Button {
                        if isExternal { appTap.togglePlayPause() } else { player.togglePlayPause() }
                    } label: {
                        ZStack {
                            Circle()
                                .fill(AuraPalette.accent(scheme))
                                .shadow(color: AuraPalette.accent(scheme).opacity(0.35), radius: 6, y: 2)
                            Image(systemName: effectivePlaying ? "pause.fill" : "play.fill")
                                .auraFont(.title3, weight: .bold)
                                .foregroundColor(AuraPalette.onAccent(scheme))
                                .offset(x: effectivePlaying ? 0 : 1)
                        }
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                    }
                    .buttonStyle(AuraCirclePressButtonStyle())
                    .accessibilityLabel(effectivePlaying ? "일시정지" : "재생")
                    .help(effectivePlaying ? "일시정지 (Space)" : "재생 (Space)")

                    Button {
                        if isExternal { appTap.nextTrack() } else { player.nextTrack() }
                    } label: {
                        ZStack {
                            Circle()
                                .fill(Color.primary.opacity(0.07))
                            Image(systemName: "forward.fill")
                                .auraFont(.callout)
                        }
                        .frame(width: 32, height: 32)
                        .contentShape(Circle())
                    }
                    .buttonStyle(AuraCirclePressButtonStyle())
                    .help("다음 곡")

                    Button {
                        if isExternal { appTap.cycleRepeat() } else { player.cycleRepeat() }
                    } label: {
                        ZStack {
                            Circle()
                                .fill(effectiveRepeat == .off ? Color.primary.opacity(0.06) : AuraPalette.accent(scheme).opacity(0.22))
                            Image(systemName: effectiveRepeat == .one ? "repeat.1" : "repeat")
                                .auraFont(.caption, weight: .semibold)
                                .foregroundColor(effectiveRepeat == .off ? .secondary : AuraPalette.accent(scheme))
                        }
                        .frame(width: 28, height: 28)
                        .contentShape(Circle())
                    }
                    .buttonStyle(AuraCirclePressButtonStyle())
                    .help("반복 모드 전환")
                }

                if isExternal {
                    PlaybackSeekBar(clock: appTap.clock) { target in
                        appTap.seek(to: target)
                    }
                } else {
                    PlaybackSeekBar(clock: player.clock) { target in
                        player.seek(to: target)
                    }
                }
            }
            .frame(minWidth: 180, maxWidth: .infinity)

            // Right: Tools, Expanded Lyrics Toggle, Volume
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    let toolsActive = player.sleepDeadline != nil || player.sleepStopAtTrackEnd || player.sleepStopAtAlbumKey != nil || player.loopA != nil
                    Button { showTools = true } label: {
                        ZStack {
                            Circle()
                                .fill(toolsActive ? AuraPalette.badgeBg(AuraPalette.mint(scheme), scheme: scheme) : Color.primary.opacity(0.07))
                            Image(systemName: "timer")
                                .foregroundColor(toolsActive ? AuraPalette.mint(scheme) : .secondary)
                        }
                        .frame(width: 28, height: 28)
                        .contentShape(Circle())
                    }
                    .buttonStyle(AuraCirclePressButtonStyle())
                    .help("취침 타이머 · A–B 구간 반복 · 북마크")

                    Button { showExpandedPlayer.toggle() } label: {
                        ZStack {
                            Circle()
                                .fill(showExpandedPlayer ? AuraPalette.accent(scheme).opacity(0.22) : Color.primary.opacity(0.06))
                            Image(systemName: showExpandedPlayer ? "chevron.down" : "quote.bubble")
                                .foregroundColor(showExpandedPlayer ? AuraPalette.accent(scheme) : .secondary)
                        }
                        .frame(width: 28, height: 28)
                        .contentShape(Circle())
                    }
                    .buttonStyle(AuraCirclePressButtonStyle())
                    .help("전체 플레이어 및 실시간 가사")

                    Menu {
                        Button {
                            library.config.preferredDeviceUID = ""
                        } label: {
                            Label("시스템 기본 출력", systemImage: library.config.preferredDeviceUID.isEmpty ? "checkmark" : "")
                        }
                        Divider()
                        ForEach(player.outputDevices) { dev in
                            Button {
                                library.config.preferredDeviceUID = dev.uid
                                if let saved = library.config.deviceProfiles[dev.uid] {
                                    library.config.applyProfile(saved)
                                }
                            } label: {
                                Label(
                                    "\(dev.name) (\(SignalInfo.formatRate(dev.sampleRate)))",
                                    systemImage: library.config.preferredDeviceUID == dev.uid ? "checkmark" : ""
                                )
                            }
                        }
                        Divider()
                        Button("장치 목록 새로고침") { player.refreshDevices() }
                    } label: {
                        ZStack {
                            Circle()
                                .fill(library.config.preferredDeviceUID.isEmpty ? Color.primary.opacity(0.07) : AuraPalette.badgeBg(AuraPalette.mint(scheme), scheme: scheme))
                            Image(systemName: "hifispeaker")
                                .foregroundColor(library.config.preferredDeviceUID.isEmpty ? .secondary : AuraPalette.mint(scheme))
                        }
                        .frame(width: 28, height: 28)
                        .contentShape(Circle())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("출력 장치 선택 (\(player.signalInfo?.deviceName ?? "시스템 기본"))")
                }

                PlaybackVolumeControl(volumeState: player.volumeState, bitPerfect: library.config.bitPerfect)
            }
            .frame(minWidth: 145, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .auraGlassCard(cornerRadius: 24)
        .shadow(color: .black.opacity(scheme == .dark ? 0.34 : 0.12), radius: 20, y: 8)
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .padding(.top, 4)
        .sheet(isPresented: $showSignalPath) { SignalPathSheet() }
        .sheet(isPresented: $showTools) { PlaybackToolsSheet() }
    }
}

/// Full-circle hit-tested button style with crisp tactile press feedback (avoids nested macOS 26 glass hit-test drops).
private struct AuraCirclePressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Circle())
            .scaleEffect(configuration.isPressed ? 0.91 : 1.0)
            .opacity(configuration.isPressed ? 0.82 : 1.0)
            .animation(.easeOut(duration: 0.10), value: configuration.isPressed)
    }
}

/// Isolated leaf view that observes PlaybackVolume so dragging volume never re-renders track lists or main window.
private struct PlaybackVolumeControl: View {
    @ObservedObject var volumeState: PlaybackVolume
    let bitPerfect: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: volumeState.value == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .auraFont(.caption)
                .foregroundColor(.secondary)
            Slider(value: $volumeState.value, in: 0...1)
                .frame(width: 68)
                .controlSize(.small)
                .accessibilityLabel("AURA 음량")
                .help(bitPerfect ? "100%에서 원본 음량을 유지합니다. 낮추면 디지털 감쇠가 적용됩니다." : "AURA 음량을 조절합니다.")
            if bitPerfect {
                Text(volumeState.value == 1 ? "100%" : "\(Int(volumeState.value * 100))%")
                    .auraFont(.caption2, monospacedDigit: true)
                    .foregroundStyle(volumeState.value == 1 ? Color.secondary : AuraPalette.warning(scheme))
                    .help(volumeState.value == 1 ? "원본 음량입니다." : "디지털 감쇠 중입니다. 비트퍼펙트 출력이 아닙니다.")
            }
        }
    }
}

struct ExternalArtworkView: View {
    let image: NSImage?
    let bundleID: String
    let size: CGFloat
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let img = image {
            Image(nsImage: img)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: appURL.path))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(scheme == .dark ? AuraPalette.darkSurface : Color(red: 0.85, green: 0.93, blue: 0.88))
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.4))
                    .foregroundColor(AuraPalette.mint(scheme))
            }
            .frame(width: size, height: size)
        }
    }
}

/// Isolated leaf view that observes PlaybackClock so progress updates never invalidate the rest of the UI.
struct PlaybackSeekBar: View {
    @ObservedObject var clock: PlaybackClock
    let onSeek: (Double) -> Void

    @State private var isScrubbing = false
    @State private var scrubTime: Double = 0

    var body: some View {
        HStack(spacing: 8) {
            Text(TimeFormat.string(isScrubbing ? scrubTime : clock.currentTime))
                .auraFont(.caption2, monospacedDigit: true)
                .foregroundColor(.secondary)
                .frame(width: 40, alignment: .trailing)

            Slider(
                value: Binding(
                    get: { isScrubbing ? scrubTime : clock.currentTime },
                    set: { scrubTime = $0 }
                ),
                in: 0...max(1, clock.duration),
                onEditingChanged: { editing in
                    isScrubbing = editing
                    if !editing { onSeek(scrubTime) }
                }
            )
            .controlSize(.small)

            Text(TimeFormat.string(clock.duration))
                .auraFont(.caption2, monospacedDigit: true)
                .foregroundColor(.secondary)
                .frame(width: 40, alignment: .leading)
        }
    }
}

// MARK: - Expanded Split Player (AURA Brand Identity + Smooth Centered Apple-Music-Style Lyrics)

struct ExpandedPlayerView: View {
    @EnvironmentObject var player: AudioPlayer
    @EnvironmentObject var library: LibraryManager
    @EnvironmentObject var lyrics: LyricsStore
    @EnvironmentObject var appTap: AppAudioTapEngine
    @EnvironmentObject var nav: AppNavigationHistory
    @Environment(\.colorScheme) var scheme
    @Environment(\.auraFontScale) var fontScale

    @Binding var isPresented: Bool
    @State private var showSignalPath = false
    @State private var showSongInfo = false
    @State private var showTools = false

    private var isExternal: Bool { appTap.isExternalControlActive }
    private var effectivePlaying: Bool { isExternal ? (appTap.nowPlaying?.isPlaying == true) : player.isPlaying }
    private var effectiveShuffle: Bool { isExternal ? (appTap.nowPlaying?.shuffle == true) : player.shuffle }
    private var effectiveRepeat: RepeatMode { isExternal ? (appTap.nowPlaying?.repeatMode ?? .off) : player.repeatMode }
    private var activeTrackForLyrics: Track? {
        isExternal ? appTap.nowPlaying?.syntheticTrack : player.currentTrack
    }

    var body: some View {
        ZStack {
            // AURA signature aurora + blurred artwork backdrop (respects AURA Light / Dark / System theme)
            AuraExpandedBackdrop(
                localTrack: isExternal ? nil : player.currentTrack,
                externalArtwork: isExternal ? appTap.externalArtwork : nil
            )

            HStack(spacing: 0) {
                // LEFT COLUMN: AURA Liquid Glass Now Playing Stage
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Button {
                            isPresented = false
                        } label: {
                            Label("플레이어 접기", systemImage: "chevron.down")
                        }
                        .auraGlassButton()
                        .controlSize(.small)

                        Spacer()

                        if !isExternal {
                            Button { showTools = true } label: {
                                Image(systemName: "timer")
                                    .auraFont(.callout)
                                    .foregroundColor(.secondary)
                                    .frame(width: 30, height: 30)
                                    .auraGlassCircle(interactive: true)
                            }
                            .buttonStyle(AuraCirclePressButtonStyle())
                            .help("취침 타이머 · A–B 구간 반복 · 북마크")
                        }

                        if !isExternal && player.currentTrack != nil {
                            Button("곡 정보") { showSongInfo = true }
                                .auraGlassButton()
                                .controlSize(.small)
                        }
                    }
                    .padding(.top, 18)
                    .padding(.horizontal, 24)

                    Spacer(minLength: 16)

                    // Centered AURA Album + Controls Stack
                    VStack(alignment: .leading, spacing: 18) {
                        Group {
                            if isExternal {
                                ExternalArtworkView(
                                    image: appTap.externalArtwork,
                                    bundleID: appTap.controllableApp?.bundleID ?? "",
                                    size: 312,
                                    cornerRadius: 20
                                )
                            } else {
                                ArtworkView(track: player.currentTrack, size: 312, cornerRadius: 20)
                            }
                        }
                        .scaleEffect(effectivePlaying ? 1.0 : 0.94)
                        .shadow(color: .black.opacity(scheme == .dark ? 0.44 : 0.20), radius: effectivePlaying ? 28 : 16, y: effectivePlaying ? 14 : 7)
                        .animation(.spring(response: 0.48, dampingFraction: 0.80), value: effectivePlaying)

                        // Track Meta & AURA Signal Path Pill
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .center, spacing: 10) {
                                Text(isExternal
                                     ? (appTap.nowPlaying?.title ?? "\(appTap.externalAppName) 재생 대기 중")
                                     : (player.currentTrack?.title ?? "재생 중인 곡 없음"))
                                    .font(.system(size: 20, weight: .bold))
                                    .foregroundColor(.primary)
                                    .lineLimit(2)
                                Spacer(minLength: 4)
                                if !isExternal, let track = player.currentTrack {
                                    Button {
                                        library.toggleFavorite(track)
                                    } label: {
                                        Image(systemName: library.isFavorite(track) ? "heart.fill" : "heart")
                                            .auraFont(.title3)
                                            .foregroundColor(library.isFavorite(track) ? AuraPalette.danger(scheme) : .secondary)
                                            .frame(width: 30, height: 30)
                                            .contentShape(Circle())
                                    }
                                    .buttonStyle(AuraCirclePressButtonStyle())
                                }
                            }

                            Text(isExternal
                                 ? (appTap.nowPlaying?.artist.isEmpty == false ? appTap.nowPlaying!.artist : appTap.externalAppName)
                                 : (player.currentTrack?.artist ?? ""))
                                .font(.system(size: 15, weight: .medium))
                                .foregroundColor(.secondary)
                                .lineLimit(1)

                            if let album = isExternal ? appTap.nowPlaying?.album : player.currentTrack?.album, !album.isEmpty {
                                Text(album)
                                    .auraFont(.caption)
                                    .foregroundColor(.secondary.opacity(0.8))
                                    .lineLimit(1)
                            }

                            if isExternal {
                                Button {
                                    isPresented = false
                                    nav.selectSection(.appAudio)
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: appTap.isRunning ? "waveform.path.ecg" : "link")
                                        Text(appTap.isRunning
                                             ? "\(appTap.externalCompactBadge) · \(appTap.outputDeviceName)"
                                             : "\(appTap.externalAppName) 제어 연동")
                                    }
                                    .auraFont(.caption2, weight: .semibold, monospacedDigit: true)
                                    .foregroundColor(AuraPalette.mint(scheme))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .auraGlassCapsule(interactive: true, tint: AuraPalette.mint(scheme).opacity(0.16))
                                }
                                .buttonStyle(.plain)
                                .padding(.top, 4)
                            } else if let sig = player.signalInfo {
                                Button { showSignalPath = true } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "waveform.path.ecg")
                                        Text("\(sig.compactBadge) · \(sig.deviceName)")
                                    }
                                    .auraFont(.caption2, weight: .semibold, monospacedDigit: true)
                                    .foregroundColor(AuraPalette.accent(scheme))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .auraGlassCapsule(interactive: true, tint: AuraPalette.accent(scheme).opacity(0.16))
                                }
                                .buttonStyle(.plain)
                                .padding(.top, 4)
                            }
                        }

                        // AURA Scrubber Bar
                        AuraExpandedSeekBar(
                            clock: isExternal ? appTap.clock : player.clock,
                            onSeek: { t in
                                if isExternal { appTap.seek(to: t) } else { player.seek(to: t) }
                            }
                        )

                        // AURA Transport Row
                        HStack {
                            Button {
                                if isExternal { appTap.toggleShuffle() } else { player.shuffle.toggle() }
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(effectiveShuffle ? AuraPalette.accent(scheme).opacity(0.22) : Color.primary.opacity(0.06))
                                    Image(systemName: "shuffle")
                                        .auraFont(.callout, weight: .semibold)
                                        .foregroundColor(effectiveShuffle ? AuraPalette.accent(scheme) : .secondary)
                                }
                                .frame(width: 34, height: 34)
                                .contentShape(Circle())
                            }
                            .buttonStyle(AuraCirclePressButtonStyle())

                            Spacer()

                            Button {
                                if isExternal { appTap.previousTrack() } else { player.previousTrack() }
                            } label: {
                                ZStack {
                                    Circle().fill(Color.primary.opacity(0.07))
                                    Image(systemName: "backward.fill")
                                        .font(.system(size: 18, weight: .semibold))
                                        .foregroundColor(.primary)
                                }
                                .frame(width: 40, height: 40)
                                .contentShape(Circle())
                            }
                            .buttonStyle(AuraCirclePressButtonStyle())

                            Spacer()

                            Button {
                                if isExternal { appTap.togglePlayPause() } else { player.togglePlayPause() }
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(AuraPalette.accent(scheme))
                                        .shadow(color: AuraPalette.accent(scheme).opacity(0.36), radius: 10, y: 3)
                                    Image(systemName: effectivePlaying ? "pause.fill" : "play.fill")
                                        .font(.system(size: 24, weight: .bold))
                                        .foregroundColor(AuraPalette.onAccent(scheme))
                                        .offset(x: effectivePlaying ? 0 : 2)
                                }
                                .frame(width: 54, height: 54)
                                .contentShape(Circle())
                            }
                            .buttonStyle(AuraCirclePressButtonStyle())
                            .accessibilityLabel(effectivePlaying ? "일시정지" : "재생")

                            Spacer()

                            Button {
                                if isExternal { appTap.nextTrack() } else { player.nextTrack() }
                            } label: {
                                ZStack {
                                    Circle().fill(Color.primary.opacity(0.07))
                                    Image(systemName: "forward.fill")
                                        .font(.system(size: 18, weight: .semibold))
                                        .foregroundColor(.primary)
                                }
                                .frame(width: 40, height: 40)
                                .contentShape(Circle())
                            }
                            .buttonStyle(AuraCirclePressButtonStyle())

                            Spacer()

                            Button {
                                if isExternal { appTap.cycleRepeat() } else { player.cycleRepeat() }
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(effectiveRepeat == .off ? Color.primary.opacity(0.06) : AuraPalette.accent(scheme).opacity(0.22))
                                    Image(systemName: effectiveRepeat == .one ? "repeat.1" : "repeat")
                                        .auraFont(.callout, weight: .semibold)
                                        .foregroundColor(effectiveRepeat == .off ? .secondary : AuraPalette.accent(scheme))
                                }
                                .frame(width: 34, height: 34)
                                .contentShape(Circle())
                            }
                            .buttonStyle(AuraCirclePressButtonStyle())
                        }

                        // AURA Volume Control
                        AuraExpandedVolumeBar(
                            volumeState: player.volumeState,
                            bitPerfect: library.config.bitPerfect
                        )

                        if !isExternal, let a = player.loopA {
                            HStack(spacing: 8) {
                                Text("A–B 반복: \(TimeFormat.string(a)) — \(player.loopB.map(TimeFormat.string) ?? "…")")
                                    .auraFont(.caption)
                                    .foregroundColor(AuraPalette.mint(scheme))
                                Spacer()
                                Button("해제") { player.clearLoop() }
                                    .buttonStyle(.plain)
                                    .auraFont(.caption, weight: .semibold)
                                    .foregroundColor(AuraPalette.accent(scheme))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .auraGlassCapsule()
                        }
                    }
                    .frame(width: 312)

                    Spacer(minLength: 24)
                }
                .frame(minWidth: 380, idealWidth: 410, maxWidth: 450)

                // RIGHT COLUMN: Centered Apple-Music-Style Lyrics in AURA's Signature Colors
                ZStack(alignment: .topTrailing) {
                    if lyrics.isLoading {
                        VStack(spacing: 14) {
                            ProgressView()
                                .scaleEffect(1.1)
                            Text("가사를 불러오고 있습니다…")
                                .auraFont(.callout)
                                .foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if !lyrics.lines.isEmpty {
                        let offset = activeTrackForLyrics.map { library.lyricOffset(for: $0) } ?? 0
                        AuraSmoothLyricsScrollView(
                            clock: isExternal ? appTap.clock : player.clock,
                            isPlaying: effectivePlaying,
                            lines: lyrics.lines,
                            offset: offset,
                            onSeek: { t in
                                if isExternal { appTap.seek(to: t) } else { player.seek(to: t) }
                            }
                        )
                    } else if !lyrics.plainLyrics.isEmpty {
                        ScrollView(showsIndicators: false) {
                            Text(lyrics.plainLyrics)
                                .font(.system(size: 24, weight: .bold))
                                .foregroundColor(.primary.opacity(0.84))
                                .lineSpacing(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 44)
                                .padding(.top, 84)
                                .padding(.bottom, 120)
                        }
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0.0),
                                    .init(color: .black, location: 0.10),
                                    .init(color: .black, location: 0.88),
                                    .init(color: .clear, location: 1.0)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    } else {
                        VStack(spacing: 14) {
                            Image(systemName: "quote.bubble")
                                .font(.system(size: 42, weight: .light))
                                .foregroundColor(.secondary.opacity(0.5))
                            Text(lyrics.statusMessage.isEmpty ? "표시할 가사가 없습니다." : lyrics.statusMessage)
                                .auraFont(.callout)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: 340)
                            if let track = activeTrackForLyrics {
                                HStack(spacing: 10) {
                                    Button("LRCLIB 가사 검색") {
                                        lyrics.fetchFromLrclib(track: track)
                                    }
                                    .auraGlassProminentButton()
                                    if !isExternal {
                                        Button("로컬 LRC 연결") {
                                            lyrics.attachLocalLrc(for: track)
                                        }
                                        .auraGlassButton()
                                    }
                                }
                                .padding(.top, 4)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(32)
                    }

                    // Minimal Floating Top-Right Lyrics Controls Pill
                    if let track = activeTrackForLyrics {
                        let offset = library.lyricOffset(for: track)
                        HStack(spacing: 8) {
                            if !lyrics.sourceLabel.isEmpty {
                                Text(lyrics.sourceLabel)
                                    .auraFont(.caption2, weight: .medium)
                                    .foregroundColor(.secondary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .auraGlassCapsule()
                            }

                            Menu {
                                Button("싱크 빠르게 (-0.2초)") { library.setLyricOffset(for: track, offset: offset - 0.2) }
                                Button("싱크 느리게 (+0.2초)") { library.setLyricOffset(for: track, offset: offset + 0.2) }
                                if abs(offset) > 0.01 {
                                    Button("싱크 오프셋 초기화 (현재 \(String(format: "%+.1fs", offset)))") {
                                        library.setLyricOffset(for: track, offset: 0)
                                    }
                                }
                                Divider()
                                if !isExternal {
                                    Button("폴더에서 LRC 다시 찾기") {
                                        lyrics.load(for: track, allowOnline: false, forceReload: true)
                                    }
                                    Button("로컬 LRC 파일 연결…") { lyrics.attachLocalLrc(for: track) }
                                }
                                Button("LRCLIB에서 가사 다시 검색") { lyrics.fetchFromLrclib(track: track) }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "text.badge.checkmark")
                                    if abs(offset) > 0.01 {
                                        Text(String(format: "%+.1fs", offset))
                                            .auraFont(.caption2, monospacedDigit: true)
                                    }
                                }
                                .auraFont(.caption, weight: .medium)
                                .foregroundColor(AuraPalette.accent(scheme))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .auraGlassCapsule(interactive: true, tint: AuraPalette.accent(scheme).opacity(0.14))
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .help("가사 싱크 조절 및 LRC·LRCLIB 설정")
                        }
                        .padding(.top, 18)
                        .padding(.trailing, 24)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            if let track = activeTrackForLyrics, !isExternal, lyrics.lines.isEmpty && lyrics.plainLyrics.isEmpty && !lyrics.isLoading {
                lyrics.load(for: track, allowOnline: library.config.lrclibEnabled, forceReload: true)
            }
        }
        .sheet(isPresented: $showSignalPath) { SignalPathSheet() }
        .sheet(isPresented: $showTools) { PlaybackToolsSheet() }
        .sheet(isPresented: $showSongInfo) {
            if let track = player.currentTrack { SongInfoSheet(track: track) }
        }
    }
}

// MARK: - AURA Brand Aurora + Blurred Artwork Backdrop (Honors Light/Dark Theme & Glass Intensity)

private struct AuraExpandedBackdrop: View {
    let localTrack: Track?
    let externalArtwork: NSImage?
    @EnvironmentObject var artworkStore: ArtworkStore
    @Environment(\.colorScheme) private var scheme
    @State private var blurredImage: NSImage?
    @State private var cachedKey: String = ""

    var body: some View {
        let artworkOpacity: Double = scheme == .dark ? 0.44 : 0.16

        GeometryReader { geo in
            ZStack {
                LinearGradient(
                    colors: scheme == .dark
                        ? [
                            Color(red: 0.05, green: 0.09, blue: 0.08),
                            Color(red: 0.08, green: 0.13, blue: 0.11),
                            Color(red: 0.05, green: 0.09, blue: 0.07)
                        ]
                        : [
                            Color(red: 0.94, green: 0.98, blue: 0.95),
                            Color(red: 0.90, green: 0.96, blue: 0.93),
                            Color(red: 0.95, green: 0.98, blue: 0.96)
                        ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                RadialGradient(
                    colors: [
                        AuraPalette.accent(scheme).opacity(scheme == .dark ? 0.20 : 0.14),
                        .clear
                    ],
                    center: UnitPoint(x: 0.18, y: 0.16),
                    startRadius: 10,
                    endRadius: 460
                )

                RadialGradient(
                    colors: [
                        AuraPalette.mintWave.opacity(scheme == .dark ? 0.14 : 0.16),
                        .clear
                    ],
                    center: UnitPoint(x: 0.84, y: 0.82),
                    startRadius: 10,
                    endRadius: 440
                )

                if let img = blurredImage {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width * 1.12, height: geo.size.height * 1.12)
                        .clipped()
                        .saturation(1.22)
                        .opacity(artworkOpacity)
                        .animation(.easeInOut(duration: 0.55), value: cachedKey)
                }

                if scheme == .light {
                    Color.white.opacity(0.32)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .drawingGroup()
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .onAppear { refresh() }
        .onDisappear {
            blurredImage = nil
            cachedKey = ""
        }
        .onChange(of: localTrack?.path) { _, _ in refresh() }
        .onChange(of: externalArtwork) { _, _ in refresh() }
    }

    private func refresh() {
        if let ext = externalArtwork {
            let key = "ext-\(ObjectIdentifier(ext))"
            guard key != cachedKey else { return }
            cachedKey = key
            artworkStore.makeBlurredBackdropImage(from: ext) { img in
                if self.cachedKey == key { self.blurredImage = img }
            }
            return
        }
        if let track = localTrack {
            let key = "loc-\(track.path)"
            guard key != cachedKey else { return }
            cachedKey = key
            artworkStore.loadBlurredBackdrop(for: track) { img in
                if self.cachedKey == key { self.blurredImage = img }
            }
            return
        }
        cachedKey = ""
        blurredImage = nil
    }
}

// MARK: - AURA Expanded Scrubber & Volume Bars (Isolated High-Frequency Observers)

private struct AuraExpandedSeekBar: View {
    @ObservedObject var clock: PlaybackClock
    let onSeek: (Double) -> Void
    @Environment(\.colorScheme) private var scheme

    @State private var isScrubbing = false
    @State private var scrubTime: Double = 0

    var body: some View {
        let dur = max(1, clock.duration)
        let current = isScrubbing ? scrubTime : clock.currentTime
        let remaining = max(0, clock.duration - current)

        VStack(spacing: 5) {
            Slider(
                value: Binding(
                    get: { min(dur, max(0, current)) },
                    set: { scrubTime = $0 }
                ),
                in: 0...dur,
                onEditingChanged: { editing in
                    isScrubbing = editing
                    if !editing { onSeek(scrubTime) }
                }
            )
            .tint(AuraPalette.accent(scheme))
            .controlSize(.small)

            HStack {
                Text(TimeFormat.string(current))
                Spacer()
                Text("-\(TimeFormat.string(remaining))")
            }
            .auraFont(.caption2, weight: .medium, monospacedDigit: true)
            .foregroundColor(.secondary)
        }
    }
}

private struct AuraExpandedVolumeBar: View {
    @ObservedObject var volumeState: PlaybackVolume
    let bitPerfect: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: volumeState.value == 0 ? "speaker.slash.fill" : "speaker.fill")
                .auraFont(.caption2)
                .foregroundColor(.secondary)
            Slider(value: $volumeState.value, in: 0...1)
                .tint(AuraPalette.accent(scheme))
                .controlSize(.small)
            Image(systemName: "speaker.wave.3.fill")
                .auraFont(.caption2)
                .foregroundColor(.secondary)
            if bitPerfect && volumeState.value < 1 {
                Text("\(Int(volumeState.value * 100))%")
                    .auraFont(.caption2, monospacedDigit: true)
                    .foregroundColor(AuraPalette.warning(scheme))
            }
        }
    }
}

// MARK: - Centered AURA-Colored Apple-Music-Style Lyrics with Silky Continuous Karaoke Wipe

private struct AuraSmoothLyricsScrollView: View {
    @ObservedObject var clock: PlaybackClock
    let isPlaying: Bool
    let lines: [LyricLine]
    let offset: Double
    let onSeek: (Double) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.auraFontScale) private var fontScale

    @State private var hoveredIndex: Int? = nil

    var body: some View {
        let pos = clock.currentTime + offset
        let active = LrcParser.activeIndex(in: lines, at: pos)
        let showIntroDots = (active < 0) && ((lines.first?.time ?? 0) >= 3.0)

        GeometryReader { geo in
            let verticalPad = max(140, geo.size.height * 0.40)

            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        Color.clear.frame(height: verticalPad).id(-100)

                        if showIntroDots {
                            AuraInterludeDots(
                                progress: min(1, max(0, pos / max(1, lines.first?.time ?? 3.0)))
                            )
                            .padding(.leading, 14)
                            .padding(.vertical, 6)
                            .id(-1)
                        }

                        ForEach(Array(lines.enumerated()), id: \.element.id) { idx, line in
                            let isActive = (idx == active)
                            let nextLineTime = (idx + 1 < lines.count) ? lines[idx + 1].time : clock.duration
                            let gapAfter = max(0, nextLineTime - line.time)
                            let inInstrumentalGap = isActive && line.text.trimmingCharacters(in: .whitespaces).isEmpty

                            VStack(alignment: .leading, spacing: 14) {
                                if inInstrumentalGap {
                                    AuraInterludeDots(
                                        progress: min(1, max(0, (pos - line.time) / max(1, gapAfter)))
                                    )
                                    .padding(.leading, 14)
                                    .padding(.vertical, 8)
                                } else if !line.text.trimmingCharacters(in: .whitespaces).isEmpty {
                                    Button {
                                        onSeek(max(0, line.time - offset))
                                    } label: {
                                        lyricRow(idx: idx, line: line, active: active, position: pos)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 8)
                                            .background(
                                                hoveredIndex == idx
                                                    ? AuraPalette.accent(scheme).opacity(scheme == .dark ? 0.14 : 0.10)
                                                    : Color.clear,
                                                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            )
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .onHover { inside in
                                        hoveredIndex = inside ? idx : (hoveredIndex == idx ? nil : hoveredIndex)
                                    }
                                }

                                if isActive && !inInstrumentalGap && gapAfter >= 7.0 && (pos - line.time) > min(4.5, gapAfter * 0.45) {
                                    let dotStart = line.time + min(4.5, gapAfter * 0.45)
                                    let dotDur = max(1.0, nextLineTime - dotStart)
                                    AuraInterludeDots(progress: min(1, max(0, (pos - dotStart) / dotDur)))
                                        .padding(.leading, 14)
                                        .transition(.opacity)
                                }
                            }
                            .id(idx)
                        }

                        Color.clear.frame(height: verticalPad)
                    }
                    .padding(.horizontal, 36)
                }
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .black, location: 0.13),
                            .init(color: .black, location: 0.87),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .onChange(of: active) { _, newIdx in
                    let target = newIdx >= 0 ? newIdx : -100
                    withAnimation(.spring(response: 0.52, dampingFraction: 0.86)) {
                        proxy.scrollTo(target, anchor: .center)
                    }
                }
                .onAppear {
                    if active >= 0 {
                        proxy.scrollTo(active, anchor: .center)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func lyricRow(idx: Int, line: LyricLine, active: Int, position: Double) -> some View {
        let isActive = (idx == active)
        let dist = idx - active
        let inactiveOpacity: Double = {
            if scheme == .light {
                if active < 0 { return idx == 0 ? 0.62 : 0.40 }
                if dist < 0 { return 0.34 }
                if dist == 1 { return 0.58 }
                if dist == 2 { return 0.44 }
                return 0.32
            }
            if active < 0 { return idx == 0 ? 0.56 : 0.34 }
            if dist < 0 { return 0.24 }
            if dist == 1 { return 0.52 }
            if dist == 2 { return 0.36 }
            return 0.24
        }()

        if isActive {
            let timing = KaraokeTiming.build(lines: lines, index: idx, duration: clock.duration)
            let lineStart = timing.slots.first?.startTime ?? line.time
            let fallbackEnd = (idx + 1 < lines.count) ? lines[idx + 1].time : (line.time + 5.0)
            let lineEnd = max(lineStart + 0.25, timing.slots.last?.endTime ?? fallbackEnd)
            SmoothKaraokeLyricLine(
                text: line.text,
                startTime: lineStart,
                endTime: lineEnd,
                clockPosition: position,
                isPlaying: isPlaying
            )
            .scaleEffect(1.025, anchor: .leading)
            .animation(.spring(response: 0.42, dampingFraction: 0.84), value: isActive)
        } else {
            Text(line.text)
                .font(.system(size: 28 * fontScale, weight: .bold))
                .lineSpacing(6)
                .multilineTextAlignment(.leading)
                .foregroundColor(
                    hoveredIndex == idx
                        ? AuraPalette.accent(scheme).opacity(0.90)
                        : Color.primary.opacity(inactiveOpacity)
                )
                .scaleEffect(0.95, anchor: .leading)
                .animation(.spring(response: 0.42, dampingFraction: 0.84), value: isActive)
        }
    }
}

/// Silky 60fps continuous karaoke wipe (pixel-smooth left-to-right across single AND wrapped multi-line lyrics).
private struct SmoothKaraokeLyricLine: View {
    let text: String
    let startTime: Double
    let endTime: Double
    let clockPosition: Double
    let isPlaying: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.auraFontScale) private var fontScale

    @State private var anchorPos: Double = 0
    @State private var anchorUptime: TimeInterval = ProcessInfo.processInfo.systemUptime

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isPlaying)) { _ in
            let now = ProcessInfo.processInfo.systemUptime
            let smoothPos = isPlaying
                ? min(endTime, anchorPos + max(0, now - anchorUptime))
                : anchorPos
            let span = max(0.25, endTime - startTime)
            let progress = max(0.0, min(1.0, (smoothPos - startTime) / span))
            let lyricFontSize = 28 * fontScale

            let baseText = Text(text)
                .font(.system(size: lyricFontSize, weight: .bold))
                .lineSpacing(6)
                .multilineTextAlignment(.leading)

            ZStack(alignment: .leading) {
                // Unsung soft AURA base
                baseText
                    .foregroundColor(
                        scheme == .dark
                            ? AuraPalette.accent(.dark).opacity(0.34)
                            : AuraPalette.lightAccent.opacity(0.38)
                    )

                // Luminous AURA karaoke fill swept continuously with soft feathered edge
                baseText
                    .foregroundStyle(
                        LinearGradient(
                            colors: scheme == .dark
                                ? [Color.white, AuraPalette.mintWave]
                                : [AuraPalette.lightAccent, Color(red: 0x14 / 255.0, green: 0x69 / 255.0, blue: 0x3e / 255.0)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .shadow(
                        color: (scheme == .dark ? AuraPalette.accent(.dark) : AuraPalette.lightAccent).opacity(0.32),
                        radius: 12,
                        y: 2
                    )
                    .mask(
                        Canvas { context, size in
                            guard size.width > 0, size.height > 0 else { return }
                            let approxLineHeight: CGFloat = max(32.0, lyricFontSize * 1.42)
                            let lineCount = max(1, Int(round(size.height / approxLineHeight)))
                            let bandH = size.height / CGFloat(lineCount)
                            let feather: CGFloat = min(38.0, size.width * 0.10)

                            for row in 0..<lineCount {
                                let rowStart = Double(row) / Double(lineCount)
                                let rowEnd = Double(row + 1) / Double(lineCount)
                                let rowProg = max(0.0, min(1.0, (progress - rowStart) / max(0.001, rowEnd - rowStart)))
                                if rowProg <= 0 { continue }

                                let y = CGFloat(row) * bandH
                                if rowProg >= 1.0 {
                                    context.fill(
                                        Path(CGRect(x: 0, y: y, width: size.width, height: bandH + 1)),
                                        with: .color(.white)
                                    )
                                } else {
                                    let headX = CGFloat(rowProg) * (size.width + feather)
                                    let solidEnd = max(0, headX - feather)
                                    if solidEnd > 0 {
                                        context.fill(
                                            Path(CGRect(x: 0, y: y, width: solidEnd, height: bandH + 1)),
                                            with: .color(.white)
                                        )
                                    }
                                    let gradRect = CGRect(x: solidEnd, y: y, width: feather, height: bandH + 1)
                                    context.fill(
                                        Path(gradRect),
                                        with: .linearGradient(
                                            Gradient(colors: [.white, .clear]),
                                            startPoint: CGPoint(x: solidEnd, y: y),
                                            endPoint: CGPoint(x: solidEnd + feather, y: y)
                                        )
                                    )
                                }
                            }
                        }
                    )
            }
        }
        .onAppear {
            anchorPos = clockPosition
            anchorUptime = ProcessInfo.processInfo.systemUptime
        }
        .onChange(of: clockPosition) { _, newPos in
            anchorPos = newPos
            anchorUptime = ProcessInfo.processInfo.systemUptime
        }
        .onChange(of: isPlaying) { _, _ in
            anchorPos = clockPosition
            anchorUptime = ProcessInfo.processInfo.systemUptime
        }
    }
}

/// AURA-tinted 3-dot instrumental interlude indicator.
private struct AuraInterludeDots: View {
    let progress: Double
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dotColor = scheme == .dark ? AuraPalette.mintWave : AuraPalette.lightAccent
        HStack(spacing: 10) {
            ForEach(0..<3, id: \.self) { i in
                let threshold = Double(i) / 3.0
                let lit = max(0.0, min(1.0, (progress - threshold) * 3.0))
                let scale = 0.78 + 0.30 * lit
                Circle()
                    .fill(dotColor.opacity(0.26 + 0.74 * lit))
                    .frame(width: 10, height: 10)
                    .scaleEffect(scale)
                    .animation(.easeInOut(duration: 0.25), value: lit)
            }
        }
        .padding(.vertical, 6)
    }
}

// MARK: - Playback Tools Sheet (Sleep Timer, A-B Loop, Bookmarks)

struct PlaybackToolsSheet: View {
    @EnvironmentObject var player: AudioPlayer
    @EnvironmentObject var library: LibraryManager
    @Environment(\.dismiss) var dismiss
    @State private var noteText = ""

    var body: some View {
        ZStack {
            AmbientArtworkBackdrop(track: player.currentTrack, intensity: 0.2)
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("재생 편의 도구")
                        .auraFont(.title2, weight: .bold)
                    Spacer()
                    Button("닫기") { dismiss() }
                        .auraGlassButton()
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("취침 타이머 (현재: \(player.sleepStatusLabel))").auraFont(.headline)
                    AuraGlassGroup(spacing: 6) {
                        HStack(spacing: 6) {
                            Button("15분") { player.setSleepMinutes(15) }.auraGlassButton()
                            Button("30분") { player.setSleepMinutes(30) }.auraGlassButton()
                            Button("60분") { player.setSleepMinutes(60) }.auraGlassButton()
                            Button("현재 곡 끝") { player.setSleepTrackEnd() }.auraGlassButton()
                            Button("현재 앨범 끝") { player.setSleepAlbumEnd() }.auraGlassButton()
                            Spacer()
                            Button("해제") { player.cancelSleep() }.auraGlassButton()
                        }
                    }
                }
                .padding(14)
                .auraContentCard(cornerRadius: 16)

                VStack(alignment: .leading, spacing: 10) {
                    Text("A–B 구간 반복").auraFont(.headline)
                    HStack(spacing: 8) {
                        Button("A 지점 설정") { player.setPointA() }
                            .auraGlassButton()
                            .disabled(player.currentTrack == nil)
                        Button("B 지점 설정") { _ = player.setPointB() }
                            .auraGlassButton()
                            .disabled(player.loopA == nil)
                        Button("반복 해제") { player.clearLoop() }
                            .auraGlassButton()
                            .disabled(player.loopA == nil)
                        Spacer()
                        if let a = player.loopA {
                            Text("\(TimeFormat.string(a)) — \(player.loopB.map(TimeFormat.string) ?? "대기")")
                                .auraFont(.caption, monospacedDigit: true)
                        }
                    }
                }
                .padding(14)
                .auraContentCard(cornerRadius: 16)

                VStack(alignment: .leading, spacing: 10) {
                    Text("재생 위치 북마크").auraFont(.headline)
                    HStack {
                        TextField("메모 (선택)", text: $noteText)
                            .textFieldStyle(.roundedBorder)
                        Button("현재 위치 저장") {
                            if let t = player.currentTrack {
                                library.addBookmark(track: t, position: player.currentTime, note: noteText)
                                noteText = ""
                            }
                        }
                        .auraGlassProminentButton()
                        .disabled(player.currentTrack == nil)
                    }
                    if library.bookmarks.isEmpty {
                        Text("저장된 북마크가 없습니다.")
                            .auraFont(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        List(library.bookmarks) { bm in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(bm.trackTitle).auraFont(.body, weight: .medium)
                                    Text("\(TimeFormat.string(bm.position))\(bm.note.isEmpty ? "" : " · \(bm.note)")")
                                        .auraFont(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Button("이동") {
                                    if let t = library.tracks.first(where: { $0.path == bm.trackPath }) {
                                        player.play(track: t, in: library.tracks)
                                        player.seek(to: bm.position)
                                        dismiss()
                                    }
                                }
                                .auraGlassButton()
                                .controlSize(.small)
                                Button(role: .destructive) {
                                    library.removeBookmark(bm)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .scrollContentBackground(.hidden)
                        .frame(height: 150)
                    }
                }
                .padding(14)
                .auraContentCard(cornerRadius: 16)
            }
            .padding(20)
        }
        .frame(width: 540)
    }
}

// MARK: - Song Info Sheet

struct SongInfoSheet: View {
    let track: Track
    @EnvironmentObject var library: LibraryManager
    @Environment(\.dismiss) var dismiss

    var body: some View {
        ZStack {
            AmbientArtworkBackdrop(track: track, intensity: 0.25)
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    ArtworkView(track: track, size: 72, cornerRadius: 14)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(track.title).auraFont(.title3, weight: .bold)
                        Text(track.artist).foregroundColor(.secondary)
                        Text(track.album).auraFont(.caption).foregroundColor(.secondary)
                    }
                    Spacer()
                    Button("닫기") { dismiss() }
                        .auraGlassButton()
                }
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    row("코덱", track.codec.uppercased())
                    row("샘플레이트", track.sampleRate > 0 ? "\(track.sampleRate) Hz" : "확인할 수 없음")
                    row("비트 깊이", track.bitDepth > 0 ? "\(track.bitDepth) bit" : "가변 / 부동소수점")
                    row("채널", "\(track.channels)채널")
                    row("재생 시간", TimeFormat.string(track.duration))
                    row("파일 크기", ByteCountFormatter.string(fromByteCount: track.fileSize, countStyle: .file))
                    row("장르", track.genre.isEmpty ? "—" : track.genre)
                    row("ReplayGain 분석값", library.trackGains[track.path].map { String(format: "%.1f LUFS (%+.1f dB)", $0.lufs, $0.gainDb) } ?? "미분석")
                    row("파일 위치", track.path)
                }
                .auraFont(.callout)
                .padding(14)
                .auraContentCard(cornerRadius: 16)
            }
            .padding(20)
        }
        .frame(width: 540)
    }

    private func row(_ key: String, _ value: String) -> some View {
        GridRow {
            Text(key).foregroundColor(.secondary).frame(width: 120, alignment: .leading)
            Text(value).textSelection(.enabled)
        }
    }
}
