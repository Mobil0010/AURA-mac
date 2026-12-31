import AVFoundation
import Foundation

private var checks = 0

private func check(_ condition: Bool, _ message: String) {
    checks += 1
    if !condition {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

private func checkApprox(_ a: Double, _ b: Double, tol: Double, _ message: String) {
    check(abs(a - b) <= tol, "\(message) (got \(a), expected \(b))")
}

// 1. Biquad & EqHeadroom
func testBiquadAndHeadroom() {
    let boost = EqBand(frequency: 1000, gain: 6.0, q: 1.0, type: .peak)
    let co = BiquadCoefficients.compute(band: boost, sampleRate: 48000)
    checkApprox(co.responseDb(at: 1000, sampleRate: 48000), 6.0, tol: 0.05, "1kHz peak boost response")
    checkApprox(co.responseDb(at: 40, sampleRate: 48000), 0.0, tol: 0.1, "Peak filter leaves far bass flat")

    var cfg = AudioConfig()
    cfg.eqEnabled = true
    cfg.eqMode = .parametric
    cfg.autoEqPreamp = true
    cfg.preampDb = 0
    cfg.parametricBands = [
        EqBand(frequency: 80, gain: 9.0, q: 1.0, type: .low),
        EqBand(frequency: 90, gain: 8.0, q: 2.0, type: .peak)
    ]
    let peak = EqHeadroom.peakDb(bands: cfg.activeBands, sampleRate: 48000)
    check(peak > 10.0, "Overlapping filters combined peak > 10 dB")
    let applied = EqHeadroom.appliedPreamp(config: cfg, sampleRate: 48000)
    checkApprox(applied, -peak - 1.0, tol: 0.05, "AutoEqPreamp reserves 1 dB headroom")

    // Disabling EQ also disables preamp (both manual & auto headroom)
    cfg.eqEnabled = false
    cfg.preampDb = -8.5
    cfg.autoEqPreamp = false
    checkApprox(EqHeadroom.appliedPreamp(config: cfg, sampleRate: 48000), 0.0, tol: 0.001, "EQ off disables manual preamp")
    checkApprox(EqHeadroom.compensationDb(config: cfg, sampleRate: 48000), 0.0, tol: 0.001, "EQ off disables compensationDb")
    cfg.autoEqPreamp = true
    checkApprox(EqHeadroom.appliedPreamp(config: cfg, sampleRate: 48000), 0.0, tol: 0.001, "EQ off disables auto preamp")
    check(!cfg.hasActiveDsp, "EQ off with saved preamp does not report active DSP")
}

// 2. 64-bit DSP Chain: bit-perfect bypass & soft limiter clip telemetry
func testDspChain() {
    let dsp = DspChain()
    dsp.configureStream(sampleRate: 48000, channels: 2)

    var cfg = AudioConfig()
    cfg.bitPerfect = true
    dsp.update(config: cfg, replayGainDb: -12.0, volume: 1.0)

    let frames = 2048
    var left = (0..<frames).map { Float(0.5 * sin(2.0 * Double.pi * 1000.0 * Double($0) / 48000.0)) }
    var right = left
    let expectedLeft = left

    left.withUnsafeMutableBufferPointer { lBuf in
        right.withUnsafeMutableBufferPointer { rBuf in
            dsp.process(buffers: [lBuf.baseAddress!, rBuf.baseAddress!], frameCount: frames)
        }
    }
    check(left == expectedLeft, "Unity bypass leaves PCM untouched")
    for level in [0.5, 0.0, 1.0] {
        left = expectedLeft
        right = expectedLeft
        dsp.update(config: cfg, replayGainDb: -12, volume: level)
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                dsp.process(buffers: [l.baseAddress!, r.baseAddress!], frameCount: frames)
            }
        }
        check(left == right, "Stereo volume stays linked")
        check(Array(left.dropFirst(240)) == expectedLeft.dropFirst(240).map { $0 * Float(level) }, "Bypass gain after ramp")
    }

    cfg.bitPerfect = false
    cfg.eqEnabled = true
    cfg.autoEqPreamp = false
    cfg.preampDb = 6.0
    cfg.limiter = true
    dsp.update(config: cfg, replayGainDb: 0, volume: 1.0)

    var hotL = (0..<4800).map { Float(0.95 * sin(2.0 * Double.pi * 1000.0 * Double($0) / 48000.0)) }
    var hotR = hotL
    hotL.withUnsafeMutableBufferPointer { lBuf in
        hotR.withUnsafeMutableBufferPointer { rBuf in
            dsp.process(buffers: [lBuf.baseAddress!, rBuf.baseAddress!], frameCount: 4800)
        }
    }
    let maxVal = hotL.map { abs($0) }.max() ?? 0
    check(maxVal <= 1.0 && maxVal > 0.94, "Soft limiter caps output below 1.0")
    check(dsp.isClippingRecently && dsp.clipCount > 0, "DSP telemetry detects limiting/clipping")

    // Verify EQ off bypasses manual preamp gain in actual DSP processing
    let dspBypassEq = DspChain()
    dspBypassEq.configureStream(sampleRate: 48000, channels: 2)
    var eqOffCfg = AudioConfig()
    eqOffCfg.bitPerfect = false
    eqOffCfg.eqEnabled = false
    eqOffCfg.autoEqPreamp = false
    eqOffCfg.preampDb = -12.0
    eqOffCfg.limiter = false
    eqOffCfg.dither = .off
    dspBypassEq.update(config: eqOffCfg, replayGainDb: 0, volume: 1.0)
    var unityL = (0..<4800).map { Float(0.5 * sin(2.0 * Double.pi * 1000.0 * Double($0) / 48000.0)) }
    var unityR = unityL
    unityL.withUnsafeMutableBufferPointer { lBuf in
        unityR.withUnsafeMutableBufferPointer { rBuf in
            dspBypassEq.process(buffers: [lBuf.baseAddress!, rBuf.baseAddress!], frameCount: 4800)
        }
    }
    let tailPeak = unityL.suffix(1000).map { Double(abs($0)) }.max() ?? 0
    checkApprox(tailPeak, 0.5, tol: 0.005, "DSP bypasses preamp when EQ is off")
}

// 3. Real libsoxr 64-bit Resampler test (44.1 kHz -> 96 kHz)
func testLibsoxrResampling() {
    guard let sox = SoxResampler64(inRate: 44100, outRate: 96000, channels: 2, quality: .vhq, phase: 50.0, cutoff: 95.0) else {
        check(false, "libsoxr 64-bit init failed")
        return
    }
    let inFrames = 4410
    var input = [Double](repeating: 0, count: inFrames * 2)
    for f in 0..<inFrames {
        let s = 0.5 * sin(2.0 * Double.pi * 1000.0 * Double(f) / 44100.0)
        input[f * 2] = s
        input[f * 2 + 1] = s
    }
    var out = sox.processInterleaved(input, frames: inFrames)
    out.append(contentsOf: sox.drain())
    let outFrames = out.count / 2
    check(abs(outFrames - 9600) <= 64, "libsoxr 44.1k -> 96k output frame count near 9600 (got \(outFrames))")
    let peak = out.map { abs($0) }.max() ?? 0
    checkApprox(peak, 0.5, tol: 0.05, "libsoxr preserves sine wave amplitude")
}

