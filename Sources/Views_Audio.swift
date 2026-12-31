import SwiftUI
import AppKit

// MARK: - Equalizer View (7-Band Graphic / Parametric 1..20 + AutoEQ + APO + Clip Meter)

struct EqualizerView: View {
    @EnvironmentObject var library: LibraryManager
    @EnvironmentObject var player: AudioPlayer
    @Environment(\.colorScheme) var scheme

    @State private var selectedBand: Int = 0
    @State private var showAutoEqSheet = false
    @State private var showApoSheet = false
    @State private var statusToast: String = ""

    private var currentSampleRate: Double {
        Double(player.signalInfo?.outputRate ?? 48000)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("이퀄라이저")
                        .auraFont(.largeTitle, weight: .bold)
                    Spacer()
                    Toggle("EQ 사용", isOn: $library.config.eqEnabled)
                        .toggleStyle(.switch)
                        .disabled(library.config.bitPerfect)
                }

                if library.config.bitPerfect {
                    HStack {
                        Image(systemName: "waveform.path.ecg")
                            .foregroundColor(AuraPalette.mint(scheme))
                        Text("비트퍼펙트 우회 모드에서는 이퀄라이저와 음향 효과를 적용하지 않습니다.")
                            .foregroundColor(.secondary)
                        Spacer()
                        Button("비트퍼펙트 끄기") {
                            library.config.bitPerfect = false
                        }
                    }
                    .padding(14)
                    .auraContentCard(cornerRadius: 18)
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            eqModePicker
                            Spacer(minLength: 12)
                            eqActionButtons
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            eqModePicker
                            eqActionButtons
                        }
                    }

                    // Frequency Response Graph Card
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("주파수 응답")
                                .auraFont(.headline)
                            Spacer()
                            Text("20 Hz — 20 kHz · 실선 전체 / 점선 선택 밴드")
                                .auraFont(.caption)
                                .foregroundColor(.secondary)
                        }
                        EqResponseGraph(
                            config: library.config,
                            sampleRate: currentSampleRate,
                            selectedIndex: selectedBand
                        )
                    }
                    .padding(14)
                    .auraContentCard(cornerRadius: 18)

                    // Band Editor
                    if library.config.eqMode == .graphic {
                        graphicEditor
                    } else {
                        parametricEditor
                    }

                    // Headroom, Preamp & Real-Time Clip Meter Card
                    headroomCard
                }

                if !statusToast.isEmpty {
                    Text(statusToast)
                        .auraFont(.caption)
                        .foregroundColor(AuraPalette.accent(scheme))
                }
            }
            .padding(24)
        }
        .auraSoftScrollEdges()
        .sheet(isPresented: $showAutoEqSheet) {
            AutoEqSearchSheet { msg in statusToast = msg }
        }
        .sheet(isPresented: $showApoSheet) {
            ApoPresetSheet { msg in statusToast = msg }
        }
    }

    private var eqModePicker: some View {
        Picker("EQ 모드", selection: $library.config.eqMode) {
            Text("7밴드 그래픽").tag(EqMode.graphic)
            Text("파라메트릭").tag(EqMode.parametric)
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 240)
    }

    private var eqActionButtons: some View {
        AuraGlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    showAutoEqSheet = true
                } label: {
                    Label("AutoEQ 검색", systemImage: "headphones")
                }
                .auraGlassButton()

                Button {
                    showApoSheet = true
                } label: {
                    Label("APO 입출력", systemImage: "doc.text")
                }
                .auraGlassButton()

                Button("평탄하게") {
                    flattenEq()
                }
                .auraGlassButton()
            }
        }
    }

    private var graphicEditor: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("7밴드 그래픽 EQ (-12 dB ~ +12 dB)")
                    .auraFont(.headline)
                Spacer()
                Text("더블 클릭으로 0 dB 초기화")
                    .auraFont(.caption2)
                    .foregroundColor(.secondary)
            }
            HStack(spacing: 6) {
                VStack {
                    Text("+12").auraFont(.caption2, monospacedDigit: true).foregroundColor(.secondary)
                    Spacer()
                    Text("0 dB").auraFont(.caption2, monospacedDigit: true).foregroundColor(.secondary)
                    Spacer()
                    Text("-12").auraFont(.caption2, monospacedDigit: true).foregroundColor(.secondary)
                }
                .frame(width: 28, height: 148)
                .padding(.top, 22)
                .padding(.bottom, 18)

                ForEach(0..<EqBand.graphicFrequencies.count, id: \.self) { idx in
                    let freq = EqBand.graphicFrequencies[idx]
                    let gainBinding = Binding<Double>(
                        get: { idx < library.config.graphicGains.count ? library.config.graphicGains[idx] : 0 },
                        set: { newVal in
                            if library.config.graphicGains.count < EqBand.graphicFrequencies.count {
                                library.config.graphicGains = EqBand.defaultGraphicGains()
                            }
                            library.config.graphicGains[idx] = newVal
                            selectedBand = idx
                        }
                    )
                    VStack(spacing: 8) {
                        Text(String(format: "%+.1f", gainBinding.wrappedValue))
                            .auraFont(.caption, monospacedDigit: true)
                            .foregroundColor(selectedBand == idx ? AuraPalette.accent(scheme) : .primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(height: 16)

                        VerticalEqFader(
                            value: gainBinding,
                            range: -12...12,
                            step: 0.5,
                            isSelected: selectedBand == idx,
                            onSelect: { selectedBand = idx }
                        )
                        .frame(height: 148)

                        Text(freq < 1000 ? "\(Int(freq)) Hz" : String(format: "%.1fk", freq / 1000))
                            .auraFont(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .frame(minWidth: 36, maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(selectedBand == idx ? AuraPalette.accent(scheme).opacity(0.10) : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
        }
        .padding(16)
        .auraContentCard(cornerRadius: 18)
    }

    private var parametricEditor: some View {
        let bands = library.config.parametricBands
        let safeIndex = min(max(0, selectedBand), max(0, bands.count - 1))
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("파라메트릭 밴드 (\(bands.count)/20)")
                    .auraFont(.headline)
                Spacer()
                Button {
                    if library.config.parametricBands.count < 20 {
                        library.config.parametricBands.append(EqBand(frequency: 1000, gain: 0, q: 1.0, type: .peak))
                        selectedBand = library.config.parametricBands.count - 1
                    }
                } label: {
                    Label("밴드 추가", systemImage: "plus")
                }
                .disabled(bands.count >= 20)

                Button {
                    if library.config.parametricBands.count > 1 && safeIndex < library.config.parametricBands.count {
                        library.config.parametricBands.remove(at: safeIndex)
                        selectedBand = min(safeIndex, library.config.parametricBands.count - 1)
                    }
                } label: {
                    Label("선택 삭제", systemImage: "minus")
                }
                .disabled(bands.count <= 1)
            }

            // Band chips
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(bands.enumerated()), id: \.element.id) { idx, b in
                        Button {
                            selectedBand = idx
                        } label: {
                            VStack(spacing: 2) {
                                Text("밴드 \(idx + 1)")
                                    .auraFont(.caption2, weight: .bold)
                                Text(String(format: "%.0fHz %+.1f", b.frequency, b.gain))
                                    .auraFont(.caption2, monospacedDigit: true)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(safeIndex == idx ? AuraPalette.accent(scheme).opacity(0.22) : Color.secondary.opacity(0.1))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if safeIndex < library.config.parametricBands.count {
                let bandBinding = $library.config.parametricBands[safeIndex]
                HStack(spacing: 16) {
                    Picker("필터 종류", selection: bandBinding.type) {
                        ForEach(EqBandType.allCases, id: \.self) { t in
                            Text(t.displayName).tag(t)
                        }
                    }
                    .frame(maxWidth: 220)

                    Spacer()
                    Text(String(format: "%.0f Hz · %+.1f dB · Q %.2f", bandBinding.frequency.wrappedValue, bandBinding.gain.wrappedValue, bandBinding.q.wrappedValue))
                        .auraFont(.caption, monospacedDigit: true)
                        .foregroundColor(.secondary)
                }

                VStack(spacing: 10) {
                    let logFreq = Binding<Double>(
                        get: { log(max(20, min(20000, bandBinding.frequency.wrappedValue))) },
                        set: { bandBinding.frequency.wrappedValue = exp($0) }
                    )
                    HStack {
                        Text("주파수").frame(width: 70, alignment: .leading)
                        Slider(value: logFreq, in: log(20)...log(20000))
                        Text(String(format: "%.0f Hz", bandBinding.frequency.wrappedValue))
                            .auraFont(.body, monospacedDigit: true)
                            .frame(width: 78, alignment: .trailing)
                    }
                    HStack {
                        Text("게인").frame(width: 70, alignment: .leading)
                        Slider(value: bandBinding.gain, in: -15...15, step: 0.1)
                        Text(String(format: "%+.1f dB", bandBinding.gain.wrappedValue))
                            .auraFont(.body, monospacedDigit: true)
                            .frame(width: 78, alignment: .trailing)
                    }
                    HStack {
                        Text("Q 값").frame(width: 70, alignment: .leading)
                        Slider(value: bandBinding.q, in: 0.2...10.0, step: 0.05)
                        Text(String(format: "%.2f", bandBinding.q.wrappedValue))
                            .auraFont(.body, monospacedDigit: true)
                            .frame(width: 78, alignment: .trailing)
                    }
                }
            }
        }
        .padding(16)
        .auraContentCard(cornerRadius: 18)
    }

    private var headroomCard: some View {
        let eqOn = library.config.eqEnabled
        let applied = EqHeadroom.appliedPreamp(config: library.config, sampleRate: currentSampleRate)
        let autoDelta = EqHeadroom.compensationDb(config: library.config, sampleRate: currentSampleRate)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Toggle("자동 프리앰프 헤드룸 보정 (최대 증폭 + 1 dB 여유)", isOn: $library.config.autoEqPreamp)
                    .lineLimit(2)
                    .disabled(!eqOn)
                Spacer(minLength: 8)
                Text(eqOn ? String(format: "적용 %+.1f dB", applied) : "꺼짐 (0.0 dB)")
                    .auraFont(.title3, weight: .bold, monospacedDigit: true)
                    .foregroundColor(eqOn ? AuraPalette.accent(scheme) : .secondary)
                    .fixedSize()
            }
            Text(eqOn
                 ? String(format: "수동 %+.1f dB · 자동 보정 %+.1f dB", library.config.preampDb, autoDelta)
                 : String(format: "EQ가 꺼져 있어 프리앰프가 적용되지 않습니다. (저장된 수동 설정 %+.1f dB)", library.config.preampDb))
                .auraFont(.caption)
                .foregroundColor(.secondary)

            HStack {
                Text("수동 프리앰프").frame(width: 100, alignment: .leading)
                Slider(value: $library.config.preampDb, in: -24...6, step: 0.5)
                Text(String(format: "%+.1f dB", library.config.preampDb))
                    .auraFont(.body, monospacedDigit: true)
                    .frame(width: 70, alignment: .trailing)
            }
            .disabled(!eqOn)
            .opacity(eqOn ? 1.0 : 0.45)

            Divider()

            RealtimePeakMeterRow(meter: player.meter, limiterEnabled: library.config.limiter)
        }
        .padding(16)
        .auraContentCard(cornerRadius: 18)
    }

    private func flattenEq() {
        if library.config.eqMode == .graphic {
            library.config.graphicGains = EqBand.defaultGraphicGains()
        } else {
            for i in library.config.parametricBands.indices {
                library.config.parametricBands[i].gain = 0
            }
        }
        statusToast = "현재 EQ 게인을 0 dB로 초기화했습니다."
    }
}

private struct VerticalEqFader: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let isSelected: Bool
    let onSelect: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geo in
            let h = max(24, geo.size.height)
            let w = geo.size.width
            let thumbR: CGFloat = 9
            let usableH = max(1, h - thumbR * 2)
            let span = max(0.001, range.upperBound - range.lowerBound)
            let norm = max(0.0, min(1.0, (value - range.lowerBound) / span))
            let zeroNorm = max(0.0, min(1.0, (0.0 - range.lowerBound) / span))
            let thumbY = thumbR + usableH * CGFloat(1.0 - norm)
            let zeroY = thumbR + usableH * CGFloat(1.0 - zeroNorm)
            let fillTop = min(thumbY, zeroY)
            let fillHeight = abs(thumbY - zeroY)

            ZStack {
                // Full vertical track
                Capsule()
                    .fill((scheme == .dark ? Color.white : Color.black).opacity(scheme == .dark ? 0.14 : 0.18))
                    .frame(width: 5, height: usableH)

                // Center 0 dB tick mark
                Capsule()
                    .fill((scheme == .dark ? Color.white : Color.black).opacity(scheme == .dark ? 0.32 : 0.38))
                    .frame(width: 14, height: 1.5)
                    .position(x: w * 0.5, y: zeroY)

                // Active gain fill from 0 dB centerline to thumb
                if fillHeight > 0.5 {
                    Capsule()
                        .fill(value >= 0 ? AuraPalette.accent(scheme) : AuraPalette.mint(scheme))
                        .frame(width: 5, height: fillHeight)
                        .position(x: w * 0.5, y: fillTop + fillHeight * 0.5)
                }

                // Draggable thumb knob
                Circle()
                    .fill(scheme == .dark ? Color.white : Color.white)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isSelected ? AuraPalette.accent(scheme) : Color.black.opacity(0.22),
                                lineWidth: isSelected ? 2.2 : 1.0
                            )
                    )
                    .shadow(color: .black.opacity(0.32), radius: 3, y: 1.5)
                    .frame(width: thumbR * 2, height: thumbR * 2)
                    .position(x: w * 0.5, y: thumbY)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { drag in
                        onSelect()
                        let clampedY = max(thumbR, min(h - thumbR, drag.location.y))
                        let frac = 1.0 - Double((clampedY - thumbR) / usableH)
                        let raw = range.lowerBound + frac * span
                        let snapped = (raw / step).rounded() * step
                        let finalVal = max(range.lowerBound, min(range.upperBound, snapped))
                        if abs(finalVal - value) >= 0.001 {
                            value = finalVal
                        }
                    }
            )
            .simultaneousGesture(
                TapGesture(count: 2).onEnded {
                    onSelect()
                    value = 0.0
                }
            )
        }
        .frame(minWidth: 28, maxWidth: 38)
    }
}

