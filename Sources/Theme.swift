import SwiftUI
import AppKit

// MARK: - AURA Brand Palette & Apple Liquid Glass System (macOS 26+ Native + macOS 14-25 Fallback)

enum AuraPalette {
    // Original mobile AURA signature soft mint-green (#b8e6cc / #9ce2b6 dark, #156c3f light)
    static let darkBg = Color(red: 0x0e / 255.0, green: 0x15 / 255.0, blue: 0x13 / 255.0)
    static let darkSurface = Color(red: 0x18 / 255.0, green: 0x23 / 255.0, blue: 0x1f / 255.0)
    static let darkAccent = Color(red: 0x9c / 255.0, green: 0xe2 / 255.0, blue: 0xb6 / 255.0)
    static let mintWave = Color(red: 0xb8 / 255.0, green: 0xe6 / 255.0, blue: 0xcc / 255.0)
    static let onDarkAccent = Color(red: 0x12 / 255.0, green: 0x28 / 255.0, blue: 0x1c / 255.0)
    static let lightBg = Color(red: 0xf3 / 255.0, green: 0xf8 / 255.0, blue: 0xf5 / 255.0)
    static let lightAccent = Color(red: 0x15 / 255.0, green: 0x6c / 255.0, blue: 0x3f / 255.0)
    static let lightMint = Color(red: 0x0f / 255.0, green: 0x63 / 255.0, blue: 0x38 / 255.0)
    static let errorRed = Color(red: 0xff / 255.0, green: 0x7a / 255.0, blue: 0x70 / 255.0)
    static let lightDanger = Color(red: 0xc6 / 255.0, green: 0x28 / 255.0, blue: 0x28 / 255.0)
    static let darkWarning = Color(red: 0xff / 255.0, green: 0xb7 / 255.0, blue: 0x4d / 255.0)
    static let lightWarning = Color(red: 0xa8 / 255.0, green: 0x55 / 255.0, blue: 0x00 / 255.0)

    static func accent(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? darkAccent : lightAccent
    }

    static func mint(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? mintWave : lightMint
    }

    static func danger(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? errorRed : lightDanger
    }

    static func warning(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? darkWarning : lightWarning
    }

    static func badgeBg(_ color: Color, scheme: ColorScheme) -> Color {
        color.opacity(scheme == .dark ? 0.22 : 0.13)
    }

    static func onAccent(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? onDarkAccent : .white
    }

    static func surface(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? darkSurface.opacity(0.65) : Color.white.opacity(0.72)
    }

    static func bg(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? darkBg : lightBg
    }
}

// MARK: - Global Font Scale Environment

private struct AuraFontScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1.12
}

extension EnvironmentValues {
    var auraFontScale: CGFloat {
        get { self[AuraFontScaleKey.self] }
        set { self[AuraFontScaleKey.self] = newValue }
    }
}

enum AuraTextStyle {
    case largeTitle
    case title
    case title2
    case title3
    case headline
    case body
    case callout
    case caption
    case caption2

    var baseSize: CGFloat {
        switch self {
        case .largeTitle: return 28
        case .title: return 23
        case .title2: return 20
        case .title3: return 17
        case .headline: return 15.5
        case .body: return 14.5
        case .callout: return 13.5
        case .caption: return 12
        case .caption2: return 11
        }
    }

    var defaultWeight: Font.Weight {
        switch self {
        case .largeTitle, .title, .title2: return .bold
        case .title3, .headline: return .semibold
        default: return .regular
        }
    }
}

private struct AuraScaledFontModifier: ViewModifier {
    let style: AuraTextStyle
    let weight: Font.Weight?
    let design: Font.Design
    let monospacedDigit: Bool
    @Environment(\.auraFontScale) private var scale

    func body(content: Content) -> some View {
        let base = Font.system(size: style.baseSize * scale, weight: weight ?? style.defaultWeight, design: design)
        content.font(monospacedDigit ? base.monospacedDigit() : base)
    }
}

extension View {
    func auraFont(
        _ style: AuraTextStyle,
        weight: Font.Weight? = nil,
        design: Font.Design = .default,
        monospacedDigit: Bool = false
    ) -> some View {
        self.modifier(AuraScaledFontModifier(style: style, weight: weight, design: design, monospacedDigit: monospacedDigit))
    }
}

