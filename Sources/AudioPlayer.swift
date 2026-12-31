import Foundation
import AVFoundation
import CoreAudio
import AudioToolbox
import MediaPlayer
import AppKit

// MARK: - CoreAudio Output Device Discovery, Sample Rate Switching & Exclusive Hog Mode

enum CoreAudioDevices {
    static func outputDevices() -> [AudioDeviceItem] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else {
            return []
        }
        let defaultID = defaultOutputDeviceID()
        var results: [AudioDeviceItem] = []
        for id in ids {
            if !hasOutputStreams(deviceID: id) { continue }
            let uid = stringProperty(deviceID: id, selector: kAudioDevicePropertyDeviceUID) ?? "\(id)"
            let name = stringProperty(deviceID: id, selector: kAudioObjectPropertyName) ?? "오디오 출력 장치"
            let rate = sampleRate(deviceID: id)
            let rates = supportedSampleRates(deviceID: id)
            results.append(AudioDeviceItem(
                deviceID: id,
                uid: uid,
                name: name,
                sampleRate: rate,
                supportedRates: rates,
                isDefault: id == defaultID
            ))
        }
        return results
    }

    static func defaultOutputDeviceID() -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
        return deviceID
    }

    static func sampleRate(deviceID: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rate: Float64 = 48000
        var size = UInt32(MemoryLayout<Float64>.size)
        if AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &rate) == noErr {
            return Int(rate.rounded())
        }
        return 48000
    }

    static func supportedSampleRates(deviceID: AudioDeviceID) -> [Int] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyAvailableNominalSampleRates,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioValueRange>.size
        var ranges = [AudioValueRange](repeating: AudioValueRange(), count: count)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &ranges) == noErr else {
            return []
        }
        let standard = [44100, 48000, 88200, 96000, 176400, 192000, 352800, 384000]
        var supported: Set<Int> = []
        for r in ranges {
            let lo = Int(r.mMinimum.rounded())
            let hi = Int(r.mMaximum.rounded())
            if lo == hi {
                supported.insert(lo)
            } else {
                for s in standard where s >= lo && s <= hi { supported.insert(s) }
            }
        }
        return supported.sorted()
    }

    @discardableResult
    static func setSampleRate(deviceID: AudioDeviceID, rate: Int) -> Bool {
        let supported = supportedSampleRates(deviceID: deviceID)
        guard supported.isEmpty || supported.contains(rate) else { return false }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var target = Float64(rate)
        let status = AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<Float64>.size), &target)
        return status == noErr
    }

    static func bestSupportedRate(deviceID: AudioDeviceID, desired: Int) -> Int? {
        guard desired > 0 else { return nil }
        let supported = supportedSampleRates(deviceID: deviceID)
        guard !supported.isEmpty else { return desired }
        if supported.contains(desired) { return desired }
        // Prefer the highest supported rate <= desired (e.g. 96kHz on Mac mini External Headphones when SoX asks for 192kHz)
        if let below = supported.filter({ $0 <= desired }).max() { return below }
        return supported.min()
    }

    static func audioUnitCurrentDevice(_ audioUnit: AudioUnit) -> AudioDeviceID {
        var devID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioUnitGetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &devID,
            &size
        )
        return status == noErr ? devID : 0
    }

    @discardableResult
    static func setHogMode(deviceID: AudioDeviceID, exclusive: Bool) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyHogMode,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid: pid_t = exclusive ? getpid() : -1
        let status = AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<pid_t>.size), &pid)
        return status == noErr
    }

    static func isHoggedBySelf(deviceID: AudioDeviceID) -> Bool {
        guard deviceID != 0 else { return false }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyHogMode,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid: pid_t = -1
        var size = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &pid) == noErr else {
            return false
        }
        return pid == getpid()
    }

    static func outputStreamIDs(deviceID: AudioDeviceID) -> [AudioStreamID] {
        guard deviceID != 0 else { return [] }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioStreamID>.size
        var streams = [AudioStreamID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &streams) == noErr else {
            return []
        }
        return streams
    }

    static func availablePhysicalFormats(streamID: AudioStreamID) -> [AudioStreamRangedDescription] {
        guard streamID != 0 else { return [] }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioStreamPropertyAvailablePhysicalFormats,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(streamID, &address, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioStreamRangedDescription>.size
        var list = [AudioStreamRangedDescription](repeating: AudioStreamRangedDescription(), count: count)
        guard AudioObjectGetPropertyData(streamID, &address, 0, nil, &size, &list) == noErr else {
            return []
        }
        return list
    }

    static func currentPhysicalFormat(deviceID: AudioDeviceID) -> AudioStreamBasicDescription? {
        guard let streamID = outputStreamIDs(deviceID: deviceID).first else { return nil }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioStreamPropertyPhysicalFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(streamID, &address, 0, nil, &size, &asbd) == noErr else {
            return nil
        }
        return asbd
    }

    static func currentVirtualFormat(deviceID: AudioDeviceID) -> AudioStreamBasicDescription? {
        guard deviceID != 0 else { return nil }
        var devAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamFormat,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        if AudioObjectGetPropertyData(deviceID, &devAddr, 0, nil, &size, &asbd) == noErr,
           asbd.mFormatID == kAudioFormatLinearPCM {
            return asbd
        }
        guard let streamID = outputStreamIDs(deviceID: deviceID).first else { return nil }
        var streamAddr = AudioObjectPropertyAddress(
            mSelector: kAudioStreamPropertyVirtualFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        if AudioObjectGetPropertyData(streamID, &streamAddr, 0, nil, &size, &asbd) == noErr,
           asbd.mFormatID == kAudioFormatLinearPCM {
            return asbd
        }
        return nil
    }

    static func isFloatPcm(_ asbd: AudioStreamBasicDescription) -> Bool {
        (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
    }

    static func describePhysicalFormat(_ asbd: AudioStreamBasicDescription) -> String {
        let rate = SignalInfo.formatRate(Int(asbd.mSampleRate.rounded()))
        let bits = Int(asbd.mBitsPerChannel)
        let kind = isFloatPcm(asbd) ? "Float" : "Integer"
        if bits > 0 {
            return "\(rate) · \(bits)-bit \(kind)"
        }
        return "\(rate) · \(kind)"
    }

    static func chooseBestPhysicalFormat(
        available: [AudioStreamRangedDescription],
        targetRate: Int,
        preferredBits: Int
    ) -> AudioStreamBasicDescription? {
        guard targetRate > 0 else { return nil }
        let wantedRate = Float64(targetRate)
        let minBits = preferredBits > 0 ? preferredBits : 24

        var candidates: [(asbd: AudioStreamBasicDescription, score: Int)] = []
        for entry in available {
            var fmt = entry.mFormat
            guard fmt.mFormatID == kAudioFormatLinearPCM, fmt.mChannelsPerFrame >= 2 else { continue }
            let minR = entry.mSampleRateRange.mMinimum
            let maxR = entry.mSampleRateRange.mMaximum
            let matchesRange = (minR > 0 && maxR > 0)
                ? (wantedRate >= minR - 1.0 && wantedRate <= maxR + 1.0)
                : (abs(fmt.mSampleRate - wantedRate) <= 1.0)
            guard matchesRange else { continue }
            fmt.mSampleRate = wantedRate

            let bits = Int(fmt.mBitsPerChannel)
            let isFloat = isFloatPcm(fmt)
            let isSignedInt = !isFloat && ((fmt.mFormatFlags & kAudioFormatFlagIsSignedInteger) != 0 || bits >= 16)
            let isStereo = fmt.mChannelsPerFrame == 2
            let stereoBonus = isStereo ? 50 : 0

            let score: Int
            if isSignedInt && bits >= minBits {
                // Prefer native signed integer PCM with smallest adequate bit depth (e.g. 24-bit for 24-bit, 16-bit for 16-bit)
                score = 10_000 + stereoBonus - (bits - minBits) * 10
            } else if isFloat && bits >= 32 {
                // Prefer 32-bit float over truncating 24-bit tracks down to 16-bit integer
                score = 5_000 + stereoBonus
            } else if isSignedInt {
                // Last resort: highest available integer bit depth at the exact sample rate
                score = 1_000 + stereoBonus + bits * 10
            } else {
                score = 100 + stereoBonus + bits
            }
            candidates.append((fmt, score))
        }
        return candidates.max(by: { $0.score < $1.score })?.asbd
    }

    static func physicalFormatMatches(
        _ current: AudioStreamBasicDescription?,
        target: AudioStreamBasicDescription?
    ) -> Bool {
        guard let c = current, let t = target else { return true }
        return abs(c.mSampleRate - t.mSampleRate) <= 1.0
            && c.mBitsPerChannel == t.mBitsPerChannel
            && isFloatPcm(c) == isFloatPcm(t)
    }

    @discardableResult
    static func setPhysicalFormat(deviceID: AudioDeviceID, targetRate: Int, preferredBits: Int) -> Bool {
        let streams = outputStreamIDs(deviceID: deviceID)
        guard !streams.isEmpty else { return false }
        var applied = false
        for streamID in streams {
            let formats = availablePhysicalFormats(streamID: streamID)
            guard var chosen = chooseBestPhysicalFormat(
                available: formats,
                targetRate: targetRate,
                preferredBits: preferredBits
            ) else { continue }
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioStreamPropertyPhysicalFormat,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            let status = AudioObjectSetPropertyData(
                streamID,
                &address,
                0,
                nil,
                UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
                &chosen
            )
            if status == noErr {
                applied = true
            }
        }
        return applied
    }

    static func deviceName(deviceID: AudioDeviceID) -> String {
        stringProperty(deviceID: deviceID, selector: kAudioObjectPropertyName) ?? "시스템 기본 출력"
    }

    private static func hasOutputStreams(deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        let status = AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size)
        return status == noErr && size > 0
    }

    private static func stringProperty(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &cfStr)
        if status == noErr, let s = cfStr?.takeRetainedValue() {
            return s as String
        }
        return nil
    }
}

// MARK: - Thread-Safe Stereo Float Ring Buffer

final class StereoRingBuffer {
    private var left: [Float]
    private var right: [Float]
    private var capacity: Int
    private var readIndex: Int = 0
    private var writeIndex: Int = 0
    private var count: Int = 0
    private var framesRead: Int64 = 0
    private var generation: Int = 0
    private let lock = NSLock()

    init(capacityFrames: Int) {
        self.capacity = max(4096, capacityFrames)
        self.left = [Float](repeating: 0, count: self.capacity)
        self.right = [Float](repeating: 0, count: self.capacity)
    }

    func resize(capacityFrames: Int) {
        var oldHead: AVAudioPCMBuffer?
        var oldRetired: AVAudioPCMBuffer?
        lock.lock()
        capacity = max(4096, capacityFrames)
        left = [Float](repeating: 0, count: capacity)
        right = [Float](repeating: 0, count: capacity)
        readIndex = 0
        writeIndex = 0
        count = 0
        framesRead = 0
        oldHead = head
        oldRetired = retiredHead
        head = nil
        retiredHead = nil
        headOffset = 0
        tailFrames = 0
        overlap = 0
        lock.unlock()
        _ = oldHead
        _ = oldRetired
    }

