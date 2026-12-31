import SwiftUI
import AppKit

// MARK: - Main Content View

struct MainContentView: View {
    @EnvironmentObject var library: LibraryManager
    @EnvironmentObject var nav: AppNavigationHistory
    @Environment(\.colorScheme) var scheme

    @State private var visitedSections: [SidebarSection] = [.home]
    @State private var searchText: String = ""
    @State private var sortOrder: SortOrder = .trackNumber
    @State private var favoritesSortOrder: SortOrder = .recent
    @State private var showNewPlaylistAlert: Bool = false
    @State private var newPlaylistName: String = ""
    @State private var infoTrack: Track?
    @State private var analysisToast: String = ""

    private var activeSection: SidebarSection { nav.activeSection }

    var body: some View {
        ZStack {
            NavigationSplitView {
                sidebar
                    .navigationSplitViewColumnWidth(min: 205, ideal: 222, max: 260)
            } detail: {
                ZStack(alignment: .bottom) {
                    detailView
                        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                        .contentMargins(.bottom, 108, for: .scrollContent)

                    VStack(alignment: .trailing, spacing: 8) {
                        FloatingStatusOverlayHost(
                            scanState: library.scanState,
                            isHomeSelected: activeSection == .home,
                            analysisToast: $analysisToast,
                            onCancelScan: { library.cancelScan() },
                            onCancelBatch: { library.cancelBatchAnalysis() }
                        )
                        .padding(.trailing, 18)

                        BottomPlayerBar(showExpandedPlayer: $nav.showExpandedPlayer)
                    }
                    .frame(maxWidth: .infinity, alignment: .bottom)
                }
                .background {
                    MainBackdropHost()
                }
                .clipped()
            }
            .searchable(text: $searchText, prompt: "곡 · 아티스트 · 앨범 · 폴더 검색")
            .toolbar {
                ToolbarItemGroup(placement: .navigation) {
                    Button {
                        nav.goBack()
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(!nav.canGoBack)
                    .help("뒤로 가기 (마우스 뒤로 버튼 · ⌘[)")

                    Button {
                        nav.goForward()
                    } label: {
                        Image(systemName: "chevron.right")
                    }
                    .disabled(!nav.canGoForward)
                    .help("앞으로 가기 (마우스 앞으로 버튼 · ⌘])")
                }
            }

            if nav.showExpandedPlayer {
                ExpandedPlayerView(isPresented: $nav.showExpandedPlayer)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(10)
            }
        }
        .background(UpdateSheetHost())
        .animation(.easeInOut(duration: 0.22), value: nav.showExpandedPlayer)
        .tint(AuraPalette.accent(scheme))
        .sheet(item: $infoTrack) { track in
            SongInfoSheet(track: track)
        }
        .alert("새 플레이리스트", isPresented: $showNewPlaylistAlert) {
            TextField("플레이리스트 이름", text: $newPlaylistName)
            Button("만들기") {
                library.createPlaylist(name: newPlaylistName)
                newPlaylistName = ""
            }
            Button("취소", role: .cancel) { newPlaylistName = "" }
        } message: {
            Text("새 플레이리스트의 이름을 입력해 주세요.")
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleFileDrop(providers)
        }
        .onChange(of: nav.selection) { _, newValue in
            let target = newValue ?? .home
            if Self.isScrollPersistentSection(target) {
                if let idx = visitedSections.firstIndex(of: target) {
                    visitedSections.remove(at: idx)
                }
                visitedSections.append(target)
                if visitedSections.count > 4 {
                    visitedSections.removeFirst(visitedSections.count - 4)
                }
            }
            nav.recordCurrentIfNeeded()
        }
        .onChange(of: library.playlists) { _, newPlaylists in
            let validIDs = Set(newPlaylists.map(\.id))
            visitedSections.removeAll { sec in
                if case .playlist(let id) = sec { return !validIDs.contains(id) }
                return false
            }
            nav.pruneDeletedPlaylists(validIDs: validIDs)
        }
    }

    // MARK: - Sidebar (AURA Mint-Green Icons & Adaptive Selection Pill)

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                sidebarGroup("감상") {
                    SidebarNavItem(title: "홈", systemImage: "house", isSelected: activeSection == .home) {
                        nav.selectSection(.home)
                    }
                    SidebarQueueItem(isSelected: activeSection == .queue) {
                        nav.selectSection(.queue)
                    }
                }

                sidebarGroup("라이브러리") {
                    SidebarNavItem(title: "모든 곡 (\(library.tracks.count))", systemImage: "music.note", isSelected: activeSection == .songs) {
                        nav.selectSection(.songs)
                    }
                    SidebarNavItem(title: "앨범", systemImage: "square.stack", isSelected: activeSection == .albums) {
                        nav.selectSection(.albums)
                    }
                    SidebarNavItem(title: "아티스트", systemImage: "person.2", isSelected: activeSection == .artists) {
                        nav.selectSection(.artists)
                    }
                    SidebarNavItem(title: "폴더", systemImage: "folder", isSelected: activeSection == .folders) {
                        nav.selectSection(.folders)
                    }
                    SidebarNavItem(title: "즐겨찾기 (\(library.favorites.count))", systemImage: "heart", isSelected: activeSection == .favorites) {
                        nav.selectSection(.favorites)
                    }
                }

                sidebarGroup("연동 · 네트워크") {
                    // Google Drive 기능 보류 (임시 주석 처리)
                    // SidebarNavItem(title: "Google Drive", systemImage: "icloud", isSelected: activeSection == .drive) {
                    //     nav.selectSection(.drive)
                    // }
                    SidebarAppAudioItem(isSelected: activeSection == .appAudio) {
                        nav.selectSection(.appAudio)
                    }
                    SidebarNavItem(title: "캐스트 · 리모컨", systemImage: "airplayaudio", isSelected: activeSection == .network) {
                        nav.selectSection(.network)
                    }
                }

                sidebarGroup("플레이리스트") {
                    ForEach(library.playlists) { pl in
                        SidebarNavItem(
                            title: pl.name,
                            systemImage: "music.note.list",
                            isSelected: activeSection == .playlist(pl.id)
                        ) {
                            nav.selectSection(.playlist(pl.id))
                        }
                        .contextMenu {
                            Button("삭제", role: .destructive) { library.deletePlaylist(pl) }
                        }
                    }
                    Button {
                        showNewPlaylistAlert = true
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: "plus.circle")
                                .frame(width: 18, alignment: .center)
                                .foregroundStyle(AuraPalette.accent(scheme))
                            Text("새 플레이리스트…")
                                .foregroundColor(AuraPalette.accent(scheme))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .auraFont(.callout, weight: .medium)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                sidebarGroup("오디오 · 음향") {
                    SidebarNavItem(title: "이퀄라이저", systemImage: "slider.vertical.3", isSelected: activeSection == .equalizer) {
                        nav.selectSection(.equalizer)
                    }
                    SidebarNavItem(title: "SoX Resampler", systemImage: "waveform.path.ecg", isSelected: activeSection == .sox) {
                        nav.selectSection(.sox)
                    }
                    SidebarNavItem(title: "음향 효과", systemImage: "waveform", isSelected: activeSection == .effects) {
                        nav.selectSection(.effects)
                    }
                    SidebarNavItem(title: "오디오 출력", systemImage: "hifispeaker", isSelected: activeSection == .output) {
                        nav.selectSection(.output)
                    }
                }

                sidebarGroup("기록 · 관리") {
                    SidebarNavItem(title: "청취 통계", systemImage: "chart.bar", isSelected: activeSection == .stats) {
                        nav.selectSection(.stats)
                    }
                    SidebarSettingsItem(isSelected: activeSection == .settings) {
                        nav.selectSection(.settings)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 18)
        }
        .auraSoftScrollEdges()
    }

    @ViewBuilder
    private func sidebarGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .auraFont(.caption, weight: .semibold)
                .foregroundColor(.secondary)
                .padding(.horizontal, 10)
                .padding(.bottom, 3)
            content()
        }
    }

    // MARK: - Detail Switcher (LRU-capped scroll preservation for browse tabs; utility/meter tabs unmount cleanly when inactive)

    private static func isScrollPersistentSection(_ sec: SidebarSection) -> Bool {
        switch sec {
        case .home, .songs, .albums, .artists, .folders, .favorites, .queue, .playlist:
            return true
        case .appAudio, .network, .equalizer, .sox, .effects, .output, .stats, .settings:
            return false
        }
    }

    private var detailView: some View {
        let current = activeSection
        let keepCurrent = Self.isScrollPersistentSection(current)
        return ZStack {
            ForEach(visitedSections, id: \.self) { sec in
                let isActive = (sec == current)
                sectionView(for: sec)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(isActive ? 1 : 0)
                    .zIndex(isActive ? 1 : 0)
                    .allowsHitTesting(isActive)
                    .accessibilityHidden(!isActive)
            }
            if !keepCurrent {
                sectionView(for: current)
                    .id(current)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .zIndex(2)
            }
        }
    }

    @ViewBuilder
    private func sectionView(for section: SidebarSection) -> some View {
        switch section {
        case .home:
            HomeView(onOpenSection: { nav.selectSection($0) }, onShowInfo: { infoTrack = $0 }, onToast: { analysisToast = $0 })
        case .songs:
            AllSongsTabView(searchText: searchText, sortOrder: $sortOrder, onShowInfo: { infoTrack = $0 }, onToast: { analysisToast = $0 })
        case .albums:
            GroupBrowserView(mode: .album, searchText: searchText, onShowInfo: { infoTrack = $0 }, onToast: { analysisToast = $0 })
        case .artists:
            GroupBrowserView(mode: .artist, searchText: searchText, onShowInfo: { infoTrack = $0 }, onToast: { analysisToast = $0 })
        case .folders:
            FolderBrowserView(searchText: searchText, onShowInfo: { infoTrack = $0 }, onToast: { analysisToast = $0 })
        case .favorites:
            FavoritesTabView(searchText: searchText, sortOrder: $favoritesSortOrder, onShowInfo: { infoTrack = $0 }, onToast: { analysisToast = $0 })
        // Google Drive 기능 보류 (임시 주석 처리)
        // case .drive:
        //     GoogleDriveView()
        case .appAudio:
            AppAudioCaptureView()
        case .network:
            NetworkCastRemoteView()
        case .queue:
            QueueView()
        case .equalizer:
            EqualizerView()
        case .sox:
            SoxResamplerView()
        case .effects:
            SoundEffectsView()
        case .output:
            AudioOutputView()
        case .stats:
            ListeningStatsView(statsStore: library.statsStore)
        case .settings:
            SettingsView()
        case .playlist(let id):
            PlaylistTabView(playlistID: id, searchText: searchText, sortOrder: $sortOrder, onShowInfo: { infoTrack = $0 }, onToast: { analysisToast = $0 })
        }
    }

    private func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
        var handled = false
        for p in providers where p.hasItemConformingToTypeIdentifier("public.file-url") {
            handled = true
            p.loadItem(forTypeIdentifier: "public.file-url", options: nil) { item, _ in
                guard let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) {
                    DispatchQueue.main.async {
                        if isDir.boolValue {
                            if !library.folders.contains(url.path) {
                                library.folders.append(url.path)
                                library.rescanAll()
                            }
                        } else if LibraryManager.supportedExtensions.contains(url.pathExtension.lowercased()) {
                            let parent = url.deletingLastPathComponent().path
                            if !library.folders.contains(parent) {
                                library.folders.append(parent)
                                library.rescanAll()
                            }
                        }
                    }
                }
            }
        }
        return handled
    }
}