extension FontScaleOption {
    var dynamicTypeSize: DynamicTypeSize {
        switch self {
        case .small: return .small
        case .normal: return .large
        case .large: return .xLarge
        case .xLarge: return .xxLarge
        case .xxLarge: return .xxxLarge
        }
    }
}

// MARK: - Liquid Glass View Modifiers & Container

struct AuraGlassGroup<Content: View>: View {
    let spacing: CGFloat?
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat? = 10, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

extension View {
    @ViewBuilder
    func auraGlassCard(cornerRadius: CGFloat = 18, interactive: Bool = false, tint: Color? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            let base = tint != nil ? Glass.regular.tint(tint) : Glass.regular
            let styled = interactive ? base.interactive() : base
            self
                .glassEffect(styled, in: shape)
                .contentShape(shape)
        } else {
            self
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 0.8))
                .contentShape(shape)
        }
    }

    @ViewBuilder
    func auraGlassCapsule(interactive: Bool = false, tint: Color? = nil) -> some View {
        if #available(macOS 26.0, *) {
            let base = tint != nil ? Glass.regular.tint(tint) : Glass.regular
            let styled = interactive ? base.interactive() : base
            self
                .glassEffect(styled, in: Capsule())
                .contentShape(Capsule())
        } else {
            self
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8))
                .contentShape(Capsule())
        }
    }

    @ViewBuilder
    func auraGlassCircle(interactive: Bool = true, tint: Color? = nil) -> some View {
        if #available(macOS 26.0, *) {
            let base = tint != nil ? Glass.regular.tint(tint) : Glass.regular
            let styled = interactive ? base.interactive() : base
            self
                .glassEffect(styled, in: Circle())
                .contentShape(Circle())
        } else {
            self
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
                .contentShape(Circle())
        }
    }

    @ViewBuilder
    func auraGlassButton() -> some View {
        if #available(macOS 26.0, *) {
            self
                .buttonStyle(.glass)
                .tint(nil)
                .foregroundStyle(.primary)
        } else {
            self
                .buttonStyle(.bordered)
                .tint(nil)
                .foregroundStyle(.primary)
        }
    }

    @ViewBuilder
    func auraGlassProminentButton() -> some View {
        self.modifier(AuraProminentButtonModifier())
    }

    /// Lightweight translucent card for scrolling content surfaces (avoids nested real-time glass refraction lag).
    @ViewBuilder
    func auraContentCard(cornerRadius: CGFloat = 18) -> some View {
        self.modifier(AuraContentCardModifier(cornerRadius: cornerRadius))
    }

    @ViewBuilder
    func auraSoftScrollEdges() -> some View {
        if #available(macOS 26.0, *) {
            self.scrollEdgeEffectStyle(.soft, for: .all)
        } else {
            self
        }
    }

    @ViewBuilder
    func auraBackgroundExtension() -> some View {
        if #available(macOS 26.0, *) {
            self.backgroundExtensionEffect()
        } else {
            self
        }
    }
}

private struct AuraProminentButtonModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .buttonStyle(.glassProminent)
                .tint(AuraPalette.accent(scheme))
                .foregroundStyle(AuraPalette.onAccent(scheme))
        } else {
            content
                .buttonStyle(.borderedProminent)
                .tint(AuraPalette.accent(scheme))
                .foregroundStyle(AuraPalette.onAccent(scheme))
        }
    }
}

private struct AuraContentCardModifier: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(
                shape.fill(
                    scheme == .dark
                        ? Color(red: 0.11, green: 0.16, blue: 0.14).opacity(0.64)
                        : Color.white.opacity(0.86)
                )
            )
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: scheme == .dark
                            ? [Color.white.opacity(0.16), Color.white.opacity(0.05)]
                            : [Color.black.opacity(0.08), Color.black.opacity(0.12)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.8
                )
            )
    }
}

// MARK: - Ambient Artwork Backdrop (GPU-cached Metal layer, zero per-scroll re-blending)

struct AmbientArtworkBackdrop: View {
    let track: Track?
    var intensity: Double = 0.30
    @EnvironmentObject var artworkStore: ArtworkStore
    @Environment(\.colorScheme) var scheme
    @State private var cachedBackdrop: NSImage?
    @State private var cachedTrackPath: String?