    func clear(generation newGen: Int? = nil) {
        var oldHead: AVAudioPCMBuffer?
        var oldRetired: AVAudioPCMBuffer?
        lock.lock()
        if let newGen { generation = newGen }
        readIndex = 0
        writeIndex = 0
        count = 0
        framesRead = 0
        oldHead = head
        oldRetired = retiredHead
        head = nil
        retiredHead = nil
        headOffset = 0
        tailFrames = 0
        overlap = 0
        lock.unlock()
        _ = oldHead
        _ = oldRetired
    }

    var currentFramesRead: Int64 {
        lock.lock()
        let v = framesRead
        lock.unlock()
        return v
    }

    var hasActiveHead: Bool {
        lock.lock()
        let active = head != nil && headRemaining > 0
        lock.unlock()
        return active
    }

    func adjustFramesRead(delta: Int64) -> Int64 {
        lock.lock()
        framesRead = max(0, framesRead + delta)
        let v = framesRead
        lock.unlock()
        return v
    }

    func releaseRetiredHead() {
        var toRelease: AVAudioPCMBuffer?
        lock.lock()
        toRelease = retiredHead
        retiredHead = nil
        lock.unlock()
        _ = toRelease
    }

    var availableToWrite: Int {
        lock.lock()
        let v = capacity - count
        lock.unlock()
        return v
    }

    var availableToRead: Int {
        lock.lock()
        let v = count + headRemaining - min(tailFrames, overlap)
        lock.unlock()
        return v
    }

    func write(left srcL: UnsafePointer<Float>, right srcR: UnsafePointer<Float>, frames: Int, generation expectedGen: Int? = nil) -> Int {
        lock.lock()
        defer { lock.unlock() }
        if let expectedGen, expectedGen != generation { return -1 }
        let n = min(frames, capacity - count)
        if n <= 0 { return 0 }
        let first = min(n, capacity - writeIndex)
        let fSize = MemoryLayout<Float>.size
        left.withUnsafeMutableBufferPointer { lBuf in
            right.withUnsafeMutableBufferPointer { rBuf in
                memcpy(lBuf.baseAddress!.advanced(by: writeIndex), srcL, first * fSize)
                memcpy(rBuf.baseAddress!.advanced(by: writeIndex), srcR, first * fSize)
                let rem = n - first
                if rem > 0 {
                    memcpy(lBuf.baseAddress!, srcL.advanced(by: first), rem * fSize)
                    memcpy(rBuf.baseAddress!, srcR.advanced(by: first), rem * fSize)
                }
            }
        }
        writeIndex = (writeIndex + n) % capacity
        count += n
        return n
    }

    // The render callback consumes the overlap in small blocks. Attaching
    // a head never copies a multi-second buffer under the audio lock, and
    // finished heads are retired off-thread so the audio callback never releases Obj-C buffers.
    private var head: AVAudioPCMBuffer?
    private var retiredHead: AVAudioPCMBuffer?
    private var tailFrames = 0
    private var overlap = 0
    private var headOffset = 0
    private var headRemaining: Int { Int(head?.frameLength ?? 0) - headOffset }

    func join(_ next: AVAudioPCMBuffer, fade: Int, generation expectedGen: Int? = nil) -> (remaining: Int, overlap: Int, boundary: Int64)? {
        guard next.floatChannelData != nil, next.frameLength > 0 else { return nil }
        var oldRetired: AVAudioPCMBuffer?
        lock.lock()
        if let expectedGen, expectedGen != generation {
            lock.unlock()
            return nil
        }
        guard headRemaining == 0 else {
            lock.unlock()
            return nil
        }
        oldRetired = retiredHead ?? head
        retiredHead = nil
        head = next
        headOffset = 0
        tailFrames = count
        overlap = max(0, min(fade, count, Int(next.frameLength)))
        let res = (remaining: count, overlap: overlap, boundary: framesRead + Int64(count))
        lock.unlock()
        _ = oldRetired
        return res
    }

    func read(left dstL: UnsafeMutablePointer<Float>, right dstR: UnsafeMutablePointer<Float>, frames: Int) -> Int {
        lock.lock()
        defer { lock.unlock() }
        var offset = 0
        if let activeHead = head, headRemaining > 0, let data = activeHead.floatChannelData {
            let channel = activeHead.format.channelCount == 1 ? 0 : 1
            while offset < frames && (tailFrames > 0 || headRemaining > 0) {
                var l: Float = 0, r: Float = 0
                if tailFrames > 0 {
                    l = left[readIndex]
                    r = right[readIndex]
                    readIndex = (readIndex + 1) % capacity
                    count -= 1
                }
                if tailFrames <= overlap {
                    let gain: Float = tailFrames == 0 ? 1 : Float(headOffset + 1) / Float(overlap)
                    l = l * (1 - gain) + data[0][headOffset] * gain
                    r = r * (1 - gain) + data[channel][headOffset] * gain
                    headOffset += 1
                }
                tailFrames = max(0, tailFrames - 1)
                dstL[offset] = l
                dstR[offset] = r
                offset += 1
            }
            if headRemaining <= 0 {
                if retiredHead == nil {
                    retiredHead = head
                }
                head = nil
                headOffset = 0
                tailFrames = 0
                overlap = 0
            }
        }
        let n = min(frames - offset, count)
        if n <= 0 {
            framesRead += Int64(offset)
            return offset
        }
        let dstL = dstL.advanced(by: offset), dstR = dstR.advanced(by: offset)
        let first = min(n, capacity - readIndex)
        let fSize = MemoryLayout<Float>.size
        left.withUnsafeBufferPointer { lBuf in
            right.withUnsafeBufferPointer { rBuf in
                memcpy(dstL, lBuf.baseAddress!.advanced(by: readIndex), first * fSize)
                memcpy(dstR, rBuf.baseAddress!.advanced(by: readIndex), first * fSize)
                let rem = n - first
                if rem > 0 {
                    memcpy(dstL.advanced(by: first), lBuf.baseAddress!, rem * fSize)
                    memcpy(dstR.advanced(by: first), rBuf.baseAddress!, rem * fSize)
                }
            }
        }
        readIndex = (readIndex + n) % capacity
        count -= n
        let total = n + offset
        framesRead += Int64(total)
        return total
    }
}

// MARK: - Isolated High-Frequency UI Publishers (prevents full-window SwiftUI invalidation)

final class PlaybackClock: ObservableObject {
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
}

final class PlaybackMeter: ObservableObject {
    @Published var peakDb: Double = -96.0
    @Published var isClipping: Bool = false
    @Published var clipCount: Int = 0
}

final class PlaybackVolume: ObservableObject {
    @Published var value: Double = 0.85 {
        didSet { onChanged?(value) }
    }
    var onChanged: ((Double) -> Void)?
}

// MARK: - Main Audio Player (64-bit DSP + libsoxr + DSD + CoreAudio Hog + Drive)

struct ShuffleOrder {
    var pending = [Int]()
    var history = [Int]()
    mutating func next(current: Int, count: Int, wrap: Bool) -> Int? {
        if pending.isEmpty {
            if !history.isEmpty && !wrap { return nil }
            pending = (0..<count).filter { $0 != current }.shuffled()
        }
        guard let index = pending.popLast() else { return nil }
        history.append(current)
        if history.count > count { history.removeFirst() }
        return index
    }
    mutating func previous(current: Int) -> Int? {
        guard let index = history.popLast() else { return nil }
        pending.removeAll { $0 == index }
        pending.append(current)
        return index
    }
}

final class AudioPlayer: ObservableObject {
    @Published var currentTrack: Track? {
        didSet {
            if oldValue?.path != currentTrack?.path {
                onTrackChanged?(currentTrack)
            }
        }
    }
    private var order = ShuffleOrder()
    @Published var queue: [Track] = [] {
        didSet {
            order = ShuffleOrder()
            if queue.isEmpty {
                pause()
                stateLock.lock()
                playbackGeneration += 1
                let gen = playbackGeneration
                stateLock.unlock()
                ring.clear(generation: gen)
                isPreparing = false
                transition = nil
            } else if !suppressQueueJoinInvalidation {
                invalidateJoin()
            }
        }
    }
    @Published var currentIndex: Int = -1
    @Published var isPlaying: Bool = false
    @Published var isPreparing: Bool = false
    @Published var shuffle: Bool = false { didSet { order = ShuffleOrder(); invalidateJoin() } }
    @Published var repeatMode: RepeatMode = .off { didSet { invalidateJoin() } }
    @Published var signalInfo: SignalInfo?
    @Published var outputDevices: [AudioDeviceItem] = []
    @Published var activeReplayGainStatus: String = "ReplayGain 꺼짐"
    @Published var errorMessage: String = ""

    /// Isolated high-frequency observers so seekbar/lyrics/meter/volume updates never re-render the main window or track lists.
    let clock = PlaybackClock()
    let meter = PlaybackMeter()
    let volumeState = PlaybackVolume()

    var onTrackChanged: ((Track?) -> Void)?
    var onVolumeChanged: ((Double) -> Void)?
    var onPlaybackStarted: (() -> Void)?

    var volume: Double {
        get { volumeState.value }
        set { volumeState.value = max(0, min(1, newValue)) }
    }

    var currentTime: Double {
        get { clock.currentTime }
        set {
            if abs(clock.currentTime - newValue) >= 0.01 || newValue == 0 {
                clock.currentTime = newValue
            }
        }
    }

    var duration: Double {
        get { clock.duration }
        set {
            if abs(clock.duration - newValue) >= 0.01 || newValue == 0 {
                clock.duration = newValue
            }
        }
    }

    // Playback tools: Sleep timer (time / track end / album end) & A-B loop
    @Published var sleepDeadline: Date?
    @Published var sleepStopAtTrackEnd: Bool = false
    @Published var sleepStopAtAlbumKey: String? = nil
    @Published var loopA: Double?
    @Published var loopB: Double?

    let dsp = DspChain()
    private var engine = AVAudioEngine()
    private var sourceNode: AVAudioSourceNode?
    private let ring = StereoRingBuffer(capacityFrames: 192000)
    private let decodeQueue = DispatchQueue(label: "dev.aura.macos.decoder", qos: .userInitiated)
    private let dsdQueue = DispatchQueue(label: "dev.aura.macos.dsd", qos: .userInitiated, attributes: .concurrent)
    private let stateLock = NSLock()

    private var hoggedDeviceID: AudioDeviceID = 0
    private var activeEngineDeviceID: AudioDeviceID = 0
    private var halDeviceID: AudioDeviceID = 0
    private var halIOProcID: AudioDeviceIOProcID?
    private var halUsingDirectOutput: Bool = false
    private var halVirtualFormat: AudioStreamBasicDescription?
    private var lastIntentionalHardwareSwitchAt: TimeInterval = 0
    private var playbackGeneration: Int = 0
    private var isPausedFlag: Bool = true
    private var reachedEOF: Bool = false
    private var baseTimeSeconds: Double = 0
    private var engineSampleRate: Double = 48000
    private var playbackFailed = false
    private var buffering = false
    private var transition: (file: AVAudioFile, boundary: Int64, overlap: Int)?
    private var waitingForRate = false
    private var suppressQueueJoinInvalidation = false
    private func invalidateJoin() {
        if transition != nil { seek(to: currentTime) }
    }
    private func isGenerationCurrent(_ gen: Int) -> Bool {
        stateLock.lock()
        let ok = (playbackGeneration == gen)
        stateLock.unlock()
        return ok
    }
    private var sleepFadeGain: Double = 1.0