// 4. Real DSF fixture parsing & libsoxr VHQ decimation
func testDsdFixture() {
    let fixture = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("app/src/androidTest/assets/tone.dsf")
    guard FileManager.default.fileExists(atPath: fixture.path) else {
        check(false, "Missing tone.dsf fixture at \(fixture.path)")
        return
    }
    do {
        let header = try DsdDecoder.parseHeader(url: fixture)
        check(header.isDsf && header.sampleRate == 2822400 && header.channels >= 1, "Parsed real tone.dsf header")
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("aura-dsd-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let wav = try DsdDecoder.preparePcmWav(source: fixture, cacheDir: tmpDir)
        let size = (try? FileManager.default.attributesOfItem(atPath: wav.path)[.size] as? Int64) ?? 0
        check(size > 44, "Converted real tone.dsf to valid PCM WAV (\(size) bytes)")
    } catch {
        check(false, "DSD fixture decode failed: \(error)")
    }
}

// 5. BS.1770 Loudness & Album accumulator
func testLoudness() {
    guard let meter = LoudnessMeter(sampleRate: 48000, channels: 2) else {
        check(false, "LoudnessMeter init failed")
        return
    }
    let n = 48000
    let tone = (0..<n).map { Float(0.1 * sin(2.0 * Double.pi * 1000.0 * Double($0) / 48000.0)) }
    tone.withUnsafeBufferPointer { buf in
        meter.accept(floatChannels: [buf.baseAddress!, buf.baseAddress!], frameCount: n)
    }
    guard let res = meter.result() else {
        check(false, "Loudness result nil")
        return
    }
    checkApprox(res.lufs, -20.0, tol: 0.15, "BS.1770 1kHz reference tone loudness")
    checkApprox(res.peak, 0.1, tol: 0.002, "Sample peak accuracy")

    let album = AlbumLoudnessAccumulator()
    album.add(meter)
    album.add(meter)
    if let aRes = album.result() {
        checkApprox(aRes.lufs, res.lufs, tol: 0.05, "Album loudness matches identical tracks")
    } else {
        check(false, "Album loudness result nil")
    }
}

// 6. AutoEQ & EqualizerAPO round-trip
func testAutoEqAndApo() {
    let idx = AutoEqCodec.parseIndex("- [Sony WH-1000XM5](./oratory1990/over-ear/Sony%20WH-1000XM5)")
    check(idx.count == 1, "AutoEq index parses markdown link")
    check(idx[0].path == "oratory1990/over-ear/Sony%20WH-1000XM5/Sony%20WH-1000XM5%20ParametricEQ.txt", "AutoEq path builds ParametricEQ URL")

    var cfg = AudioConfig()
    cfg.eqMode = .parametric
    cfg.preampDb = -4.5
    cfg.parametricBands = [
        EqBand(frequency: 105, gain: 5.4, q: 0.70, type: .low),
        EqBand(frequency: 10000, gain: -2.0, q: 0.71, type: .high)
    ]
    let apo = AutoEqCodec.formatApo(cfg)
    do {
        let parsed = try AutoEqCodec.parseApo(apo)
        checkApprox(parsed.preampDb, -4.5, tol: 0.01, "APO preamp round-trip")
        check(parsed.bands.count == 2, "APO band count round-trip")
        check(parsed.bands[0].type == .low && parsed.bands[1].type == .high, "APO filter types round-trip")
    } catch {
        check(false, "APO round-trip threw: \(error)")
    }

    var threw = false
    do { _ = try AutoEqCodec.parseApo("Filter 1: ON PK Fc 999999 Hz Gain 0 dB Q 1") } catch { threw = true }
    check(threw, "Invalid APO frequency rejected")
}

// 7. LRC & Karaoke Word Timing
func testLrcAndKaraoke() {
    let raw = """
    [offset:100]
    [00:01.00]<00:01.00>Hello <00:01.50>world
    [00:03.50]Second line
    """
    let lines = LrcParser.parse(raw)
    check(lines.count == 2, "LRC parsed 2 lines")
    checkApprox(lines[0].time, 1.1, tol: 0.001, "LRC offset applied")
    check(lines[0].text == "Hello world", "Enhanced LRC plain text assembled")
    check(lines[0].words.count == 2, "Enhanced LRC word count")
    check(LrcParser.activeIndex(in: lines, at: 2.0) == 0, "Active index before second line")
    check(LrcParser.activeIndex(in: lines, at: 4.0) == 1, "Active index after second line")

    let exactTiming = KaraokeTiming.build(lines: lines, index: 0, duration: 10.0)
    check(!exactTiming.estimated && exactTiming.slots.count == 2, "Exact word timing detected")
    let estTiming = KaraokeTiming.build(lines: lines, index: 1, duration: 10.0)
    check(estTiming.estimated && estTiming.slots.count == 2, "Estimated word timing splits line words")
    let midCount = KaraokeTiming.highlightedCharCount(text: lines[1].text, timing: estTiming, at: 5.0)
    check(midCount > 0 && midCount <= lines[1].text.count, "Karaoke highlight progresses within line")

    // Automatic folder LRC discovery + multi-encoding reader tests
    let lrcTmp = FileManager.default.temporaryDirectory.appendingPathComponent("aura-lrc-test-\(UUID().uuidString)")
    let albumDir = lrcTmp.appendingPathComponent("Album")
    let lyricsSub = albumDir.appendingPathComponent("Lyrics")
    let singleDir = lrcTmp.appendingPathComponent("Single")
    defer { try? FileManager.default.removeItem(at: lrcTmp) }
    try? FileManager.default.createDirectory(at: lyricsSub, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: singleDir, withIntermediateDirectories: true)

    let makeTrack: (URL, String, String, Int) -> Track = { url, title, artist, tn in
        Track(path: url.path, title: title, artist: artist, album: "Album", genre: "", folder: "Album", duration: 200, trackNumber: tn, discNumber: 1, sampleRate: 48000, bitDepth: 24, channels: 2, codec: "flac", fileSize: 1000, addedAt: Date(), lrcPath: nil)
    }

    // 1. Track-number-stripped title match ("01. アメヲマツ、.flac" <-> "アメヲマツ、.LRC")
    let t1URL = albumDir.appendingPathComponent("01. アメヲマツ、.flac")
    let lrc1 = albumDir.appendingPathComponent("アメヲマツ、.LRC")
    try? Data([0]).write(to: t1URL)
    try? "\u{FEFF}[00:01.00]雨を待つ\n".data(using: .utf8)?.write(to: lrc1)
    let found1 = LyricsStore.findLocalLrcURL(for: makeTrack(t1URL, "アメヲマツ、", "美波", 1))
    check(found1?.resolvingSymlinksInPath().path == lrc1.resolvingSymlinksInPath().path, "Finds title-matched .LRC ignoring leading track number & case")
    let decoded1 = found1.flatMap { LyricsStore.readLrcText(from: $0) } ?? ""
    check(LrcParser.parse(decoded1).first?.text == "雨を待つ", "Reads UTF-8 BOM LRC cleanly")

    // 2. Lyrics/ subfolder Artist - Title match + Shift-JIS encoding
    let t2URL = albumDir.appendingPathComponent("02. Lemon.flac")
    let lrc2 = lyricsSub.appendingPathComponent("米津玄師 - Lemon.lrc")
    try? Data([0]).write(to: t2URL)
    if let sjis = "[00:02.50]夢ならばどれほど\n".data(using: .shiftJIS) {
        try? sjis.write(to: lrc2)
    }
    let found2 = LyricsStore.findLocalLrcURL(for: makeTrack(t2URL, "Lemon", "米津玄師", 2))
    check(found2?.resolvingSymlinksInPath().path == lrc2.resolvingSymlinksInPath().path, "Finds Artist - Title LRC inside Lyrics/ subfolder")
    let decoded2 = found2.flatMap { LyricsStore.readLrcText(from: $0) } ?? ""
    check(LrcParser.parse(decoded2).first?.text == "夢ならばどれほど", "Reads Shift-JIS encoded LRC cleanly")

    // 3. Track-number-only LRC match ("03. DROP.flac" <-> "03.lrc") + Korean EUC-KR encoding
    let t3URL = albumDir.appendingPathComponent("03. DROP.flac")
    let lrc3 = albumDir.appendingPathComponent("03.lrc")
    try? Data([0]).write(to: t3URL)
    let eucKREnc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.EUC_KR.rawValue)))
    if let krData = "[00:03.00]한글 가사 테스트\n".data(using: eucKREnc) {
        try? krData.write(to: lrc3)
    }
    let found3 = LyricsStore.findLocalLrcURL(for: makeTrack(t3URL, "DROP", "美波", 3))
    check(found3?.resolvingSymlinksInPath().path == lrc3.resolvingSymlinksInPath().path, "Finds track-number LRC in album folder")
    let decoded3 = found3.flatMap { LyricsStore.readLrcText(from: $0) } ?? ""
    check(LrcParser.parse(decoded3).first?.text == "한글 가사 테스트", "Reads Korean EUC-KR encoded LRC cleanly")

    // 4. Single-track folder fallback (1 audio + 1 LRC even with different name)
    let sURL = singleDir.appendingPathComponent("track_master.flac")
    let sLrc = singleDir.appendingPathComponent("subtitles_kr.lrc")
    try? Data([0]).write(to: sURL)
    try? "[00:04.00]싱글 가사\n".data(using: .utf8)?.write(to: sLrc)
    let foundSingle = LyricsStore.findLocalLrcURL(for: makeTrack(sURL, "Different Name", "Artist", 1))
    check(foundSingle?.resolvingSymlinksInPath().path == sLrc.resolvingSymlinksInPath().path, "Single-track folder automatically adopts its lone LRC file")

    // 5. Unmatched track in multi-track folder must NOT wrongly steal another track's LRC
    let t4URL = albumDir.appendingPathComponent("04. Unrelated.flac")
    try? Data([0]).write(to: t4URL)
    let found4 = LyricsStore.findLocalLrcURL(for: makeTrack(t4URL, "Unrelated", "Other", 4))
    check(found4 == nil, "Unmatched track in multi-track folder does not steal other track LRC")
}

