import Foundation
import AVFoundation

// MARK: - RBJ Audio EQ Cookbook Biquad (exact port of Android Biquad.java)

struct BiquadCoefficients: Equatable {
    let b0: Double
    let b1: Double
    let b2: Double
    let a1: Double
    let a2: Double

    static let identity = BiquadCoefficients(b0: 1, b1: 0, b2: 0, a1: 0, a2: 0)

    static func compute(band: EqBand, sampleRate: Double) -> BiquadCoefficients {
        let rate = max(8000.0, sampleRate)
        let f = max(10.0, min(rate * 0.49, band.frequency))
        let A = pow(10.0, band.gain / 40.0)
        let w = 2.0 * Double.pi * f / rate
        let c = cos(w)
        let a = sin(w) / (2.0 * max(0.1, band.q))
        let z = 2.0 * sqrt(A) * a

        let b0, b1, b2, a0, a1, a2: Double
        switch band.type {
        case .low:
            b0 = A * ((A + 1) - (A - 1) * c + z)
            b1 = 2 * A * ((A - 1) - (A + 1) * c)
            b2 = A * ((A + 1) - (A - 1) * c - z)
            a0 = (A + 1) + (A - 1) * c + z
            a1 = -2 * ((A - 1) + (A + 1) * c)
            a2 = (A + 1) + (A - 1) * c - z
        case .high:
            b0 = A * ((A + 1) + (A - 1) * c + z)
            b1 = -2 * A * ((A - 1) + (A + 1) * c)
            b2 = A * ((A + 1) + (A - 1) * c - z)
            a0 = (A + 1) - (A - 1) * c + z
            a1 = 2 * ((A - 1) - (A + 1) * c)
            a2 = (A + 1) - (A - 1) * c - z
        case .highpass:
            b0 = (1 + c) / 2
            b1 = -(1 + c)
            b2 = b0
            a0 = 1 + a
            a1 = -2 * c
            a2 = 1 - a
        case .lowpass:
            b0 = (1 - c) / 2
            b1 = 1 - c
            b2 = b0
            a0 = 1 + a
            a1 = -2 * c
            a2 = 1 - a
        case .peak:
            b0 = 1 + a * A
            b1 = -2 * c
            b2 = 1 - a * A
            a0 = 1 + a / A
            a1 = -2 * c
            a2 = 1 - a / A
        }
        return BiquadCoefficients(
            b0: b0 / a0,
            b1: b1 / a0,
            b2: b2 / a0,
            a1: a1 / a0,
            a2: a2 / a0
        )
    }

    func magnitudeSquared(at frequency: Double, sampleRate: Double) -> Double {
        let w = 2.0 * Double.pi * frequency / sampleRate
        let c = cos(w)
        let s = sin(w)
        let c2 = cos(2.0 * w)
        let s2 = sin(2.0 * w)
        let nr = b0 + b1 * c + b2 * c2
        let ni = b1 * s + b2 * s2
        let dr = 1.0 + a1 * c + a2 * c2
        let di = a1 * s + a2 * s2
        return (nr * nr + ni * ni) / max(1e-30, dr * dr + di * di)
    }

    func responseDb(at frequency: Double, sampleRate: Double) -> Double {
        10.0 * log10(max(1e-30, magnitudeSquared(at: frequency, sampleRate: sampleRate)))
    }
}

final class BiquadFilter {
    private var z1: [Double]
    private var z2: [Double]
    private var current = BiquadCoefficients.identity

    init(channels: Int) {
        let count = max(1, channels)
        z1 = Array(repeating: 0, count: count)
        z2 = Array(repeating: 0, count: count)
    }

    func reset() {
        for i in 0..<z1.count {
            z1[i] = 0
            z2[i] = 0
        }
    }

    @inline(__always)
    func process(_ input: Double, channel: Int, target: BiquadCoefficients) -> Double {
        if channel == 0 {
            current = BiquadCoefficients(
                b0: current.b0 + (target.b0 - current.b0) * 0.002,
                b1: current.b1 + (target.b1 - current.b1) * 0.002,
                b2: current.b2 + (target.b2 - current.b2) * 0.002,
                a1: current.a1 + (target.a1 - current.a1) * 0.002,
                a2: current.a2 + (target.a2 - current.a2) * 0.002
            )
        }
        let out = current.b0 * input + z1[channel]
        z1[channel] = current.b1 * input - current.a1 * out + z2[channel]
        z2[channel] = current.b2 * input - current.a2 * out
        return out
    }
}