    private var activeConfig = AudioConfig()
    private var activeReplayGainDb: Double = 0.0
    private var uiTimer: Timer?
    private var configChangeObserver: NSObjectProtocol?
    private var defaultDeviceListenerBlock: AudioObjectPropertyListenerBlock?
    private var devicesListListenerBlock: AudioObjectPropertyListenerBlock?
    private var listeningAccumulator: Double = 0
    private var lastTickTime: TimeInterval = 0

    weak var library: LibraryManager?
    weak var drive: DriveManager?

    init() {
        volumeState.onChanged = { [weak self] value in
            self?.syncDsp()
            self?.onVolumeChanged?(value)
        }
        #if !AURA_CORE_TEST
        refreshDevices()
        setupRemoteCommands()
        observeEngineConfigurationChanges()
        observeCoreAudioHardwareChanges()
        #endif
    }

    deinit {
        #if !AURA_CORE_TEST
        removeCoreAudioHardwareObservers()
        #endif
        if let obs = configChangeObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        uiTimer?.invalidate()
        teardownHalOutput()
        releaseHogIfNeeded()
        engine.stop()
    }

    private final class HalRenderContext {
        let scratchCapacity: Int
        let scratchL: UnsafeMutablePointer<Float>
        let scratchR: UnsafeMutablePointer<Float>

        init(scratchCapacity: Int = 16384) {
            self.scratchCapacity = scratchCapacity
            self.scratchL = .allocate(capacity: scratchCapacity)
            self.scratchR = .allocate(capacity: scratchCapacity)
            self.scratchL.initialize(repeating: 0, count: scratchCapacity)
            self.scratchR.initialize(repeating: 0, count: scratchCapacity)
        }

        deinit {
            scratchL.deallocate()
            scratchR.deallocate()
        }
    }

    private var isOutputActive: Bool {
        halUsingDirectOutput || (sourceNode != nil && engine.isRunning)
    }

    private func teardownHalOutput() {
        if let procID = halIOProcID, halDeviceID != 0 {
            AudioDeviceStop(halDeviceID, procID)
            AudioDeviceDestroyIOProcID(halDeviceID, procID)
        }
        halIOProcID = nil
        halDeviceID = 0
        halUsingDirectOutput = false
        halVirtualFormat = nil
    }

    private func teardownAVAudioEngine() {
        if let obs = configChangeObserver {
            NotificationCenter.default.removeObserver(obs)
            configChangeObserver = nil
        }
        engine.stop()
        engine.reset()
        sourceNode = nil
        engine = AVAudioEngine()
        observeEngineConfigurationChanges()
    }

    private func resolveSelectedDevice() -> (deviceID: AudioDeviceID, usingCustomDevice: Bool) {
        if !activeConfig.preferredDeviceUID.isEmpty,
           let match = outputDevices.first(where: { $0.uid == activeConfig.preferredDeviceUID }) {
            return (match.deviceID, true)
        }
        return (CoreAudioDevices.defaultOutputDeviceID(), false)
    }

    @inline(__always)
    private static func floatToInt16(_ s: Float) -> Int16 {
        let scaled = Double(s) * 32768.0
        if scaled >= 32767.0 { return Int16.max }
        if scaled <= -32768.0 { return Int16.min }
        return Int16(scaled.rounded())
    }

    @inline(__always)
    private static func floatToInt24(_ s: Float) -> Int32 {
        let scaled = Double(s) * 8388608.0
        if scaled >= 8388607.0 { return 8388607 }
        if scaled <= -8388608.0 { return -8388608 }
        return Int32(scaled.rounded())
    }

    @inline(__always)
    private static func floatToInt32(_ s: Float) -> Int32 {
        let scaled = Double(s) * 2147483648.0
        if scaled >= 2147483647.0 { return Int32.max }
        if scaled <= -2147483648.0 { return Int32.min }
        return Int32(scaled.rounded())
    }