// 8. Constant-Time Token Security Check
func testTokenSecurity() {
    check(LanNetwork.constantTimeEquals("abc123", "abc123"), "Constant-time equals matches identical strings")
    check(!LanNetwork.constantTimeEquals("abc123", "abc124"), "Constant-time equals rejects different strings")

    // Verify position-only external playback ticks do not look like metadata changes (prevents 2s full-UI re-renders)
    let np1 = ExternalNowPlaying(appName: "Spotify", bundleID: TappableAudioApp.spotifyBundleID, title: "Song", artist: "Artist", album: "Album", genre: "", year: 0, duration: 200, position: 10.0, isPlaying: true, shuffle: false, repeatMode: .off, bitRate: 0, sampleRate: 0, artworkURL: "https://example.com/a.jpg")
    let np2 = ExternalNowPlaying(appName: "Spotify", bundleID: TappableAudioApp.spotifyBundleID, title: "Song", artist: "Artist", album: "Album", genre: "", year: 0, duration: 200, position: 12.0, isPlaying: true, shuffle: false, repeatMode: .off, bitRate: 0, sampleRate: 0, artworkURL: "https://example.com/a.jpg")
    let np3 = ExternalNowPlaying(appName: "Spotify", bundleID: TappableAudioApp.spotifyBundleID, title: "Song", artist: "Artist", album: "Album", genre: "", year: 0, duration: 200, position: 12.0, isPlaying: false, shuffle: false, repeatMode: .off, bitRate: 0, sampleRate: 0, artworkURL: "https://example.com/a.jpg")
    check(np1.isVisuallyEqual(to: np2), "Position-only external tick stays visually equal")
    check(!np1.isVisuallyEqual(to: np3), "Play-state flip invalidates visual equality")

    // Verify external app sample rate picker options follow hardware capabilities
    let opts = AppAudioTapEngine.selectableSampleRates(deviceRates: [44100, 48000, 96000])
    check(opts == [0, 44100, 48000, 96000], "Selectable external tap sample rates match device support")
    let fallbackOpts = AppAudioTapEngine.selectableSampleRates(deviceRates: [])
    check(fallbackOpts == [0, 44100, 48000, 96000], "Empty device rates fall back to standard options")
    check(AppAudioTapEngine.sampleRateLabel(0) == "장치 유지", "Zero rate formats as device-keep label")
    check(AppAudioTapEngine.sampleRateLabel(44100) == "44.1 kHz", "44100 formats as 44.1 kHz")

    // Verify hierarchical Mouse Back/Forward navigation across Albums & Folders after tab switching
    let nav = AppNavigationHistory()
    nav.rootFoldersProvider = { ["/Music"] }
    nav.selectSection(.albums)
    nav.openAlbum("STRAY SHEEP")
    nav.selectSection(.folders)
    nav.openFolder("/Music/Kenshi/STRAY SHEEP")
    nav.selectSection(.albums) // returns directly to STRAY SHEEP detail inside Albums
    check(nav.activeSection == .albums && nav.selectedAlbum == "STRAY SHEEP", "Returning to Albums keeps selected album")
    check(nav.goBack(), "Back inside Albums succeeds")
    check(nav.activeSection == .albums && nav.selectedAlbum == nil, "Back steps up inside Albums before jumping to Folders")
    check(nav.goForward(), "Forward returns to album detail")
    check(nav.activeSection == .albums && nav.selectedAlbum == "STRAY SHEEP", "Forward restores STRAY SHEEP detail")
    check(nav.goBack() && nav.activeSection == .albums && nav.selectedAlbum == nil, "Back returns to Albums root")
    check(nav.goBack() && nav.activeSection == .folders && nav.folderPath == "/Music/Kenshi/STRAY SHEEP", "Next Back jumps to Folders")
    // Now test Back inside nested Folder after switching to Albums and returning to Folders
    nav.selectSection(.albums)
    nav.selectSection(.folders)
    check(nav.goBack() && nav.activeSection == .folders && nav.folderPath == "/Music/Kenshi", "Back inside Folders steps up to parent folder first")
    check(nav.goBack() && nav.activeSection == .folders && nav.folderPath == "/Music", "Second Back steps up to root folder")
    check(nav.goBack() && nav.activeSection == .albums, "Third Back from single root returns to previous tab")
}