// MARK: - EQ Headroom Auto-Compensation (port of EqHeadroom.java)

enum EqHeadroom {
    static func peakDb(bands: [EqBand], sampleRate: Double) -> Double {
        guard !bands.isEmpty else { return 0 }
        let coeffs = bands.map { BiquadCoefficients.compute(band: $0, sampleRate: sampleRate) }
        let nyquist = sampleRate * 0.5
        var points: [Double] = []
        points.reserveCapacity(512 + bands.count)
        for i in 0...256 {
            points.append(nyquist * Double(i) / 256.0)
        }
        for i in 0...256 {
            points.append(min(nyquist, 10.0 * pow(nyquist / 10.0, Double(i) / 256.0)))
        }
        for b in bands {
            points.append(max(10.0, min(sampleRate * 0.49, b.frequency)))
        }
        points.sort()

        func combinedMag(_ f: Double) -> Double {
            var prod = 1.0
            for co in coeffs {
                prod *= co.magnitudeSquared(at: f, sampleRate: sampleRate)
            }
            return prod
        }

        var values = [Double](repeating: 1.0, count: points.count)
        var peak = 1.0
        for i in 0..<points.count {
            let v = combinedMag(points[i])
            values[i] = v
            if v > peak { peak = v }
        }
        if points.count >= 3 {
            for i in 1..<(points.count - 1) {
                if values[i] >= values[i - 1] && values[i] >= values[i + 1] && values[i] > 1.000001 {
                    var lo = points[i - 1]
                    var hi = points[i + 1]
                    for _ in 0..<18 {
                        let a = lo + (hi - lo) / 3.0
                        let b = hi - (hi - lo) / 3.0
                        let av = combinedMag(a)
                        let bv = combinedMag(b)
                        if av > peak { peak = av }
                        if bv > peak { peak = bv }
                        if av < bv { lo = a } else { hi = b }
                    }
                }
            }
        }
        return 10.0 * log10(peak)
    }

    static func appliedPreamp(config: AudioConfig, sampleRate: Double) -> Double {
        if config.bitPerfect || !config.eqEnabled {
            return 0.0
        }
        if !config.autoEqPreamp {
            return config.preampDb
        }
        let peak = peakDb(bands: config.activeBands, sampleRate: sampleRate)
        return min(config.preampDb, -peak - (peak > 0.01 ? 1.0 : 0.0))
    }

    static func compensationDb(config: AudioConfig, sampleRate: Double) -> Double {
        if config.bitPerfect || !config.eqEnabled {
            return 0.0
        }
        return appliedPreamp(config: config, sampleRate: sampleRate) - config.preampDb
    }
}

// MARK: - Dynamic Bass (port of DynamicBass.java)

final class DynamicBassProcessor {
    private let filter: BiquadFilter
    private var coeff = BiquadCoefficients.identity
    private var amount: Double = -1
    private var frequency: Double = -1
    private var rate: Double = -1
    private var attenuation: Double = 1.0
    private var wet: Double = 0.0

    init(channels: Int) {
        filter = BiquadFilter(channels: channels)
    }

    func reset() {
        filter.reset()
        attenuation = 1.0
        wet = 0.0
    }

    func configure(amount: Double, frequency: Double, sampleRate: Double) {
        if amount != self.amount || frequency != self.frequency || sampleRate != self.rate {
            self.amount = amount
            self.frequency = frequency
            self.rate = sampleRate
            coeff = BiquadCoefficients.compute(
                band: EqBand(frequency: frequency, gain: amount * 0.12, q: 0.707, type: .low),
                sampleRate: sampleRate
            )
        }
    }

    var isActive: Bool {
        wet > 0.00001 || attenuation < 0.9999
    }

    func processFrame(_ samples: inout [Double], channels: Int) {
        let target = amount > 0 ? 1.0 : 0.0
        wet += (target - wet) * 0.002
        var peak = 0.0
        for ch in 0..<channels {
            let raw = samples[ch]
            let boosted = filter.process(raw, channel: ch, target: coeff)
            let mixed = raw + (boosted - raw) * wet
            samples[ch] = mixed
            let a = abs(mixed)
            if a > peak { peak = a }
        }
        let desired = peak > 0.97 ? 0.97 / peak : 1.0
        if desired < attenuation {
            attenuation = desired
        } else {
            attenuation += (desired - attenuation) * 0.0002
        }
        for ch in 0..<channels {
            samples[ch] *= attenuation
        }
    }
}