// MARK: - Home View

struct HomeView: View {
    @EnvironmentObject var library: LibraryManager
    @EnvironmentObject var player: AudioPlayer
    @Environment(\.colorScheme) var scheme

    let onOpenSection: (SidebarSection) -> Void
    let onShowInfo: (Track) -> Void
    let onToast: (String) -> Void
    @State private var showMixSheet = false
    @State private var mixName = ""
    @State private var mixGenre = ""
    @State private var mixFav = false
    @State private var mixUnheard = false
    @State private var mixHiRes = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("AURA")
                            .auraFont(.largeTitle, weight: .bold)
                        Text("로컬 고해상도 음악과 64-bit DSP 음향을 한곳에서 감상하세요.")
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    AuraGlassGroup(spacing: 8) {
                        HStack(spacing: 8) {
                            Button {
                                library.addFolderViaPanel()
                            } label: {
                                Label("음악 폴더 추가", systemImage: "folder.badge.plus")
                            }
                            .auraGlassProminentButton()

                            Button {
                                library.importFilesViaPanel { imported in
                                    if let first = imported.first {
                                        player.play(track: first, in: imported)
                                    }
                                }
                            } label: {
                                Label("파일 바로 열기", systemImage: "doc.badge.plus")
                            }
                            .auraGlassButton()
                        }
                    }
                }

                HomeScanSection(scanState: library.scanState, hasTracks: !library.tracks.isEmpty, onAddFolder: { library.addFolderViaPanel() }, onCancelScan: { library.cancelScan() })

                if !library.tracks.isEmpty {
                    if !library.recentTracks.isEmpty {
                        railSection(title: "최근 추가한 곡", tracks: library.recentTracks)
                    }
                    if !library.favoriteTracks.isEmpty {
                        railSection(title: "즐겨찾는 음악", tracks: Array(library.favoriteTracks.prefix(24)))
                    }
                    if !library.longTimeUnheardTracks.isEmpty {
                        railSection(title: "오랜만에 듣는 곡", tracks: library.longTimeUnheardTracks)
                    }
                    if !library.unheardTracks.isEmpty {
                        railSection(title: "아직 듣지 않은 곡", tracks: library.unheardTracks)
                    }
                    ForEach(library.customMixes) { rule in
                        let items = library.tracks(for: rule)
                        if !items.isEmpty {
                            railSection(title: rule.name, tracks: items, onDeleteRule: { library.deleteCustomMix(rule) })
                        }
                    }
                    Button {
                        showMixSheet = true
                    } label: {
                        Label("나만의 맞춤 모음 만들기", systemImage: "sparkles")
                    }
                    .auraGlassButton()
                }
            }
            .padding(24)
        }
        .auraSoftScrollEdges()
        .sheet(isPresented: $showMixSheet) {
            VStack(alignment: .leading, spacing: 14) {
                Text("나만의 맞춤 음악 모음").auraFont(.title2, weight: .bold)
                TextField("홈에 표시할 모음 이름", text: $mixName).textFieldStyle(.roundedBorder)
                TextField("장르 필터 (비우면 모든 장르)", text: $mixGenre).textFieldStyle(.roundedBorder)
                Toggle("즐겨찾는 곡만", isOn: $mixFav)
                Toggle("아직 듣지 않은 곡만", isOn: $mixUnheard)
                Toggle("Hi-Res / DSD 고해상도 곡만", isOn: $mixHiRes)
                HStack {
                    Spacer()
                    Button("취소") { showMixSheet = false }
                    Button("만들기") {
                        let name = mixName.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !name.isEmpty {
                            library.addCustomMix(CustomMixRule(
                                name: name,
                                genre: mixGenre,
                                favoriteOnly: mixFav,
                                unheardOnly: mixUnheard,
                                hiResOnly: mixHiRes
                            ))
                            mixName = ""; mixGenre = ""; mixFav = false; mixUnheard = false; mixHiRes = false
                            showMixSheet = false
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(22)
            .frame(width: 400)
        }
    }

    private func railSection(title: String, tracks: [Track], onDeleteRule: (() -> Void)? = nil) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).auraFont(.title2, weight: .bold)
                Spacer()
                if let onDeleteRule {
                    Button("모음 삭제", role: .destructive) { onDeleteRule() }
                        .buttonStyle(.plain)
                        .foregroundColor(.secondary)
                        .padding(.trailing, 8)
                }
                Button("전체 재생") {
                    if let first = tracks.first { player.play(track: first, in: tracks) }
                }
                .buttonStyle(.plain)
                .foregroundColor(AuraPalette.accent(scheme))
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(tracks) { track in
                        VStack(alignment: .leading, spacing: 6) {
                            ArtworkView(track: track, size: 136, cornerRadius: 12)
                            Text(track.title)
                                .auraFont(.callout, weight: .medium)
                                .lineLimit(1)
                            Text(track.artist)
                                .auraFont(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                        .frame(width: 136)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            player.play(track: track, in: tracks)
                        }
                        .contextMenu {
                            TrackContextMenu(track: track, queue: tracks, onShowInfo: onShowInfo, onToast: onToast)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Track List & Row

struct TrackListView: View {
    let title: String
    let tracks: [Track]
    @Binding var sortOrder: SortOrder
    let showSort: Bool
    var playlist: Playlist? = nil
    let onShowInfo: (Track) -> Void
    let onToast: (String) -> Void

    @EnvironmentObject var player: AudioPlayer
    @EnvironmentObject var library: LibraryManager
    @Environment(\.colorScheme) var scheme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).auraFont(.largeTitle, weight: .bold)
                    Text("\(tracks.count)곡").auraFont(.caption).foregroundColor(.secondary)
                }
                Spacer()
                if showSort {
                    Picker("정렬", selection: $sortOrder) {
                        ForEach(SortOrder.allCases, id: \.self) { order in
                            Text(order.displayName).tag(order)
                        }
                    }
                    .frame(width: 175)
                }
                if !tracks.isEmpty {
                    AuraGlassGroup(spacing: 8) {
                        HStack(spacing: 8) {
                            Button {
                                library.analyzeReplayGain(tracks: tracks) { msg in
                                    onToast(msg)
                                    player.updateReplayGain(for: player.currentTrack)
                                }
                            } label: {
                                Label("ReplayGain 일괄 분석", systemImage: "waveform.badge.magnifyingglass")
                            }
                            .auraGlassButton()
                            .disabled(library.isBatchAnalyzing)

                            Button {
                                if let first = tracks.first { player.play(track: first, in: tracks) }
                            } label: {
                                Label("전체 재생", systemImage: "play.fill")
                            }
                            .auraGlassProminentButton()
                        }
                    }
                }
            }
            .padding(20)

            Divider()

            if tracks.isEmpty {
                VStack(spacing: 10) {
                    Text("표시할 곡이 없습니다.").foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    List {
                        ForEach(tracks) { track in
                            TrackRowView(
                                track: track,
                                isCurrent: player.currentTrack?.path == track.path,
                                isPlaying: player.isPlaying && player.currentTrack?.path == track.path,
                                isFavorite: library.isFavorite(track),
                                onToggleFavorite: { library.toggleFavorite(track) }
                            )
                            .id(track.id)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                player.play(track: track, in: tracks)
                            }
                            .contextMenu {
                                TrackContextMenu(track: track, queue: tracks, onShowInfo: onShowInfo, onToast: onToast)
                                if let pl = playlist {
                                    Divider()
                                    Button("플레이리스트에서 제거", role: .destructive) {
                                        if let idx = tracks.firstIndex(where: { $0.path == track.path }) {
                                            library.removeTrack(at: idx, from: pl)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.inset)
                    .scrollContentBackground(.hidden)
                    .auraSoftScrollEdges()
                    .onChange(of: sortOrder) { _, _ in
                        if let first = tracks.first {
                            proxy.scrollTo(first.id, anchor: .top)
                        }
                    }
                }
            }
        }
    }
}

struct TrackRowView: View {
    let track: Track
    let isCurrent: Bool
    let isPlaying: Bool
    let isFavorite: Bool
    let onToggleFavorite: () -> Void
    @Environment(\.colorScheme) var scheme
    @Environment(\.auraFontScale) var fontScale

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(track: track, size: 44, cornerRadius: 7)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if isCurrent {
                        Image(systemName: isPlaying ? "speaker.wave.2.fill" : "pause.fill")
                            .font(.system(size: 11.5 * fontScale))
                            .foregroundColor(AuraPalette.accent(scheme))
                    }
                    Text(track.title)
                        .font(.system(size: 14.5 * fontScale, weight: isCurrent ? .semibold : .medium))
                        .foregroundColor(isCurrent ? AuraPalette.accent(scheme) : .primary)
                        .lineLimit(1)
                }
                Text("\(track.artist) · \(track.album)")
                    .font(.system(size: 12 * fontScale))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if !track.formatBadge.isEmpty {
                let badgeColor = AuraPalette.mint(scheme)
                Text(track.formatBadge)
                    .font(.system(size: 11 * fontScale, weight: track.isHiRes ? .semibold : .regular).monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(track.isHiRes ? AuraPalette.badgeBg(badgeColor, scheme: scheme) : Color.primary.opacity(scheme == .dark ? 0.09 : 0.07))
                    .foregroundColor(track.isHiRes ? badgeColor : .secondary)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }

            Button(action: onToggleFavorite) {
                Image(systemName: isFavorite ? "heart.fill" : "heart")
                    .font(.system(size: 12.5 * fontScale))
                    .foregroundColor(isFavorite ? AuraPalette.danger(scheme) : .secondary.opacity(0.7))
            }
            .buttonStyle(.plain)

            Text(TimeFormat.string(track.duration))
                .font(.system(size: 12 * fontScale).monospacedDigit())
                .foregroundColor(.secondary)
                .frame(width: max(46, 44 * fontScale), alignment: .trailing)
        }
        .padding(.vertical, 3)
    }
}

struct TrackContextMenu: View {
    let track: Track
    let queue: [Track]
    let onShowInfo: (Track) -> Void
    let onToast: (String) -> Void

    @EnvironmentObject var player: AudioPlayer
    @EnvironmentObject var library: LibraryManager
    // Google Drive 기능 보류 (임시 주석 처리)
    // @EnvironmentObject var drive: DriveManager

    var body: some View {
        Button("지금 재생") { player.play(track: track, in: queue) }
        Button("다음 곡으로 예약") { player.enqueueNext(track) }
        Button(library.isFavorite(track) ? "즐겨찾기 해제" : "즐겨찾기 추가") {
            library.toggleFavorite(track)
        }
        if !library.playlists.isEmpty {
            Menu("플레이리스트에 추가") {
                ForEach(library.playlists) { pl in
                    Button(pl.name) { library.addTrack(track, to: pl) }
                }
            }
        }
        /* Google Drive 기능 보류 (임시 주석 처리)
        if track.isDrive {
            Divider()
            if drive.isOffline(track) {
                Button("오프라인 사본 삭제", role: .destructive) { drive.deleteOfflineCopy(for: track) }
            } else {
                Button("오프라인 보관") {
                    drive.downloadOffline(
                        tracks: [track],
                        quotaMB: library.config.offlineQuotaMB,
                        autoClean: library.config.offlineAutoClean
                    )
                }
            }
        }
        */
        Divider()
        Button("ReplayGain 음량 분석") {
            library.analyzeReplayGain(tracks: [track]) { msg in
                onToast(msg)
                player.updateReplayGain(for: player.currentTrack)
            }
        }
        Button("곡 정보") { onShowInfo(track) }
        Button("라이브러리에서 숨기기") { library.hideTrack(track) }
        if !track.isDrive {
            Button("Finder에서 보기") {
                NSWorkspace.shared.activateFileViewerSelecting([track.url])
            }
        }
    }
}

// MARK: - Hierarchical Subfolder Browser

struct FolderBrowserView: View {
    let searchText: String
    let onShowInfo: (Track) -> Void
    let onToast: (String) -> Void

    @EnvironmentObject var library: LibraryManager
    @EnvironmentObject var player: AudioPlayer
    @EnvironmentObject var nav: AppNavigationHistory
    @Environment(\.colorScheme) var scheme

    @State private var sortOrder: SortOrder = .trackNumber
    @AppStorage("aura.layout.folder") private var layoutModeRaw: String = BrowserLayoutMode.grid.rawValue
    @AppStorage("aura.sort.folder") private var folderSortRaw: String = CollectionSortOrder.nameAsc.rawValue

    private var currentPath: String? { nav.folderPath }

    private func setCurrentPath(_ path: String?) {
        nav.openFolder(path)
    }

    private var layoutMode: BrowserLayoutMode {
        BrowserLayoutMode(rawValue: layoutModeRaw) ?? .grid
    }

    private var folderSort: CollectionSortOrder {
        CollectionSortOrder(rawValue: folderSortRaw) ?? .nameAsc
    }

    private struct SubfolderItem: Identifiable {
        var id: String { path }
        let path: String
        let name: String
        let childFolderCount: Int
        let totalTrackCount: Int
        let latestAddedAt: Date
        let sampleTrack: Track?
    }

    private func sortSubfolders(_ items: [SubfolderItem]) -> [SubfolderItem] {
        let keyed = items.map { (item: $0, lower: $0.name.lowercased()) }
        switch folderSort {
        case .nameAsc:
            return keyed.sorted { $0.lower < $1.lower }.map(\.item)
        case .nameDesc:
            return keyed.sorted { $0.lower > $1.lower }.map(\.item)
        case .countDesc:
            return keyed.sorted {
                $0.item.totalTrackCount != $1.item.totalTrackCount
                    ? $0.item.totalTrackCount > $1.item.totalTrackCount
                    : $0.lower < $1.lower
            }.map(\.item)
        case .countAsc:
            return keyed.sorted {
                $0.item.totalTrackCount != $1.item.totalTrackCount
                    ? $0.item.totalTrackCount < $1.item.totalTrackCount
                    : $0.lower < $1.lower
            }.map(\.item)
        case .recentDesc:
            return keyed.sorted {
                $0.item.latestAddedAt != $1.item.latestAddedAt
                    ? $0.item.latestAddedAt > $1.item.latestAddedAt
                    : $0.lower < $1.lower
            }.map(\.item)
        case .recentAsc:
            return keyed.sorted {
                $0.item.latestAddedAt != $1.item.latestAddedAt
                    ? $0.item.latestAddedAt < $1.item.latestAddedAt
                    : $0.lower < $1.lower
            }.map(\.item)
        }
    }

    private func normalizedPath(_ raw: String) -> String {
        var p = raw
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }

    private var rootPaths: [String] {
        let configured = library.folders.map(normalizedPath)
        if !configured.isEmpty { return configured }
        let idx = library.folderIndex
        return idx.directTracks.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private func activeRoot(for path: String) -> String? {
        let norm = normalizedPath(path)
        return rootPaths
            .filter { norm == $0 || norm.hasPrefix($0 + "/") }
            .max(by: { $0.count < $1.count })
    }

    private func breadcrumbs(for path: String) -> [(title: String, path: String)] {
        let norm = normalizedPath(path)
        guard let root = activeRoot(for: norm) else {
            return [(URL(fileURLWithPath: norm).lastPathComponent, norm)]
        }
        var crumbs: [(String, String)] = [(URL(fileURLWithPath: root).lastPathComponent, root)]
        if norm.count > root.count {
            let rel = String(norm.dropFirst(root.count + 1))
            var accum = root
            for comp in rel.split(separator: "/").map(String.init) {
                accum += "/" + comp
                crumbs.append((comp, accum))
            }
        }
        return crumbs
    }

    private func parentPath(of path: String) -> String? {
        let norm = normalizedPath(path)
        if let root = activeRoot(for: norm), norm == root {
            return rootPaths.count > 1 ? nil : nil
        }
        let parent = normalizedPath((norm as NSString).deletingLastPathComponent)
        if parent == norm || parent.isEmpty { return nil }
        if let root = activeRoot(for: norm), !parent.hasPrefix(root) {
            return nil
        }
        return parent
    }

    private func matchesQuery(_ track: Track, q: String) -> Bool {
        guard !q.isEmpty else { return true }
        return track.title.lowercased().contains(q)
            || track.artist.lowercased().contains(q)
            || track.album.lowercased().contains(q)
            || track.folder.lowercased().contains(q)
            || URL(fileURLWithPath: track.path).lastPathComponent.lowercased().contains(q)
    }

    /// Lazily collects all tracks inside a folder subtree ONLY when the user clicks Play or Analyze (never during UI rendering!).
    private func collectSubtreeTracks(in dirPath: String) -> [Track] {
        let norm = normalizedPath(dirPath)
        let prefix = norm == "/" ? "/" : norm + "/"
        let matched = library.tracks.filter { !$0.isDrive && $0.path.hasPrefix(prefix) }
        return library.sorted(matched, by: .trackNumber)
    }

    private func buildRootItems(query q: String) -> [SubfolderItem] {
        let idx = library.folderIndex
        let items: [SubfolderItem] = rootPaths.compactMap { root in
            let name = URL(fileURLWithPath: root).lastPathComponent
            let total = idx.subtreeTrackCount[root] ?? 0
            if !q.isEmpty && !name.lowercased().contains(q) && total == 0 { return nil }
            return SubfolderItem(
                path: root,
                name: name,
                childFolderCount: idx.childDirs[root]?.count ?? 0,
                totalTrackCount: total,
                latestAddedAt: idx.subtreeLatestAddedAt[root] ?? .distantPast,
                sampleTrack: idx.sampleTrack[root]
            )
        }
        return sortSubfolders(items)
    }

    /// O(1) lookup via pre-indexed FolderTreeIndex when search is empty (0.01ms even for 10,000+ tracks!).
    private func buildChildren(in dirPath: String, query q: String) -> (subfolders: [SubfolderItem], directTracks: [Track], totalSubtreeCount: Int) {
        let norm = normalizedPath(dirPath)
        let idx = library.folderIndex

        if q.isEmpty {
            let childPaths = idx.childDirs[norm] ?? []
            let subfolders = sortSubfolders(childPaths.map { childPath in
                SubfolderItem(
                    path: childPath,
                    name: URL(fileURLWithPath: childPath).lastPathComponent,
                    childFolderCount: idx.childDirs[childPath]?.count ?? 0,
                    totalTrackCount: idx.subtreeTrackCount[childPath] ?? 0,
                    latestAddedAt: idx.subtreeLatestAddedAt[childPath] ?? .distantPast,
                    sampleTrack: idx.sampleTrack[childPath]
                )
            })
            let direct = library.sorted(idx.directTracks[norm] ?? [], by: sortOrder)
            let totalCount = idx.subtreeTrackCount[norm] ?? direct.count
            return (subfolders, direct, totalCount)
        }

        // Search mode: filter immediate subfolders & direct tracks cleanly
        let childPaths = idx.childDirs[norm] ?? []
        let subfolders = sortSubfolders(childPaths.compactMap { childPath in
            let name = URL(fileURLWithPath: childPath).lastPathComponent
            if name.lowercased().contains(q) {
                return SubfolderItem(
                    path: childPath,
                    name: name,
                    childFolderCount: idx.childDirs[childPath]?.count ?? 0,
                    totalTrackCount: idx.subtreeTrackCount[childPath] ?? 0,
                    latestAddedAt: idx.subtreeLatestAddedAt[childPath] ?? .distantPast,
                    sampleTrack: idx.sampleTrack[childPath]
                )
            }
            let prefix = childPath + "/"
            let matchingTracks = library.tracks.filter { !$0.isDrive && $0.path.hasPrefix(prefix) && matchesQuery($0, q: q) }
            if matchingTracks.isEmpty { return nil }
            return SubfolderItem(
                path: childPath,
                name: name,
                childFolderCount: idx.childDirs[childPath]?.count ?? 0,
                totalTrackCount: matchingTracks.count,
                latestAddedAt: matchingTracks.map(\.addedAt).max() ?? .distantPast,
                sampleTrack: matchingTracks.first
            )
        })
        let direct = library.sorted((idx.directTracks[norm] ?? []).filter { matchesQuery($0, q: q) }, by: sortOrder)
        let total = direct.count + subfolders.reduce(0) { $0 + $1.totalTrackCount }
        return (subfolders, direct, total)
    }

    var body: some View {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        VStack(spacing: 0) {
            if let dir = currentPath {
                let content = buildChildren(in: dir, query: q)
                let crumbs = breadcrumbs(for: dir)

                // Header + Breadcrumbs
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        if let up = parentPath(of: dir) {
                            Button {
                                setCurrentPath(up)
                            } label: {
                                Label("상위 폴더", systemImage: "chevron.left")
                            }
                            .auraGlassButton()
                            .controlSize(.small)
                        } else if rootPaths.count > 1 {
                            Button {
                                setCurrentPath(nil)
                            } label: {
                                Label("전체 폴더", systemImage: "chevron.left")
                            }
                            .auraGlassButton()
                            .controlSize(.small)
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 5) {
                                if rootPaths.count > 1 {
                                    Button("전체 폴더") { setCurrentPath(nil) }
                                        .buttonStyle(.plain)
                                        .auraFont(.caption)
                                        .foregroundColor(.secondary)
                                    Image(systemName: "chevron.right")
                                        .auraFont(.caption2)
                                        .foregroundColor(.secondary.opacity(0.7))
                                }
                                ForEach(Array(crumbs.enumerated()), id: \.offset) { idx, crumb in
                                    if idx > 0 {
                                        Image(systemName: "chevron.right")
                                            .auraFont(.caption2)
                                            .foregroundColor(.secondary.opacity(0.7))
                                    }
                                    Button(crumb.title) {
                                        setCurrentPath(crumb.path)
                                    }
                                    .buttonStyle(.plain)
                                    .auraFont(.caption, weight: idx == crumbs.count - 1 ? .semibold : .regular)
                                    .foregroundColor(idx == crumbs.count - 1 ? AuraPalette.accent(scheme) : .secondary)
                                }
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                    }

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(URL(fileURLWithPath: dir).lastPathComponent)
                                .auraFont(.largeTitle, weight: .bold)
                                .lineLimit(1)
                            Text(folderSummaryText(subfolders: content.subfolders.count, direct: content.directTracks.count, total: content.totalSubtreeCount))
                                .auraFont(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        if !content.subfolders.isEmpty {
                            Picker("폴더 정렬", selection: $folderSortRaw) {
                                ForEach(CollectionSortOrder.allCases, id: \.self) { order in
                                    Text(order.displayName).tag(order.rawValue)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 155)

                            Picker("보기 방식", selection: $layoutModeRaw) {
                                ForEach(BrowserLayoutMode.allCases, id: \.self) { m in
                                    Image(systemName: m.systemImage)
                                        .help(m.displayName)
                                        .tag(m.rawValue)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 72)
                        }
                        if !content.directTracks.isEmpty {
                            Picker("곡 정렬", selection: $sortOrder) {
                                ForEach(SortOrder.allCases, id: \.self) { order in
                                    Text(order.displayName).tag(order)
                                }
                            }
                            .frame(width: 170)
                        }
                        if content.totalSubtreeCount > 0 {
                            AuraGlassGroup(spacing: 8) {
                                HStack(spacing: 8) {
                                    Button {
                                        let all = collectSubtreeTracks(in: dir)
                                        library.analyzeReplayGain(tracks: all) { msg in
                                            onToast(msg)
                                            player.updateReplayGain(for: player.currentTrack)
                                        }
                                    } label: {
                                        Label("ReplayGain 분석", systemImage: "waveform.badge.magnifyingglass")
                                    }
                                    .auraGlassButton()
                                    .disabled(library.isBatchAnalyzing)

                                    Button {
                                        let target = content.directTracks.isEmpty ? collectSubtreeTracks(in: dir) : content.directTracks
                                        if let first = target.first {
                                            player.play(track: first, in: target)
                                        }
                                    } label: {
                                        Label(content.directTracks.isEmpty ? "하위 폴더 전체 재생" : "이 폴더 재생", systemImage: "play.fill")
                                    }
                                    .auraGlassProminentButton()

                                    if !content.directTracks.isEmpty && !content.subfolders.isEmpty {
                                        Button {
                                            let all = collectSubtreeTracks(in: dir)
                                            if let first = all.first {
                                                player.play(track: first, in: all)
                                            }
                                        } label: {
                                            Label("하위 포함 재생", systemImage: "play.square.stack")
                                        }
                                        .auraGlassButton()
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 18)
                .padding(.bottom, 14)

                Divider()

                if content.subfolders.isEmpty && content.directTracks.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "folder")
                            .auraFont(.largeTitle)
                            .foregroundColor(.secondary)
                        Text("이 폴더에 표시할 하위 폴더나 곡이 없습니다.")
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 20) {
                                Color.clear.frame(height: 0).id("folder-scroll-top")

                                if !content.subfolders.isEmpty {
                                    VStack(alignment: .leading, spacing: 12) {
                                        Text("하위 폴더 (\(content.subfolders.count))")
                                            .auraFont(.headline)
                                            .foregroundColor(.secondary)

                                        if layoutMode == .grid {
                                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 164), spacing: 16)], spacing: 16) {
                                                ForEach(content.subfolders) { sf in
                                                    folderTile(sf)
                                                }
                                            }
                                        } else {
                                            LazyVStack(spacing: 4) {
                                                ForEach(content.subfolders) { sf in
                                                    folderListRow(sf)
                                                }
                                            }
                                            .padding(8)
                                            .auraContentCard(cornerRadius: 16)
                                        }
                                    }
                                }

                                if !content.directTracks.isEmpty {
                                    VStack(alignment: .leading, spacing: 8) {
                                        if !content.subfolders.isEmpty {
                                            Text("이 폴더의 곡 (\(content.directTracks.count))")
                                                .auraFont(.headline)
                                                .foregroundColor(.secondary)
                                                .padding(.top, 4)
                                        }
                                        LazyVStack(spacing: 2) {
                                            ForEach(content.directTracks) { track in
                                                TrackRowView(
                                                    track: track,
                                                    isCurrent: player.currentTrack?.path == track.path,
                                                    isPlaying: player.isPlaying && player.currentTrack?.path == track.path,
                                                    isFavorite: library.isFavorite(track),
                                                    onToggleFavorite: { library.toggleFavorite(track) }
                                                )
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 4)
                                                .background(
                                                    player.currentTrack?.path == track.path
                                                        ? AuraPalette.accent(scheme).opacity(0.12)
                                                        : Color.clear,
                                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                )
                                                .contentShape(Rectangle())
                                                .onTapGesture {
                                                    player.play(track: track, in: content.directTracks)
                                                }
                                                .contextMenu {
                                                    TrackContextMenu(track: track, queue: content.directTracks, onShowInfo: onShowInfo, onToast: onToast)
                                                }
                                            }
                                        }
                                        .padding(8)
                                        .auraContentCard(cornerRadius: 16)
                                    }
                                }
                            }
                            .padding(24)
                        }
                        .auraSoftScrollEdges()
                        .onChange(of: currentPath) { _, _ in
                            proxy.scrollTo("folder-scroll-top", anchor: .top)
                        }
                    }
                }
            } else {
                // Root folder chooser (multiple music roots or empty state)
                let roots = buildRootItems(query: q)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            Color.clear.frame(height: 0).id("folder-root-top")

                            HStack(spacing: 10) {
                                Text("폴더 (\(roots.count))")
                                    .auraFont(.largeTitle, weight: .bold)
                                Spacer()
                                if !roots.isEmpty {
                                    Picker("폴더 정렬", selection: $folderSortRaw) {
                                        ForEach(CollectionSortOrder.allCases, id: \.self) { order in
                                            Text(order.displayName).tag(order.rawValue)
                                        }
                                    }
                                    .labelsHidden()
                                    .frame(width: 155)

                                    Picker("보기 방식", selection: $layoutModeRaw) {
                                        ForEach(BrowserLayoutMode.allCases, id: \.self) { m in
                                            Image(systemName: m.systemImage)
                                                .help(m.displayName)
                                                .tag(m.rawValue)
                                        }
                                    }
                                    .pickerStyle(.segmented)
                                    .labelsHidden()
                                    .frame(width: 72)
                                }
                                Button {
                                    library.addFolderViaPanel()
                                } label: {
                                    Label("음악 폴더 추가", systemImage: "folder.badge.plus")
                                }
                                .auraGlassButton()
                            }

                            if roots.isEmpty {
                                VStack(spacing: 12) {
                                    Image(systemName: "folder.badge.plus")
                                        .font(.system(size: 44))
                                        .foregroundColor(AuraPalette.mint(scheme))
                                    Text("등록된 음악 폴더가 없습니다.")
                                        .foregroundColor(.secondary)
                                    Button("음악 폴더 추가하기") {
                                        library.addFolderViaPanel()
                                    }
                                    .auraGlassProminentButton()
                                }
                                .frame(maxWidth: .infinity)
                                .padding(44)
                                .auraContentCard(cornerRadius: 20)
                            } else if layoutMode == .grid {
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 176), spacing: 16)], spacing: 18) {
                                    ForEach(roots) { root in
                                        folderTile(root)
                                    }
                                }
                            } else {
                                LazyVStack(spacing: 4) {
                                    ForEach(roots) { root in
                                        folderListRow(root)
                                    }
                                }
                                .padding(8)
                                .auraContentCard(cornerRadius: 16)
                            }
                        }
                        .padding(24)
                    }
                    .auraSoftScrollEdges()
                    .onChange(of: currentPath) { _, _ in
                        proxy.scrollTo("folder-root-top", anchor: .top)
                    }
                }
            }
        }
        .onAppear {
            if currentPath == nil && rootPaths.count == 1 {
                nav.setInitialFolderIfUnset(rootPaths[0])
            }
        }
        .onChange(of: library.folders) { _, _ in
            if let cur = currentPath, activeRoot(for: cur) == nil {
                setCurrentPath(rootPaths.count == 1 ? rootPaths[0] : nil)
            } else if currentPath == nil && rootPaths.count == 1 {
                nav.setInitialFolderIfUnset(rootPaths[0])
            }
        }
    }

    private func folderSummaryText(subfolders: Int, direct: Int, total: Int) -> String {
        var parts: [String] = []
        if subfolders > 0 { parts.append("하위 폴더 \(subfolders)개") }
        if direct > 0 { parts.append("현재 폴더 \(direct)곡") }
        if subfolders > 0 { parts.append("전체 \(total)곡") }
        return parts.isEmpty ? "비어 있음" : parts.joined(separator: " · ")
    }

    private func folderTile(_ item: SubfolderItem) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .bottomTrailing) {
                AsyncFolderArtworkView(dirPath: item.path, fallbackTrack: item.sampleTrack, size: 164)

                Image(systemName: "folder.fill")
                    .auraFont(.caption, weight: .semibold)
                    .foregroundColor(.white)
                    .padding(6)
                    .background(Color.black.opacity(0.55), in: Circle())
                    .padding(8)
            }
            Text(item.name)
                .auraFont(.callout, weight: .semibold)
                .lineLimit(1)
            Text(item.childFolderCount > 0 ? "하위 폴더 \(item.childFolderCount)개 · \(item.totalTrackCount)곡" : "\(item.totalTrackCount)곡")
                .auraFont(.caption)
                .foregroundColor(.secondary)
        }
        .frame(width: 164, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture {
            setCurrentPath(item.path)
        }
        .contextMenu {
            folderContextMenu(item)
        }
    }

    private func folderListRow(_ item: SubfolderItem) -> some View {
        HStack(spacing: 14) {
            ZStack(alignment: .bottomTrailing) {
                AsyncFolderArtworkView(dirPath: item.path, fallbackTrack: item.sampleTrack, size: 52)
                Image(systemName: "folder.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(3)
                    .background(Color.black.opacity(0.6), in: Circle())
                    .padding(2)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name)
                    .auraFont(.body, weight: .semibold)
                    .lineLimit(1)
                Text(item.childFolderCount > 0 ? "하위 폴더 \(item.childFolderCount)개 · \(item.totalTrackCount)곡" : "\(item.totalTrackCount)곡")
                    .auraFont(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .auraFont(.caption, weight: .semibold)
                .foregroundColor(.secondary.opacity(0.65))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture {
            setCurrentPath(item.path)
        }
        .contextMenu {
            folderContextMenu(item)
        }
    }

    @ViewBuilder
    private func folderContextMenu(_ item: SubfolderItem) -> some View {
        Button("이 폴더 전체 재생") {
            let all = collectSubtreeTracks(in: item.path)
            if let first = all.first {
                player.play(track: first, in: all)
            }
        }
        Button("ReplayGain 일괄 분석") {
            let all = collectSubtreeTracks(in: item.path)
            library.analyzeReplayGain(tracks: all) { msg in
                onToast(msg)
                player.updateReplayGain(for: player.currentTrack)
            }
        }
        Divider()
        Button("Finder에서 보기") {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
        }
    }
}

// MARK: - Album / Artist Group Browser

enum GroupMode: String {
    case album, artist, folder
    var title: String {
        switch self {
        case .album: return "앨범"
        case .artist: return "아티스트"
        case .folder: return "폴더"
        }
    }
}

struct GroupBrowserView: View {
    let mode: GroupMode
    let searchText: String
    let onShowInfo: (Track) -> Void
    let onToast: (String) -> Void

    @EnvironmentObject var library: LibraryManager
    @EnvironmentObject var nav: AppNavigationHistory
    @Environment(\.colorScheme) var scheme

    @State private var sortOrder: SortOrder = .trackNumber
    @State private var layoutMode: BrowserLayoutMode = .grid
    @State private var collectionSort: CollectionSortOrder = .nameAsc
    @State private var didLoadPrefs = false

    private var selectedGroup: String? {
        mode == .album ? nav.selectedAlbum : nav.selectedArtist
    }

    private func setSelectedGroup(_ key: String?) {
        if mode == .album {
            nav.openAlbum(key)
        } else {
            nav.openArtist(key)
        }
    }

    private var layoutPrefKey: String { "aura.layout.\(mode.rawValue)" }
    private var sortPrefKey: String { "aura.sort.\(mode.rawValue)" }

    private var grouped: [(key: String, tracks: [Track])] {
        let base: [(key: String, tracks: [Track])]
        switch mode {
        case .album: base = library.groupedAlbums()
        case .artist: base = library.groupedArtists()
        case .folder: base = library.groupedAlbums()
        }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = q.isEmpty ? base : base.filter { $0.key.lowercased().contains(q) }
        switch collectionSort {
        case .nameAsc:
            // library.groupedAlbums()/groupedArtists() are already pre-sorted by lowercased ascending (O(1) fast path!)
            return filtered
        case .nameDesc:
            return filtered.reversed()
        case .countDesc:
            let keyed = filtered.map { (group: $0, lower: $0.key.lowercased()) }
            return keyed.sorted {
                $0.group.tracks.count != $1.group.tracks.count
                    ? $0.group.tracks.count > $1.group.tracks.count
                    : $0.lower < $1.lower
            }.map(\.group)
        case .countAsc:
            let keyed = filtered.map { (group: $0, lower: $0.key.lowercased()) }
            return keyed.sorted {
                $0.group.tracks.count != $1.group.tracks.count
                    ? $0.group.tracks.count < $1.group.tracks.count
                    : $0.lower < $1.lower
            }.map(\.group)
        case .recentDesc:
            let keyed: [(group: (key: String, tracks: [Track]), date: Date, lower: String)] = filtered.map { g in
                let latest = g.tracks.reduce(Date.distantPast) { max($0, $1.addedAt) }
                return (group: g, date: latest, lower: g.key.lowercased())
            }
            return keyed.sorted { lhs, rhs in
                if lhs.date != rhs.date { return lhs.date > rhs.date }
                return lhs.lower < rhs.lower
            }.map(\.group)
        case .recentAsc:
            let keyed: [(group: (key: String, tracks: [Track]), date: Date, lower: String)] = filtered.map { g in
                let latest = g.tracks.reduce(Date.distantPast) { max($0, $1.addedAt) }
                return (group: g, date: latest, lower: g.key.lowercased())
            }
            return keyed.sorted { lhs, rhs in
                if lhs.date != rhs.date { return lhs.date < rhs.date }
                return lhs.lower < rhs.lower
            }.map(\.group)
        }
    }

    var body: some View {
        let items = grouped
        let activeMatch = selectedGroup.flatMap { name in items.first(where: { $0.key == name }) }
        let showingDetail = activeMatch != nil

        ZStack {
            // Keep collection ScrollView mounted underneath detail so returning preserves exact scroll offset
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 10) {
                        Text("\(mode.title) (\(items.count))")
                            .auraFont(.largeTitle, weight: .bold)
                        Spacer()
                        Picker("정렬", selection: $collectionSort) {
                            ForEach(CollectionSortOrder.allCases, id: \.self) { order in
                                Text(order.displayName).tag(order)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 165)

                        Picker("보기 방식", selection: $layoutMode) {
                            ForEach(BrowserLayoutMode.allCases, id: \.self) { m in
                                Image(systemName: m.systemImage)
                                    .help(m.displayName)
                                    .tag(m)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 72)
                    }

                    if layoutMode == .grid {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 156), spacing: 16)], spacing: 18) {
                            ForEach(items, id: \.key) { group in
                                VStack(alignment: .leading, spacing: 6) {
                                    ArtworkView(track: group.tracks.first, size: 156, cornerRadius: 12)
                                    Text(group.key)
                                        .auraFont(.callout, weight: .semibold)
                                        .lineLimit(1)
                                    Text(groupSubtitle(group))
                                        .auraFont(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                                .contentShape(Rectangle())
                                .onTapGesture { setSelectedGroup(group.key) }
                                .contextMenu { groupContextMenu(group) }
                            }
                        }
                    } else {
                        LazyVStack(spacing: 4) {
                            ForEach(items, id: \.key) { group in
                                HStack(spacing: 14) {
                                    ArtworkView(track: group.tracks.first, size: 52, cornerRadius: 8)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(group.key)
                                            .auraFont(.body, weight: .semibold)
                                            .lineLimit(1)
                                        Text(groupSubtitle(group))
                                            .auraFont(.caption)
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .auraFont(.caption, weight: .semibold)
                                        .foregroundColor(.secondary.opacity(0.65))
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .contentShape(Rectangle())
                                .onTapGesture { setSelectedGroup(group.key) }
                                .contextMenu { groupContextMenu(group) }
                            }
                        }
                        .padding(8)
                        .auraContentCard(cornerRadius: 16)
                    }
                }
                .padding(24)
            }
            .auraSoftScrollEdges()
            .opacity(showingDetail ? 0 : 1)
            .allowsHitTesting(!showingDetail)
            .accessibilityHidden(showingDetail)

            if let match = activeMatch {
                VStack(spacing: 0) {
                    HStack {
                        Button {
                            setSelectedGroup(nil)
                        } label: {
                            Label("\(mode.title) 목록으로", systemImage: "chevron.left")
                        }
                        .auraGlassButton()
                        .controlSize(.small)
                        Spacer()
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)

                    TrackListView(
                        title: match.key,
                        tracks: library.sorted(match.tracks, by: sortOrder),
                        sortOrder: $sortOrder,
                        showSort: true,
                        onShowInfo: onShowInfo,
                        onToast: onToast
                    )
                }
                // Unique identity per selected album/artist ensures entering a sub-album ALWAYS starts at the very top
                .id(match.key)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            guard !didLoadPrefs else { return }
            didLoadPrefs = true
            if let rawL = UserDefaults.standard.string(forKey: layoutPrefKey),
               let parsedL = BrowserLayoutMode(rawValue: rawL) {
                layoutMode = parsedL
            }
            if let rawS = UserDefaults.standard.string(forKey: sortPrefKey),
               let parsedS = CollectionSortOrder(rawValue: rawS) {
                collectionSort = parsedS
            }
        }
        .onChange(of: layoutMode) { _, newValue in
            UserDefaults.standard.set(newValue.rawValue, forKey: layoutPrefKey)
        }
        .onChange(of: collectionSort) { _, newValue in
            UserDefaults.standard.set(newValue.rawValue, forKey: sortPrefKey)
        }
    }

    private func groupSubtitle(_ group: (key: String, tracks: [Track])) -> String {
        if mode == .album, let artist = group.tracks.first?.artist, !artist.isEmpty {
            return "\(artist) · \(group.tracks.count)곡"
        }
        return "\(group.tracks.count)곡"
    }

    @ViewBuilder
    private func groupContextMenu(_ group: (key: String, tracks: [Track])) -> some View {
        GroupContextMenu(tracks: group.tracks, onToast: onToast)
    }
}

private struct GroupContextMenu: View {
    let tracks: [Track]
    let onToast: (String) -> Void
    @EnvironmentObject var player: AudioPlayer
    @EnvironmentObject var library: LibraryManager

    var body: some View {
        Button("전체 재생") {
            if let first = tracks.first {
                player.play(track: first, in: tracks)
            }
        }
        Button("ReplayGain 일괄 분석") {
            library.analyzeReplayGain(tracks: tracks) { msg in
                onToast(msg)
                player.updateReplayGain(for: player.currentTrack)
            }
        }
    }
}

// MARK: - Queue View

struct QueueView: View {
    @EnvironmentObject var player: AudioPlayer
    @EnvironmentObject var library: LibraryManager

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("재생 대기열 (\(player.queue.count)곡)")
                    .auraFont(.largeTitle, weight: .bold)
                Spacer()
                if !player.queue.isEmpty {
                    Button("대기열 비우기") {
                        player.pause()
                        player.queue = []
                        player.currentIndex = -1
                        player.currentTrack = nil
                    }
                    .auraGlassButton()
                }
            }
            .padding(20)
            Divider()
            if player.queue.isEmpty {
                Text("재생 대기열이 비어 있습니다.")
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(Array(player.queue.enumerated()), id: \.offset) { idx, track in
                        TrackRowView(
                            track: track,
                            isCurrent: idx == player.currentIndex,
                            isPlaying: player.isPlaying && idx == player.currentIndex,
                            isFavorite: library.isFavorite(track),
                            onToggleFavorite: { library.toggleFavorite(track) }
                        )
                        .contentShape(Rectangle())
                        .onTapGesture { player.playFromQueue(index: idx) }
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .auraSoftScrollEdges()
            }
        }
    }
}