private struct RealtimePeakMeterRow: View {
    @ObservedObject var meter: PlaybackMeter
    let limiterEnabled: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(meter.isClipping ? AuraPalette.danger(scheme) : (meter.peakDb <= -90 ? Color.secondary : AuraPalette.mint(scheme)))
                .frame(width: 9, height: 9)
            if meter.isClipping {
                Text(String(format: "%@ · 피크 %.1f dBFS · 프리앰프를 낮추거나 자동 보정을 켜 주세요.", limiterEnabled ? "소프트 리미터 작동" : "클리핑 감지", meter.peakDb))
                    .auraFont(.caption)
                    .foregroundColor(AuraPalette.danger(scheme))
            } else if meter.peakDb <= -90 {
                Text("실시간 출력 레벨 · 대기 중")
                    .auraFont(.caption)
                    .foregroundColor(.secondary)
            } else {
                Text(String(format: "실시간 출력 피크 %.1f dBFS · 여유 양호", meter.peakDb))
                    .auraFont(.caption, monospacedDigit: true)
                    .foregroundColor(AuraPalette.mint(scheme))
            }
        }
    }
}

// MARK: - AutoEQ Online Search Sheet

struct AutoEqSearchSheet: View {
    @EnvironmentObject var library: LibraryManager
    @Environment(\.dismiss) var dismiss
    @Environment(\.colorScheme) private var scheme
    let onApplied: (String) -> Void