// MARK: - 64-bit Real-Time DSP Chain (runs inside AVAudioSourceNode render callback)

final class DspChain {
    private let lock = NSLock()
    private var config = AudioConfig()
    private var replayGainDb: Double = 0.0
    private var masterVolume: Double = 1.0
    private var sampleRate: Double = 48000
    private var channels: Int = 2

    private var filters: [BiquadFilter] = []
    private var coefficients: [BiquadCoefficients] = []
    private var cachedAutoGain: Double = 1.0
    private var bass = DynamicBassProcessor(channels: 2)
    private var frameScratch: [Double] = [0, 0]
    private var errorScratch: [Double] = [0, 0]

    private var bypassVolume: Double?
    private var gain: Double = 1.0
    private var autoGain: Double = 1.0
    private var wet: Double = 0.0
    private var mixValue: Double = 0.0
    private var balanceValue: Double = 0.0
    private var prngState: UInt64 = 0x9E3779B97F4A7C15

    // Telemetry (read from main thread)
    private(set) var peakDb: Double = -96.0
    private(set) var lastClipTime: TimeInterval = 0
    private(set) var clipCount: Int = 0

    var isClippingRecently: Bool {
        let t = lastClipTime
        return t > 0 && (ProcessInfo.processInfo.systemUptime - t) < 2.0
    }

    func resetMeters() {
        peakDb = -96.0
        lastClipTime = 0
        clipCount = 0
    }

    func configureStream(sampleRate: Double, channels: Int) {
        lock.lock()
        defer { lock.unlock() }
        bypassVolume = nil
        self.sampleRate = max(8000, sampleRate)
        self.channels = max(1, min(8, channels))
        bass = DynamicBassProcessor(channels: self.channels)
        frameScratch = Array(repeating: 0, count: self.channels)
        errorScratch = Array(repeating: 0, count: self.channels)
        rebuildFiltersLocked()
        resetMeters()
    }

    func update(config: AudioConfig, replayGainDb: Double, volume: Double) {
        lock.lock()
        defer { lock.unlock() }
        self.config = config
        self.replayGainDb = replayGainDb
        self.masterVolume = max(0, min(1, volume))
        rebuildFiltersLocked()
    }

    private func rebuildFiltersLocked() {
        let bands = config.activeBands
        if filters.count != bands.count {
            filters = (0..<bands.count).map { _ in BiquadFilter(channels: channels) }
        }
        coefficients = bands.map { BiquadCoefficients.compute(band: $0, sampleRate: sampleRate) }
        cachedAutoGain = pow(10.0, EqHeadroom.compensationDb(config: config, sampleRate: sampleRate) / 20.0)
        bass.configure(amount: config.dynamicBass, frequency: config.bassFrequency, sampleRate: sampleRate)
    }

    @inline(__always)
    private func nextUnitDouble() -> Double {
        var x = prngState
        if x == 0 { x = 0x9E3779B97F4A7C15 }
        x ^= x >> 12
        x ^= x << 25
        x ^= x >> 27
        prngState = x
        let v = (x &* 0x2545F4914F6CDD1D) >> 11
        return Double(v) * (1.0 / 9007199254740992.0)
    }