// MARK: - Listening Statistics View

struct ListeningStatsView: View {
    enum Period: String, CaseIterable {
        case day = "오늘"
        case week = "최근 7일"
        case month = "최근 30일"
        case all = "전체"

        var cutoff: Date {
            let now = Date()
            switch self {
            case .day: return Calendar.current.startOfDay(for: now)
            case .week: return now.addingTimeInterval(-7 * 86400)
            case .month: return now.addingTimeInterval(-30 * 86400)
            case .all: return .distantPast
            }
        }
    }

    @ObservedObject var statsStore: ListeningStatsStore
    @Environment(\.colorScheme) var scheme
    @State private var period: Period = .week

    private var events: [ListeningEvent] {
        let cut = period.cutoff
        return statsStore.events.filter { $0.timestamp >= cut }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Text("청취 통계")
                        .auraFont(.largeTitle, weight: .bold)
                    Spacer()
                    Picker("기간", selection: $period) {
                        ForEach(Period.allCases, id: \.self) { p in
                            Text(p.rawValue).tag(p)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 280)
                }

                let totalSeconds = events.reduce(0) { $0 + $1.seconds }
                HStack(spacing: 16) {
                    statTile("총 청취 시간", TimeFormat.durationKorean(totalSeconds))
                    statTile("기록된 감상 세션", "\(events.count)회")
                    statTile("들은 곡 수", "\(Set(events.map(\.trackPath)).count)곡")
                }

                let topTracks = rank(by: { "\($0.title) — \($0.artist)" })
                let topArtists = rank(by: \.artist)

                HStack(alignment: .top, spacing: 16) {
                    rankCard("인기 곡", items: topTracks)
                    rankCard("인기 아티스트", items: topArtists)
                }
            }
            .padding(24)
        }
        .auraSoftScrollEdges()
    }

    private func statTile(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).auraFont(.caption).foregroundColor(.secondary)
            Text(value).auraFont(.title, weight: .bold, monospacedDigit: true).foregroundColor(AuraPalette.accent(scheme))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .auraContentCard(cornerRadius: 18)
    }

    private func rank(by keyPath: (ListeningEvent) -> String) -> [(name: String, seconds: Double)] {
        var totals: [String: Double] = [:]
        for e in events {
            let k = keyPath(e)
            if !k.isEmpty { totals[k, default: 0] += e.seconds }
        }
        return totals.sorted { $0.value > $1.value }.prefix(10).map { ($0.key, $0.value) }
    }

    private func rankCard(_ title: String, items: [(name: String, seconds: Double)]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).auraFont(.headline)
            if items.isEmpty {
                Text("아직 청취 기록이 없습니다.")
                    .auraFont(.caption)
                    .foregroundColor(.secondary)
            } else {
                ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                    HStack {
                        Text("\(idx + 1).").auraFont(.caption, monospacedDigit: true).foregroundColor(.secondary).frame(width: 22, alignment: .trailing)
                        Text(item.name).lineLimit(1)
                        Spacer()
                        Text(TimeFormat.durationKorean(item.seconds))
                            .auraFont(.caption, monospacedDigit: true)
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .auraContentCard(cornerRadius: 18)
    }
}