// 9. FLAC METADATA_BLOCK_PICTURE & Automatic Folder Album Art Discovery
func testArtworkDiscoveryAndFlacPicture() {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("aura-art-test-\(UUID().uuidString)")
    let albumDir = tmp.appendingPathComponent("Artist/MyAlbum")
    let cd1Dir = albumDir.appendingPathComponent("CD1")
    let customDir = tmp.appendingPathComponent("Artist/CustomArt")
    defer { try? FileManager.default.removeItem(at: tmp) }
    try? FileManager.default.createDirectory(at: cd1Dir, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: customDir, withIntermediateDirectories: true)

    // Write cover image in parent albumDir and verify CD1 inherits it
    let parentCover = albumDir.appendingPathComponent("Folder.JPEG")
    try? Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]).write(to: parentCover)
    let foundParent = LibraryManager.scanFolderForArtwork(dir: cd1Dir, rootFolders: [tmp.path])
    check(foundParent?.resolvingSymlinksInPath().path == parentCover.resolvingSymlinksInPath().path, "CD1 subfolder inherits parent Folder.JPEG")

    // Write both a back scan and a custom album art image; verify front/custom wins over back
    let backImg = customDir.appendingPathComponent("back_scan.jpg")
    let customImg = customDir.appendingPathComponent("MyJacket.png")
    try? Data(repeating: 0xAA, count: 2048).write(to: backImg)
    try? Data(repeating: 0xBB, count: 512).write(to: customImg)
    let foundCustom = LibraryManager.scanFolderForArtwork(dir: customDir, rootFolders: [tmp.path])
    check(foundCustom?.resolvingSymlinksInPath().path == customImg.resolvingSymlinksInPath().path, "Custom jacket image prioritized over back scan")

    // Build synthetic FLAC header containing STREAMINFO (0), VORBIS_COMMENT (4), and METADATA_BLOCK_PICTURE (6)
    var flac = Data([0x66, 0x4C, 0x61, 0x43]) // "fLaC"
    func appendBE32(_ v: UInt32, to d: inout Data) {
        d.append(UInt8((v >> 24) & 0xFF))
        d.append(UInt8((v >> 16) & 0xFF))
        d.append(UInt8((v >> 8) & 0xFF))
        d.append(UInt8(v & 0xFF))
    }
    func appendLE32(_ v: UInt32, to d: inout Data) {
        d.append(UInt8(v & 0xFF))
        d.append(UInt8((v >> 8) & 0xFF))
        d.append(UInt8((v >> 16) & 0xFF))
        d.append(UInt8((v >> 24) & 0xFF))
    }
    func appendFlacBlock(type: UInt8, isLast: Bool, payload: Data, to d: inout Data) {
        let len = payload.count
        d.append((isLast ? 0x80 : 0x00) | (type & 0x7F))
        d.append(UInt8((len >> 16) & 0xFF))
        d.append(UInt8((len >> 8) & 0xFF))
        d.append(UInt8(len & 0xFF))
        d.append(payload)
    }

    // STREAMINFO: 48000 Hz, 2ch, 24-bit, 480000 samples (10.0s)
    var si = Data(repeating: 0, count: 34)
    let sr: UInt64 = 48000
    let ch: UInt64 = 2 - 1
    let bps: UInt64 = 24 - 1
    let totalSamples: UInt64 = 480000
    let packed: UInt64 = (sr << 44) | (ch << 41) | (bps << 36) | totalSamples
    for i in 0..<8 {
        si[10 + i] = UInt8((packed >> UInt64((7 - i) * 8)) & 0xFF)
    }
    appendFlacBlock(type: 0, isLast: false, payload: si, to: &flac)

    // VORBIS_COMMENT
    var vc = Data()
    let vendor = Data("AURA".utf8)
    appendLE32(UInt32(vendor.count), to: &vc)
    vc.append(vendor)
    let comments = ["TITLE=フライハイト", "ARTIST=美波", "ALBUM=DROP", "GENRE=Rock", "TRACKNUMBER=2/5", "DISCNUMBER=1"]
    appendLE32(UInt32(comments.count), to: &vc)
    for c in comments {
        let b = Data(c.utf8)
        appendLE32(UInt32(b.count), to: &vc)
        vc.append(b)
    }
    appendFlacBlock(type: 4, isLast: false, payload: vc, to: &flac)

    // METADATA_BLOCK_PICTURE
    let mime = Data("image/jpeg".utf8)
    let imgPayload = Data([0xFF, 0xD8, 0xFF, 0xDB, 0x11, 0x22, 0x33, 0x44])
    var pic = Data()
    appendBE32(3, to: &pic) // Front cover
    appendBE32(UInt32(mime.count), to: &pic)
    pic.append(mime)
    appendBE32(0, to: &pic) // empty description
    appendBE32(500, to: &pic); appendBE32(500, to: &pic); appendBE32(24, to: &pic); appendBE32(0, to: &pic)
    appendBE32(UInt32(imgPayload.count), to: &pic)
    pic.append(imgPayload)
    appendFlacBlock(type: 6, isLast: true, payload: pic, to: &flac)

    let flacURL = tmp.appendingPathComponent("sample.flac")
    try? flac.write(to: flacURL)
    let flacMeta = LibraryManager.extractFlacMetadata(url: flacURL)
    check(flacMeta != nil, "Native FLAC metadata parsed")
    check(flacMeta?.sampleRate == 48000 && flacMeta?.bitDepth == 24 && flacMeta?.channels == 2, "FLAC STREAMINFO rate/bits/channels exact")
    checkApprox(flacMeta?.duration ?? 0, 10.0, tol: 0.01, "FLAC STREAMINFO duration exact")
    check(flacMeta?.title == "フライハイト" && flacMeta?.artist == "美波" && flacMeta?.album == "DROP", "FLAC VORBIS_COMMENT UTF-8 tags exact")
    check(flacMeta?.genre == "Rock" && flacMeta?.trackNumber == 2 && flacMeta?.discNumber == 1, "FLAC genre/track/disc exact")
    check(flacMeta?.artworkData == imgPayload, "Native FLAC METADATA_BLOCK_PICTURE extracted intact")
}