    /// Processes planar float buffers in place at 64-bit internal precision.
    func process(buffers: [UnsafeMutablePointer<Float>], frameCount: Int) {
        guard frameCount > 0 else { return }
        let chCount = min(channels, buffers.count)
        guard chCount > 0 else { return }

        lock.lock()
        let c = config
        let rgDb = replayGainDb
        let vol = masterVolume
        let co = coefficients
        let automatic = cachedAutoGain
        lock.unlock()

        if c.bitPerfect {
            // Only apply explicit app attenuation. Leave unity samples untouched.
            let previous = bypassVolume ?? vol
            let ramp = min(frameCount, Int(sampleRate * 0.005))
            bypassVolume = vol
            var bufferPeak = 0.0
            for f in 0..<frameCount {
                let level = previous != vol && f + 1 < ramp
                    ? previous + (vol - previous) * Double(f + 1) / Double(ramp) : vol
                for ch in 0..<chCount {
                    if level != 1 { buffers[ch][f] *= Float(level) }
                    let a = abs(Double(buffers[ch][f]))
                    if a > bufferPeak { bufferPeak = a }
                }
            }
            peakDb = bufferPeak > 1e-5 ? min(0.0, 20.0 * log10(bufferPeak)) : -96.0
            return
        }

        bypassVolume = nil
        if automatic < autoGain { autoGain = automatic }
        let rg = c.replayGainMode == .off ? 0.0 : rgDb
        let activePreamp = c.eqEnabled ? c.preampDb : 0.0
        let targetGain = pow(10.0, (activePreamp + rg) / 20.0) * (c.volumeCeiling / 100.0) * vol
        if targetGain < gain { gain = targetGain }

        let targetWet = c.eqEnabled ? 1.0 : 0.0
        let targetMix = c.crossfeed / 100.0
        let targetBalance = c.balance / 100.0
        let eqOn = c.eqEnabled
        let bassOn = c.dynamicBass > 0
        let limiterOn = c.limiter
        let ditherMode = c.dither
        let outBits = c.outputBits > 0 ? c.outputBits : 24
        let quantScale = pow(2.0, Double(outBits - 1))
        let applyDither = (ditherMode != .off) && (
            ditherMode == .tpdf
            || ditherMode == .shaped
            || (ditherMode == .auto && (c.outputBits > 0 || c.soxEnabled || eqOn || c.crossfeed > 0 || abs(c.balance) > 0.01))
        )
        let quantizeInt = c.outputBits > 0 || ditherMode == .tpdf || ditherMode == .shaped

        var bufferPeak = 0.0
        var bufferClipped = false

        for f in 0..<frameCount {
            gain += (targetGain - gain) * 0.002
            autoGain += (automatic - autoGain) * 0.0005
            wet += (targetWet - wet) * 0.002
            mixValue += (targetMix - mixValue) * 0.002
            balanceValue += (targetBalance - balanceValue) * 0.002

            let totalGain = gain * autoGain
            let runEq = eqOn || wet > 0.00001

            for ch in 0..<chCount {
                let raw = Double(buffers[ch][f])
                var v = raw
                if runEq {
                    let filterCount = min(filters.count, co.count)
                    for b in 0..<filterCount {
                        v = filters[b].process(v, channel: ch, target: co[b])
                    }
                }
                frameScratch[ch] = (raw + (v - raw) * wet) * totalGain
            }

            if bassOn || bass.isActive {
                bass.processFrame(&frameScratch, channels: chCount)
            }

            if chCount == 2 && mixValue > 0 {
                let l = frameScratch[0]
                let r = frameScratch[1]
                let inv = 1.0 / (1.0 + mixValue)
                frameScratch[0] = (l + mixValue * r) * inv
                frameScratch[1] = (r + mixValue * l) * inv
            }

            for ch in 0..<chCount {
                var v = frameScratch[ch]
                if chCount == 2 {
                    v *= (ch == 0) ? (1.0 - max(0.0, balanceValue)) : (1.0 + min(0.0, balanceValue))
                }
                var a = abs(v)
                if a > 0.95 && limiterOn {
                    bufferClipped = true
                    let limited = 0.95 + 0.05 * tanh((a - 0.95) / 0.05)
                    v = v < 0 ? -limited : limited
                    a = abs(v)
                } else if a >= 1.0 {
                    bufferClipped = true
                }
                if a > bufferPeak { bufferPeak = a }

                if quantizeInt {
                    var shaped = v * quantScale
                    if ditherMode == .shaped { shaped += errorScratch[ch] * 0.75 }
                    let q = shaped + (applyDither ? (nextUnitDouble() - nextUnitDouble()) : 0.0)
                    let quant = max(-quantScale, min(quantScale - 1.0, q.rounded()))
                    errorScratch[ch] = shaped - quant
                    v = quant / quantScale
                }
                buffers[ch][f] = Float(max(-1.0, min(1.0, v)))
            }
        }

        peakDb = bufferPeak > 1e-5 ? min(0.0, 20.0 * log10(bufferPeak)) : -96.0
        if bufferClipped {
            lastClipTime = ProcessInfo.processInfo.systemUptime
            clipCount += 1
        }
    }
}