// MARK: - Isolated Scan & Batch Progress Overlays (zero re-render cost on 10,000+ track views)

struct FloatingScanAndBatchOverlay: View {
    @ObservedObject var scanState: ScanProgressState
    let isHomeSelected: Bool
    @Binding var analysisToast: String
    let onCancelScan: () -> Void
    let onCancelBatch: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if scanState.isScanning && !isHomeSelected {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(scanState.scanPhase.isEmpty ? "음악 폴더 탐색 중" : scanState.scanPhase)
                            .auraFont(.caption, weight: .semibold)
                        Spacer(minLength: 10)
                        Text(scanState.scanStatus)
                            .auraFont(.caption, monospacedDigit: true)
                            .foregroundColor(.secondary)
                        Button("취소") { onCancelScan() }
                            .auraGlassButton()
                            .controlSize(.mini)
                    }
                    if let progress = scanState.scanProgress {
                        ProgressView(value: progress)
                            .progressViewStyle(.linear)
                    }
                    if !scanState.scanCurrentItem.isEmpty {
                        Text(scanState.scanCurrentItem)
                            .auraFont(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .frame(width: 340)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .auraGlassCard(cornerRadius: 16)
                .shadow(color: .black.opacity(0.24), radius: 12, y: 4)
            } else if !scanState.scanCompletedBanner.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(AuraPalette.mint(scheme))
                    Text(scanState.scanCompletedBanner).auraFont(.caption)
                    Button("닫기") { scanState.scanCompletedBanner = "" }
                        .auraGlassButton()
                        .controlSize(.mini)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .auraGlassCapsule()
                .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
            }