// 10. GitHub Release Update Checker (SemVer, DMG Asset Selection, Draft/Prerelease Filtering)
func testGitHubUpdateChecker() {
    check(UpdateManager.extractVersion(fromTag: "v0.22.0") == "0.22.0", "Extracts semver from v-prefixed tag")
    check(UpdateManager.extractVersion(fromTag: "macos-v0.22.1") == "0.22.1", "Extracts semver from macos-v tag")
    check(UpdateManager.compareSemVer("0.21.1", "0.21.0") == 1, "Patch bump detected as newer")
    check(UpdateManager.compareSemVer("0.22.0", "0.21.9") == 1, "Minor bump detected as newer")
    check(UpdateManager.compareSemVer("0.20.9", "0.21.0") == -1, "Older GitHub release not flagged as update")
    check(UpdateManager.compareSemVer("0.21.0", "0.21.0") == 0, "Equal version detected")

    let sampleJSON = """
    [
      {
        "tag_name": "v0.23.0-beta1",
        "name": "Beta",
        "draft": false,
        "prerelease": true,
        "html_url": "https://github.com/Mobil0010/AURA/releases/tag/v0.23.0-beta1",
        "body": "beta",
        "assets": []
      },
      {
        "tag_name": "v0.22.0",
        "name": "AURA 0.22.0",
        "draft": false,
        "prerelease": false,
        "html_url": "https://github.com/Mobil0010/AURA/releases/tag/v0.22.0",
        "body": "macOS Liquid Glass update",
        "published_at": "2026-12-24T00:00:00Z",
        "assets": [
          {
            "name": "AURA-macOS-0.22.0.dmg",
            "size": 2100000,
            "browser_download_url": "https://github.com/Mobil0010/AURA/releases/download/v0.22.0/AURA-macOS-0.22.0.dmg"
          }
        ]
      }
    ]
    """.data(using: .utf8)!

    let resNewer = UpdateManager.parseBestRelease(fromJSONData: sampleJSON, currentVersion: "0.21.0")
    check(resNewer != nil && resNewer!.isNewer, "GitHub release 0.22.0 flagged as newer than 0.21.0")
    check(resNewer?.release.dmgAssetName == "AURA-macOS-0.22.0.dmg", "DMG asset extracted from release")
    check(resNewer?.release.dmgDownloadURL?.absoluteString.hasSuffix(".dmg") == true, "DMG download URL extracted")

    let resSame = UpdateManager.parseBestRelease(fromJSONData: sampleJSON, currentVersion: "0.22.0")
    check(resSame != nil && !resSame!.isNewer, "Same version not flagged as update")
}

func testPlaybackAndUpdate() {
    check(!DriveManager.canReuse("old", rejected: nil, expiry: .distantPast), "Expired credential refresh")
    check(!DriveManager.canReuse("old", rejected: "old", expiry: .distantFuture), "Rejected token refresh")
    check(DriveManager.canReuse("new", rejected: "old", expiry: .distantFuture), "Concurrent refresh reuse")
    check(AudioPlayer.matchesPCM(source: 48000, engine: 48000, hardware: 48000, channels: 2, converted: false), "Matching PCM")
    check(!AudioPlayer.matchesPCM(source: 192000, engine: 48000, hardware: 48000, channels: 2, converted: false), "Reject resampled PCM")
    check(!AudioPlayer.matchesPCM(source: 48000, engine: 48000, hardware: 44100, channels: 2, converted: false), "Reject DAC mismatch")
    check(!AudioPlayer.matchesPCM(source: 48000, engine: 48000, hardware: 48000, channels: 2, converted: true), "Reject converted DSD")
    var order = ShuffleOrder()
    var visited = [2]
    for _ in 1..<10 { visited.append(order.next(current: visited.last!, count: 10, wrap: false)!) }
    check(Set(visited).count == 10, "Shuffle visits each item once")
    check(order.next(current: visited.last!, count: 10, wrap: false) == nil, "Shuffle terminates")
    check(order.previous(current: visited[9]) == visited[8], "Shuffle history")
    check(order.next(current: visited[8], count: 10, wrap: false) == visited[9], "Shuffle forward")
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
    let head = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4)!
    head.frameLength = 4
    for i in 0..<4 { head.floatChannelData![0][i] = 3 }
    let ring = StereoRingBuffer(capacityFrames: 4096)
    let tail: [Float] = [1,1,1,1]
    for fade in [0,2,4] {
        ring.clear()
        _ = ring.write(left: tail, right: tail, frames: 4)
        check(ring.join(head, fade: fade)?.overlap == fade, "Join length")
        check(ring.availableToRead == 8-fade, "Overlap frame accounting")
        _ = ring.write(left: tail, right: tail, frames: 4)
        var output = [Float]()
        while ring.availableToRead > 0 {
            var l = [Float](repeating: 0, count: 3), r = l
            let n = ring.read(left: &l, right: &r, frames: 3)
            check(l == r && n > 0, "Stereo continuity across callback boundaries")
            output += l.prefix(n)
        }
        let expected: [Float] = fade == 0 ? [1,1,1,1,3,3,3,3] : fade == 2 ? [1,1,2,3,3,3] : [1.5,2,2.5,3]
        check(output == expected + tail, "Gapless and linear crossfade samples")
    }
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: temp) }
    try! Data("abc".utf8).write(to: temp)
    let digest = "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    check(UpdateManager.matches(temp, size: 3, digest: digest), "Verified installer bytes")
    check(!UpdateManager.matches(temp, size: 4, digest: digest), "Reject truncated installer")
    check(!UpdateManager.matches(temp, size: 3, digest: nil), "Reject missing digest")
    check(!UpdateManager.matches(temp, size: 3, digest: digest + "0"), "Reject invalid hash")
    check(String(decoding: DriveManager.form(["x":"a+b&c="]), as: UTF8.self) == "x=a%2Bb%26c%3D", "OAuth form escaping")
}