// MARK: - BS.1770 Loudness Meter (port of Loudness.java with Album integration)

final class LoudnessMeter {
    private final class Stage {
        let b0, b1, b2, a1, a2: Double
        var x: [Double] = [0, 0]
        var y: [Double] = [0, 0]

        init(k: Double, q: Double, high: Double, mid: Double, highPass: Bool) {
            let d = 1.0 + k / q + k * k
            b0 = highPass ? 1.0 : (high + mid * k / q + k * k) / d
            b1 = highPass ? -2.0 : 2.0 * (k * k - high) / d
            b2 = highPass ? 1.0 : (high - mid * k / q + k * k) / d
            a1 = 2.0 * (k * k - 1.0) / d
            a2 = (1.0 - k / q + k * k) / d
        }

        func run(_ v: Double, channel c: Int) -> Double {
            let out = b0 * v + x[c]
            x[c] = b1 * v - a1 * out + y[c]
            y[c] = b2 * v - a2 * out
            return out
        }
    }

    private(set) var energy: [Double] = []
    private(set) var peak: Double = 0.0
    private let shelf: Stage
    private let highPass: Stage
    private let channels: Int
    private let hop: Int
    private var ring: [Double] = [0, 0, 0, 0]
    private var frames: Int = 0
    private var blocks: Int = 0
    private var sum: Double = 0.0

    init?(sampleRate: Double, channels: Int) {
        guard sampleRate >= 8000, channels >= 1, channels <= 2 else { return nil }
        self.channels = channels
        self.hop = max(1, Int((sampleRate / 10.0).rounded()))
        let gain = pow(10.0, 3.99984385397 / 20.0)
        shelf = Stage(
            k: tan(Double.pi * 1681.97445096 / sampleRate),
            q: 0.70717523696,
            high: gain,
            mid: pow(gain, 0.49966677415),
            highPass: false
        )
        highPass = Stage(
            k: tan(Double.pi * 38.135470876 / sampleRate),
            q: 0.5003270373,
            high: 0,
            mid: 0,
            highPass: true
        )
    }

    func accept(floatChannels: [UnsafePointer<Float>], frameCount: Int) {
        let ch = min(channels, floatChannels.count)
        for f in 0..<frameCount {
            for c in 0..<ch {
                let s = Double(floatChannels[c][f])
                let a = abs(s)
                if a > peak { peak = a }
                let v = highPass.run(shelf.run(s, channel: c), channel: c)
                sum += v * v
            }
            frames += 1
            if frames == hop {
                ring[blocks % 4] = sum / Double(hop)
                blocks += 1
                if blocks >= 4 {
                    let mean = (ring[0] + ring[1] + ring[2] + ring[3]) * 0.25
                    if Self.level(mean) >= -70.0 {
                        energy.append(mean)
                    }
                }
                frames = 0
                sum = 0
            }
        }
    }

    static func level(_ mean: Double) -> Double {
        -0.691 + 10.0 * log10(max(1e-30, mean))
    }

    static func integrate(blocks: [Double], peak: Double) -> MeasuredGain? {
        guard !blocks.isEmpty, peak.isFinite else { return nil }
        let avg = blocks.reduce(0, +) / Double(blocks.count)
        let gate = avg / 10.0
        var total = 0.0
        var count = 0
        for e in blocks where e >= gate {
            total += e
            count += 1
        }
        guard count > 0 else { return nil }
        return MeasuredGain(lufs: level(total / Double(count)), peak: peak)
    }

    func result() -> MeasuredGain? {
        Self.integrate(blocks: energy, peak: peak)
    }

