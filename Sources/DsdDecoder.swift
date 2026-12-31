import Foundation

// MARK: - Uncompressed DSF / DSDIFF (.dsf / .dff) Decoder using libsoxr VHQ decimation

struct DsdHeader: Equatable {
    let channels: Int
    let sampleRate: Int // e.g. 2822400 (DSD64)
    let sampleCount: Int64
    let blockSize: Int
    let lsbFirst: Bool
    let dataOffset: UInt64
    let dataSize: UInt64
    let isDsf: Bool

    var durationSeconds: Double {
        guard sampleRate > 0 else { return 0 }
        return Double(sampleCount) / Double(sampleRate)
    }

    var dsdLabel: String {
        switch sampleRate {
        case 2822400: return "DSD64"
        case 5644800: return "DSD128"
        case 11289600: return "DSD256"
        case 22579200: return "DSD512"
        default: return "DSD"
        }
    }
}

enum DsdDecoder {
    private static func readBytes(_ fh: FileHandle, count: Int) throws -> Data {
        let data = try fh.read(upToCount: count) ?? Data()
        guard data.count == count else {
            throw NSError(domain: "DSD", code: 1, userInfo: [NSLocalizedDescriptionKey: "DSD 파일 데이터가 손상되었습니다."])
        }
        return data
    }

    private static func le32(_ data: Data, _ off: Int = 0) -> UInt32 {
        UInt32(data[off]) | (UInt32(data[off + 1]) << 8) | (UInt32(data[off + 2]) << 16) | (UInt32(data[off + 3]) << 24)
    }

    private static func le64(_ data: Data, _ off: Int = 0) -> UInt64 {
        UInt64(le32(data, off)) | (UInt64(le32(data, off + 4)) << 32)
    }

    private static func be16(_ data: Data, _ off: Int = 0) -> UInt16 {
        (UInt16(data[off]) << 8) | UInt16(data[off + 1])
    }

    private static func be32(_ data: Data, _ off: Int = 0) -> UInt32 {
        (UInt32(data[off]) << 24) | (UInt32(data[off + 1]) << 16) | (UInt32(data[off + 2]) << 8) | UInt32(data[off + 3])
    }

    private static func be64(_ data: Data, _ off: Int = 0) -> UInt64 {
        (UInt64(be32(data, off)) << 32) | UInt64(be32(data, off + 4))
    }