#if AURA_CORE_TEST
func testDelayedPlayback() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
    defer { try? FileManager.default.removeItem(at: url) }
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    do {
        var settings = format.settings
        settings[AVLinearPCMIsNonInterleaved] = false
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let samples = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000)!
        samples.frameLength = 48000
        try file.write(from: samples)
    }
    func track(_ path: String) -> Track {
        Track(path: path, title: "Test", artist: "", album: "", genre: "", folder: "", duration: 1,
              trackNumber: 1, discNumber: 1, sampleRate: 48000, bitDepth: 32, channels: 2,
              codec: "wav", fileSize: 0, addedAt: Date(), lrcPath: nil)
    }
    let player = AudioPlayer()
    let good = track(url.path), bad = track(url.path + ".missing")
    player.delayTestDecoder()
    player.play(track: good, in: [good])
    RunLoop.main.run(until: Date().addingTimeInterval(0.19))
    check(player.isPreparing && player.testTimerRunning, "Timer survives first tick before decoding")
    player.pause()
    RunLoop.main.run(until: Date().addingTimeInterval(0.35))
    check(!player.isPlaying && player.testPaused && !player.testTimerRunning && player.testFrames == 48000, "Pause during buffering stays paused")
    player.play(track: bad, in: [bad,good])
    player.nextTrack()
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    check(player.isPlaying && !player.testPaused && player.errorMessage.isEmpty, "Stale error ignored")
    player.consumeTestFrames(24000)
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    checkApprox(player.currentTime, 0.5, tol: 0.01, "Clock follows rendered frames")
    player.consumeTestFrames(24000)
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    check(!player.isPlaying && !player.testTimerRunning, "Queue end stops timer")

    player.play(track: good, in: [good, good])
    RunLoop.main.run(until: Date().addingTimeInterval(0.35))
    check(player.testFrames == 96000, "Next file head prepared with 2s cushion before queue boundary")
    player.consumeTestFrames(52800)
    RunLoop.main.run(until: Date().addingTimeInterval(0.35))
    check(player.currentIndex == 1 && player.isPlaying, "Automatic handoff")
    checkApprox(player.currentTime, 0.1, tol: 0.01, "Handoff preserves rendered offset")
    check(player.testFrames == 43200, "Continuation does not duplicate or skip PCM frames")
    player.pause()
    check(!player.isPlaying && player.testPaused, "Pause toggles state cleanly")
    player.togglePlayPause()
    check(player.isPlaying && !player.testPaused, "togglePlayPause resumes playback cleanly")
    player.queue = []
    check(!player.isPlaying && player.testFrames == 0, "Queue clearing invalidates prepared audio")
}