    @State private var query = ""
    @State private var catalog: [AutoEqProfile] = []
    @State private var isLoading = false
    @State private var errorText = ""

    private var filtered: [AutoEqProfile] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if term.isEmpty { return Array(catalog.prefix(50)) }
        return Array(catalog.filter { $0.name.lowercased().contains(term) }.prefix(80))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("AutoEQ 헤드폰 모델 검색")
                    .auraFont(.title2, weight: .bold)
                Spacer()
                Button("닫기") { dismiss() }
            }
            Text("Jaakko Pasanen의 AutoEq 추천 목록을 GitHub에서 불러옵니다. 검색은 기기에서 수행합니다.")
                .auraFont(.caption)
                .foregroundColor(.secondary)

            HStack {
                TextField("제조사 또는 모델명 (예: HD 600, AirPods Max, WH-1000XM5)", text: $query)
                    .textFieldStyle(.roundedBorder)
                Button("목록 새로고침") { loadCatalog() }
            }

            if isLoading {
                ProgressView("AutoEQ 데이터를 불러오고 있습니다…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !errorText.isEmpty {
                Text(errorText).foregroundColor(AuraPalette.danger(scheme))
                Spacer()
            } else {
                List(filtered) { item in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(item.name).auraFont(.body, weight: .medium)
                            Text(item.sourceLabel).auraFont(.caption).foregroundColor(.secondary)
                        }
                        Spacer()
                        Button("적용") { applyProfile(item) }
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 560, height: 480)
        .onAppear {
            if catalog.isEmpty { loadCatalog() }
        }
    }

    private func loadCatalog() {
        isLoading = true
        errorText = ""
        guard let url = URL(string: AutoEqCodec.rootURL + "README.md") else { return }
        URLSession.shared.dataTask(with: url) { data, response, err in
            DispatchQueue.main.async {
                isLoading = false
                if let err {
                    errorText = "목록을 불러오지 못했습니다: \(err.localizedDescription)"
                    return
                }
                guard let data, let text = String(data: data, encoding: .utf8) else {
                    errorText = "목록 형식을 읽을 수 없습니다."
                    return
                }
                catalog = AutoEqCodec.parseIndex(text)
                if catalog.isEmpty { errorText = "검색할 수 있는 모델이 없습니다." }
            }
        }.resume()
    }

    private func applyProfile(_ item: AutoEqProfile) {
        isLoading = true
        errorText = ""
        guard let url = URL(string: AutoEqCodec.rootURL + item.path) else { return }
        URLSession.shared.dataTask(with: url) { data, _, err in
            DispatchQueue.main.async {
                isLoading = false
                if let err {
                    errorText = "필터를 불러오지 못했습니다: \(err.localizedDescription)"
                    return
                }
                guard let data, let text = String(data: data, encoding: .utf8) else {
                    errorText = "필터 파일을 읽을 수 없습니다."
                    return
                }
                do {
                    let preset = try AutoEqCodec.parseApo(text)
                    library.config.eqMode = .parametric
                    library.config.eqEnabled = true
                    library.config.parametricBands = preset.bands
                    library.config.preampDb = preset.preampDb
                    library.config.autoEqPreamp = false
                    onApplied("\(item.name) AutoEQ 프리셋(\(preset.bands.count)밴드)을 적용했습니다.")
                    dismiss()
                } catch {
                    errorText = error.localizedDescription
                }
            }
        }.resume()
    }
}