            if scanState.isBatchAnalyzing || !analysisToast.isEmpty {
                HStack(spacing: 10) {
                    if scanState.isBatchAnalyzing {
                        ProgressView().controlSize(.small)
                        Text(scanState.batchAnalysisStatus).auraFont(.caption)
                        Button("취소") { onCancelBatch() }
                            .auraGlassButton()
                            .controlSize(.small)
                    } else {
                        Text(analysisToast).auraFont(.caption)
                        Button("닫기") { analysisToast = "" }
                            .auraGlassButton()
                            .controlSize(.small)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .auraGlassCapsule()
                .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
            }
        }
    }
}

struct HomeScanSection: View {
    @ObservedObject var scanState: ScanProgressState
    let hasTracks: Bool
    let onAddFolder: () -> Void
    let onCancelScan: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 16) {
            if scanState.isScanning {
                FolderScanProgressCard(scanState: scanState, onCancel: onCancelScan)
            }
            if !hasTracks && !scanState.isScanning {
                VStack(spacing: 14) {
                    Image(systemName: "waveform.circle")
                        .font(.system(size: 56))
                        .foregroundColor(AuraPalette.mint(scheme))
                    Text("음악 폴더를 연결하거나 오디오 파일을 창에 끌어다 놓으세요.")
                        .auraFont(.title3, weight: .medium)
                    Text("FLAC · WAV · DSD(.dsf/.dff) · ALAC · MP3 · M4A · AIFF · AAC 포맷을 지원합니다.")
                        .auraFont(.caption)
                        .foregroundColor(.secondary)
                    Button("음악 폴더 추가하기") {
                        onAddFolder()
                    }
                    .auraGlassProminentButton()
                }
                .frame(maxWidth: .infinity)
                .padding(48)
                .auraContentCard(cornerRadius: 22)
            }
        }
    }
}