func testAuditFixes() throws {
    // 1. SHA256SUMS.txt parser
    let sampleHash = String(repeating: "a", count: 64)
    let sums = "\(sampleHash)  AURA-macOS-0.22.1.dmg\n0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef *other.dmg\n"
    check(UpdateManager.parseSha256Sum(from: sums, assetName: "AURA-macOS-0.22.1.dmg") == "sha256:" + sampleHash, "SHA256SUMS parses standard format")
    check(UpdateManager.parseSha256Sum(from: sums, assetName: "other.dmg") == "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef", "SHA256SUMS parses binary * format")
    check(UpdateManager.parseSha256Sum(from: sums, assetName: "missing.dmg") == nil, "SHA256SUMS rejects missing asset")

    // 2. StereoRingBuffer generation guard & framesRead tracking
    let ring = StereoRingBuffer(capacityFrames: 8192)
    ring.clear(generation: 7)
    let ones = [Float](repeating: 0.25, count: 512)
    let rejected = ones.withUnsafeBufferPointer { lp in
        ones.withUnsafeBufferPointer { rp in
            ring.write(left: lp.baseAddress!, right: rp.baseAddress!, frames: 512, generation: 6)
        }
    }
    check(rejected == -1 && ring.availableToRead == 0, "Ring buffer rejects stale generation writes")
    let accepted = ones.withUnsafeBufferPointer { lp in
        ones.withUnsafeBufferPointer { rp in
            ring.write(left: lp.baseAddress!, right: rp.baseAddress!, frames: 512, generation: 7)
        }
    }
    check(accepted == 512 && ring.availableToRead == 512, "Ring buffer accepts matching generation")
    var outL = [Float](repeating: 0, count: 256), outR = outL
    let got = ring.read(left: &outL, right: &outR, frames: 256)
    check(got == 256 && ring.currentFramesRead == 256, "Ring buffer tracks rendered frames accurately")

    // 3. Truncated DSF file exits cleanly without infinite loop & cache pruning works
    let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("aura-audit-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }
    var dsf = Data()
    func le32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { dsf.append(contentsOf: $0) } }
    func le64(_ v: UInt64) { var x = v.littleEndian; withUnsafeBytes(of: &x) { dsf.append(contentsOf: $0) } }
    dsf.append(contentsOf: "DSD ".utf8); le64(28); le64(120); le64(0)
    dsf.append(contentsOf: "fmt ".utf8); le64(52); le32(1); le32(0); le32(2); le32(2)
    le32(2822400); le32(1); le64(65536); le32(4096); le32(0)
    dsf.append(contentsOf: "data".utf8); le64(12 + 32)
    dsf.append(Data(repeating: 0x69, count: 32)) // truncated well before 65536 samples
    let truncURL = tmpDir.appendingPathComponent("trunc.dsf")
    try dsf.write(to: truncURL)
    let outWav = try DsdDecoder.preparePcmWav(source: truncURL, cacheDir: tmpDir)
    check(FileManager.default.fileExists(atPath: outWav.path), "Truncated DSF terminates cleanly without infinite loop")
    DsdDecoder.pruneCache(in: tmpDir, maxBytes: 0)
    check(!FileManager.default.fileExists(atPath: outWav.path), "DSD cache pruner removes old WAVs over quota")

    // 4. LanNetwork sendAll + recvHeaders over fragmented socketpair
    var fds: [Int32] = [-1, -1]
    check(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0, "socketpair created")
    if fds[0] >= 0 && fds[1] >= 0 {
        defer { close(fds[0]); close(fds[1]) }
        LanNetwork.configureClientSocket(fds[0], timeoutSec: 2)
        LanNetwork.configureClientSocket(fds[1], timeoutSec: 2)
        DispatchQueue.global().async {
            _ = LanNetwork.sendAll(fds[1], data: Data("GET /status ".utf8))
            usleep(10_000)
            _ = LanNetwork.sendAll(fds[1], data: Data("HTTP/1.1\r\nHost: local\r\n\r\n".utf8))
        }
        let headers = LanNetwork.recvHeaders(fds[0], maxBytes: 4096)
        check(headers?.contains("GET /status HTTP/1.1") == true, "recvHeaders reassembles fragmented TCP headers")
    }

    // 5. SortOrder ascending/descending & FolderTreeIndex latestAddedAt
    let lib = LibraryManager()
    let now = Date()
    let t1 = Track(path: "/music/a/01.flac", title: "Alpha", artist: "BArtist", album: "BAlbum", genre: "", folder: "a", duration: 120, trackNumber: 1, discNumber: 1, sampleRate: 48000, bitDepth: 24, channels: 2, codec: "flac", fileSize: 1000, addedAt: now.addingTimeInterval(-100))
    let t2 = Track(path: "/music/b/02.flac", title: "Zeta", artist: "AArtist", album: "AAlbum", genre: "", folder: "b", duration: 300, trackNumber: 2, discNumber: 1, sampleRate: 48000, bitDepth: 24, channels: 2, codec: "flac", fileSize: 1000, addedAt: now)
    check(lib.sorted([t1, t2], by: .titleDesc).first?.title == "Zeta", "SortOrder.titleDesc sorts descending")
    check(lib.sorted([t1, t2], by: .artistDesc).first?.artist == "BArtist", "SortOrder.artistDesc sorts descending")
    check(lib.sorted([t1, t2], by: .oldest).first?.title == "Alpha", "SortOrder.oldest sorts oldest first")
    check(lib.sorted([t1, t2], by: .durationDesc).first?.duration == 300, "SortOrder.durationDesc sorts longest first")
    let fIdx = FolderTreeIndex.build(from: [t1, t2], roots: ["/music"])
    check(fIdx.subtreeLatestAddedAt["/music"] == now, "FolderTreeIndex tracks subtree latest addedAt")

    // 6. AppNavigationHistory (Mouse Back/Forward + tab/folder/album history)
    let nav = AppNavigationHistory()
    check(!nav.canGoBack && !nav.canGoForward, "Initial nav history has no back/forward")
    nav.selectSection(.folders)
    nav.setInitialFolderIfUnset("/music")
    nav.openFolder("/music/artistA")
    nav.selectSection(.albums)
    nav.openAlbum("Album1")
    check(nav.canGoBack && !nav.canGoForward, "History records section + folder + album steps")
    nav.showExpandedPlayer = true
    check(nav.goBack() && !nav.showExpandedPlayer && nav.selectedAlbum == "Album1", "Back closes expanded player first")
    check(nav.goBack() && nav.activeSection == .albums && nav.selectedAlbum == nil, "Back returns from album detail to album list")
    check(nav.goBack() && nav.activeSection == .folders && nav.folderPath == "/music/artistA", "Back returns to previous subfolder")
    check(nav.goBack() && nav.activeSection == .folders && nav.folderPath == "/music", "Back returns to root folder without bouncing to nil")
    check(nav.goBack() && nav.activeSection == .home && !nav.canGoBack && nav.canGoForward, "Back returns to Home")
    check(nav.goForward() && nav.activeSection == .folders && nav.folderPath == "/music", "Forward steps to root folder")
    check(nav.goForward() && nav.activeSection == .folders && nav.folderPath == "/music/artistA", "Forward steps to subfolder")
    nav.selectSection(.songs)
    check(!nav.canGoForward && nav.activeSection == .songs, "New navigation truncates forward branch")

    // 7. AppAudioTapEngine stereo buffer extraction & writing (interleaved + planar + offset)
    var interleavedIn: [Float] = [0.25, -0.25, 0.5, -0.5, 0.75, -0.75, 1.0, -1.0]
    var tapL = [Float](repeating: 0, count: 4), tapR = [Float](repeating: 0, count: 4)
    interleavedIn.withUnsafeMutableBytes { rawIn in
        var abl = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(rawIn.count), mData: rawIn.baseAddress)
        )
        let n = withUnsafePointer(to: &abl) { ptr in
            AppAudioTapEngine.extractStereo(from: ptr, tapBufferOffset: 0, left: &tapL, right: &tapR, maxFrames: 4)
        }
        check(n == 4 && abs(tapL[2] - 0.75) < 1e-6 && abs(tapR[2] + 0.75) < 1e-6, "AppAudioTapEngine extracts interleaved stereo Float32")
    }
    var interleavedOut = [Float](repeating: 0, count: 8)
    interleavedOut.withUnsafeMutableBytes { rawOut in
        var abl = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(rawOut.count), mData: rawOut.baseAddress)
        )
        withUnsafeMutablePointer(to: &abl) { ptr in
            AppAudioTapEngine.writeStereo(left: tapL, right: tapR, frames: 4, to: ptr)
        }
    }
    check(abs(interleavedOut[4] - 0.75) < 1e-6 && abs(interleavedOut[5] + 0.75) < 1e-6, "AppAudioTapEngine writes interleaved stereo Float32")

    // 8. Apple Music & Spotify external metadata parser
    let amRaw = "playing\tDROP\t美波\tDROP EP\tJ-Pop\t2021\t245.5\t62.25\ttrue\tone\t1411\t48000\t"
    let amParsed = AppAudioTapEngine.parseExternalPollOutput(amRaw, appName: "Apple Music", bundleID: TappableAudioApp.appleMusicBundleID)
    check(amParsed?.title == "DROP" && amParsed?.artist == "美波" && amParsed?.year == 2021, "Apple Music metadata parsed accurately")
    check(amParsed?.isPlaying == true && amParsed?.shuffle == true && amParsed?.repeatMode == .one && amParsed?.sampleRate == 48000, "Apple Music playback flags & rate parsed")
    let spRaw = "paused\tKawaki wo Ameku\tMinami\tKawaki wo Ameku\t\t0\t251.2\t30.5\tfalse\ttrue\t0\t0\thttps://i.scdn.co/image/test"
    let spParsed = AppAudioTapEngine.parseExternalPollOutput(spRaw, appName: "Spotify", bundleID: TappableAudioApp.spotifyBundleID)
    check(spParsed?.isPlaying == false && spParsed?.repeatMode == .all && spParsed?.artworkURL == "https://i.scdn.co/image/test", "Spotify metadata & artwork URL parsed")

    // 9. Direct CoreAudio HAL Bit-Perfect format selection, bit-exact PCM writing, auto-unity volume & SignalInfo badges
    func makePhysDesc(rate: Double, bits: UInt32, isFloat: Bool, channels: UInt32 = 2) -> AudioStreamRangedDescription {
        let flags: AudioFormatFlags = isFloat
            ? (kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked)
            : (kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked)
        let bytesPerSample = bits / 8
        let asbd = AudioStreamBasicDescription(
            mSampleRate: rate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: flags,
            mBytesPerPacket: bytesPerSample * channels,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerSample * channels,
            mChannelsPerFrame: channels,
            mBitsPerChannel: bits,
            mReserved: 0
        )
        return AudioStreamRangedDescription(
            mFormat: asbd,
            mSampleRateRange: AudioValueRange(mMinimum: rate, mMaximum: rate)
        )
    }

    let dacFormats = [
        makePhysDesc(rate: 44100, bits: 16, isFloat: false),
        makePhysDesc(rate: 44100, bits: 24, isFloat: false),
        makePhysDesc(rate: 44100, bits: 32, isFloat: true),
        makePhysDesc(rate: 96000, bits: 16, isFloat: false),
        makePhysDesc(rate: 96000, bits: 32, isFloat: true),
    ]
    let chosen24at44 = CoreAudioDevices.chooseBestPhysicalFormat(available: dacFormats, targetRate: 44100, preferredBits: 24)
    check(chosen24at44?.mBitsPerChannel == 24 && !CoreAudioDevices.isFloatPcm(chosen24at44!), "24-bit/44.1kHz selects 24-bit Integer physical format over 16-bit and Float")
    let chosen16at44 = CoreAudioDevices.chooseBestPhysicalFormat(available: dacFormats, targetRate: 44100, preferredBits: 16)
    check(chosen16at44?.mBitsPerChannel == 16 && !CoreAudioDevices.isFloatPcm(chosen16at44!), "16-bit/44.1kHz selects 16-bit Integer physical format")
    let chosen24at96 = CoreAudioDevices.chooseBestPhysicalFormat(available: dacFormats, targetRate: 96000, preferredBits: 24)
    check(chosen24at96?.mBitsPerChannel == 32 && CoreAudioDevices.isFloatPcm(chosen24at96!), "24-bit/96kHz prefers 32-bit Float over truncating down to 16-bit Integer")
    let chosenMissing = CoreAudioDevices.chooseBestPhysicalFormat(available: dacFormats, targetRate: 192000, preferredBits: 24)
    check(chosenMissing == nil, "Unsupported DAC sample rate returns nil physical format")

    // Bit-exact Direct HAL output conversion tests (Int16, Int32 carrying 24-bit, Float32 multi-ch)
    let int16SamplesL: [Int16] = [-32768, -12345, 0, 32767]
    let int16SamplesR: [Int16] = [32767, 0, -1, -32768]
    let flt16L = int16SamplesL.map { Float($0) / 32768.0 }
    let flt16R = int16SamplesR.map { Float($0) / 32768.0 }
    var outInt16 = [Int16](repeating: 0, count: 8)
    let fmtInt16 = makePhysDesc(rate: 44100, bits: 16, isFloat: false).mFormat
    outInt16.withUnsafeMutableBytes { raw in
        var abl = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress)
        )
        withUnsafeMutablePointer(to: &abl) { ptr in
            check(AudioPlayer.halFrameCount(in: ptr, format: fmtInt16) == 4, "halFrameCount computes exact Int16 stereo frame count")
            AudioPlayer.writeHalOutput(left: flt16L, right: flt16R, frameOffset: 0, frames: 4, to: ptr, format: fmtInt16)
        }
    }
    check(outInt16[0] == -32768 && outInt16[1] == 32767 && outInt16[2] == -12345 && outInt16[5] == -1 && outInt16[6] == 32767 && outInt16[7] == -32768, "Direct HAL Int16 output is bit-exact across full dynamic range")

    let int24SamplesL: [Int32] = [-8388608, -1234567, 0, 8388607]
    let int24SamplesR: [Int32] = [8388607, 42, -1, -8388608]
    let flt24L = int24SamplesL.map { Float($0) / 8388608.0 }
    let flt24R = int24SamplesR.map { Float($0) / 8388608.0 }
    var outInt32 = [Int32](repeating: 0, count: 8)
    let fmtInt32 = makePhysDesc(rate: 96000, bits: 32, isFloat: false).mFormat
    outInt32.withUnsafeMutableBytes { raw in
        var abl = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress)
        )
        withUnsafeMutablePointer(to: &abl) { ptr in
            AudioPlayer.writeHalOutput(left: flt24L, right: flt24R, frameOffset: 0, frames: 4, to: ptr, format: fmtInt32)
        }
    }
    check(outInt32[0] == (-8388608 << 8) && outInt32[1] == (8388607 << 8) && outInt32[2] == (-1234567 << 8) && outInt32[3] == (42 << 8) && outInt32[5] == (-1 << 8) && outInt32[6] == (8388607 << 8), "Direct HAL 24-in-32 Int32 output is 100% bit-exact (0 LSB error)")

    var out4chFloat = [Float](repeating: 99.0, count: 16)
    let fmt4chFloat = makePhysDesc(rate: 48000, bits: 32, isFloat: true, channels: 4).mFormat
    out4chFloat.withUnsafeMutableBytes { raw in
        var abl = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(mNumberChannels: 4, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress)
        )
        withUnsafeMutablePointer(to: &abl) { ptr in
            AudioPlayer.writeHalOutput(left: flt16L, right: flt16R, frameOffset: 0, frames: 4, to: ptr, format: fmt4chFloat)
        }
    }
    check(out4chFloat[0] == flt16L[0] && out4chFloat[1] == flt16R[0] && out4chFloat[2] == 0 && out4chFloat[3] == 0, "Direct HAL multi-channel Float32 writes L/R and zeroes unused channels")

    // Auto-unity volume snap when enabling Bit-Perfect
    let bpPlayer = AudioPlayer()
    check(bpPlayer.volume < 1.0, "Default player volume starts below 100%")
    var bpCfg = AudioConfig()
    bpCfg.bitPerfect = true
    bpPlayer.applyConfig(bpCfg)
    check(abs(bpPlayer.volume - 1.0) < 1e-6, "Enabling Bit-Perfect automatically snaps volume to 100% unity")

    // SignalInfo compactBadge clarity
    let bpSig = SignalInfo(inputRate: 44100, inputBits: 24, outputRate: 44100, outputBits: 24, channels: 2, deviceName: "DAC", bitPerfect: true, attenuated: false, exclusiveHog: true, directHal: true, physicalFormatSummary: "44.1 kHz · 24-bit Integer", soxUsed: false, dsdConverted: false)
    check(bpSig.compactBadge == "Bit-Perfect · 24bit · 44.1 kHz · Hog", "Bit-Perfect + Hog compactBadge clearly reports active Bit-Perfect state")
    var attSig = bpSig
    attSig.bitPerfect = false
    attSig.attenuated = true
    check(attSig.compactBadge.hasPrefix("감쇠 · "), "Attenuated Bit-Perfect compactBadge clearly warns of attenuation")
}
#endif

@main
struct AuraCoreTestRunner {
    static func main() {
        testBiquadAndHeadroom()
        testDspChain()
        testLibsoxrResampling()
        testDsdFixture()
        testLoudness()
        testAutoEqAndApo()
        testLrcAndKaraoke()
        testTokenSecurity()
        testArtworkDiscoveryAndFlacPicture()
        testGitHubUpdateChecker()
        testPlaybackAndUpdate()
        #if AURA_CORE_TEST
        try! testDelayedPlayback()
        try! testAuditFixes()
        #endif
        print("PASS: \(checks) macOS AURA full-suite checks passed")
    }
}