// MARK: - EqualizerAPO Import / Export Sheet

struct ApoPresetSheet: View {
    @EnvironmentObject var library: LibraryManager
    @Environment(\.dismiss) var dismiss
    @Environment(\.colorScheme) private var scheme
    let onApplied: (String) -> Void

    @State private var text: String = ""
    @State private var message: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("EqualizerAPO 프리셋 가져오기 · 내보내기")
                    .auraFont(.title3, weight: .bold)
                Spacer()
                Button("닫기") { dismiss() }
            }
            Text("현재 파라메트릭 EQ를 복사하거나, 외부 EqualizerAPO 텍스트를 붙여 넣어 적용할 수 있습니다.")
                .auraFont(.caption)
                .foregroundColor(.secondary)

            TextEditor(text: $text)
                .auraFont(.body, design: .monospaced)
                .frame(minHeight: 220)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))

            if !message.isEmpty {
                Text(message).auraFont(.caption).foregroundColor(AuraPalette.danger(scheme))
            }

            HStack {
                Button("현재 EQ 불러오기") {
                    text = AutoEqCodec.formatApo(library.config)
                }
                Button("클립보드 복사") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    onApplied("EqualizerAPO 텍스트를 클립보드에 복사했습니다.")
                    dismiss()
                }
                Spacer()
                Button("텍스트 적용") {
                    do {
                        let preset = try AutoEqCodec.parseApo(text)
                        library.config.eqMode = .parametric
                        library.config.eqEnabled = true
                        library.config.parametricBands = preset.bands
                        library.config.preampDb = preset.preampDb
                        library.config.autoEqPreamp = false
                        onApplied("EqualizerAPO \(preset.bands.count)개 필터를 적용했습니다.")
                        dismiss()
                    } catch {
                        message = error.localizedDescription
                    }
                }
                .auraGlassProminentButton()
            }
        }
        .padding(20)
        .frame(width: 540, height: 400)
        .onAppear {
            text = AutoEqCodec.formatApo(library.config)
        }
    }
}

// MARK: - Sound Effects View (ReplayGain, Dynamic Bass, Crossfeed, Balance, Limiter, Dither, Crossfade)

struct SoundEffectsView: View {
    @EnvironmentObject var library: LibraryManager
    @EnvironmentObject var player: AudioPlayer
    @Environment(\.colorScheme) var scheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("음향 효과")
                    .auraFont(.largeTitle, weight: .bold)

                if library.config.bitPerfect {
                    Text("비트퍼펙트 우회 모드에서는 아래 음향 효과를 모두 우회합니다.")
                        .foregroundColor(.secondary)
                        .padding(14)
                        .background(AuraPalette.surface(scheme))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }

                // ReplayGain
                card("ReplayGain 음량 맞춤") {
                    Picker("모드", selection: $library.config.replayGainMode) {
                        ForEach(ReplayGainMode.allCases, id: \.self) { m in
                            Text(m.displayName).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text("현재 상태: \(player.activeReplayGainStatus) · 곡 또는 앨범 메뉴에서 BS.1770 자체 분석을 실행할 수 있습니다.")
                        .auraFont(.caption)
                        .foregroundColor(.secondary)
                }

                // Dynamic Bass
                card("다이내믹 베이스") {
                    sliderRow("저음 강화", value: $library.config.dynamicBass, range: 0...100, unit: "%")
                    sliderRow("중심 주파수", value: $library.config.bassFrequency, range: 40...160, unit: " Hz")
                    Text("저역을 보강하면서 큰 소리의 피크를 자동으로 완화합니다.")
                        .auraFont(.caption)
                        .foregroundColor(.secondary)
                }

                // Spatial & Balance
                card("헤드폰 공간감 및 밸런스") {
                    sliderRow("크로스피드", value: $library.config.crossfeed, range: 0...50, unit: "%")
                    sliderRow("좌우 밸런스", value: $library.config.balance, range: -100...100, unit: "")
                }

                // Protection, Dither & Crossfade
                card("보호 · 디더링 · 곡 전환") {
                    Toggle("소프트 리미터 (0.95 이상 피크 부드럽게 제한)", isOn: $library.config.limiter)
                    sliderRow("앱 볼륨 상한", value: $library.config.volumeCeiling, range: 10...100, unit: "%")
                    Picker("출력 디더링 (24-bit 양자화 기준)", selection: $library.config.dither) {
                        ForEach(DitherMode.allCases, id: \.self) { m in
                            Text(m.displayName).tag(m)
                        }
                    }
                    Picker("곡 전환 (크로스페이드)", selection: $library.config.crossfadeSeconds) {
                        Text("갭리스").tag(0)
                        ForEach(1...8, id: \.self) { sec in
                            Text("\(sec)초 페이드").tag(sec)
                        }
                    }
                    Text("순서대로 재생할 때 출력 주파수와 일치하는 다음 로컬 음원에 적용됩니다. DSD와 Drive는 일반 전환을 사용합니다.").auraFont(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(24)
            .disabled(library.config.bitPerfect)
            .opacity(library.config.bitPerfect ? 0.55 : 1.0)
        }
        .auraSoftScrollEdges()
    }

    private func card<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).auraFont(.headline)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .auraContentCard(cornerRadius: 18)
    }

    private func sliderRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, unit: String) -> some View {
        HStack {
            Text(title).frame(width: 110, alignment: .leading)
            Slider(value: value, in: range)
            Text(String(format: "%.0f%@", value.wrappedValue, unit))
                .auraFont(.body, monospacedDigit: true)
                .frame(width: 68, alignment: .trailing)
        }
    }
}

// MARK: - SoX (libsoxr) Resampler & Bit Depth View

struct SoxResamplerView: View {
    @EnvironmentObject var library: LibraryManager
    @Environment(\.colorScheme) var scheme

    private let rates = [0, 44100, 48000, 88200, 96000, 176400, 192000, 352800, 384000]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("SoX Resampler (libsoxr 64-bit)")
                    .auraFont(.largeTitle, weight: .bold)

                if library.config.bitPerfect {
                    HStack {
                        Text("비트퍼펙트 모드에서는 SoX 리샘플링과 비트 변환을 우회합니다.")
                            .foregroundColor(.secondary)
                        Spacer()
                        Button("비트퍼펙트 끄기") { library.config.bitPerfect = false }
                    }
                    .padding(16)
                    .background(AuraPalette.surface(scheme))
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                } else {
                    VStack(alignment: .leading, spacing: 14) {
                        Toggle("SoX 64-bit 리샘플링 사용", isOn: $library.config.soxEnabled)

                        Picker("목표 출력 샘플레이트", selection: $library.config.soxTargetRate) {
                            Text("원본 / 장치 자동").tag(0)
                            ForEach(rates.dropFirst(), id: \.self) { hz in
                                Text(SignalInfo.formatRate(hz)).tag(hz)
                            }
                        }

                        Picker("품질 (SoX Quality)", selection: $library.config.soxQuality) {
                            ForEach(SoxQuality.allCases, id: \.self) { q in
                                Text(q.displayName).tag(q)
                            }
                        }
                        .pickerStyle(.segmented)

                        HStack {
                            Text("위상 응답 (0 최소 · 50 선형 · 100 최대)")
                            Spacer()
                            Text(String(format: "%.0f", library.config.soxPhase))
                                .auraFont(.body, monospacedDigit: true)
                        }
                        Slider(value: $library.config.soxPhase, in: 0...100, step: 1)

                        HStack {
                            Text("컷오프 (Nyquist 대비 %)")
                            Spacer()
                            Text(String(format: "%.0f%%", library.config.soxCutoff))
                                .auraFont(.body, monospacedDigit: true)
                        }
                        Slider(value: $library.config.soxCutoff, in: 80...99, step: 1)
                    }
                    .padding(16)
                    .auraContentCard(cornerRadius: 18)

                    VStack(alignment: .leading, spacing: 14) {
                        Text("출력 비트 깊이 · 디더링")
                            .auraFont(.headline)

                        Picker("출력 Bit Depth", selection: $library.config.outputBits) {
                            Text("원본 자동 (32-bit float)").tag(0)
                            Text("16 bit 정수 양자화").tag(16)
                            Text("24 bit 정수 양자화").tag(24)
                            Text("32 bit 정수 양자화").tag(32)
                        }

                        Picker("출력 디더링", selection: $library.config.dither) {
                            ForEach(DitherMode.allCases, id: \.self) { m in
                                Text(m.displayName).tag(m)
                            }
                        }

                        Text("실제 libsoxr 64-bit 엔진을 사용해 리샘플링합니다. 목표 샘플레이트가 DAC의 지원 범위 내이고 '샘플레이트 자동 맞춤'이 켜져 있으면 CoreAudio 장치의 샘플레이트도 함께 전환합니다.")
                            .auraFont(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(16)
                    .auraContentCard(cornerRadius: 18)
                }
            }
            .padding(24)
        }
        .auraSoftScrollEdges()
    }
}