struct FolderScanProgressCard: View {
    @ObservedObject var scanState: ScanProgressState
    let onCancel: () -> Void
    @Environment(\.colorScheme) var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text(scanState.scanPhase.isEmpty ? "음악 폴더 탐색 중" : scanState.scanPhase)
                        .auraFont(.headline)
                    Text(scanState.scanStatus.isEmpty ? "오디오 파일을 확인하고 있습니다…" : scanState.scanStatus)
                        .auraFont(.callout, monospacedDigit: true)
                        .foregroundColor(.secondary)
                }
                Spacer()
                if scanState.scanTotalCount > 0 {
                    let pct = Int((Double(scanState.scanProcessedCount) / Double(max(1, scanState.scanTotalCount)) * 100.0).rounded())
                    Text("\(pct)%")
                        .auraFont(.title3, weight: .bold, monospacedDigit: true)
                        .foregroundColor(AuraPalette.accent(scheme))
                } else if scanState.scanDiscoveredCount > 0 {
                    Text("\(scanState.scanDiscoveredCount)개 발견")
                        .auraFont(.callout, weight: .bold, monospacedDigit: true)
                        .foregroundColor(AuraPalette.mint(scheme))
                }
                Button("탐색 취소") {
                    onCancel()
                }
                .auraGlassButton()
                .controlSize(.small)
            }

            if let progress = scanState.scanProgress {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .tint(AuraPalette.accent(scheme))
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(AuraPalette.accent(scheme))
            }

            if !scanState.scanCurrentItem.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: scanState.scanProgress == nil ? "folder" : "music.note")
                        .auraFont(.caption)
                        .foregroundColor(.secondary)
                    Text("현재 항목: \(scanState.scanCurrentItem)")
                        .auraFont(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .auraContentCard(cornerRadius: 20)
    }
}