    static func parseHeader(url: URL) throws -> DsdHeader {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        let fileLength = try fh.seekToEnd()
        try fh.seek(toOffset: 0)
        guard fileLength >= 28 else {
            throw NSError(domain: "DSD", code: 2, userInfo: [NSLocalizedDescriptionKey: "DSD 헤더가 너무 짧습니다."])
        }
        let magic = String(data: try readBytes(fh, count: 4), encoding: .ascii) ?? ""

        if magic == "DSD " {
            let chunkSize = le64(try readBytes(fh, count: 8))
            guard chunkSize == 28 else {
                throw NSError(domain: "DSD", code: 3, userInfo: [NSLocalizedDescriptionKey: "잘못된 DSF 헤더입니다."])
            }
            try fh.seek(toOffset: 28)
            var ch = 0, rate = 0, block = 0, bits = 0
            var samples: Int64 = 0
            while (try fh.offset()) + 12 <= fileLength {
                let start = try fh.offset()
                let tag = String(data: try readBytes(fh, count: 4), encoding: .ascii) ?? ""
                let size = le64(try readBytes(fh, count: 8))
                guard size >= 12 && size <= fileLength - start else {
                    throw NSError(domain: "DSD", code: 4, userInfo: [NSLocalizedDescriptionKey: "DSF 청크 크기 오류입니다."])
                }
                if tag == "fmt " {
                    guard size >= 52 else {
                        throw NSError(domain: "DSD", code: 5, userInfo: [NSLocalizedDescriptionKey: "DSF fmt 청크 오류입니다."])
                    }
                    let fmt = try readBytes(fh, count: 40)
                    let formatId = le32(fmt, 4)
                    guard formatId == 0 else {
                        throw NSError(domain: "DSD", code: 6, userInfo: [NSLocalizedDescriptionKey: "압축 DSF는 지원하지 않습니다."])
                    }
                    ch = Int(le32(fmt, 12))
                    rate = Int(le32(fmt, 16))
                    bits = Int(le32(fmt, 20))
                    samples = Int64(bitPattern: le64(fmt, 24))
                    block = Int(le32(fmt, 32))
                } else if tag == "data" {
                    try validate(ch: ch, rate: rate, samples: samples, block: block)
                    guard bits == 1 || bits == 8 else {
                        throw NSError(domain: "DSD", code: 7, userInfo: [NSLocalizedDescriptionKey: "DSF 비트 순서 오류입니다."])
                    }
                    return DsdHeader(
                        channels: ch,
                        sampleRate: rate,
                        sampleCount: samples,
                        blockSize: block,
                        lsbFirst: bits == 1,
                        dataOffset: start + 12,
                        dataSize: size - 12,
                        isDsf: true
                    )
                }
                try fh.seek(toOffset: start + size)
            }
        } else if magic == "FRM8" {
            _ = try readBytes(fh, count: 8)
            let formType = String(data: try readBytes(fh, count: 4), encoding: .ascii) ?? ""
            guard formType == "DSD " else {
                throw NSError(domain: "DSD", code: 8, userInfo: [NSLocalizedDescriptionKey: "DSDIFF 형식이 아닙니다."])
            }
            var ch = 0, rate = 0
            var raw = false
            while (try fh.offset()) + 12 <= fileLength {
                let tag = String(data: try readBytes(fh, count: 4), encoding: .ascii) ?? ""
                let size = be64(try readBytes(fh, count: 8))
                let start = try fh.offset()
                guard size <= fileLength - start else {
                    throw NSError(domain: "DSD", code: 9, userInfo: [NSLocalizedDescriptionKey: "DFF 청크 크기 오류입니다."])
                }
                if tag == "PROP" {
                    let propType = String(data: try readBytes(fh, count: 4), encoding: .ascii) ?? ""
                    guard propType == "SND " else {
                        throw NSError(domain: "DSD", code: 10, userInfo: [NSLocalizedDescriptionKey: "잘못된 DFF PROP입니다."])
                    }
                    let end = start + size
                    while (try fh.offset()) + 12 <= end {
                        let t = String(data: try readBytes(fh, count: 4), encoding: .ascii) ?? ""
                        let n = be64(try readBytes(fh, count: 8))
                        let at = try fh.offset()
                        guard n <= end - at else { break }
                        if t == "FS  " && n >= 4 { rate = Int(be32(try readBytes(fh, count: 4))) }
                        else if t == "CHNL" && n >= 2 { ch = Int(be16(try readBytes(fh, count: 2))) }
                        else if t == "CMPR" && n >= 4 {
                            raw = (String(data: try readBytes(fh, count: 4), encoding: .ascii) == "DSD ")
                        }
                        try fh.seek(toOffset: at + n + (n & 1))
                    }
                } else if tag == "DSD " {
                    let samples = ch > 0 ? Int64(size * 8 / UInt64(ch)) : 0
                    try validate(ch: ch, rate: rate, samples: samples, block: 4096)
                    guard raw else {
                        throw NSError(domain: "DSD", code: 11, userInfo: [NSLocalizedDescriptionKey: "압축 DST는 지원하지 않습니다."])
                    }
                    return DsdHeader(
                        channels: ch,
                        sampleRate: rate,
                        sampleCount: samples,
                        blockSize: 4096,
                        lsbFirst: false,
                        dataOffset: start,
                        dataSize: size,
                        isDsf: false
                    )
                }
                try fh.seek(toOffset: start + size + (size & 1))
            }
        }
        throw NSError(domain: "DSD", code: 12, userInfo: [NSLocalizedDescriptionKey: "지원하지 않는 DSD 파일입니다."])
    }

    private static func validate(ch: Int, rate: Int, samples: Int64, block: Int) throws {
        guard ch >= 1 && ch <= 2 && rate >= 2822400 && rate <= 22579200 && samples >= 1 && block >= 1 && block <= 1_048_576 else {
            throw NSError(domain: "DSD", code: 13, userInfo: [NSLocalizedDescriptionKey: "지원하지 않는 DSD 구성입니다."])
        }
    }