    static func measureFile(url: URL) throws -> LoudnessMeter {
        let file = try AVAudioFile(forReading: url)
        let srcFormat = file.processingFormat
        let ch = min(2, Int(srcFormat.channelCount))
        guard let meter = LoudnessMeter(sampleRate: srcFormat.sampleRate, channels: ch) else {
            throw NSError(domain: "AURA", code: 1, userInfo: [NSLocalizedDescriptionKey: "모노·스테레오 오디오만 분석할 수 있습니다."])
        }
        let chunkFrames: AVAudioFrameCount = 16384
        guard let buffer = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: chunkFrames) else {
            throw NSError(domain: "AURA", code: 2, userInfo: [NSLocalizedDescriptionKey: "분석 버퍼를 할당할 수 없습니다."])
        }
        while true {
            buffer.frameLength = 0
            try file.read(into: buffer, frameCount: chunkFrames)
            if buffer.frameLength == 0 { break }
            if let data = buffer.floatChannelData {
                var ptrs: [UnsafePointer<Float>] = []
                for c in 0..<ch { ptrs.append(UnsafePointer(data[c])) }
                meter.accept(floatChannels: ptrs, frameCount: Int(buffer.frameLength))
            }
        }
        return meter
    }
}

final class AlbumLoudnessAccumulator {
    private var blocks: [Double] = []
    private var peak: Double = 0.0

    func add(_ meter: LoudnessMeter) {
        blocks.append(contentsOf: meter.energy)
        peak = max(peak, meter.peak)
    }

    func result() -> MeasuredGain? {
        LoudnessMeter.integrate(blocks: blocks, peak: peak)
    }
}

// MARK: - AutoEQ & EqualizerAPO Parser / Formatter

struct AutoEqProfile: Identifiable, Hashable {
    var id: String { path }
    let name: String
    let path: String
    var sourceLabel: String {
        path.split(separator: "/").first.map { String($0).removingPercentEncoding ?? String($0) } ?? ""
    }
}

struct AutoEqPreset: Equatable {
    let preampDb: Double
    let bands: [EqBand]
}

enum AutoEqCodec {
    static let rootURL = "https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results/"

    static func parseIndex(_ markdown: String) -> [AutoEqProfile] {
        var result: [AutoEqProfile] = []
        guard let regex = try? NSRegularExpression(pattern: #"^- \[(.+?)\]\(\./(.+)\)\s*$"#, options: [.anchorsMatchLines]) else {
            return []
        }
        let ns = markdown as NSString
        let matches = regex.matches(in: markdown, range: NSRange(location: 0, length: ns.length))
        for m in matches {
            let name = ns.substring(with: m.range(at: 1))
            let path = ns.substring(with: m.range(at: 2))
            if path.contains("..") || !path.contains("/") { continue }
            let last = path.split(separator: "/").last.map(String.init) ?? ""
            let full = "\(path)/\(last)%20ParametricEQ.txt"
            result.append(AutoEqProfile(name: name, path: full))
        }
        return result
    }