// MARK: - AURA Themed Sidebar Navigation Item

private struct SidebarNavItem: View {
    let title: String
    let systemImage: String
    let isSelected: Bool
    var badge: String? = nil
    var badgeColor: Color? = nil
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    var body: some View {
        let accent = AuraPalette.accent(scheme)
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: systemImage)
                    .frame(width: 18, alignment: .center)
                    .foregroundStyle(isSelected ? accent : accent.opacity(scheme == .dark ? 0.88 : 0.92))
                Text(title)
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if let badge {
                    let color = badgeColor ?? accent
                    Text(badge)
                        .font(.system(size: 9.5, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(AuraPalette.badgeBg(color, scheme: scheme), in: Capsule())
                        .foregroundColor(color)
                }
            }
            .auraFont(.callout, weight: isSelected ? .semibold : .regular)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        isSelected
                            ? accent.opacity(scheme == .dark ? 0.20 : 0.15)
                            : (isHovered ? Color.primary.opacity(scheme == .dark ? 0.08 : 0.06) : Color.clear)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        isSelected ? accent.opacity(scheme == .dark ? 0.36 : 0.32) : Color.clear,
                        lineWidth: 0.9
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { inside in
            isHovered = inside
        }
    }
}

// MARK: - Isolated Track Tab Wrappers (prevents MainContentView body from sorting/filtering 18,000+ tracks on every state tick)