// MARK: - Output Device & Settings Views

struct AudioOutputView: View {
    @EnvironmentObject var library: LibraryManager
    @EnvironmentObject var player: AudioPlayer
    @Environment(\.colorScheme) var scheme
    @State private var profileToast = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("오디오 출력 · DAC 프로필")
                        .auraFont(.largeTitle, weight: .bold)
                    Spacer()
                    Button {
                        player.refreshDevices()
                    } label: {
                        Label("장치 새로고침", systemImage: "arrow.clockwise")
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    Toggle("비트퍼펙트 · Direct CoreAudio HAL 직접 출력", isOn: Binding(
                        get: { library.config.bitPerfect },
                        set: { enabled in
                            library.config.bitPerfect = enabled
                            if enabled && player.volume < 1.0 {
                                player.volume = 1.0
                            }
                        }
                    ))
                    if library.config.bitPerfect {
                        BitPerfectStatusBanner(
                            player: player,
                            volumeState: player.volumeState,
                            exclusiveHogEnabled: library.config.exclusiveHogMode
                        )
                    }
                    Toggle("CoreAudio 독점(Hog) 모드 · USB DAC 직접 점유 시도", isOn: $library.config.exclusiveHogMode)
                    Toggle("DAC 샘플레이트 자동 맞춤 · 곡/SoX 샘플레이트에 맞춰 장치 전환", isOn: $library.config.autoMatchSampleRate)
                    Picker("출력 버퍼 크기", selection: $library.config.bufferMs) {
                        Text("50 ms (저지연)").tag(50)
                        Text("100 ms (표준)").tag(100)
                        Text("200 ms (안정)").tag(200)
                        Text("500 ms (고안정)").tag(500)
                    }
                    .frame(maxWidth: 260)
                    Text("비트퍼펙트 모드에서는 AVAudioEngine과 내부 믹서를 우회해 CoreAudio HAL로 직접 출력하며, DAC의 물리 스트림 포맷과 샘플레이트를 원본에 맞춥니다. 독점(Hog) 모드를 함께 켜면 다른 앱의 시스템 믹싱까지 완전히 차단합니다.")
                        .auraFont(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(16)
                .auraContentCard(cornerRadius: 18)

                // Device Sound Profile Save/Load
                VStack(alignment: .leading, spacing: 10) {
                    Text("출력 기기별 음향 프로필")
                        .auraFont(.headline)
                    Text("현재 선택된 출력 장치에 맞춰 EQ · 프리앰프 · 다이내믹 베이스 · 크로스피드 설정을 저장하고 불러올 수 있습니다.")
                        .auraFont(.caption)
                        .foregroundColor(.secondary)
                    HStack {
                        Button("현재 기기 프로필 저장") {
                            let key = player.activeDeviceKey
                            library.config.deviceProfiles[key] = library.config.captureProfile()
                            profileToast = "현재 출력 기기의 음향 프로필을 저장했습니다."
                        }
                        .auraGlassButton()
                        Button("저장된 프로필 불러오기") {
                            let key = player.activeDeviceKey
                            if let saved = library.config.deviceProfiles[key] {
                                library.config.applyProfile(saved)
                                profileToast = "저장된 기기 음향 프로필을 적용했습니다."
                            } else {
                                profileToast = "이 출력 기기에 저장된 프로필이 없습니다."
                            }
                        }
                        .auraGlassButton()
                    }
                    if !profileToast.isEmpty {
                        Text(profileToast).auraFont(.caption).foregroundColor(AuraPalette.accent(scheme))
                    }
                }
                .padding(16)
                .auraContentCard(cornerRadius: 18)

                VStack(alignment: .leading, spacing: 10) {
                    Text("CoreAudio 출력 장치")
                        .auraFont(.headline)

                    deviceRow(uid: "", name: "시스템 기본 출력 사용", rate: 0, supported: [], isDefault: true)
                    ForEach(player.outputDevices) { dev in
                        deviceRow(uid: dev.uid, name: dev.name, rate: dev.sampleRate, supported: dev.supportedRates, isDefault: dev.isDefault)
                    }
                }
                .padding(16)
                .auraContentCard(cornerRadius: 18)
            }
            .padding(24)
        }
        .auraSoftScrollEdges()
        .onAppear { player.refreshDevices() }
    }

    private func deviceRow(uid: String, name: String, rate: Int, supported: [Int], isDefault: Bool) -> some View {
        let selected = library.config.preferredDeviceUID == uid
        return Button {
            library.config.preferredDeviceUID = uid
            let key = uid.isEmpty ? player.activeDeviceKey : uid
            if let saved = library.config.deviceProfiles[key] {
                library.config.applyProfile(saved)
                profileToast = "\(name)의 저장된 음향 프로필을 자동으로 불러왔습니다."
            }
        } label: {
            HStack {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundColor(selected ? AuraPalette.accent(scheme) : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).auraFont(.body)
                    if rate > 0 {
                        let ratesText = supported.isEmpty ? "" : " · 지원: " + supported.map(SignalInfo.formatRate).joined(separator: ", ")
                        Text("현재 \(SignalInfo.formatRate(rate))\(isDefault ? " · 시스템 기본" : "")\(ratesText)")
                            .auraFont(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer()
            }
            .padding(10)
            .background(selected ? AuraPalette.accent(scheme).opacity(0.10) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }
}

private struct BitPerfectStatusBanner: View {
    @ObservedObject var player: AudioPlayer
    @ObservedObject var volumeState: PlaybackVolume
    let exclusiveHogEnabled: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let sig = player.signalInfo
        let volPct = Int((volumeState.value * 100).rounded())
        let isAttenuated = volPct < 100 || (sig?.attenuated == true)
        let statusTitle: String = {
            if isAttenuated {
                return "디지털 감쇠로 비트퍼펙트 해제 (음량 \(volPct)%)"
            }
            guard let sig else {
                return "재생 대기 중 · 곡을 재생하면 Direct CoreAudio HAL로 전환됩니다"
            }
            if sig.bitPerfect {
                return sig.directHal
                    ? "비트퍼펙트 활성 · Direct CoreAudio HAL 출력 중"
                    : "비트퍼펙트 활성 · 원본 샘플레이트 일치"
            }
            return "비트퍼펙트 미일치 · 장치 지원 샘플레이트를 확인해 주세요"
        }()
        let statusColor: Color = {
            if isAttenuated { return AuraPalette.warning(scheme) }
            guard let sig else { return AuraPalette.accent(scheme) }
            return sig.bitPerfect ? AuraPalette.mint(scheme) : AuraPalette.danger(scheme)
        }()

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                Text(statusTitle)
                    .auraFont(.callout, weight: .semibold)
                    .foregroundColor(statusColor)
                Spacer()
                if isAttenuated {
                    Button("음량 100%로 복원") {
                        player.volume = 1.0
                    }
                    .auraGlassProminentButton()
                }
            }
            if let sig {
                HStack(spacing: 12) {
                    Text("경로: \(sig.directHal ? "Direct HAL (믹서 우회)" : "AVAudioEngine")")
                    if !sig.physicalFormatSummary.isEmpty {
                        Text("하드웨어: \(sig.physicalFormatSummary)")
                    }
                    Text("독점(Hog): \(sig.exclusiveHog ? "점유 중" : (exclusiveHogEnabled ? "장치 미지원" : "꺼짐"))")
                    Text("음량: \(volPct)%")
                }
                .auraFont(.caption, monospacedDigit: true)
                .foregroundColor(.secondary)
            } else {
                Text("비트퍼펙트를 켜면 AURA 음량이 자동으로 100% 무감쇠로 맞춰집니다.")
                    .auraFont(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .padding(12)
        .background(statusColor.opacity(scheme == .dark ? 0.12 : 0.10))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(statusColor.opacity(0.30), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct SettingsView: View {
    @EnvironmentObject var library: LibraryManager
    @EnvironmentObject var updater: UpdateManager
    @Environment(\.colorScheme) var scheme
    @State private var backupMessage: String = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("설정")
                    .auraFont(.largeTitle, weight: .bold)

                // Folders
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("음악 폴더 관리")
                            .auraFont(.headline)
                        Spacer()
                        Button("폴더 추가") { library.addFolderViaPanel() }
                            .auraGlassButton()
                        Button("메타데이터 다시 읽기") { library.refreshAllMetadata() }
                            .auraGlassButton()
                            .disabled(library.isScanning || library.localTracks.isEmpty)
                        Button("앨범아트 다시 불러오기") { library.refreshAllArtwork() }
                            .auraGlassButton()
                            .disabled(library.isScanning)
                        Button("전체 다시 검색") { library.rescanAll() }
                            .auraGlassButton()
                            .disabled(library.isScanning)
                    }
                    Toggle("앱 시작 시 음악 변경 자동 확인", isOn: $library.config.scanOnLaunch)

                    if library.folders.isEmpty {
                        Text("등록된 음악 폴더가 없습니다. 폴더를 추가해 라이브러리를 구성해 주세요.")
                            .auraFont(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(library.folders, id: \.self) { folder in
                            HStack {
                                Image(systemName: "folder")
                                    .foregroundColor(AuraPalette.accent(scheme))
                                Text(folder).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Button("이 폴더 검색") { library.rescanFolder(folder) }
                                    .disabled(library.isScanning)
                                Button("제거") { library.removeFolder(folder) }
                                    .foregroundColor(AuraPalette.danger(scheme))
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    SettingsScanStatusView(scanState: library.scanState, onCancel: { library.cancelScan() })
                }
                .padding(16)
                .auraContentCard(cornerRadius: 18)

                // Lyrics, Sleep & Appearance
                VStack(alignment: .leading, spacing: 12) {
                    Text("가사 · 재생 · 화면")
                        .auraFont(.headline)
                    Toggle("LRCLIB 온라인 가사 자동 검색", isOn: $library.config.lrclibEnabled)
                    Text("켜면 로컬 LRC가 없을 때 곡명·아티스트·앨범·재생 시간을 LRCLIB에 조회해 실시간 가사를 불러옵니다.")
                        .auraFont(.caption)
                        .foregroundColor(.secondary)
                    Toggle("취침 타이머 종료 전 5초 페이드 아웃", isOn: $library.config.sleepFadeOut)

                    Picker("화면 테마", selection: $library.config.appearance) {
                        ForEach(AppearanceMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 320)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("글자 크기")
                                .auraFont(.callout, weight: .medium)
                            Spacer()
                            Text("\(library.fontScale.displayName) (\(library.fontScale.percentLabel))")
                                .auraFont(.caption, weight: .semibold, monospacedDigit: true)
                                .foregroundColor(AuraPalette.accent(scheme))
                        }
                        Picker("글자 크기", selection: $library.fontScale) {
                            ForEach(FontScaleOption.allCases, id: \.self) { opt in
                                Text(opt.displayName).tag(opt)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(maxWidth: 420)

                        Text("곡 목록·폴더·사이드바·재생바·실시간 가사의 글자 크기를 앱 전체에 즉시 반영합니다.")
                            .auraFont(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(.top, 4)
                }
                .padding(16)
                .auraContentCard(cornerRadius: 18)

                if !library.hiddenTracks.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("숨긴 곡 (\(library.hiddenTracks.count)곡)")
                            .auraFont(.headline)
                        ForEach(library.hiddenTracks) { t in
                            HStack {
                                Text("\(t.title) — \(t.artist) (\(t.folder))")
                                    .auraFont(.callout)
                                    .lineLimit(1)
                                Spacer()
                                Button("숨김 해제") { library.unhideTrack(t) }
                                    .auraGlassButton()
                                    .controlSize(.small)
                            }
                        }
                    }
                    .padding(16)
                    .auraContentCard(cornerRadius: 18)
                }

                // Backup & Restore
                VStack(alignment: .leading, spacing: 12) {
                    Text("백업 및 복원 (JSON)")
                        .auraFont(.headline)
                    Text("음향 설정, 플레이리스트, 맞춤 모음, 즐겨찾기, 숨긴 곡, 북마크, 청취 통계, ReplayGain 분석값을 JSON 파일로 내보내거나 복원합니다.")
                        .auraFont(.caption)
                        .foregroundColor(.secondary)
                    HStack {
                        Button("백업 내보내기") {
                            if let msg = library.exportBackup() { backupMessage = msg }
                        }
                        .auraGlassButton()
                        Button("백업 복원") {
                            if let msg = library.importBackup() { backupMessage = msg }
                        }
                        .auraGlassButton()
                    }
                    if !backupMessage.isEmpty {
                        Text(backupMessage)
                            .auraFont(.caption)
                            .foregroundColor(AuraPalette.accent(scheme))
                    }
                }
                .padding(16)
                .auraContentCard(cornerRadius: 18)

                // App Update & About (GitHub Auto-Update)
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("AURA for macOS · \(UpdateManager.currentVersion)")
                                .auraFont(.headline)
                            Text("GitHub 연동 저장소: github.com/\(UpdateManager.repoSlug)")
                                .auraFont(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        AuraGlassGroup(spacing: 8) {
                            HStack(spacing: 8) {
                                if let upd = updater.availableUpdate {
                                    Button("v\(upd.version) 업데이트 보기") {
                                        updater.showUpdateSheet = true
                                    }
                                    .auraGlassProminentButton()
                                }
                                Button(updater.isChecking ? "확인 중…" : "지금 업데이트 확인") {
                                    updater.checkForUpdates(manual: true)
                                }
                                .auraGlassButton()
                                .disabled(updater.isChecking)
                            }
                        }
                    }

                    Toggle("GitHub 새 릴리스 자동 확인 및 업데이트 알림", isOn: $updater.autoCheckEnabled)
                    Text("앱을 시작할 때와 실행 중 주기적으로 GitHub 릴리스를 확인해 새 버전이 올라오면 자동으로 업데이트 알림을 띄웁니다.")
                        .auraFont(.caption)
                        .foregroundColor(.secondary)

                    HStack(spacing: 10) {
                        if !updater.statusMessage.isEmpty {
                            Text(updater.statusMessage)
                                .auraFont(.caption)
                                .foregroundColor(updater.availableUpdate != nil ? AuraPalette.mint(scheme) : AuraPalette.accent(scheme))
                        } else if let last = updater.lastCheckedDate {
                            Text("마지막 확인: \(last.formatted(date: .abbreviated, time: .shortened))")
                                .auraFont(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        if !updater.skippedVersion.isEmpty {
                            Button("건너뛴 버전(\(updater.skippedVersion)) 알림 다시 받기") {
                                updater.clearSkippedVersion()
                                updater.checkForUpdates(manual: true)
                            }
                            .auraGlassButton()
                            .controlSize(.small)
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .auraContentCard(cornerRadius: 18)
            }
            .padding(24)
        }
        .auraSoftScrollEdges()
    }
}

private struct SettingsScanStatusView: View {
    @ObservedObject var scanState: ScanProgressState
    let onCancel: () -> Void

    var body: some View {
        if scanState.isScanning {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("\(scanState.scanPhase) · \(scanState.scanStatus)")
                        .auraFont(.caption, monospacedDigit: true)
                    Spacer()
                    Button("취소") { onCancel() }
                        .auraGlassButton()
                        .controlSize(.small)
                }
                if let progress = scanState.scanProgress {
                    ProgressView(value: progress).progressViewStyle(.linear)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
                if !scanState.scanCurrentItem.isEmpty {
                    Text("현재 항목: \(scanState.scanCurrentItem)")
                        .auraFont(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(.top, 4)
        } else if !scanState.scanStatus.isEmpty {
            Text(scanState.scanStatus).auraFont(.caption).foregroundColor(.secondary)
        }
    }
}