    static func parseApo(_ text: String) throws -> AutoEqPreset {
        var bands: [EqBand] = []
        var preamp: Double = 0.0
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            if parts[0].caseInsensitiveCompare("Preamp:") == .orderedSame, parts.count >= 2,
               let v = Double(parts[1]) {
                guard v >= -30 && v <= 12 else {
                    throw NSError(domain: "AutoEq", code: 1, userInfo: [NSLocalizedDescriptionKey: "프리앰프 범위는 -30 ~ +12 dB입니다."])
                }
                preamp = v
                continue
            }
            guard parts[0].caseInsensitiveCompare("Filter") == .orderedSame, parts.count >= 7 else { continue }
            if parts[2].caseInsensitiveCompare("OFF") == .orderedSame { continue }
            guard parts[2].caseInsensitiveCompare("ON") == .orderedSame else {
                throw NSError(domain: "AutoEq", code: 2, userInfo: [NSLocalizedDescriptionKey: "필터 형식이 올바르지 않습니다."])
            }
            let type: EqBandType
            switch parts[3].uppercased() {
            case "PK": type = .peak
            case "LSC", "LS": type = .low
            case "HSC", "HS": type = .high
            case "HP", "HPQ": type = .highpass
            case "LP", "LPQ": type = .lowpass
            default:
                throw NSError(domain: "AutoEq", code: 3, userInfo: [NSLocalizedDescriptionKey: "지원하지 않는 필터 종류입니다: \(parts[3])"])
            }
            var f = Double.nan
            var g = 0.0
            var q = 0.707
            var i = 4
            while i + 1 < parts.count {
                let key = parts[i].lowercased()
                if key == "fc", let v = Double(parts[i + 1]) { f = v }
                else if key == "gain", let v = Double(parts[i + 1]) { g = v }
                else if key == "q", let v = Double(parts[i + 1]) { q = v }
                i += 1
            }
            guard f >= 10 && f <= 24000 && abs(g) <= 24 && q >= 0.1 && q <= 30 && bands.count < 20 else {
                throw NSError(domain: "AutoEq", code: 4, userInfo: [NSLocalizedDescriptionKey: "필터 수치 또는 개수(최대 20개)가 범위를 벗어났습니다."])
            }
            bands.append(EqBand(frequency: f, gain: g, q: q, type: type))
        }
        guard !bands.isEmpty else {
            throw NSError(domain: "AutoEq", code: 5, userInfo: [NSLocalizedDescriptionKey: "적용할 필터가 없습니다."])
        }
        return AutoEqPreset(preampDb: preamp, bands: bands)
    }

    static func formatApo(_ config: AudioConfig) -> String {
        var lines: [String] = [String(format: "Preamp: %.1f dB", config.preampDb)]
        for (idx, b) in config.activeBands.enumerated() {
            lines.append(
                String(
                    format: "Filter %d: ON %@ Fc %.0f Hz Gain %.1f dB Q %.2f",
                    idx + 1,
                    b.type.apoCode,
                    b.frequency,
                    b.gain,
                    b.q
                )
            )
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Native 64-bit SoX (libsoxr) Streaming Resampler

final class SoxResampler64 {
    private var handle: UnsafeMutableRawPointer?
    let inRate: Int
    let outRate: Int
    let channels: Int

    init?(inRate: Int, outRate: Int, channels: Int, quality: SoxQuality, phase: Double, cutoff: Double) {
        guard let h = aura_sox_create64(Int32(inRate), Int32(outRate), Int32(channels), Int32(quality.rawValue), phase, cutoff) else {
            return nil
        }
        self.handle = h
        self.inRate = inRate
        self.outRate = outRate
        self.channels = channels
    }

    deinit {
        close()
    }

    func close() {
        if let h = handle {
            aura_sox_destroy(h)
            handle = nil
        }
    }

    func processInterleaved(_ input: [Double], frames: Int) -> [Double] {
        guard let h = handle, frames > 0 else { return [] }
        let ratio = Double(outRate) / Double(max(1, inRate))
        let capFrames = max(256, Int(ceil(Double(frames) * ratio)) + 1024)
        var out = [Double](repeating: 0, count: capFrames * channels)
        let made = input.withUnsafeBufferPointer { inPtr in
            out.withUnsafeMutableBufferPointer { outPtr in
                Int(aura_sox_process64(h, inPtr.baseAddress, frames, outPtr.baseAddress, capFrames))
            }
        }
        if made < capFrames {
            out.removeLast((capFrames - made) * channels)
        }
        return out
    }

    func drain() -> [Double] {
        guard let h = handle else { return [] }
        var all: [Double] = []
        let capFrames = 8192
        var block = [Double](repeating: 0, count: capFrames * channels)
        while true {
            let made = block.withUnsafeMutableBufferPointer { outPtr in
                Int(aura_sox_process64(h, nil, 0, outPtr.baseAddress, capFrames))
            }
            if made == 0 { break }
            all.append(contentsOf: block[0..<(made * channels)])
        }
        return all
    }
}

// MARK: - Offline DSP+SoX WAV Renderer (for DLNA Relay with current EQ/SoX)

enum OfflineAudioRenderer {
    static func renderToWavIfNeeded(sourceURL: URL, config: AudioConfig, replayGainDb: Double, cacheDir: URL) throws -> URL {
        if config.bitPerfect || !config.hasActiveDsp {
            return sourceURL
        }
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let outURL = cacheDir.appendingPathComponent("relay-\(UUID().uuidString).wav")
        let inFile = try AVAudioFile(forReading: sourceURL)
        let srcFmt = inFile.processingFormat
        let inRate = Int(srcFmt.sampleRate.rounded())
        let outRate = (config.soxEnabled && config.soxTargetRate > 0) ? config.soxTargetRate : inRate
        let ch = 2
        let bits = config.outputBits > 0 ? config.outputBits : 24

        let dsp = DspChain()
        dsp.configureStream(sampleRate: Double(outRate), channels: ch)
        dsp.update(config: config, replayGainDb: replayGainDb, volume: 1.0)

        let sox = (inRate != outRate)
            ? SoxResampler64(inRate: inRate, outRate: outRate, channels: ch, quality: config.soxQuality, phase: config.soxPhase, cutoff: config.soxCutoff)
            : nil

        FileManager.default.createFile(atPath: outURL.path, contents: nil)
        let outFH = try FileHandle(forWritingTo: outURL)
        defer { try? outFH.close() }
        try outFH.write(contentsOf: DsdDecoder.makeWavHeader(rate: outRate, channels: ch, bits: bits, dataBytes: 0))

        guard let stereoFmt = AVAudioFormat(standardFormatWithSampleRate: srcFmt.sampleRate, channels: 2),
              let conv = AVAudioConverter(from: srcFmt, to: stereoFmt),
              let srcBuf = AVAudioPCMBuffer(pcmFormat: srcFmt, frameCapacity: 8192),
              let stBuf = AVAudioPCMBuffer(pcmFormat: stereoFmt, frameCapacity: 8192) else {
            return sourceURL
        }

        let bytesPerSample = bits / 8
        let scale = pow(2.0, Double(bits - 1))
        var totalBytes: UInt64 = 0

        func writeStereo(left: inout [Float], right: inout [Float], count: Int) throws {
            guard count > 0 else { return }
            left.withUnsafeMutableBufferPointer { lPtr in
                right.withUnsafeMutableBufferPointer { rPtr in
                    dsp.process(buffers: [lPtr.baseAddress!, rPtr.baseAddress!], frameCount: count)
                }
            }
            var data = Data(capacity: count * ch * bytesPerSample)
            for f in 0..<count {
                for s in [left[f], right[f]] {
                    let v = Int64(max(-scale, min(scale - 1.0, (Double(s) * scale).rounded())))
                    for b in 0..<bytesPerSample {
                        data.append(UInt8(truncatingIfNeeded: v >> (b * 8)))
                    }
                }
            }
            try outFH.write(contentsOf: data)
            totalBytes += UInt64(data.count)
        }

        var done = false
        while !done {
            stBuf.frameLength = 0
            var err: NSError?
            let status = conv.convert(to: stBuf, error: &err) { _, outStatus in
                srcBuf.frameLength = 0
                do {
                    try inFile.read(into: srcBuf, frameCount: 8192)
                    if srcBuf.frameLength == 0 {
                        done = true
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                    outStatus.pointee = .haveData
                    return srcBuf
                } catch {
                    done = true
                    outStatus.pointee = .endOfStream
                    return nil
                }
            }
            let n = Int(stBuf.frameLength)
            if n > 0, let d = stBuf.floatChannelData {
                if let sox {
                    var interleaved = [Double](repeating: 0, count: n * 2)
                    for i in 0..<n {
                        interleaved[i * 2] = Double(d[0][i])
                        interleaved[i * 2 + 1] = Double(d[1][i])
                    }
                    let res = sox.processInterleaved(interleaved, frames: n)
                    let outFrames = res.count / 2
                    var l = [Float](repeating: 0, count: outFrames)
                    var r = [Float](repeating: 0, count: outFrames)
                    for i in 0..<outFrames {
                        l[i] = Float(res[i * 2])
                        r[i] = Float(res[i * 2 + 1])
                    }
                    try writeStereo(left: &l, right: &r, count: outFrames)
                } else {
                    var l = Array(UnsafeBufferPointer(start: d[0], count: n))
                    var r = Array(UnsafeBufferPointer(start: d[1], count: n))
                    try writeStereo(left: &l, right: &r, count: n)
                }
            }
            if status == .endOfStream || status == .error { break }
        }
        if let sox {
            let tail = sox.drain()
            let outFrames = tail.count / 2
            if outFrames > 0 {
                var l = [Float](repeating: 0, count: outFrames)
                var r = [Float](repeating: 0, count: outFrames)
                for i in 0..<outFrames {
                    l[i] = Float(tail[i * 2])
                    r[i] = Float(tail[i * 2 + 1])
                }
                try writeStereo(left: &l, right: &r, count: outFrames)
            }
        }
        try outFH.seek(toOffset: 0)
        try outFH.write(contentsOf: DsdDecoder.makeWavHeader(rate: outRate, channels: ch, bits: bits, dataBytes: UInt32(min(UInt64(UInt32.max - 44), totalBytes))))
        return outURL
    }
}
