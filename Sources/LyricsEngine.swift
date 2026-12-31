import Foundation
import AppKit

// MARK: - LRC Parser (port of Android Lrc.java)

struct LyricWord: Identifiable, Equatable {
    let id = UUID()
    let time: Double // seconds
    let text: String
}

struct LyricLine: Identifiable, Equatable {
    let id = UUID()
    let time: Double // seconds
    let text: String
    let words: [LyricWord]
}

enum LrcParser {
    private static let lineRegex = try! NSRegularExpression(pattern: #"\[(\d+):(\d{2})(?:[.:](\d{1,3}))?\]"#)
    private static let wordRegex = try! NSRegularExpression(pattern: #"<(\d+):(\d{2})(?:[.:](\d{1,3}))?>"#)
    private static let offsetRegex = try! NSRegularExpression(pattern: #"\[offset:([+-]?\d+)\]"#, options: [.caseInsensitive])

    private static func timestamp(match: NSTextCheckingResult, in ns: NSString) -> Double? {
        guard let mins = Double(ns.substring(with: match.range(at: 1))),
              let secs = Double(ns.substring(with: match.range(at: 2))),
              secs < 60 else { return nil }
        var ms: Double = 0
        if match.range(at: 3).location != NSNotFound {
            let frac = ns.substring(with: match.range(at: 3))
            let padded = (frac + "00").prefix(3)
            ms = Double(padded) ?? 0
        }
        return mins * 60.0 + secs + ms / 1000.0
    }

    static func parse(_ content: String) -> [LyricLine] {
        var offsetSec: Double = 0
        let fullNS = content as NSString
        if let m = offsetRegex.firstMatch(in: content, range: NSRange(location: 0, length: fullNS.length)),
           let ms = Double(fullNS.substring(with: m.range(at: 1))) {
            offsetSec = ms / 1000.0
        }

        var lines: [LyricLine] = []
        for raw in content.components(separatedBy: .newlines) {
            let ns = raw as NSString
            let matches = lineRegex.matches(in: raw, range: NSRange(location: 0, length: ns.length))
            if matches.isEmpty { continue }
            var times: [Double] = []
            var endIdx = 0
            for m in matches {
                if let t = timestamp(match: m, in: ns) {
                    times.append(max(0, t + offsetSec))
                    endIdx = m.range.location + m.range.length
                }
            }
            if times.isEmpty { continue }
            let lyric = ns.substring(from: endIdx).trimmingCharacters(in: .whitespaces)
            let lyricNS = lyric as NSString
            let wordMatches = wordRegex.matches(in: lyric, range: NSRange(location: 0, length: lyricNS.length))

            var words: [LyricWord] = []
            var plain = lyric
            if !wordMatches.isEmpty {
                var builder = lyricNS.substring(to: wordMatches[0].range.location)
                for i in 0..<wordMatches.count {
                    let wm = wordMatches[i]
                    let start = wm.range.location + wm.range.length
                    let stop = (i + 1 < wordMatches.count) ? wordMatches[i + 1].range.location : lyricNS.length
                    let segment = lyricNS.substring(with: NSRange(location: start, length: max(0, stop - start)))
                    if let wt = timestamp(match: wm, in: lyricNS) {
                        words.append(LyricWord(time: max(0, wt + offsetSec), text: segment))
                    }
                    builder += segment
                }
                plain = builder
            }
            for t in times {
                lines.append(LyricLine(time: t, text: plain, words: words))
            }
        }
        return lines.sorted { $0.time < $1.time }
    }

    static func activeIndex(in lines: [LyricLine], at position: Double) -> Int {
        var lo = 0
        var hi = lines.count - 1
        var found = -1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            if lines[mid].time <= position {
                found = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return found
    }
}

// MARK: - Karaoke Word Timing (port of Android KaraokeTiming.java)

struct KaraokeSlot: Equatable {
    let startIndex: Int // UTF-16/character offset in line.text
    let endIndex: Int
    let startTime: Double
    let endTime: Double
}

struct KaraokeLineTiming: Equatable {
    let slots: [KaraokeSlot]
    let estimated: Bool
}

enum KaraokeTiming {
    static func build(lines: [LyricLine], index: Int, duration: Double) -> KaraokeLineTiming {
        let line = lines[index]
        let chars = Array(line.text)
        let rawEnd: Double = (index + 1 < lines.count)
            ? lines[index + 1].time
            : min(duration > line.time ? duration : line.time + 6.0, line.time + 8.0)
        let end = max(line.time + 0.05, rawEnd)

        if !line.words.isEmpty {
            var slots: [KaraokeSlot] = []
            var cursor = 0
            for i in 0..<line.words.count {
                let w = line.words[i]
                let wChars = Array(w.text)
                let start = cursor
                let stop = min(chars.count, start + wChars.count)
                let t0 = max(line.time, w.time)
                let t1 = (i + 1 < line.words.count) ? max(t0 + 0.05, line.words[i + 1].time) : max(t0 + 0.05, end)
                if stop > start {
                    slots.append(KaraokeSlot(startIndex: start, endIndex: stop, startTime: t0, endTime: t1))
                }
                cursor = stop
            }
            return KaraokeLineTiming(slots: slots, estimated: false)
        }

        // Estimate word spans when only line-level timestamps exist
        var spans: [(Int, Int)] = []
        var i = 0
        while i < chars.count {
            while i < chars.count && chars[i].isWhitespace { i += 1 }
            let start = i
            while i < chars.count && !chars[i].isWhitespace { i += 1 }
            if i > start { spans.append((start, i)) }
        }
        let totalWeight = max(1, spans.reduce(0) { $0 + ($1.1 - $1.0) })
        let until = min(end, line.time + 10.0)
        var walked = 0
        var slots: [KaraokeSlot] = []
        for (s, e) in spans {
            let w = e - s
            let t0 = line.time + (until - line.time) * Double(walked) / Double(totalWeight)
            walked += w
            let t1 = line.time + (until - line.time) * Double(walked) / Double(totalWeight)
            slots.append(KaraokeSlot(startIndex: s, endIndex: e, startTime: t0, endTime: max(t0 + 0.02, t1)))
        }
        return KaraokeLineTiming(slots: slots, estimated: true)
    }

    /// Returns number of characters highlighted up to `position`.
    static func highlightedCharCount(text: String, timing: KaraokeLineTiming, at position: Double) -> Int {
        var current: KaraokeSlot?
        for slot in timing.slots {
            if slot.startTime > position { break }
            current = slot
        }
        guard let slot = current else { return 0 }
        if position >= slot.endTime { return slot.endIndex }
        let span = max(1, slot.endIndex - slot.startIndex)
        let frac = max(0.0, min(1.0, (position - slot.startTime) / max(0.001, slot.endTime - slot.startTime)))
        return min(text.count, slot.startIndex + Int(ceil(frac * Double(span))))
    }
}

// MARK: - Lyrics Repository (Local LRC + Optional LRCLIB Online Fetch)

final class LyricsStore: ObservableObject {
    @Published var lines: [LyricLine] = []
    @Published var plainLyrics: String = ""
    @Published var sourceLabel: String = ""
    @Published var statusMessage: String = "곡을 재생하면 가사를 표시합니다."
    @Published var isLoading: Bool = false

    private var currentTrackPath: String = ""
    private let cacheDir: URL

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        cacheDir = base.appendingPathComponent("AURA/LyricsCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    private func cacheFile(for path: String) -> URL {
        var hash: UInt64 = 14695981039346656037
        for byte in path.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return cacheDir.appendingPathComponent(String(format: "%016llx.lrc", hash))
    }

    func load(for track: Track?, allowOnline: Bool, forceReload: Bool = false) {
        guard let track else {
            currentTrackPath = ""
            isLoading = false
            lines = []
            plainLyrics = ""
            sourceLabel = ""
            statusMessage = "재생 중인 곡이 없습니다."
            return
        }
        if !forceReload && track.path == currentTrackPath && (!lines.isEmpty || !plainLyrics.isEmpty) { return }
        currentTrackPath = track.path
        lines = []
        plainLyrics = ""
        sourceLabel = ""
        isLoading = true

        let expectedPath = track.path
        let cached = cacheFile(for: track.path)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var found: (String, String)?
            if let lrcURL = Self.findLocalLrcURL(for: track),
               let content = Self.readLrcText(from: lrcURL) {
                found = (content, "로컬 LRC · \(lrcURL.lastPathComponent)")
            } else if FileManager.default.fileExists(atPath: cached.path),
                      let content = Self.readLrcText(from: cached) {
                found = (content, "저장된 가사")
            }
            DispatchQueue.main.async {
                guard let self, self.currentTrackPath == expectedPath else { return }
                if let (text, src) = found {
                    self.isLoading = false
                    self.apply(text: text, source: src)
                } else if allowOnline {
                    self.fetchFromLrclib(track: track)
                } else {
                    self.isLoading = false
                    self.statusMessage = "폴더 내 일치하는 LRC 가사가 없습니다. 설정에서 LRCLIB 검색을 켜거나 LRC 파일을 연결해 주세요."
                }
            }
        }
    }

    func attachLocalLrc(for track: Track) {
        let panel = NSOpenPanel()
        panel.title = "LRC 가사 파일 연결"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url,
           let text = Self.readLrcText(from: url) {
            try? text.write(to: cacheFile(for: track.path), atomically: true, encoding: .utf8)
            apply(text: text, source: "연결된 LRC · \(url.lastPathComponent)")
        }
    }

    // MARK: - Automatic Folder LRC Discovery & Multi-Encoding Reader

    private static let lrcSubfolderNames: Set<String> = ["lyrics", "lrc", "lyric", "subtitles", "가사"]

    /// Decodes `.lrc` text supporting UTF-8 (with/without BOM), UTF-16 LE/BE, Korean CP949/EUC-KR, and Japanese Shift-JIS.
    static func readLrcText(from url: URL) -> String? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        let bytes = [UInt8](data.prefix(3))
        var text: String?

        // Check explicit Unicode BOMs first
        if bytes.count >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF {
            text = String(data: data.dropFirst(3), encoding: .utf8)
        } else if bytes.count >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE {
            text = String(data: data, encoding: .utf16LittleEndian)
        } else if bytes.count >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF {
            text = String(data: data, encoding: .utf16BigEndian)
        }

        if text == nil {
            let eucKR = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.EUC_KR.rawValue)))
            let cp949 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosKorean.rawValue)))
            let dosJP = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosJapanese.rawValue)))
            // Strict UTF-8 first; then strict EUC-KR (rejects Shift-JIS 0x81..0x9F lead bytes); then Shift-JIS; then CP949 fallback
            let candidates: [String.Encoding] = [.utf8, eucKR, .shiftJIS, dosJP, cp949, .utf16, .isoLatin1]
            for enc in candidates {
                if let decoded = String(data: data, encoding: enc), !decoded.isEmpty {
                    text = decoded
                    break
                }
            }
        }

        guard var result = text else { return nil }
        if result.hasPrefix("\u{FEFF}") {
            result.removeFirst()
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : result
    }

    private static func normalizeLrcKey(_ raw: String, stripLeadingTrackNumber: Bool) -> String {
        var s = raw.precomposedStringWithCompatibilityMapping.lowercased()
        if stripLeadingTrackNumber {
            // Strip common prefixes like "01. ", "1-02 - ", "03_", "[01] "
            if let rx = try? NSRegularExpression(pattern: #"^\s*(?:\[\s*\d+\s*\]|\d{1,2}\s*[-.]\s*\d{1,3}|\d{1,3})\s*[-._)\]]*\s+"#) {
                let ns = s as NSString
                s = rx.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: ns.length), withTemplate: "")
            }
        }
        return s.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    private static func leadingTrackNumber(in stem: String) -> Int? {
        let s = stem.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespaces)
        // Match "1-03 ..." (disc-track -> track 3) or "03. ..." / "03 ..." / "03"
        if let discRx = try? NSRegularExpression(pattern: #"^\d{1,2}\s*[-.]\s*(\d{1,3})(?:\b|[\s._\-\)])"#) {
            let ns = s as NSString
            if let m = discRx.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)),
               let num = Int(ns.substring(with: m.range(at: 1))), num > 0 {
                return num
            }
        }
        if let rx = try? NSRegularExpression(pattern: #"^(\d{1,3})(?:$|[\s._\-\)])"#) {
            let ns = s as NSString
            if let m = rx.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)),
               let num = Int(ns.substring(with: m.range(at: 1))), num > 0 {
                return num
            }
        }
        return nil
    }

    /// Automatically locates a matching `.lrc` file in the track's folder, `Lyrics/` subfolder, or parent disc folder.
    static func findLocalLrcURL(for track: Track) -> URL? {
        guard !track.isDrive, !track.path.hasPrefix("external://") else { return nil }
        let fm = FileManager.default

        // 0. Fast-path explicit lrcPath or exact sibling .lrc
        if let explicit = track.lrcPath, !explicit.isEmpty, fm.fileExists(atPath: explicit) {
            return URL(fileURLWithPath: explicit)
        }
        let exactSibling = track.url.deletingPathExtension().appendingPathExtension("lrc")
        if fm.fileExists(atPath: exactSibling.path) {
            return exactSibling
        }

        let dir = track.url.deletingLastPathComponent()
        var candidateDirs: [URL] = [dir]
        if let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for entry in entries {
                if (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                   lrcSubfolderNames.contains(entry.lastPathComponent.lowercased()) {
                    candidateDirs.append(entry)
                }
            }
        }
        let dirLower = dir.lastPathComponent.lowercased()
        if dirLower.hasPrefix("cd") || dirLower.hasPrefix("disc") || dirLower.hasPrefix("disk") || dirLower.contains("bonus") {
            let parent = dir.deletingLastPathComponent()
            if parent.path != dir.path { candidateDirs.append(parent) }
        }

        var lrcFiles: [(url: URL, stem: String, isSameDir: Bool)] = []
        var audioCountInDir = 0

        for (dirIdx, searchDir) in candidateDirs.enumerated() {
            guard let items = try? fm.contentsOfDirectory(
                at: searchDir,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for item in items {
                let name = item.lastPathComponent
                if name.hasPrefix("._") || name.hasPrefix(".") { continue }
                let ext = item.pathExtension.lowercased()
                if dirIdx == 0 && LibraryManager.supportedExtensions.contains(ext) {
                    audioCountInDir += 1
                }
                if ext == "lrc" {
                    lrcFiles.append((url: item, stem: item.deletingPathExtension().lastPathComponent, isSameDir: dirIdx == 0))
                }
            }
        }
        guard !lrcFiles.isEmpty else { return nil }

        let audioStem = track.url.deletingPathExtension().lastPathComponent
        let audioStemNFC = audioStem.precomposedStringWithCompatibilityMapping.lowercased()

        // 1. Exact stem match (case / NFD-NFC / .LRC extension insensitive)
        if let exact = lrcFiles.first(where: { $0.stem.precomposedStringWithCompatibilityMapping.lowercased() == audioStemNFC }) {
            return exact.url
        }

        let audioKey = normalizeLrcKey(audioStem, stripLeadingTrackNumber: true)
        let titleKey = normalizeLrcKey(track.title, stripLeadingTrackNumber: true)
        let artistTitleKey = track.artist.isEmpty ? "" : normalizeLrcKey("\(track.artist) \(track.title)", stripLeadingTrackNumber: false)
        let titleArtistKey = track.artist.isEmpty ? "" : normalizeLrcKey("\(track.title) \(track.artist)", stripLeadingTrackNumber: false)
        let trackNum = track.trackNumber > 0 ? track.trackNumber : leadingTrackNumber(in: audioStem)

        // 2. Normalized title or stripped audio stem match (e.g. "01. Song.flac" <-> "Song.lrc")
        var bestURL: URL?
        var bestScore = 0

        for cand in lrcFiles {
            let fullKey = normalizeLrcKey(cand.stem, stripLeadingTrackNumber: false)
            let strippedKey = normalizeLrcKey(cand.stem, stripLeadingTrackNumber: true)
            let candNum = leadingTrackNumber(in: cand.stem)
            let sameDirBonus = cand.isSameDir ? 5 : 0
            let numBonus = (trackNum != nil && candNum == trackNum) ? 12 : 0
            var score = 0

            if !audioKey.isEmpty && (strippedKey == audioKey || fullKey == audioKey) {
                score = 100 + sameDirBonus + numBonus
            } else if !titleKey.isEmpty && (strippedKey == titleKey || fullKey == titleKey) {
                score = 95 + sameDirBonus + numBonus
            } else if !artistTitleKey.isEmpty && (fullKey == artistTitleKey || fullKey == titleArtistKey || strippedKey == artistTitleKey || strippedKey == titleArtistKey) {
                score = 90 + sameDirBonus + numBonus
            } else if titleKey.count >= 2 && (strippedKey.contains(titleKey) || fullKey.contains(titleKey)) {
                let lenDiff = abs(strippedKey.count - titleKey.count)
                score = max(55, 80 - min(25, lenDiff)) + sameDirBonus + numBonus
            } else if !strippedKey.isEmpty && strippedKey.count >= 3 && (audioKey.contains(strippedKey) || titleKey.contains(strippedKey)) {
                let lenDiff = abs(audioKey.count - strippedKey.count)
                score = max(50, 74 - min(24, lenDiff)) + sameDirBonus + numBonus
            }

            if score > bestScore {
                bestScore = score
                bestURL = cand.url
            }
        }
        if let bestURL { return bestURL }

        // 3. Unique leading track number match inside the same album folder (e.g. "03. DROP.flac" <-> "03.lrc")
        if let tNum = trackNum {
            let numMatches = lrcFiles.filter { $0.isSameDir && leadingTrackNumber(in: $0.stem) == tNum }
            if numMatches.count == 1 {
                return numMatches[0].url
            }
        }

        // 4. Single-track folder fallback (1 audio file + 1 LRC file in folder)
        if audioCountInDir <= 1 && lrcFiles.count == 1 {
            return lrcFiles[0].url
        }

        return nil
    }

    func fetchFromLrclib(track: Track) {
        isLoading = true
        statusMessage = "LRCLIB에서 가사를 찾고 있습니다…"
        var comps = URLComponents(string: "https://lrclib.net/api/get")!
        comps.queryItems = [
            URLQueryItem(name: "track_name", value: track.title),
            URLQueryItem(name: "artist_name", value: track.artist),
            URLQueryItem(name: "album_name", value: track.album),
            URLQueryItem(name: "duration", value: String(Int(track.duration.rounded())))
        ]
        guard let url = comps.url else {
            isLoading = false
            statusMessage = "가사 검색 주소를 만들 수 없습니다."
            return
        }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("AURA-macOS/\(UpdateManager.currentVersion) (https://github.com/Mobil0010/AURA-mac)", forHTTPHeaderField: "User-Agent")

        let expectedPath = track.path
        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self, self.currentTrackPath == expectedPath else { return }
                self.isLoading = false
                guard error == nil,
                      let http = response as? HTTPURLResponse,
                      http.statusCode == 200,
                      let data,
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    self.statusMessage = "일치하는 온라인 가사를 찾지 못했습니다."
                    return
                }
                if let synced = obj["syncedLyrics"] as? String, !synced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    try? synced.write(to: self.cacheFile(for: track.path), atomically: true, encoding: .utf8)
                    self.apply(text: synced, source: "LRCLIB 싱크 가사")
                } else if let plain = obj["plainLyrics"] as? String, !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    try? plain.write(to: self.cacheFile(for: track.path), atomically: true, encoding: .utf8)
                    self.apply(text: plain, source: "LRCLIB 일반 가사")
                } else {
                    self.statusMessage = "가사 내용이 비어 있습니다."
                }
            }
        }.resume()
    }

    private func apply(text: String, source: String) {
        let parsed = LrcParser.parse(text)
        sourceLabel = source
        if !parsed.isEmpty {
            lines = parsed
            plainLyrics = ""
            statusMessage = ""
        } else {
            lines = []
            plainLyrics = text.trimmingCharacters(in: .whitespacesAndNewlines)
            statusMessage = plainLyrics.isEmpty ? "가사가 비어 있습니다." : ""
        }
    }
}