    /// Converts uncompressed DSF/DFF to cached 176.4 kHz / 24-bit PCM WAV using libsoxr VHQ decimation.
    static func preparePcmWav(
        source: URL,
        cacheDir: URL,
        targetRate: Int = 176400,
        shouldCancel: (() -> Bool)? = nil
    ) throws -> URL {
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        pruneCache(in: cacheDir, maxBytes: 2 * 1024 * 1024 * 1024)
        let attrs = try? FileManager.default.attributesOfItem(atPath: source.path)
        let size = (attrs?[.size] as? Int64) ?? 0
        let mod = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let keyStr = "\(source.path):\(size):\(mod):\(targetRate)"
        var hash: UInt64 = 14695981039346656037
        for b in keyStr.utf8 { hash ^= UInt64(b); hash = hash &* 1099511628211 }
        let outURL = cacheDir.appendingPathComponent(String(format: "dsd-%016llx.wav", hash))
        if FileManager.default.fileExists(atPath: outURL.path),
           let existingSize = (try? FileManager.default.attributesOfItem(atPath: outURL.path)[.size] as? Int64),
           existingSize > 44 {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: outURL.path)
            return outURL
        }
        if shouldCancel?() == true { throw CancellationError() }

        let header = try parseHeader(url: source)
        let inFH = try FileHandle(forReadingFrom: source)
        defer { try? inFH.close() }
        try inFH.seek(toOffset: header.dataOffset)

        let tmpURL = cacheDir.appendingPathComponent(String(format: "dsd-%016llx.partial", hash))
        FileManager.default.createFile(atPath: tmpURL.path, contents: nil)
        let outFH = try FileHandle(forWritingTo: tmpURL)
        defer {
            try? outFH.close()
            try? FileManager.default.removeItem(at: tmpURL)
        }

        let outRate = targetRate
        let bits = 24
        try outFH.write(contentsOf: makeWavHeader(rate: outRate, channels: header.channels, bits: bits, dataBytes: 0))

        guard let sox = aura_sox_create32(Int32(header.sampleRate), Int32(outRate), Int32(header.channels), 6, 50.0, 95.0) else {
            throw NSError(domain: "DSD", code: 14, userInfo: [NSLocalizedDescriptionKey: "DSD SoX 리샘플러를 초기화하지 못했습니다."])
        }
        defer { aura_sox_destroy(sox) }

        let chCount = header.channels
        var planar = (0..<chCount).map { _ in [UInt8](repeating: 0, count: header.blockSize) }
        var floatBlock = [Float](repeating: 0, count: 8192 * chCount)
        let outCapFrames = 8192
        var outFloats = [Float](repeating: 0, count: outCapFrames * chCount)
        var pcm24 = Data()
        pcm24.reserveCapacity(outCapFrames * chCount * 3)

        func flushFloats(_ countFrames: Int) throws {
            guard countFrames > 0 else { return }
            let totalSamples = countFrames * chCount
            pcm24.removeAll(keepingCapacity: true)
            for i in 0..<totalSamples {
                let scaled = Double(outFloats[i]) * 8388608.0
                let v = Int32(max(-8388608.0, min(8388607.0, scaled.rounded())))
                pcm24.append(UInt8(truncatingIfNeeded: v))
                pcm24.append(UInt8(truncatingIfNeeded: v >> 8))
                pcm24.append(UInt8(truncatingIfNeeded: v >> 16))
            }
            try outFH.write(contentsOf: pcm24)
        }