    static func halFrameCount(in outputList: UnsafePointer<AudioBufferList>, format: AudioStreamBasicDescription) -> Int {
        let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: outputList))
        guard let first = abl.first, first.mData != nil, first.mDataByteSize > 0 else { return 0 }
        let bytesPerSample = max(1, Int(format.mBitsPerChannel) / 8)
        let isNonInterleaved = (format.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
            || (abl.count >= 2 && first.mNumberChannels == 1)
        let bytesPerFrame: Int
        if isNonInterleaved {
            bytesPerFrame = format.mBytesPerFrame > 0 ? Int(format.mBytesPerFrame) : bytesPerSample
        } else {
            let ch = max(1, Int(first.mNumberChannels))
            bytesPerFrame = format.mBytesPerFrame > 0 ? Int(format.mBytesPerFrame) : ch * bytesPerSample
        }
        return bytesPerFrame > 0 ? Int(first.mDataByteSize) / bytesPerFrame : 0
    }

    static func writeHalOutput(
        left: UnsafePointer<Float>,
        right: UnsafePointer<Float>,
        frameOffset: Int,
        frames: Int,
        to outputList: UnsafeMutablePointer<AudioBufferList>,
        format: AudioStreamBasicDescription
    ) {
        guard frames > 0 else { return }
        let abl = UnsafeMutableAudioBufferListPointer(outputList)
        guard !abl.isEmpty else { return }

        let isFloat = (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let bits = Int(format.mBitsPerChannel)
        let isNonInterleaved = (format.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
            || (abl.count >= 2 && abl[0].mNumberChannels == 1)

        if isFloat && bits == 32 {
            if isNonInterleaved && abl.count >= 2 {
                if let pL = abl[0].mData?.assumingMemoryBound(to: Float.self) {
                    memcpy(pL.advanced(by: frameOffset), left, frames * MemoryLayout<Float>.size)
                }
                if let pR = abl[1].mData?.assumingMemoryBound(to: Float.self) {
                    memcpy(pR.advanced(by: frameOffset), right, frames * MemoryLayout<Float>.size)
                }
                if abl.count > 2 {
                    for b in 2..<abl.count {
                        if let p = abl[b].mData?.assumingMemoryBound(to: Float.self) {
                            memset(p.advanced(by: frameOffset), 0, frames * MemoryLayout<Float>.size)
                        }
                    }
                }
            } else if let dst = abl[0].mData?.assumingMemoryBound(to: Float.self) {
                let ch = max(1, Int(abl[0].mNumberChannels))
                if ch == 2 {
                    let base = dst.advanced(by: frameOffset * 2)
                    for i in 0..<frames {
                        base[i * 2] = left[i]
                        base[i * 2 + 1] = right[i]
                    }
                } else if ch == 1 {
                    let base = dst.advanced(by: frameOffset)
                    for i in 0..<frames {
                        base[i] = (left[i] + right[i]) * 0.5
                    }
                } else {
                    let base = dst.advanced(by: frameOffset * ch)
                    for i in 0..<frames {
                        let idx = i * ch
                        base[idx] = left[i]
                        base[idx + 1] = right[i]
                        for c in 2..<ch { base[idx + c] = 0 }
                    }
                }
                if abl.count > 1 {
                    for b in 1..<abl.count {
                        if let p = abl[b].mData?.assumingMemoryBound(to: Float.self) {
                            let bch = max(1, Int(abl[b].mNumberChannels))
                            memset(p.advanced(by: frameOffset * bch), 0, frames * bch * MemoryLayout<Float>.size)
                        }
                    }
                }
            }
            return
        }

        if !isFloat && bits == 32 {
            if isNonInterleaved && abl.count >= 2 {
                if let pL = abl[0].mData?.assumingMemoryBound(to: Int32.self),
                   let pR = abl[1].mData?.assumingMemoryBound(to: Int32.self) {
                    let dL = pL.advanced(by: frameOffset)
                    let dR = pR.advanced(by: frameOffset)
                    for i in 0..<frames {
                        dL[i] = floatToInt32(left[i])
                        dR[i] = floatToInt32(right[i])
                    }
                }
                if abl.count > 2 {
                    for b in 2..<abl.count {
                        if let p = abl[b].mData?.assumingMemoryBound(to: Int32.self) {
                            memset(p.advanced(by: frameOffset), 0, frames * MemoryLayout<Int32>.size)
                        }
                    }
                }
            } else if let dst = abl[0].mData?.assumingMemoryBound(to: Int32.self) {
                let ch = max(1, Int(abl[0].mNumberChannels))
                let base = dst.advanced(by: frameOffset * ch)
                if ch == 1 {
                    for i in 0..<frames { base[i] = floatToInt32((left[i] + right[i]) * 0.5) }
                } else {
                    for i in 0..<frames {
                        let idx = i * ch
                        base[idx] = floatToInt32(left[i])
                        base[idx + 1] = floatToInt32(right[i])
                        for c in 2..<ch { base[idx + c] = 0 }
                    }
                }
                if abl.count > 1 {
                    for b in 1..<abl.count {
                        if let p = abl[b].mData?.assumingMemoryBound(to: Int32.self) {
                            let bch = max(1, Int(abl[b].mNumberChannels))
                            memset(p.advanced(by: frameOffset * bch), 0, frames * bch * MemoryLayout<Int32>.size)
                        }
                    }
                }
            }
            return
        }

        if !isFloat && bits == 16 {
            if isNonInterleaved && abl.count >= 2 {
                if let pL = abl[0].mData?.assumingMemoryBound(to: Int16.self),
                   let pR = abl[1].mData?.assumingMemoryBound(to: Int16.self) {
                    let dL = pL.advanced(by: frameOffset)
                    let dR = pR.advanced(by: frameOffset)
                    for i in 0..<frames {
                        dL[i] = floatToInt16(left[i])
                        dR[i] = floatToInt16(right[i])
                    }
                }
                if abl.count > 2 {
                    for b in 2..<abl.count {
                        if let p = abl[b].mData?.assumingMemoryBound(to: Int16.self) {
                            memset(p.advanced(by: frameOffset), 0, frames * MemoryLayout<Int16>.size)
                        }
                    }
                }
            } else if let dst = abl[0].mData?.assumingMemoryBound(to: Int16.self) {
                let ch = max(1, Int(abl[0].mNumberChannels))
                let base = dst.advanced(by: frameOffset * ch)
                if ch == 1 {
                    for i in 0..<frames { base[i] = floatToInt16((left[i] + right[i]) * 0.5) }
                } else {
                    for i in 0..<frames {
                        let idx = i * ch
                        base[idx] = floatToInt16(left[i])
                        base[idx + 1] = floatToInt16(right[i])
                        for c in 2..<ch { base[idx + c] = 0 }
                    }
                }
                if abl.count > 1 {
                    for b in 1..<abl.count {
                        if let p = abl[b].mData?.assumingMemoryBound(to: Int16.self) {
                            let bch = max(1, Int(abl[b].mNumberChannels))
                            memset(p.advanced(by: frameOffset * bch), 0, frames * bch * MemoryLayout<Int16>.size)
                        }
                    }
                }
            }
            return
        }

        if !isFloat && bits == 24 {
            @inline(__always)
            func write24(_ ptr: UnsafeMutablePointer<UInt8>, _ value: Int32) {
                let u = UInt32(bitPattern: value)
                ptr[0] = UInt8(u & 0xFF)
                ptr[1] = UInt8((u >> 8) & 0xFF)
                ptr[2] = UInt8((u >> 16) & 0xFF)
            }
            if isNonInterleaved && abl.count >= 2 {
                if let pL = abl[0].mData?.assumingMemoryBound(to: UInt8.self),
                   let pR = abl[1].mData?.assumingMemoryBound(to: UInt8.self) {
                    for i in 0..<frames {
                        let off = (frameOffset + i) * 3
                        write24(pL.advanced(by: off), floatToInt24(left[i]))
                        write24(pR.advanced(by: off), floatToInt24(right[i]))
                    }
                }
            } else if let dst = abl[0].mData?.assumingMemoryBound(to: UInt8.self) {
                let ch = max(1, Int(abl[0].mNumberChannels))
                for i in 0..<frames {
                    let base = (frameOffset + i) * ch * 3
                    if ch == 1 {
                        write24(dst.advanced(by: base), floatToInt24((left[i] + right[i]) * 0.5))
                    } else {
                        write24(dst.advanced(by: base), floatToInt24(left[i]))
                        write24(dst.advanced(by: base + 3), floatToInt24(right[i]))
                        for c in 2..<ch {
                            let off = base + c * 3
                            dst[off] = 0; dst[off + 1] = 0; dst[off + 2] = 0
                        }
                    }
                }
            }
        }
    }

    private func startDirectHalOutput(deviceID: AudioDeviceID, targetRate: Double, wantedRingFrames: Int) -> Bool {
        guard deviceID != 0,
              let vFmt = CoreAudioDevices.currentVirtualFormat(deviceID: deviceID),
              vFmt.mFormatID == kAudioFormatLinearPCM else {
            return false
        }
        let bits = Int(vFmt.mBitsPerChannel)
        let isFloat = (vFmt.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        guard (isFloat && bits == 32) || (!isFloat && (bits == 16 || bits == 24 || bits == 32)) else {
            return false
        }

        teardownHalOutput()
        teardownAVAudioEngine()

        let finalRate = vFmt.mSampleRate > 0 ? vFmt.mSampleRate : targetRate
        engineSampleRate = finalRate
        activeEngineDeviceID = deviceID
        ring.resize(capacityFrames: wantedRingFrames)
        dsp.configureStream(sampleRate: finalRate, channels: 2)
        syncDsp()

        let ctx = HalRenderContext(scratchCapacity: 16384)
        let ringRef = self.ring
        let dspRef = self.dsp
        let lockRef = self.stateLock
        let fmt = vFmt

        var procID: AudioDeviceIOProcID?
        let createStatus = AudioDeviceCreateIOProcIDWithBlock(&procID, deviceID, nil) { [weak self] _, _, _, outOutputData, _ in
            let totalFrames = AudioPlayer.halFrameCount(in: outOutputData, format: fmt)
            guard totalFrames > 0 else { return }

            lockRef.lock()
            let paused = self?.isPausedFlag ?? true
            lockRef.unlock()

            var offset = 0
            while offset < totalFrames {
                let chunk = min(totalFrames - offset, ctx.scratchCapacity)
                if paused {
                    memset(ctx.scratchL, 0, chunk * MemoryLayout<Float>.size)
                    memset(ctx.scratchR, 0, chunk * MemoryLayout<Float>.size)
                } else {
                    let read = ringRef.read(left: ctx.scratchL, right: ctx.scratchR, frames: chunk)
                    if read < chunk {
                        memset(ctx.scratchL.advanced(by: read), 0, (chunk - read) * MemoryLayout<Float>.size)
                        memset(ctx.scratchR.advanced(by: read), 0, (chunk - read) * MemoryLayout<Float>.size)
                    }
                    if read > 0 {
                        dspRef.process(buffers: [ctx.scratchL, ctx.scratchR], frameCount: read)
                    }
                }
                AudioPlayer.writeHalOutput(
                    left: ctx.scratchL,
                    right: ctx.scratchR,
                    frameOffset: offset,
                    frames: chunk,
                    to: outOutputData,
                    format: fmt
                )
                offset += chunk
            }
        }
        guard createStatus == noErr, let validProcID = procID else {
            return false
        }

        let startStatus = AudioDeviceStart(deviceID, validProcID)
        guard startStatus == noErr else {
            AudioDeviceDestroyIOProcID(deviceID, validProcID)
            return false
        }

        halDeviceID = deviceID
        halIOProcID = validProcID
        halVirtualFormat = vFmt
        halUsingDirectOutput = true
        return true
    }

    private func observeCoreAudioHardwareChanges() {
        let sysObj = AudioObjectID(kAudioObjectSystemObject)
        var defAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let defBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in
                self?.handleSystemAudioHardwareChange(defaultOutputChanged: true)
            }
        }
        if AudioObjectAddPropertyListenerBlock(sysObj, &defAddr, DispatchQueue.main, defBlock) == noErr {
            defaultDeviceListenerBlock = defBlock
        }

        var listAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let listBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in
                self?.handleSystemAudioHardwareChange(defaultOutputChanged: false)
            }
        }
        if AudioObjectAddPropertyListenerBlock(sysObj, &listAddr, DispatchQueue.main, listBlock) == noErr {
            devicesListListenerBlock = listBlock
        }
    }

    private func removeCoreAudioHardwareObservers() {
        let sysObj = AudioObjectID(kAudioObjectSystemObject)
        if let defBlock = defaultDeviceListenerBlock {
            var defAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(sysObj, &defAddr, DispatchQueue.main, defBlock)
            defaultDeviceListenerBlock = nil
        }
        if let listBlock = devicesListListenerBlock {
            var listAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(sysObj, &listAddr, DispatchQueue.main, listBlock)
            devicesListListenerBlock = nil
        }
    }

    private func handleSystemAudioHardwareChange(defaultOutputChanged: Bool) {
        refreshDevices()
        let recentlySwitched = (ProcessInfo.processInfo.systemUptime - lastIntentionalHardwareSwitchAt) < 1.5
        let usingSystemDefault = activeConfig.preferredDeviceUID.isEmpty
        let newDefaultID = CoreAudioDevices.defaultOutputDeviceID()
        guard usingSystemDefault else {
            // If preferred device disappeared, fall back cleanly on next play or rebuild if currently playing
            let stillExists = outputDevices.contains(where: { $0.uid == activeConfig.preferredDeviceUID })
            if !stillExists && isPlaying && !isPreparing && !waitingForRate, let track = currentTrack {
                rebuildEnginePreservingPosition(targetTrack: track, position: clock.currentTime, resumePlayback: true)
            }
            return
        }
        guard defaultOutputChanged || (activeEngineDeviceID != 0 && activeEngineDeviceID != newDefaultID) else { return }
        if recentlySwitched && activeEngineDeviceID == newDefaultID { return }
        if isPlaying, !isPreparing, !waitingForRate, let track = currentTrack {
            rebuildEnginePreservingPosition(targetTrack: track, position: clock.currentTime, resumePlayback: true)
        } else if !isPlaying && !isPreparing && !waitingForRate {
            // Discard stale engine / HAL IOProc bound to the previous output device so next Play routes cleanly to the new default
            invalidateIdleEngine()
        }
    }

    private func invalidateIdleEngine() {
        teardownHalOutput()
        releaseHogIfNeeded()
        activeEngineDeviceID = 0
        teardownAVAudioEngine()
    }

    private func observeEngineConfigurationChanges() {
        if let obs = configChangeObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            if self.halUsingDirectOutput { return }
            let recentlySwitched = (ProcessInfo.processInfo.systemUptime - self.lastIntentionalHardwareSwitchAt) < 1.5
            if recentlySwitched { return }
            if self.isPlaying, !self.isPreparing, !self.waitingForRate, let track = self.currentTrack {
                let pos = self.clock.currentTime
                self.rebuildEnginePreservingPosition(targetTrack: track, position: pos, resumePlayback: true)
            } else if !self.isPlaying, !self.isPreparing, !self.waitingForRate {
                self.invalidateIdleEngine()
            }
        }
    }

    private func releaseHogIfNeeded() {
        if hoggedDeviceID != 0 {
            CoreAudioDevices.setHogMode(deviceID: hoggedDeviceID, exclusive: false)
            hoggedDeviceID = 0
        }
    }

    func applyConfig(_ config: AudioConfig) {
        let bitPerfectJustEnabled = !activeConfig.bitPerfect && config.bitPerfect
        let structuralChange =
            config.preferredDeviceUID != activeConfig.preferredDeviceUID
            || config.exclusiveHogMode != activeConfig.exclusiveHogMode
            || config.soxEnabled != activeConfig.soxEnabled
            || config.soxTargetRate != activeConfig.soxTargetRate
            || config.soxQuality != activeConfig.soxQuality
            || config.soxPhase != activeConfig.soxPhase
            || config.soxCutoff != activeConfig.soxCutoff
            || config.autoMatchSampleRate != activeConfig.autoMatchSampleRate
            || config.crossfadeSeconds != activeConfig.crossfadeSeconds
            || config.bufferMs != activeConfig.bufferMs
            || config.bitPerfect != activeConfig.bitPerfect

        activeConfig = config
        if bitPerfectJustEnabled && volume < 1.0 {
            volume = 1.0
        }
        updateReplayGain(for: currentTrack)
        syncDsp()

        if structuralChange {
            rebuildEnginePreservingPosition()
        }
    }

    func refreshDevices() {
        outputDevices = CoreAudioDevices.outputDevices()
    }

    var activeDeviceKey: String {
        if !activeConfig.preferredDeviceUID.isEmpty { return activeConfig.preferredDeviceUID }
        let defID = CoreAudioDevices.defaultOutputDeviceID()
        return outputDevices.first(where: { $0.deviceID == defID })?.uid ?? "default"
    }

    private var pcmMatches = false

    private func syncVolumeStatus() {
        guard var info = signalInfo else { return }
        info.attenuated = activeConfig.bitPerfect && volume < 1
        info.bitPerfect = activeConfig.bitPerfect && pcmMatches && !info.attenuated
        if info != signalInfo { signalInfo = info }
    }

    private func syncDsp() {
        syncVolumeStatus()
        let effectiveVolume = activeConfig.bitPerfect ? volume : volume * sleepFadeGain
        dsp.update(config: activeConfig, replayGainDb: activeReplayGainDb, volume: effectiveVolume)
    }

    func updateReplayGain(for track: Track?) {
        guard activeConfig.replayGainMode != .off else {
            activeReplayGainDb = 0
            activeReplayGainStatus = "ReplayGain 꺼짐"
            syncDsp()
            return
        }
        guard let track, let library else {
            activeReplayGainDb = 0
            activeReplayGainStatus = "ReplayGain 대기 중"
            syncDsp()
            return
        }
        let resolved = library.resolveReplayGain(for: track, mode: activeConfig.replayGainMode)
        activeReplayGainDb = resolved.gainDb
        activeReplayGainStatus = resolved.status
        syncDsp()
    }

    // MARK: - Queue & Transport

    func play(track: Track, in list: [Track]) {
        let items = list.isEmpty ? [track] : list
        suppressQueueJoinInvalidation = true
        queue = items
        suppressQueueJoinInvalidation = false
        currentIndex = items.firstIndex(where: { $0.path == track.path }) ?? 0
        loadCurrentTrack(startPlaying: true)
    }

    func playFromQueue(index: Int) {
        guard index >= 0, index < queue.count else { return }
        order = ShuffleOrder()
        currentIndex = index
        loadCurrentTrack(startPlaying: true)
    }

    func enqueueNext(_ track: Track) {
        if queue.isEmpty {
            play(track: track, in: [track])
            return
        }
        let insertAt = min(queue.count, max(0, currentIndex + 1))
        queue.insert(track, at: insertAt)
    }

    func togglePlayPause() {
        if currentTrack == nil {
            if !queue.isEmpty {
                currentIndex = max(0, min(currentIndex, queue.count - 1))
                loadCurrentTrack(startPlaying: true)
            } else if let all = library?.tracks, !all.isEmpty {
                play(track: all[0], in: all)
            }
            return
        }
        if isPlaying { pause() } else { resume() }
    }

    func pause() {
        stateLock.lock()
        isPausedFlag = true
        stateLock.unlock()
        isPlaying = false
        stopTimer()
        updateNowPlaying()
    }

    func resume() {
        guard let track = currentTrack else { return }
        stateLock.lock()
        let preparing = buffering
        let eof = reachedEOF
        stateLock.unlock()
        if waitingForRate || isPreparing || preparing {
            isPlaying = true
            startTimerIfNeeded()
            updateNowPlaying()
            return
        }
        #if !AURA_CORE_TEST
        if playbackFailed || !isOutputActive {
            errorMessage = ""
            resolveAndStart(track: track, startSeconds: currentTime, startPlaying: true)
            updateNowPlaying()
            return
        }
        #else
        if playbackFailed {
            errorMessage = ""
            loadCurrentTrack(startPlaying: true)
            return
        }
        #endif
        if eof && ring.availableToRead == 0 {
            isPlaying = true
            seek(to: 0)
            return
        }
        #if !AURA_CORE_TEST
        if !halUsingDirectOutput && !engine.isRunning {
            do {
                try engine.start()
            } catch {
                errorMessage = "오디오 출력을 시작하지 못했습니다: \(error.localizedDescription)"
                return
            }
        }
        #endif
        stateLock.lock()
        isPausedFlag = false
        stateLock.unlock()
        isPlaying = true
        onPlaybackStarted?()
        startTimerIfNeeded()
        updateNowPlaying()
    }

    func nextTrack(userInitiated: Bool = true) {
        guard !queue.isEmpty else { return }
        if !userInitiated && repeatMode == .one {
            seek(to: 0)
            resume()
            return
        }
        let next: Int
        if shuffle && queue.count > 1 {
            guard let candidate = order.next(current: currentIndex, count: queue.count, wrap: userInitiated || repeatMode == .all) else {
                pause()
                return
            }
            next = candidate
        } else if currentIndex + 1 < queue.count {
            next = currentIndex + 1
        } else if repeatMode == .all || userInitiated {
            next = 0
        } else {
            pause()
            return
        }

        // Check album-end sleep timer before advancing automatically
        if !userInitiated, let stopAlbum = sleepStopAtAlbumKey {
            if queue[next].albumKey != stopAlbum {
                pause()
                cancelSleep()
                return
            }
        }

        currentIndex = next
        loadCurrentTrack(startPlaying: true)
    }

    func previousTrack() {
        guard !queue.isEmpty else { return }
        if !shuffle && currentTime > 3.0 {
            seek(to: 0)
            return
        }
        if shuffle, let prior = order.previous(current: currentIndex) {
            currentIndex = prior
        } else if shuffle {
            seek(to: 0)
            return
        } else if currentIndex > 0 {
            currentIndex -= 1
        } else if repeatMode == .all {
            currentIndex = queue.count - 1
        } else {
            seek(to: 0)
            return
        }
        loadCurrentTrack(startPlaying: true)
    }

    func seek(to seconds: Double) {
        guard let track = currentTrack else { return }
        let clamped = max(0, min(duration > 0 ? duration : track.duration, seconds))
        currentTime = clamped
        resolveAndStart(track: track, startSeconds: clamped, startPlaying: isPlaying)
        updateNowPlaying()
    }

    func cycleRepeat() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
    }

    // MARK: - Sleep Timer & A-B Loop

    func setSleepMinutes(_ minutes: Int) {
        sleepStopAtTrackEnd = false
        sleepStopAtAlbumKey = nil
        sleepFadeGain = 1.0
        sleepDeadline = Date().addingTimeInterval(Double(minutes) * 60.0)
        syncDsp()
    }

    func setSleepTrackEnd() {
        invalidateJoin()
        sleepDeadline = nil
        sleepStopAtAlbumKey = nil
        sleepFadeGain = 1.0
        sleepStopAtTrackEnd = true
        syncDsp()
    }

    func setSleepAlbumEnd() {
        invalidateJoin()
        sleepDeadline = nil
        sleepStopAtTrackEnd = false
        sleepFadeGain = 1.0
        sleepStopAtAlbumKey = currentTrack?.albumKey ?? ""
        syncDsp()
    }

    func cancelSleep() {
        sleepDeadline = nil
        sleepStopAtTrackEnd = false
        sleepStopAtAlbumKey = nil
        sleepFadeGain = 1.0
        syncDsp()
    }

    var sleepStatusLabel: String {
        if let deadline = sleepDeadline {
            let left = max(0, deadline.timeIntervalSinceNow)
            let mins = Int(ceil(left / 60.0))
            return "남은 시간 \(mins)분"
        }
        if sleepStopAtTrackEnd { return "현재 곡 끝에 정지" }
        if sleepStopAtAlbumKey != nil { return "현재 앨범 끝에 정지" }
        return "꺼짐"
    }

    func setPointA() {
        invalidateJoin()
        loopA = currentTime
        loopB = nil
    }

    func setPointB() -> Bool {
        guard let a = loopA, currentTime - a >= 0.5 else { return false }
        loopB = currentTime
        return true
    }

    func clearLoop() {
        loopA = nil
        loopB = nil
    }

    // MARK: - Track Resolution (Local / DSD / Google Drive) & Engine Pipeline

    private func loadCurrentTrack(startPlaying: Bool) {
        guard currentIndex >= 0, currentIndex < queue.count else { return }
        if startPlaying { onPlaybackStarted?() }
        let track = queue[currentIndex]
        flushListeningLog()
        clearLoop()
        errorMessage = ""
        currentTrack = track
        duration = track.duration
        currentTime = 0

        updateReplayGain(for: track)
        resolveAndStart(track: track, startSeconds: 0, startPlaying: startPlaying)
        preloadNextDriveTrackIfNeeded()
        updateNowPlaying()
    }

    private func preloadNextDriveTrackIfNeeded() {
        guard currentIndex + 1 < queue.count else { return }
        let next = queue[currentIndex + 1]
        if next.isDrive {
            drive?.preload(track: next)
        }
    }

    private func rebuildEnginePreservingPosition(targetTrack: Track? = nil, position: Double? = nil, resumePlayback: Bool? = nil) {
        let wasPlaying = resumePlayback ?? isPlaying
        let pos = position ?? currentTime
        let track = targetTrack ?? currentTrack
        teardownHalOutput()
        releaseHogIfNeeded()
        activeEngineDeviceID = 0
        teardownAVAudioEngine()
        if let track {
            resolveAndStart(track: track, startSeconds: pos, startPlaying: wasPlaying)
        }
    }

    private func resolveAndStart(track: Track, startSeconds: Double, startPlaying: Bool) {
        pcmMatches = false
        signalInfo = nil
        transition = nil
        playbackFailed = false
        waitingForRate = false
        isPlaying = startPlaying
        isPreparing = true
        stateLock.lock()
        buffering = true
        playbackGeneration += 1
        let gen = playbackGeneration
        reachedEOF = false
        baseTimeSeconds = startSeconds
        isPausedFlag = true
        stateLock.unlock()
        ring.clear(generation: gen)

        if track.isDrive {
            isPreparing = true
            drive?.resolvePlayableURL(for: track) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self, self.isGenerationCurrent(gen) else { return }
                    switch result {
                    case .success(let localURL):
                        self.startPrepared(track: track, playableURL: localURL, dsdConverted: false, generation: gen, startSeconds: startSeconds)
                    case .failure(let err):
                        self.playbackFailed = true
                        self.stateLock.lock()
                        self.buffering = false
                        self.stateLock.unlock()
                        self.isPreparing = false
                        self.errorMessage = "Drive 재생 실패: \(err.localizedDescription)"
                        self.pause()
                    }
                }
            }
            return
        }

        if track.isDsd {
            isPreparing = true
            let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
                .appendingPathComponent("AURA-DSD", isDirectory: true)
            dsdQueue.async { [weak self] in
                do {
                    let wavURL = try DsdDecoder.preparePcmWav(
                        source: track.url,
                        cacheDir: cacheDir,
                        shouldCancel: { [weak self] in self?.isGenerationCurrent(gen) != true }
                    )
                    DispatchQueue.main.async {
                        guard let self, self.isGenerationCurrent(gen) else { return }
                        self.startPrepared(track: track, playableURL: wavURL, dsdConverted: true, generation: gen, startSeconds: startSeconds)
                    }
                } catch is CancellationError {
                    return
                } catch {
                    DispatchQueue.main.async {
                        guard let self, self.isGenerationCurrent(gen) else { return }
                        self.playbackFailed = true
                        self.stateLock.lock()
                        self.buffering = false
                        self.stateLock.unlock()
                        self.isPreparing = false
                        self.errorMessage = "DSD 변환 실패: \(error.localizedDescription)"
                        self.pause()
                    }
                }
            }
            return
        }

        startPrepared(track: track, playableURL: track.url, dsdConverted: false, generation: gen, startSeconds: startSeconds)
    }

    #if AURA_CORE_TEST
    // Exercise the production decoder, timer and generation checks without
    // claiming the user's audio device or taking over media keys.
    var testTimerRunning: Bool { uiTimer != nil }
    var testPaused: Bool { isPausedFlag }
    var testFrames: Int { ring.availableToRead }
    func delayTestDecoder() { decodeQueue.async { Thread.sleep(forTimeInterval: 0.3) } }
    func consumeTestFrames(_ count: Int) {
        var left = [Float](repeating: 0, count: count), right = left
        _ = ring.read(left: &left, right: &right, frames: count)
    }
    #endif

    private func startPrepared(track: Track, playableURL: URL, dsdConverted: Bool, generation gen: Int, startSeconds: Double) {
        #if AURA_CORE_TEST
        startDecoding(url: playableURL, generation: gen, startSeconds: startSeconds)
        #else
        let wantedSourceRate: Int
        if dsdConverted { wantedSourceRate = 176400 }
        else if track.sampleRate > 0 { wantedSourceRate = track.sampleRate }
        else { wantedSourceRate = Int((try? AVAudioFile(forReading: playableURL).processingFormat.sampleRate) ?? 48000) }
        let desiredRate: Int
        if activeConfig.bitPerfect {
            desiredRate = wantedSourceRate
        } else if activeConfig.soxEnabled && activeConfig.soxTargetRate > 0 {
            desiredRate = activeConfig.soxTargetRate
        } else {
            desiredRate = wantedSourceRate
        }

        let (device, _) = resolveSelectedDevice()
        let targetHardwareRate: Int
        if activeConfig.bitPerfect {
            targetHardwareRate = desiredRate
        } else {
            targetHardwareRate = CoreAudioDevices.bestSupportedRate(deviceID: device, desired: desiredRate) ?? desiredRate
        }

        func finish(_ switched: Bool) {
            guard isGenerationCurrent(gen) else { return }
            waitingForRate = false
            ensureEngineReady(for: track, dsdConverted: dsdConverted, rateSwitched: switched)
            guard isOutputActive else {
                playbackFailed = true
                stateLock.lock()
                buffering = false
                stateLock.unlock()
                isPreparing = false
                pause()
                return
            }
            startDecoding(url: playableURL, generation: gen, startSeconds: startSeconds)
        }

        let currentDevRate = CoreAudioDevices.sampleRate(deviceID: device)
        let wantsBitPerfectPcm = activeConfig.bitPerfect && !dsdConverted
        let needsRateSwitch = (activeConfig.autoMatchSampleRate || activeConfig.bitPerfect)
            && targetHardwareRate > 0
            && currentDevRate != targetHardwareRate

        var desiredPhysFormat: AudioStreamBasicDescription? = nil
        var needsPhysicalFormatSwitch = false
        if wantsBitPerfectPcm && targetHardwareRate > 0,
           let streamID = CoreAudioDevices.outputStreamIDs(deviceID: device).first {
            let avail = CoreAudioDevices.availablePhysicalFormats(streamID: streamID)
            desiredPhysFormat = CoreAudioDevices.chooseBestPhysicalFormat(
                available: avail,
                targetRate: targetHardwareRate,
                preferredBits: track.bitDepth
            )
            let currentPhys = CoreAudioDevices.currentPhysicalFormat(deviceID: device)
            if desiredPhysFormat != nil && !CoreAudioDevices.physicalFormatMatches(currentPhys, target: desiredPhysFormat) {
                needsPhysicalFormatSwitch = true
            }
        }

        let needsHogAcquire = activeConfig.exclusiveHogMode && (hoggedDeviceID != device || !CoreAudioDevices.isHoggedBySelf(deviceID: device))
        let needsHogRelease = !activeConfig.exclusiveHogMode && hoggedDeviceID != 0

        guard needsRateSwitch || needsPhysicalFormatSwitch || needsHogAcquire || needsHogRelease else {
            finish(false)
            return
        }

        waitingForRate = true
        lastIntentionalHardwareSwitchAt = ProcessInfo.processInfo.systemUptime

        // Release both Direct HAL and AVAudioEngine before acquiring Hog / switching DAC clock or physical format
        teardownHalOutput()
        teardownAVAudioEngine()

        // Sequence 1: Acquire or release Hog Mode BEFORE switching physical format / sample rate
        var hogChanged = false
        if activeConfig.exclusiveHogMode {
            if hoggedDeviceID != device {
                releaseHogIfNeeded()
                if CoreAudioDevices.setHogMode(deviceID: device, exclusive: true) {
                    hoggedDeviceID = device
                    hogChanged = true
                }
            } else if !CoreAudioDevices.isHoggedBySelf(deviceID: device) {
                if CoreAudioDevices.setHogMode(deviceID: device, exclusive: true) {
                    hoggedDeviceID = device
                    hogChanged = true
                }
            }
        } else if hoggedDeviceID != 0 {
            releaseHogIfNeeded()
            hogChanged = true
        }

        // Sequence 2: Switch DAC physical stream format (bit depth + sample rate) or nominal sample rate
        var formatSwitched = false
        if wantsBitPerfectPcm && (needsPhysicalFormatSwitch || needsRateSwitch) {
            if CoreAudioDevices.setPhysicalFormat(deviceID: device, targetRate: targetHardwareRate, preferredBits: track.bitDepth) {
                formatSwitched = true
            }
        }
        if (needsRateSwitch || (wantsBitPerfectPcm && CoreAudioDevices.sampleRate(deviceID: device) != targetHardwareRate)),
           targetHardwareRate > 0 {
            if CoreAudioDevices.setSampleRate(deviceID: device, rate: targetHardwareRate) {
                formatSwitched = true
            }
        }

        guard formatSwitched || hogChanged else {
            finish(false)
            return
        }

        // Wait up to 800ms for USB DAC / CoreAudio HAL clock & physical format to settle cleanly
        let settleDelay = hogChanged && !formatSwitched ? 0.03 : 0.02
        func poll(_ attempts: Int) {
            guard isGenerationCurrent(gen) else { return }
            let rateOK = !needsRateSwitch || targetHardwareRate <= 0 || CoreAudioDevices.sampleRate(deviceID: device) == targetHardwareRate
            let physOK = !needsPhysicalFormatSwitch || CoreAudioDevices.physicalFormatMatches(
                CoreAudioDevices.currentPhysicalFormat(deviceID: device),
                target: desiredPhysFormat
            )
            if attempts == 0 || (rateOK && physOK) {
                lastIntentionalHardwareSwitchAt = ProcessInfo.processInfo.systemUptime
                finish(true)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { poll(attempts - 1) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + settleDelay) {
            poll(80)
        }
        #endif
    }

    private func ensureEngineReady(for track: Track, dsdConverted: Bool, rateSwitched: Bool) {
        let (selectedDeviceID, usingCustomDevice) = resolveSelectedDevice()

        if activeConfig.exclusiveHogMode {
            if hoggedDeviceID != selectedDeviceID || !CoreAudioDevices.isHoggedBySelf(deviceID: selectedDeviceID) {
                if hoggedDeviceID != selectedDeviceID { releaseHogIfNeeded() }
                if CoreAudioDevices.setHogMode(deviceID: selectedDeviceID, exclusive: true) {
                    hoggedDeviceID = selectedDeviceID
                }
            }
        } else {
            releaseHogIfNeeded()
        }

        let actualDevRate = Double(CoreAudioDevices.sampleRate(deviceID: selectedDeviceID))
        let wantsDirectHal = activeConfig.bitPerfect && !dsdConverted && selectedDeviceID != 0
        let baseRate = actualDevRate > 0 ? actualDevRate : Double(max(44100, track.sampleRate))
        let wantedRingFrames = max(65536, Int(baseRate * Double(activeConfig.crossfadeSeconds + 2)), Int(baseRate * Double(max(50, activeConfig.bufferMs)) / 1000.0 * 10.0))

        var directHalActive = false
        if wantsDirectHal {
            let canReuseHal = halUsingDirectOutput
                && halDeviceID == selectedDeviceID
                && !rateSwitched
                && abs(engineSampleRate - baseRate) <= 1.0
            if canReuseHal {
                directHalActive = true
                syncDsp()
            } else if startDirectHalOutput(deviceID: selectedDeviceID, targetRate: baseRate, wantedRingFrames: wantedRingFrames) {
                directHalActive = true
            }
        } else if halUsingDirectOutput {
            teardownHalOutput()
        }

        if !directHalActive {
            let currentAUDevice = engine.outputNode.audioUnit.map { CoreAudioDevices.audioUnitCurrentDevice($0) } ?? 0
            let deviceChanged = (activeEngineDeviceID != selectedDeviceID) || (selectedDeviceID != 0 && currentAUDevice != 0 && currentAUDevice != selectedDeviceID)
            let needFreshEngine = rateSwitched || deviceChanged || activeEngineDeviceID == 0
            let hwFormatBefore = engine.outputNode.outputFormat(forBus: 0)
            let outRate: Double
            if actualDevRate > 0 && (needFreshEngine || usingCustomDevice) {
                outRate = actualDevRate
            } else if hwFormatBefore.sampleRate > 0 && !rateSwitched && !usingCustomDevice {
                outRate = hwFormatBefore.sampleRate
            } else if actualDevRate > 0 {
                outRate = actualDevRate
            } else if hwFormatBefore.sampleRate > 0 {
                outRate = hwFormatBefore.sampleRate
            } else {
                outRate = 48000
            }

            let avRingFrames = max(65536, Int(outRate * Double(activeConfig.crossfadeSeconds + 2)), Int(outRate * Double(max(50, activeConfig.bufferMs)) / 1000.0 * 10.0))
            let needRebuild = sourceNode == nil || needFreshEngine || abs(outRate - engineSampleRate) > 1.0 || !engine.isRunning

            if needRebuild {
                if needFreshEngine {
                    teardownAVAudioEngine()
                } else {
                    engine.stop()
                    if let existing = sourceNode {
                        engine.detach(existing)
                        sourceNode = nil
                    }
                }

                if selectedDeviceID != 0, let audioUnit = engine.outputNode.audioUnit {
                    let boundID = CoreAudioDevices.audioUnitCurrentDevice(audioUnit)
                    if usingCustomDevice || (boundID != selectedDeviceID) {
                        var devID = selectedDeviceID
                        AudioUnitSetProperty(
                            audioUnit,
                            kAudioOutputUnitProperty_CurrentDevice,
                            kAudioUnitScope_Global,
                            0,
                            &devID,
                            UInt32(MemoryLayout<AudioDeviceID>.size)
                        )
                    }
                }
                activeEngineDeviceID = selectedDeviceID

                // Re-read hardware output format after clean engine reset / device assignment
                let hwFormat = engine.outputNode.outputFormat(forBus: 0)
                let finalRate: Double
                if actualDevRate > 0 && (rateSwitched || hwFormat.sampleRate <= 0 || abs(hwFormat.sampleRate - actualDevRate) > 1.0) {
                    finalRate = actualDevRate
                } else if hwFormat.sampleRate > 0 {
                    finalRate = hwFormat.sampleRate
                } else {
                    finalRate = outRate
                }
                engineSampleRate = finalRate
                ring.resize(capacityFrames: avRingFrames)
                dsp.configureStream(sampleRate: finalRate, channels: 2)
                syncDsp()

                guard let renderFormat = AVAudioFormat(standardFormatWithSampleRate: finalRate, channels: 2) else { return }
                let ringRef = self.ring
                let dspRef = self.dsp
                let lockRef = self.stateLock

                let node = AVAudioSourceNode(format: renderFormat) { [weak self] _, _, frameCount, audioBufferList -> OSStatus in
                    let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
                    guard abl.count >= 2,
                          let ptrL = abl[0].mData?.assumingMemoryBound(to: Float.self),
                          let ptrR = abl[1].mData?.assumingMemoryBound(to: Float.self) else {
                        return noErr
                    }
                    let frames = Int(frameCount)
                    lockRef.lock()
                    let paused = self?.isPausedFlag ?? true
                    lockRef.unlock()
                    if paused {
                        memset(ptrL, 0, frames * MemoryLayout<Float>.size)
                        memset(ptrR, 0, frames * MemoryLayout<Float>.size)
                        return noErr
                    }

                    let read = ringRef.read(left: ptrL, right: ptrR, frames: frames)
                    if read < frames {
                        memset(ptrL.advanced(by: read), 0, (frames - read) * MemoryLayout<Float>.size)
                        memset(ptrR.advanced(by: read), 0, (frames - read) * MemoryLayout<Float>.size)
                    }
                    if read > 0 {
                        dspRef.process(buffers: [ptrL, ptrR], frameCount: read)
                    }
                    return noErr
                }
                sourceNode = node
                engine.attach(node)
                // When bit-perfect falls back to AVAudioEngine and formats match 1:1, bypass mainMixerNode directly to outputNode
                let canBypassMixer = activeConfig.bitPerfect
                    && hwFormat.channelCount == 2
                    && abs(hwFormat.sampleRate - finalRate) <= 1.0
                if canBypassMixer {
                    engine.connect(node, to: engine.outputNode, format: renderFormat)
                } else {
                    engine.connect(node, to: engine.mainMixerNode, format: renderFormat)
                    engine.connect(engine.mainMixerNode, to: engine.outputNode, format: nil)
                    engine.mainMixerNode.outputVolume = 1.0
                }
                engine.prepare()
            }

            if !engine.isRunning {
                do {
                    try engine.start()
                } catch {
                    // Retry once with a clean AVAudioEngine if the previous graph became stale
                    teardownAVAudioEngine()
                    let fallbackRate = max(44100.0, engine.outputNode.outputFormat(forBus: 0).sampleRate)
                    engineSampleRate = fallbackRate
                    dsp.configureStream(sampleRate: fallbackRate, channels: 2)
                    syncDsp()
                    if let renderFormat = AVAudioFormat(standardFormatWithSampleRate: fallbackRate, channels: 2) {
                        let ringRef = self.ring
                        let dspRef = self.dsp
                        let lockRef = self.stateLock
                        let node = AVAudioSourceNode(format: renderFormat) { [weak self] _, _, frameCount, audioBufferList -> OSStatus in
                            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
                            guard abl.count >= 2,
                                  let ptrL = abl[0].mData?.assumingMemoryBound(to: Float.self),
                                  let ptrR = abl[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
                            let frames = Int(frameCount)
                            lockRef.lock()
                            let paused = self?.isPausedFlag ?? true
                            lockRef.unlock()
                            if paused {
                                memset(ptrL, 0, frames * MemoryLayout<Float>.size)
                                memset(ptrR, 0, frames * MemoryLayout<Float>.size)
                                return noErr
                            }
                            let read = ringRef.read(left: ptrL, right: ptrR, frames: frames)
                            if read < frames {
                                memset(ptrL.advanced(by: read), 0, (frames - read) * MemoryLayout<Float>.size)
                                memset(ptrR.advanced(by: read), 0, (frames - read) * MemoryLayout<Float>.size)
                            }
                            if read > 0 {
                                dspRef.process(buffers: [ptrL, ptrR], frameCount: read)
                            }
                            return noErr
                        }
                        sourceNode = node
                        engine.attach(node)
                        engine.connect(node, to: engine.mainMixerNode, format: renderFormat)
                        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: nil)
                        engine.mainMixerNode.outputVolume = 1.0
                        engine.prepare()
                        do {
                            try engine.start()
                        } catch {
                            errorMessage = "오디오 엔진을 시작하지 못했습니다: \(error.localizedDescription)"
                        }
                    }
                }
            }
        }

        let devName = CoreAudioDevices.deviceName(deviceID: selectedDeviceID)
        let inRate = track.sampleRate > 0 ? track.sampleRate : Int(engineSampleRate.rounded())
        let outRateInt = Int(engineSampleRate.rounded())
        let useSox = dsdConverted || (!activeConfig.bitPerfect && activeConfig.soxEnabled && inRate != outRateInt)
        let physDesc = CoreAudioDevices.currentPhysicalFormat(deviceID: selectedDeviceID)
            .map(CoreAudioDevices.describePhysicalFormat) ?? ""
        let hogActive = activeConfig.exclusiveHogMode && (hoggedDeviceID == selectedDeviceID || CoreAudioDevices.isHoggedBySelf(deviceID: selectedDeviceID))

        signalInfo = SignalInfo(
            inputRate: inRate,
            inputBits: track.bitDepth,
            outputRate: outRateInt,
            outputBits: activeConfig.bitPerfect ? track.bitDepth : activeConfig.outputBits,
            channels: max(1, track.channels),
            deviceName: devName,
            bitPerfect: false,
            exclusiveHog: hogActive,
            directHal: directHalActive,
            physicalFormatSummary: physDesc,
            soxUsed: useSox,
            dsdConverted: dsdConverted
        )
    }

    static func matchesPCM(source: Int, engine: Int, hardware: Int, channels: Int, converted: Bool) -> Bool {
        source > 0 && source == engine && source == hardware && channels == 2 && !converted
    }

    private func startDecoding(url: URL, generation gen: Int, startSeconds: Double, continuation: AVAudioFile? = nil) {
        guard playbackGeneration == gen else { return }
        if isPlaying { startTimerIfNeeded() } else { stopTimer() }
        let targetRate = engineSampleRate
        let cfg = activeConfig

        decodeQueue.async { [weak self] in
            guard let self else { return }
            do {
                let file = try continuation ?? AVAudioFile(forReading: url)
                let srcFormat = file.processingFormat
                let totalSeconds = Double(file.length) / max(1.0, srcFormat.sampleRate)
                DispatchQueue.main.async {
                    guard self.playbackGeneration == gen else { return }
                    self.duration = totalSeconds
                    let rate = Int(srcFormat.sampleRate.rounded())
                    let hw = self.activeEngineDeviceID == 0 ? 0 : CoreAudioDevices.sampleRate(deviceID: self.activeEngineDeviceID)
                    if self.signalInfo?.dsdConverted == false { self.signalInfo?.inputRate = rate }
                    if self.activeEngineDeviceID != 0 {
                        if let phys = CoreAudioDevices.currentPhysicalFormat(deviceID: self.activeEngineDeviceID) {
                            self.signalInfo?.physicalFormatSummary = CoreAudioDevices.describePhysicalFormat(phys)
                        }
                        self.signalInfo?.exclusiveHog = self.activeConfig.exclusiveHogMode
                            && CoreAudioDevices.isHoggedBySelf(deviceID: self.activeEngineDeviceID)
                    }
                    self.signalInfo?.directHal = self.halUsingDirectOutput
                    self.pcmMatches = Self.matchesPCM(source: rate, engine: Int(targetRate.rounded()),
                        hardware: hw, channels: Int(srcFormat.channelCount), converted: self.currentTrack?.isDsd != false)
                    self.syncVolumeStatus()
                    if cfg.bitPerfect && !self.pcmMatches {
                        self.errorMessage = "출력 장치가 \(SignalInfo.formatRate(rate))를 지원하지 않아 비트퍼펙트 재생을 보장할 수 없습니다. (현재 장치: \(SignalInfo.formatRate(hw)))"
                    }
                }

                if startSeconds > 0.01 && file.length > 0 {
                    let startFrame = AVAudioFramePosition(max(0, min(Double(file.length - 1), startSeconds * srcFormat.sampleRate)))
                    file.framePosition = startFrame
                }

                let inRate = Int(srcFormat.sampleRate.rounded())
                let outRate = Int(targetRate.rounded())
                let useLibSoxr = !cfg.bitPerfect && cfg.soxEnabled && inRate != outRate
                let sox: SoxResampler64? = useLibSoxr
                    ? SoxResampler64(inRate: inRate, outRate: outRate, channels: 2, quality: cfg.soxQuality, phase: cfg.soxPhase, cutoff: cfg.soxCutoff)
                    : nil

                var didUnpause = false
                func releasePauseIfNeeded() {
                    guard !didUnpause else { return }
                    didUnpause = true
                    DispatchQueue.main.async {
                        guard self.playbackGeneration == gen else { return }
                        self.isPreparing = false
                        self.stateLock.lock()
                        self.buffering = false
                        self.isPausedFlag = !self.isPlaying
                        self.stateLock.unlock()
                        if self.isPlaying { self.startTimerIfNeeded() }
                    }
                }

                func pushStereoPointers(left: UnsafePointer<Float>, right: UnsafePointer<Float>, count: Int) -> Bool {
                    var offset = 0
                    while offset < count {
                        let written = self.ring.write(
                            left: left.advanced(by: offset),
                            right: right.advanced(by: offset),
                            frames: count - offset,
                            generation: gen
                        )
                        if written < 0 { return false }
                        if written > 0 {
                            offset += written
                            releasePauseIfNeeded()
                        } else {
                            if !self.isGenerationCurrent(gen) { return false }
                            Thread.sleep(forTimeInterval: 0.008)
                        }
                    }
                    return true
                }

                func pushStereoArrays(left: [Float], right: [Float], count: Int) -> Bool {
                    left.withUnsafeBufferPointer { lPtr in
                        right.withUnsafeBufferPointer { rPtr in
                            guard let lb = lPtr.baseAddress, let rb = rPtr.baseAddress else { return true }
                            return pushStereoPointers(left: lb, right: rb, count: count)
                        }
                    }
                }

                let srcChunk: AVAudioFrameCount = 8192
                let canReadDirectly = (srcFormat.commonFormat == .pcmFormatFloat32)
                    && !srcFormat.isInterleaved
                    && (srcFormat.channelCount == 1 || srcFormat.channelCount == 2)
                    && (inRate == outRate || sox != nil)

                if canReadDirectly {
                    // Direct zero-converter path: reads Float32 planar frames directly from AVAudioFile (no AVAudioConverter frame drops!)
                    guard let srcBuffer = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: srcChunk) else { return }
                    let isMono = srcFormat.channelCount == 1
                    while true {
                        self.stateLock.lock()
                        let currentGen = self.playbackGeneration
                        self.stateLock.unlock()
                        if currentGen != gen { return }

                        if self.ring.availableToWrite < 16384 {
                            Thread.sleep(forTimeInterval: 0.012)
                            continue
                        }

                        srcBuffer.frameLength = 0
                        var hitEOF = false
                        do {
                            try file.read(into: srcBuffer, frameCount: srcChunk)
                        } catch {
                            hitEOF = true
                        }
                        let n = Int(srcBuffer.frameLength)
                        if n > 0, let data = srcBuffer.floatChannelData {
                            let chL = data[0]
                            let chR = isMono ? data[0] : data[1]
                            if let sox {
                                var interleaved = [Double](repeating: 0, count: n * 2)
                                for i in 0..<n {
                                    interleaved[i * 2] = Double(chL[i])
                                    interleaved[i * 2 + 1] = Double(chR[i])
                                }
                                let res = sox.processInterleaved(interleaved, frames: n)
                                let outFrames = res.count / 2
                                if outFrames > 0 {
                                    var l = [Float](repeating: 0, count: outFrames)
                                    var r = [Float](repeating: 0, count: outFrames)
                                    for i in 0..<outFrames {
                                        l[i] = Float(res[i * 2])
                                        r[i] = Float(res[i * 2 + 1])
                                    }
                                    if !pushStereoArrays(left: l, right: r, count: outFrames) { return }
                                }
                            } else {
                                if !pushStereoPointers(left: chL, right: chR, count: n) { return }
                            }
                        }

                        if hitEOF || n == 0 {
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
                                    _ = pushStereoArrays(left: l, right: r, count: outFrames)
                                }
                            }
                            releasePauseIfNeeded()
                            self.prepareJoin(generation: gen, rate: targetRate)
                            return
                        }
                    }
                } else {
                    // Resampling / channel downmix path using AVAudioConverter (safe single-provide per convert call)
                    guard let stereoSrcFormat = AVAudioFormat(standardFormatWithSampleRate: srcFormat.sampleRate, channels: 2),
                          let dstFormat = AVAudioFormat(standardFormatWithSampleRate: targetRate, channels: 2) else {
                        return
                    }
                    let converterFormat = (sox != nil) ? stereoSrcFormat : dstFormat
                    guard let converter = AVAudioConverter(from: srcFormat, to: converterFormat) else {
                        throw NSError(domain: "AURA", code: 10, userInfo: [NSLocalizedDescriptionKey: "오디오 포맷 변환기를 초기화하지 못했습니다."])
                    }
                    converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue

                    let convRatio = converterFormat.sampleRate / max(1.0, srcFormat.sampleRate)
                    let convCap = AVAudioFrameCount(max(8192, Int(ceil(Double(srcChunk) * convRatio)) + 1024))
                    guard let srcBuffer = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: srcChunk),
                          let convBuffer = AVAudioPCMBuffer(pcmFormat: converterFormat, frameCapacity: convCap) else {
                        return
                    }

                    var fileDone = false
                    while true {
                        self.stateLock.lock()
                        let currentGen = self.playbackGeneration
                        self.stateLock.unlock()
                        if currentGen != gen { return }

                        if self.ring.availableToWrite < 16384 {
                            Thread.sleep(forTimeInterval: 0.012)
                            continue
                        }

                        convBuffer.frameLength = 0
                        var convError: NSError?
                        var providedThisPass = false
                        let inputBlock: AVAudioConverterInputBlock = { _, outStatus in
                            if fileDone {
                                outStatus.pointee = .endOfStream
                                return nil
                            }
                            if providedThisPass {
                                outStatus.pointee = .noDataNow
                                return nil
                            }
                            srcBuffer.frameLength = 0
                            do {
                                try file.read(into: srcBuffer, frameCount: srcChunk)
                                if srcBuffer.frameLength == 0 {
                                    fileDone = true
                                    outStatus.pointee = .endOfStream
                                    return nil
                                }
                                providedThisPass = true
                                outStatus.pointee = .haveData
                                return srcBuffer
                            } catch {
                                fileDone = true
                                outStatus.pointee = .endOfStream
                                return nil
                            }
                        }

                        let status = converter.convert(to: convBuffer, error: &convError, withInputFrom: inputBlock)
                        let n = Int(convBuffer.frameLength)
                        if n > 0, let data = convBuffer.floatChannelData {
                            if let sox {
                                var interleaved = [Double](repeating: 0, count: n * 2)
                                for i in 0..<n {
                                    interleaved[i * 2] = Double(data[0][i])
                                    interleaved[i * 2 + 1] = Double(data[1][i])
                                }
                                let res = sox.processInterleaved(interleaved, frames: n)
                                let outFrames = res.count / 2
                                if outFrames > 0 {
                                    var l = [Float](repeating: 0, count: outFrames)
                                    var r = [Float](repeating: 0, count: outFrames)
                                    for i in 0..<outFrames {
                                        l[i] = Float(res[i * 2])
                                        r[i] = Float(res[i * 2 + 1])
                                    }
                                    if !pushStereoArrays(left: l, right: r, count: outFrames) { return }
                                }
                            } else {
                                if !pushStereoPointers(left: data[0], right: data[1], count: n) { return }
                            }
                        }
                        if status == .endOfStream || status == .error || (fileDone && n == 0) {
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
                                    _ = pushStereoArrays(left: l, right: r, count: outFrames)
                                }
                            }
                            releasePauseIfNeeded()
                            self.prepareJoin(generation: gen, rate: targetRate)
                            return
                        }
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    guard self.isGenerationCurrent(gen) else { return }
                    self.playbackFailed = true
                    self.stateLock.lock()
                    self.buffering = false
                    self.stateLock.unlock()
                    self.isPreparing = false
                    self.errorMessage = "곡을 재생할 수 없습니다: \(error.localizedDescription)"
                    self.pause()
                }
            }
        }
    }

    // Local PCM-compatible tracks can share the running engine. Other
    // formats use the regular resolver so device matching stays intact.
    private func joinCandidate() -> Track? {
        guard !shuffle, repeatMode != .one, loopA == nil, !sleepStopAtTrackEnd,
              currentIndex >= 0, currentIndex + 1 < queue.count,
              currentTrack?.isDsd == false, currentTrack?.isDrive == false else { return nil }
        let next = queue[currentIndex+1]
        guard !next.isDrive, !next.isDsd, sleepStopAtAlbumKey == nil || sleepStopAtAlbumKey == next.albumKey else { return nil }
        return next
    }

    private func markReachedEOF(generation gen: Int) {
        stateLock.lock()
        if playbackGeneration == gen { reachedEOF = true }
        stateLock.unlock()
    }

    private func prepareJoin(generation gen: Int, rate: Double) {
        DispatchQueue.main.async {
            self.ring.releaseRetiredHead()
            guard self.isGenerationCurrent(gen) else { return }
            guard let next = self.joinCandidate() else {
                self.markReachedEOF(generation: gen)
                return
            }
            let bitPerfect = self.activeConfig.bitPerfect
            // In Bit-Perfect mode, skip gapless join if the next track needs a higher DAC physical bit depth
            if bitPerfect, self.activeEngineDeviceID != 0,
               let curPhys = CoreAudioDevices.currentPhysicalFormat(deviceID: self.activeEngineDeviceID),
               next.bitDepth > Int(curPhys.mBitsPerChannel) {
                self.markReachedEOF(generation: gen)
                return
            }
            let fade = bitPerfect ? 0 : Int(rate) * min(8, max(0, self.activeConfig.crossfadeSeconds))
            let cushion = max(Int(rate) * 2, 16384)
            self.decodeQueue.async {
                guard self.isGenerationCurrent(gen) else { return }
                let file = try? AVAudioFile(forReading: next.url)
                var head: AVAudioPCMBuffer?
                if let file, file.processingFormat.sampleRate == rate {
                    let chOK = bitPerfect
                        ? file.processingFormat.channelCount == 2
                        : (1...2).contains(file.processingFormat.channelCount)
                    if chOK,
                       let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(fade + cushion)),
                       (try? file.read(into: b)) != nil, b.frameLength > 0 {
                        head = b
                    }
                }
                func attach(retriesLeft: Int) {
                    DispatchQueue.main.async { [head] in
                        self.ring.releaseRetiredHead()
                        guard self.isGenerationCurrent(gen) else { return }
                        guard self.joinCandidate()?.path == next.path, let file, let head else {
                            self.markReachedEOF(generation: gen)
                            return
                        }
                        if self.ring.hasActiveHead && retriesLeft > 0 {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                                attach(retriesLeft: retriesLeft - 1)
                            }
                            return
                        }
                        let effectiveFade = min(fade, max(0, Int(head.frameLength) - min(Int(rate) / 2, Int(head.frameLength) / 2)))
                        guard let splice = self.ring.join(head, fade: effectiveFade, generation: gen) else {
                            self.markReachedEOF(generation: gen)
                            return
                        }
                        self.transition = (file, splice.boundary, splice.overlap)
                    }
                }
                attach(retriesLeft: 40)
            }
        }
    }

    // MARK: - Periodic UI Tick (only active while playing; zero idle CPU/GPU cost)

    private func startTimerIfNeeded() {
        guard uiTimer == nil else { return }
        lastTickTime = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        uiTimer = timer
    }

    private func stopTimer() {
        uiTimer?.invalidate()
        uiTimer = nil
        if meter.peakDb != -96.0 { meter.peakDb = -96.0 }
        if meter.isClipping { meter.isClipping = false }
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        let dt = max(0, min(0.5, now - lastTickTime))
        lastTickTime = now

        let newPeak = dsp.peakDb
        let newClip = dsp.isClippingRecently
        let newCount = dsp.clipCount
        if abs(meter.peakDb - newPeak) >= 0.4 { meter.peakDb = newPeak }
        if meter.isClipping != newClip { meter.isClipping = newClip }
        if meter.clipCount != newCount { meter.clipCount = newCount }

        ring.releaseRetiredHead()

        let frames = ring.currentFramesRead
        stateLock.lock()
        let base = baseTimeSeconds
        let eof = reachedEOF
        let paused = isPausedFlag
        stateLock.unlock()

        if !paused {
            let pos = base + Double(frames) / max(1.0, engineSampleRate)
            let clamped = duration > 0 ? min(duration, pos) : pos
            if abs(clock.currentTime - clamped) >= 0.04 {
                clock.currentTime = clamped
            }
            listeningAccumulator += dt
            if listeningAccumulator >= 15.0 {
                flushListeningLog()
            }

            if let a = loopA, let b = loopB, b > a, clock.currentTime >= b {
                seek(to: a)
                return
            }

            if let deadline = sleepDeadline {
                let left = deadline.timeIntervalSinceNow
                if left <= 0 {
                    pause()
                    cancelSleep()
                    return
                } else if left <= 5.0 && activeConfig.sleepFadeOut && !activeConfig.bitPerfect {
                    sleepFadeGain = max(0.0, min(1.0, left / 5.0))
                    syncDsp()
                }
            }

            if let join = transition, frames >= join.boundary {
                errorMessage = ""
                transition = nil
                flushListeningLog()
                currentIndex += 1
                let track = queue[currentIndex]
                currentTrack = track
                duration = track.duration
                let adjustedFrames = ring.adjustFramesRead(delta: Int64(join.overlap) - join.boundary)
                stateLock.lock()
                baseTimeSeconds = 0
                let gen = playbackGeneration
                stateLock.unlock()
                let position = Double(adjustedFrames) / max(1.0, engineSampleRate)
                currentTime = position
                signalInfo?.inputRate = Int(engineSampleRate)
                if activeConfig.bitPerfect { signalInfo?.outputBits = track.bitDepth }
                signalInfo?.inputBits = track.bitDepth
                signalInfo?.channels = track.channels
                signalInfo?.soxUsed = false
                updateReplayGain(for: track)
                startDecoding(url: track.url, generation: gen, startSeconds: 0, continuation: join.file)
                updateNowPlaying()
                preloadNextDriveTrackIfNeeded()
                return
            }
            if eof && ring.availableToRead == 0 {
                flushListeningLog()
                if sleepStopAtTrackEnd {
                    pause()
                    cancelSleep()
                } else {
                    nextTrack(userInitiated: false)
                }
            }
        } else if !isPlaying {
            stopTimer()
        }
    }

    func flushListeningLog() {
        guard listeningAccumulator >= 3.0, let track = currentTrack else {
            listeningAccumulator = 0
            return
        }
        let secs = listeningAccumulator
        listeningAccumulator = 0
        library?.recordListening(track: track, seconds: secs)
    }

    // MARK: - macOS Now Playing & Media Keys

    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in DispatchQueue.main.async { [weak self] in self?.resume() }; return .success }
        center.pauseCommand.addTarget { [weak self] _ in DispatchQueue.main.async { [weak self] in self?.pause() }; return .success }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in DispatchQueue.main.async { [weak self] in self?.togglePlayPause() }; return .success }
        center.nextTrackCommand.addTarget { [weak self] _ in DispatchQueue.main.async { [weak self] in self?.nextTrack(userInitiated: true) }; return .success }
        center.previousTrackCommand.addTarget { [weak self] _ in DispatchQueue.main.async { [weak self] in self?.previousTrack() }; return .success }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            if let e = event as? MPChangePlaybackPositionCommandEvent {
                let time = e.positionTime
                DispatchQueue.main.async { [weak self] in self?.seek(to: time) }
                return .success
            }
            return .commandFailed
        }
    }

    private func updateNowPlaying() {
        #if !AURA_CORE_TEST
        guard let track = currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        if let img = library?.artwork(for: track) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
        #endif
    }
}