private struct AllSongsTabView: View {
    let searchText: String
    @Binding var sortOrder: SortOrder
    let onShowInfo: (Track) -> Void
    let onToast: (String) -> Void
    @EnvironmentObject var library: LibraryManager

    private var displayTracks: [Track] {
        let base = library.sortedAllTracks(by: sortOrder)
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter {
            $0.title.lowercased().contains(q)
                || $0.artist.lowercased().contains(q)
                || $0.album.lowercased().contains(q)
                || $0.folder.lowercased().contains(q)
        }
    }

    var body: some View {
        TrackListView(
            title: "모든 곡",
            tracks: displayTracks,
            sortOrder: $sortOrder,
            showSort: true,
            onShowInfo: onShowInfo,
            onToast: onToast
        )
    }
}

private struct FavoritesTabView: View {
    let searchText: String
    @Binding var sortOrder: SortOrder
    let onShowInfo: (Track) -> Void
    let onToast: (String) -> Void
    @EnvironmentObject var library: LibraryManager

    private var displayTracks: [Track] {
        let base = library.sorted(library.favoriteTracks, by: sortOrder)
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter {
            $0.title.lowercased().contains(q)
                || $0.artist.lowercased().contains(q)
                || $0.album.lowercased().contains(q)
                || $0.folder.lowercased().contains(q)
        }
    }

    var body: some View {
        TrackListView(
            title: "즐겨찾기",
            tracks: displayTracks,
            sortOrder: $sortOrder,
            showSort: true,
            onShowInfo: onShowInfo,
            onToast: onToast
        )
    }
}

private struct PlaylistTabView: View {
    let playlistID: UUID
    let searchText: String
    @Binding var sortOrder: SortOrder
    let onShowInfo: (Track) -> Void
    let onToast: (String) -> Void
    @EnvironmentObject var library: LibraryManager

    var body: some View {
        if let pl = library.playlists.first(where: { $0.id == playlistID }) {
            let base = library.tracks(in: pl)
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let tracks = q.isEmpty ? base : base.filter {
                $0.title.lowercased().contains(q)
                    || $0.artist.lowercased().contains(q)
                    || $0.album.lowercased().contains(q)
                    || $0.folder.lowercased().contains(q)
            }
            TrackListView(
                title: pl.name,
                tracks: tracks,
                sortOrder: $sortOrder,
                showSort: false,
                playlist: pl,
                onShowInfo: onShowInfo,
                onToast: onToast
            )
        } else {
            Text("선택한 플레이리스트를 찾을 수 없습니다.")
                .foregroundColor(.secondary)
        }
    }
}

// MARK: - Isolated Leaf Observers (keeps MainContentView & scroll lists completely immune to Player/Tap/Updater ticks)

private struct SidebarQueueItem: View {
    let isSelected: Bool
    let action: () -> Void
    @EnvironmentObject var player: AudioPlayer

    var body: some View {
        SidebarNavItem(title: "재생 대기열 (\(player.queue.count))", systemImage: "list.bullet", isSelected: isSelected, action: action)
    }
}

private struct SidebarAppAudioItem: View {
    let isSelected: Bool
    let action: () -> Void
    @EnvironmentObject var appTap: AppAudioTapEngine
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        SidebarNavItem(
            title: "외부 앱 오디오",
            systemImage: "waveform.badge.plus",
            isSelected: isSelected,
            badge: appTap.isRunning ? "LIVE" : (appTap.isExternalControlActive ? "SYNC" : nil),
            badgeColor: appTap.isRunning ? AuraPalette.mint(scheme) : AuraPalette.accent(scheme),
            action: action
        )
    }
}

private struct SidebarSettingsItem: View {
    let isSelected: Bool
    let action: () -> Void
    @EnvironmentObject var updater: UpdateManager
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        SidebarNavItem(
            title: "설정",
            systemImage: "gearshape",
            isSelected: isSelected,
            badge: updater.availableUpdate != nil ? "NEW" : nil,
            badgeColor: AuraPalette.mint(scheme),
            action: action
        )
    }
}

private struct MainBackdropHost: View {
    @EnvironmentObject var player: AudioPlayer

    var body: some View {
        AmbientArtworkBackdrop(track: player.currentTrack, intensity: 0.24)
    }
}

private struct UpdateSheetHost: View {
    @EnvironmentObject var updater: UpdateManager

    var body: some View {
        Color.clear
            .sheet(isPresented: $updater.showUpdateSheet) {
                UpdateAvailableSheet()
            }
    }
}

private struct FloatingStatusOverlayHost: View {
    @ObservedObject var scanState: ScanProgressState
    let isHomeSelected: Bool
    @Binding var analysisToast: String
    let onCancelScan: () -> Void
    let onCancelBatch: () -> Void
    @EnvironmentObject var player: AudioPlayer
    @EnvironmentObject var updater: UpdateManager
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            FloatingScanAndBatchOverlay(
                scanState: scanState,
                isHomeSelected: isHomeSelected,
                analysisToast: $analysisToast,
                onCancelScan: onCancelScan,
                onCancelBatch: onCancelBatch
            )

            if let upd = updater.availableUpdate, !updater.showUpdateSheet && updater.skippedVersion != upd.version {
                Button {
                    updater.showUpdateSheet = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.down.circle.fill")
                            .foregroundColor(AuraPalette.mint(scheme))
                        Text("AURA \(upd.version) 업데이트 가능")
                            .auraFont(.caption, weight: .medium)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .auraGlassCapsule(interactive: true, tint: AuraPalette.accent(scheme).opacity(0.20))
                    .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
                }
                .buttonStyle(.plain)
            }

            if !player.errorMessage.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(AuraPalette.danger(scheme))
                    Text(player.errorMessage)
                        .auraFont(.caption)
                        .lineLimit(2)
                    Button("닫기") { player.errorMessage = "" }
                        .auraGlassButton()
                        .controlSize(.mini)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .auraGlassCapsule(tint: AuraPalette.danger(scheme).opacity(0.16))
                .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
            }
        }
    }
}