    var body: some View {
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

                // Zero-blur radial aurora glows (AURA mint-green luminous depth, 0 Gaussian blur cost)
                RadialGradient(
                    colors: [
                        AuraPalette.accent(scheme).opacity(scheme == .dark ? 0.18 : 0.14),
                        .clear
                    ],
                    center: UnitPoint(x: 0.18, y: 0.14),
                    startRadius: 10,
                    endRadius: 420
                )

                RadialGradient(
                    colors: [
                        AuraPalette.mintWave.opacity(scheme == .dark ? 0.14 : 0.16),
                        .clear
                    ],
                    center: UnitPoint(x: 0.84, y: 0.86),
                    startRadius: 10,
                    endRadius: 380
                )

                if let img = cachedBackdrop {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .opacity(scheme == .dark ? intensity : intensity * 0.28)
                        .allowsHitTesting(false)
                }

                if scheme == .light {
                    Color.white.opacity(0.28)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .drawingGroup()
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .onAppear { refreshBackdrop(for: track) }
        .onChange(of: track?.path) { _, _ in
            refreshBackdrop(for: track)
        }
    }

    private func refreshBackdrop(for target: Track?) {
        let newPath = target?.path
        if newPath == cachedTrackPath && (newPath == nil || cachedBackdrop != nil) { return }
        cachedTrackPath = newPath
        guard let target else {
            cachedBackdrop = nil
            return
        }
        artworkStore.loadBlurredBackdrop(for: target) { img in
            if self.cachedTrackPath == target.path {
                self.cachedBackdrop = img
            }
        }
    }
}

// MARK: - Artwork Thumbnail

struct ArtworkView: View {
    let track: Track?
    let size: CGFloat
    var cornerRadius: CGFloat = 12
    @EnvironmentObject var artworkStore: ArtworkStore
    @Environment(\.colorScheme) var scheme
    @State private var loadedImage: NSImage?
    @State private var loadedKey: String = ""

    private var targetPixel: Int {
        size <= 56 ? 120 : 360
    }

    var body: some View {
        let rev = artworkStore.revision
        let trackPath = track?.path ?? ""
        let requestKey = "\(rev)|\(targetPixel)|\(trackPath)"
        let displayImg: NSImage? = {
            guard let track else { return nil }
            if let hit = artworkStore.cachedArtwork(for: track, maxPixel: targetPixel) { return hit }
            return loadedKey == requestKey ? loadedImage : nil
        }()

        Group {
            if let img = displayImg {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    LinearGradient(
                        colors: scheme == .dark
                            ? [Color(red: 0.11, green: 0.18, blue: 0.15), Color(red: 0.07, green: 0.12, blue: 0.10)]
                            : [Color(red: 0.86, green: 0.94, blue: 0.89), Color(red: 0.78, green: 0.89, blue: 0.82)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: "waveform")
                        .font(.system(size: max(14, size * 0.32), weight: .medium))
                        .foregroundColor(AuraPalette.mint(scheme))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(scheme == .dark ? 0.14 : 0.35), lineWidth: 0.7)
        )
        .task(id: requestKey) {
            guard let track else {
                loadedImage = nil
                loadedKey = requestKey
                return
            }
            if artworkStore.cachedArtwork(for: track, maxPixel: targetPixel) != nil {
                if loadedImage != nil { loadedImage = nil }
                return
            }
            let expected = requestKey
            artworkStore.loadArtworkAsync(for: track, maxPixel: targetPixel) { img in
                guard !Task.isCancelled else { return }
                loadedKey = expected
                loadedImage = img
            }
        }
        .onDisappear {
            // Release strongly-pinned bitmap so NSCache eviction works properly across 10,000+ scrolled rows
            loadedImage = nil
            loadedKey = ""
        }
    }
}

struct AsyncFolderArtworkView: View {
    let dirPath: String
    let fallbackTrack: Track?
    let size: CGFloat
    @EnvironmentObject var artworkStore: ArtworkStore
    @Environment(\.colorScheme) var scheme
    @State private var folderImg: NSImage?
    @State private var loadedKey: String = ""