        var consumed: Int64 = 0
        var totalDataBytes: UInt64 = 0
        while consumed < header.sampleCount {
            if shouldCancel?() == true { throw CancellationError() }
            let frames = Int(min(Int64(header.blockSize), (header.sampleCount - consumed + 7) / 8))
            var effectiveFrames = frames
            var truncatedEOF = false
            if header.isDsf {
                var minChannelBytes = frames
                for ch in 0..<chCount {
                    let chunk = try inFH.read(upToCount: header.blockSize) ?? Data()
                    let copyCount = min(chunk.count, header.blockSize)
                    if copyCount > 0 {
                        chunk.copyBytes(to: &planar[ch], count: copyCount)
                    }
                    if copyCount < frames {
                        for idx in copyCount..<frames { planar[ch][idx] = 0x69 }
                        minChannelBytes = min(minChannelBytes, copyCount)
                        truncatedEOF = true
                    }
                }
                effectiveFrames = minChannelBytes
                if effectiveFrames == 0 { break }
            } else {
                let chunk = try inFH.read(upToCount: frames * chCount) ?? Data()
                let actualFrames = chunk.count / chCount
                if actualFrames == 0 { break }
                for f in 0..<actualFrames {
                    for ch in 0..<chCount {
                        planar[ch][f] = chunk[f * chCount + ch]
                    }
                }
                effectiveFrames = actualFrames
                if actualFrames < frames { truncatedEOF = true }
            }

            let samples = Int(min(Int64(effectiveFrames) * 8, header.sampleCount - consumed))
            var start = 0
            while start < samples {
                let count = min(8192, samples - start)
                for f in 0..<count {
                    let at = start + f
                    let byteIdx = at >> 3
                    let bit = header.lsbFirst ? (at & 7) : (7 - (at & 7))
                    for ch in 0..<chCount {
                        let one = ((planar[ch][byteIdx] >> bit) & 1) != 0
                        floatBlock[f * chCount + ch] = one ? 1.0 : -1.0
                    }
                }
                let made = floatBlock.withUnsafeBufferPointer { inPtr in
                    outFloats.withUnsafeMutableBufferPointer { outPtr in
                        Int(aura_sox_process32(sox, inPtr.baseAddress, count, outPtr.baseAddress, outCapFrames))
                    }
                }
                try flushFloats(made)
                totalDataBytes += UInt64(made * chCount * 3)
                start += count
            }
            consumed += Int64(effectiveFrames) * 8
            if truncatedEOF { break }
        }

        if shouldCancel?() == true { throw CancellationError() }

        // Drain SoX tail
        while true {
            let made = outFloats.withUnsafeMutableBufferPointer { outPtr in
                Int(aura_sox_process32(sox, nil, 0, outPtr.baseAddress, outCapFrames))
            }
            if made == 0 { break }
            try flushFloats(made)
            totalDataBytes += UInt64(made * chCount * 3)
        }

        try outFH.seek(toOffset: 0)
        try outFH.write(contentsOf: makeWavHeader(rate: outRate, channels: chCount, bits: bits, dataBytes: UInt32(min(UInt64(UInt32.max - 44), totalDataBytes))))
        try outFH.close()

        try? FileManager.default.removeItem(at: outURL)
        try FileManager.default.moveItem(at: tmpURL, to: outURL)
        pruneCache(in: cacheDir, maxBytes: 2 * 1024 * 1024 * 1024, keep: outURL)
        return outURL
    }

    static func pruneCache(in cacheDir: URL, maxBytes: Int64, keep: URL? = nil) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: cacheDir,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]
        ) else { return }
        let now = Date()
        var candidates: [(url: URL, date: Date, size: Int64)] = []
        var total: Int64 = 0
        for url in items {
            let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let date = vals?.contentModificationDate ?? .distantPast
            let sz = Int64(vals?.fileSize ?? 0)
            if url.pathExtension == "partial" && now.timeIntervalSince(date) > 300 {
                try? fm.removeItem(at: url)
                continue
            }
            if url.pathExtension == "wav" {
                total += sz
                if url.path != keep?.path {
                    candidates.append((url, date, sz))
                }
            }
        }
        guard total > maxBytes else { return }
        for item in candidates.sorted(by: { $0.date < $1.date }) where total > maxBytes {
            try? fm.removeItem(at: item.url)
            total -= item.size
        }
    }

    static func makeWavHeader(rate: Int, channels: Int, bits: Int, dataBytes: UInt32) -> Data {
        var d = Data(capacity: 44)
        func putLE32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
        }
        func putLE16(_ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
        }
        d.append(contentsOf: "RIFF".utf8)
        putLE32(dataBytes &+ 36)
        d.append(contentsOf: "WAVEfmt ".utf8)
        putLE32(16)
        putLE16(1) // PCM
        putLE16(UInt16(channels))
        putLE32(UInt32(rate))
        putLE32(UInt32(rate * channels * bits / 8))
        putLE16(UInt16(channels * bits / 8))
        putLE16(UInt16(bits))
        d.append(contentsOf: "data".utf8)
        putLE32(dataBytes)
        return d
    }
}