    var body: some View {
        let rev = artworkStore.revision
        let reqKey = "\(rev)|\(dirPath)"
        let resolved: NSImage? = artworkStore.cachedFolderArtwork(forDirectoryPath: dirPath) ?? (loadedKey == reqKey ? folderImg : nil)

        Group {
            if let img = resolved {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.white.opacity(scheme == .dark ? 0.14 : 0.35), lineWidth: 0.7)
                    )
            } else {
                ArtworkView(track: fallbackTrack, size: size, cornerRadius: 14)
            }
        }
        .task(id: reqKey) {
            if artworkStore.cachedFolderArtwork(forDirectoryPath: dirPath) != nil {
                if folderImg != nil { folderImg = nil }
                return
            }
            let expected = reqKey
            artworkStore.loadFolderArtworkAsync(forDirectoryPath: dirPath) { img in
                guard !Task.isCancelled else { return }
                loadedKey = expected
                folderImg = img
            }
        }
        .onDisappear {
            folderImg = nil
            loadedKey = ""
        }
    }
}

// MARK: - Real-Time Frequency Response Graph (Canvas)

struct EqResponseGraph: View {
    let config: AudioConfig
    let sampleRate: Double
    let selectedIndex: Int
    @Environment(\.colorScheme) var scheme

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let minDb: Double = -18
            let maxDb: Double = 18

            func yFor(_ db: Double) -> CGFloat {
                let norm = (maxDb - db) / (maxDb - minDb)
                return CGFloat(max(0, min(1, norm))) * h
            }

            func xFor(_ freq: Double) -> CGFloat {
                let norm = log(max(20, min(20000, freq)) / 20.0) / log(1000.0)
                return CGFloat(norm) * w
            }

            let gridColor = (scheme == .dark ? Color.white : Color.black).opacity(scheme == .dark ? 0.09 : 0.13)
            for db in stride(from: -12.0, through: 12.0, by: 6.0) {
                var p = Path()
                let y = yFor(db)
                p.move(to: CGPoint(x: 0, y: y))
                p.addLine(to: CGPoint(x: w, y: y))
                ctx.stroke(p, with: .color(db == 0 ? gridColor.opacity(2.3) : gridColor), lineWidth: db == 0 ? 1.2 : 0.7)
            }
            for f in [30.0, 60, 125, 250, 500, 1000, 2000, 4000, 8000, 16000] {
                var p = Path()
                let x = xFor(f)
                p.move(to: CGPoint(x: x, y: 0))
                p.addLine(to: CGPoint(x: x, y: h))
                ctx.stroke(p, with: .color(gridColor), lineWidth: 0.7)
            }

            let bands = config.activeBands
            let coeffs = bands.map { BiquadCoefficients.compute(band: $0, sampleRate: sampleRate) }
            let appliedPreamp = EqHeadroom.appliedPreamp(config: config, sampleRate: sampleRate)
            let steps = 220

            if config.eqEnabled && selectedIndex >= 0 && selectedIndex < coeffs.count {
                var selPath = Path()
                for i in 0...steps {
                    let frac = Double(i) / Double(steps)
                    let f = 20.0 * pow(1000.0, frac)
                    let db = coeffs[selectedIndex].responseDb(at: f, sampleRate: sampleRate)
                    let pt = CGPoint(x: CGFloat(frac) * w, y: yFor(db))
                    if i == 0 { selPath.move(to: pt) } else { selPath.addLine(to: pt) }
                }
                ctx.stroke(
                    selPath,
                    with: .color(AuraPalette.mint(scheme).opacity(0.8)),
                    style: StrokeStyle(lineWidth: 1.5, dash: [4, 4])
                )
            }

            var totalPath = Path()
            for i in 0...steps {
                let frac = Double(i) / Double(steps)
                let f = 20.0 * pow(1000.0, frac)
                var db = 0.0
                if config.eqEnabled {
                    db = appliedPreamp
                    for co in coeffs {
                        db += co.responseDb(at: f, sampleRate: sampleRate)
                    }
                }
                let pt = CGPoint(x: CGFloat(frac) * w, y: yFor(db))
                if i == 0 { totalPath.move(to: pt) } else { totalPath.addLine(to: pt) }
            }
            ctx.stroke(
                totalPath,
                with: .color(AuraPalette.accent(scheme).opacity(config.eqEnabled ? 1.0 : 0.45)),
                style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round)
            )

            if config.eqEnabled {
                for (idx, b) in bands.enumerated() {
                    let cx = xFor(b.frequency)
                    let cy = yFor(b.gain + appliedPreamp)
                    let r: CGFloat = idx == selectedIndex ? 5.5 : 3.5
                    let rect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
                    ctx.fill(
                        Path(ellipseIn: rect),
                        with: .color(idx == selectedIndex ? AuraPalette.mint(scheme) : AuraPalette.accent(scheme))
                    )
                }
            }
        }
        .frame(height: 184)
        .background(scheme == .dark ? Color.black.opacity(0.18) : Color.black.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

// MARK: - Audio Signal Path Diagram Sheet (Liquid Glass)

struct SignalPathSheet: View {
    @EnvironmentObject var player: AudioPlayer
    @EnvironmentObject var library: LibraryManager
    @Environment(\.dismiss) var dismiss
    @Environment(\.colorScheme) var scheme

    var body: some View {
        ZStack {
            AmbientArtworkBackdrop(track: player.currentTrack, intensity: 0.22)
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("오디오 신호 경로")
                        .auraFont(.title2, weight: .bold)
                    Spacer()
                    Button("닫기") { dismiss() }
                        .auraGlassButton()
                        .keyboardShortcut(.cancelAction)
                }

                if let sig = player.signalInfo, let track = player.currentTrack {
                    let c = library.config
                    ScrollView {
                        VStack(spacing: 8) {
                            stepCard(
                                stage: "1 · 입력 원본",
                                summary: "\(sig.inputSummary) · \(sig.channels)채널",
                                detail: "\(track.codec.uppercased()) · \(track.title)",
                                color: AuraPalette.accent(scheme)
                            )
                            arrow
                            if c.bitPerfect {
                                stepCard(
                                    stage: "2 · 음향 처리",
                                    summary: sig.attenuated
                                        ? "디지털 감쇠 · 비트퍼펙트 해제"
                                        : (sig.bitPerfect
                                            ? "비트퍼펙트 활성 · DSP 및 믹서 완전 우회"
                                            : "DSP 우회 · 샘플레이트 또는 형식 불일치"),
                                    detail: sig.attenuated
                                        ? "음향 효과는 우회하고 AURA 음량만 적용 중입니다. 비트퍼펙트 출력을 유지하려면 음량을 100%로 설정해 주세요."
                                        : (sig.bitPerfect
                                            ? "EQ·리샘플링·디지털 볼륨 감쇠 없이 원본 PCM 샘플을 그대로 출력합니다."
                                            : "현재 출력 장치가 원본 샘플레이트(\(SignalInfo.formatRate(sig.inputRate)))를 지원하지 않거나 DSD 변환 중입니다."),
                                    color: sig.attenuated
                                        ? AuraPalette.warning(scheme)
                                        : (sig.bitPerfect ? AuraPalette.mint(scheme) : AuraPalette.danger(scheme))
                                )
                            } else {
                                let appliedPreamp = EqHeadroom.appliedPreamp(config: c, sampleRate: Double(sig.outputRate))
                                var gainParts: [String] = []
                                let _ = {
                                    if c.replayGainMode != .off { gainParts.append("ReplayGain \(player.activeReplayGainStatus)") }
                                    if abs(appliedPreamp) > 0.05 { gainParts.append(String(format: "프리앰프 %+.1f dB", appliedPreamp)) }
                                    if c.volumeCeiling < 100 { gainParts.append(String(format: "볼륨 상한 %.0f%%", c.volumeCeiling)) }
                                }()
                                stepCard(
                                    stage: "2 · 음량 보정",
                                    summary: gainParts.isEmpty ? "음량 보정 없음 (0.0 dB)" : gainParts.joined(separator: " · "),
                                    detail: c.replayGainMode == .off ? "ReplayGain 꺼짐" : "",
                                    color: gainParts.isEmpty ? .secondary : AuraPalette.accent(scheme)
                                )
                                arrow
                                let dspSummary = activeDspSummary(config: c, signal: sig)
                                stepCard(
                                    stage: "3 · 64-bit DSP 처리",
                                    summary: dspSummary.isEmpty ? "효과 없음 (직접 통과)" : dspSummary.joined(separator: " · "),
                                    detail: sig.dsdConverted
                                        ? "DSD → PCM (libsoxr VHQ 데시메이션)"
                                        : (sig.soxUsed
                                            ? String(format: "libsoxr 64-bit 리샘플링 (%@ · 위상 %.0f · 컷오프 %.0f%%)", c.soxQuality.displayName, c.soxPhase, c.soxCutoff)
                                            : (sig.inputRate != sig.outputRate ? "CoreAudio 리샘플링" : "샘플레이트 유지")),
                                    color: dspSummary.isEmpty && !sig.soxUsed ? .secondary : AuraPalette.accent(scheme)
                                )
                                arrow
                                SignalPathMeterStepCard(meter: player.meter, limiterEnabled: c.limiter)
                            }
                            arrow
                            stepCard(
                                stage: c.bitPerfect ? "3 · CoreAudio 출력" : "5 · CoreAudio 출력",
                                summary: sig.directHal
                                    ? "\(sig.outputSummary) · Direct CoreAudio HAL"
                                    : sig.outputSummary,
                                detail: {
                                    var parts = ["출력 장치: \(sig.deviceName)"]
                                    if !sig.physicalFormatSummary.isEmpty {
                                        parts.append("하드웨어 물리 포맷: \(sig.physicalFormatSummary)")
                                    }
                                    if sig.directHal {
                                        parts.append("AVAudioEngine · 믹서 우회")
                                    }
                                    if sig.exclusiveHog {
                                        parts.append("독점(Hog) 점유 중")
                                    }
                                    return parts.joined(separator: " · ")
                                }(),
                                color: AuraPalette.mint(scheme)
                            )
                        }
                        .padding(.vertical, 4)
                    }
                    .auraSoftScrollEdges()

                    Text(sig.directHal
                        ? "Direct CoreAudio HAL IOProc을 통해 AVAudioEngine 및 내부 믹서를 거치지 않고 DAC로 직접 출력 중입니다."
                        : "앱이 CoreAudio로 출력한 PCM 경로입니다. 시스템 믹서나 DAC 내부의 최종 처리 형식은 다를 수 있습니다.")
                        .auraFont(.caption)
                        .foregroundColor(.secondary)
                } else {
                    Text("재생이 시작되면 실제 오디오 신호 경로와 처리 상태를 표시합니다.")
                        .foregroundColor(.secondary)
                        .padding(.vertical, 24)
                }
            }
            .padding(22)
        }
        .frame(width: 500, height: 550)
    }

    private var arrow: some View {
        Image(systemName: "arrow.down")
            .auraFont(.caption)
            .foregroundColor(.secondary)
    }

    private func stepCard(stage: String, summary: String, detail: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(stage).auraFont(.caption).foregroundColor(.secondary)
            }
            Text(summary).auraFont(.body, weight: .medium)
            if !detail.isEmpty {
                Text(detail).auraFont(.caption).foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(13)
        .auraContentCard(cornerRadius: 16)
    }

    private func activeDspSummary(config c: AudioConfig, signal: SignalInfo) -> [String] {
        var parts: [String] = []
        if c.eqEnabled {
            parts.append("\(c.eqMode == .graphic ? "7밴드 EQ" : "파라메트릭 EQ") (\(c.activeBands.count)밴드)")
        }
        if c.dynamicBass > 0 {
            parts.append(String(format: "다이내믹 베이스 %.0f%% (%.0f Hz)", c.dynamicBass, c.bassFrequency))
        }
        if c.crossfeed > 0 {
            parts.append(String(format: "크로스피드 %.0f%%", c.crossfeed))
        }
        if abs(c.balance) > 0.5 {
            parts.append(String(format: "좌우 밸런스 %+.0f", c.balance))
        }
        if c.limiter { parts.append("소프트 리미터") }
        if c.dither != .off { parts.append("디더링 (\(c.dither.displayName))") }
        return parts
    }
}

private struct SignalPathMeterStepCard: View {
    @ObservedObject var meter: PlaybackMeter
    let limiterEnabled: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let color = meter.isClipping ? AuraPalette.danger(scheme) : AuraPalette.mint(scheme)
        let summary = meter.isClipping
            ? String(format: "%@ · 피크 %.1f dBFS", limiterEnabled ? "리미터 작동 중" : "클리핑 감지", meter.peakDb)
            : (meter.peakDb <= -90 ? "무음 또는 대기 중" : String(format: "현재 피크 %.1f dBFS · 헤드룸 양호", meter.peakDb))
        let detail = meter.isClipping ? "누적 제한/클리핑 \(meter.clipCount)회 · 프리앰프를 낮추거나 자동 보정을 켜 주세요." : ""
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text("4 · 실시간 출력 레벨").auraFont(.caption).foregroundColor(.secondary)
            }
            Text(summary).auraFont(.body, weight: .medium)
            if !detail.isEmpty {
                Text(detail).auraFont(.caption).foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(13)
        .auraContentCard(cornerRadius: 16)
    }
}
