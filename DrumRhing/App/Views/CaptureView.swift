import AVKit
import DrumRhingCore
import SwiftUI

struct CaptureView: View {
    @EnvironmentObject var model: StudioModel

    var body: some View {
        let s = model.session
        ScrollView {
            VStack(spacing: 14) {
                Text("Tap a rhythm or beatbox for a few bars. Stop recording to turn the hits into a loop you can edit.")
                    .font(.footnote).foregroundStyle(Theme.dim).frame(maxWidth: .infinity, alignment: .leading)
                recordCard(s)
                if s.raw != nil { rawCard(s) }
                if s.loop != nil { loopCard(s) }
                LoopSetupCard()
            }
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func recordCard(_ s: DrumSession) -> some View {
        Card(title: "Record a take") {
            VStack(spacing: 12) {
                HStack(spacing: 16) {
                    Button { model.toggleRecord(.beat) } label: {
                        ZStack {
                            Circle().fill(model.recMode == .beat ? Theme.pink : Theme.accent).frame(width: 84, height: 84)
                            Image(systemName: model.recMode == .beat ? "stop.fill" : "circle.fill")
                                .font(.system(size: 30)).foregroundStyle(.black)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(model.recMode == .phrase)
                    .accessibilityLabel(model.recMode == .beat ? "Stop recording" : "Record")
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.recMode == .beat ? "Recording…" : (model.busy ?? "Tap to record"))
                            .font(.headline).foregroundStyle(Theme.text)
                        Text(timeString(model.recSeconds)).font(.title2.monospacedDigit()).foregroundStyle(Theme.dim)
                        if model.recMode == .beat {
                            ProgressView(value: Double(min(1, model.micLevel))).tint(Theme.green)
                                .accessibilityLabel("Input level")
                        }
                    }
                    Spacer()
                }
                HStack(spacing: 8) {
                    StatTile(value: s.raw != nil ? fmtBPM(s.bpm) : "--", label: "BPM")
                    StatTile(value: s.raw != nil ? "\(s.onsets.count)" : "--", label: "Hits")
                    StatTile(value: s.raw != nil ? "\(Int((s.confidence * 100).rounded()))%" : "--", label: "Conf")
                }
                Button { model.guardTakeChange { model.importingAudio = true } } label: { Label("Import audio", systemImage: "square.and.arrow.down") }
                    .pill().frame(maxWidth: .infinity, alignment: .leading)
                if let e = model.recordError { MessageText(text: e, error: true) }
                if let w = s.analyzeWarning { MessageText(text: w) }
            }
        }
    }

    private func rawCard(_ s: DrumSession) -> some View {
        Card(title: "Recording", subtitle: "amber = downbeat — tap to change") {
            GeometryReader { geo in
                WaveformView(buffer: s.raw, markers: s.onsets.enumerated().map { i, o in
                    WaveMarker(time: o.time, color: i == s.downbeatIdx ? Theme.downbeat : Theme.marker, width: i == s.downbeatIdx ? 3 : 2)
                })
                .contentShape(Rectangle())
                .onTapGesture { p in
                    guard let raw = s.raw else { return }
                    s.setDownbeat(near: Double(p.x / geo.size.width) * raw.duration)
                    model.changed(program: false)
                }
            }
            .frame(height: 90)
        }
    }

    private func loopCard(_ s: DrumSession) -> some View {
        Card(title: "Loop") {
            VStack(alignment: .leading, spacing: 10) {
                if let n = s.loopNotice { MessageText(text: n) }
                ZStack {
                    WaveformView(buffer: s.loop?.buffer, markers: (s.loop?.onsets ?? []).map { WaveMarker(time: $0.time, color: Theme.marker) })
                    PlayheadOverlay(color: Color(hex: 0x00E5FF), follow: \.loopAnchor)
                }
                .frame(height: 90)
                transportRow("Loop", play: { model.playLoopOnly() }, pause: { model.pauseLoopOnly() }, stop: { model.stopLoopOnly() })
                Text("Pattern — tap a hit: top = change sound, bottom = mute · use + Add / Erase to place or delete hits")
                    .font(.caption).foregroundStyle(Theme.dim)
                PatternLane()
                laneTools(s)
                transportRow("Pattern", play: { model.playPatternOnly() }, pause: { model.pausePatternOnly() }, stop: { model.stopPatternOnly() })
                transportRow("Mix both", play: { model.playMix() }, pause: { model.pauseMix() }, stop: { model.stopEverything() })
                ParamSlider(label: "Loop level", value: Binding(get: { s.settings.loopLevel }, set: { s.settings.loopLevel = $0; model.changed() }), range: 0...1.5, step: 0.05, format: pct)
                ParamSlider(label: "Pattern level", value: Binding(get: { s.settings.patternLevel }, set: { s.settings.patternLevel = $0; model.changed() }), range: 0...1.5, step: 0.05, format: pct)
                Button { model.tab = .studio } label: { Label("Open step sequencer", systemImage: "arrow.right") }.pill()
            }
        }
    }

    private func laneTools(_ s: DrumSession) -> some View {
        HStack(spacing: 6) {
            Picker("Add hit as", selection: Binding(get: { model.addVoice }, set: { model.addVoice = $0 })) {
                ForEach(s.pat.voiceOrder, id: \.self) { Text(s.pat.label(for: $0)).tag($0) }
            }
            .pickerStyle(.menu).tint(Theme.accent)
            Button(model.laneMode == .add ? "Adding…" : "+ Add") { model.laneMode = model.laneMode == .add ? .edit : .add }
                .pill(active: model.laneMode == .add)
            Button(model.laneMode == .erase ? "Erasing…" : "Erase") { model.laneMode = model.laneMode == .erase ? .edit : .erase }
                .pill(active: model.laneMode == .erase)
            Button(model.laneMode == .chance ? "🎲 tap hits" : "🎲 %") { model.laneMode = model.laneMode == .chance ? .edit : .chance }
                .pill(active: model.laneMode == .chance)
                .accessibilityLabel("Chance mode")
        }
        .font(.caption)
    }

    private func transportRow(_ title: String, play: @escaping () -> Void, pause: @escaping () -> Void, stop: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(Theme.dim).frame(width: 64, alignment: .leading)
            Button(action: play) { Image(systemName: "play.fill") }.pill().accessibilityLabel("Play \(title)")
            Button(action: pause) { Image(systemName: "pause.fill") }.pill().accessibilityLabel("Pause \(title)")
            Button(action: stop) { Image(systemName: "stop.fill") }.pill().accessibilityLabel("Stop \(title)")
            Spacer()
        }
    }
}

/// The loop waveform with every pattern hit marked in its sound's colour.
struct PatternLane: View {
    @EnvironmentObject var model: StudioModel

    var body: some View {
        let s = model.session
        GeometryReader { geo in
            ZStack {
                WaveformView(buffer: s.loop?.buffer, markers: s.pat.classified.map { o in
                    let idx = s.pat.colorIndex(for: o.voice)
                    let alpha = 0.3 + 0.7 * (o.prob ?? 1)
                    return WaveMarker(time: o.time, color: o.muted ? Color(hex: 0x444466) : Theme.voice(idx).opacity(alpha))
                }, height: 110)
                PlayheadOverlay(color: Theme.marker, follow: \.patternAnchor)
            }
            .contentShape(Rectangle())
            .onTapGesture { p in
                guard let lp = s.loop else { return }
                model.tapLane(time: Double(p.x / geo.size.width) * lp.loopDuration, bottomHalf: p.y > geo.size.height * 0.55)
            }
        }
        .frame(height: 110)
    }
}

struct LoopSetupCard: View {
    @EnvironmentObject var model: StudioModel
    @State private var bpmText = ""

    var body: some View {
        let s = model.session
        Card(title: "Loop setup", subtitle: s.setupSummary, collapsible: true, expanded: false) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Bars and sensitivity are auto-detected from your recording. Adjust below only if it guessed wrong, then tap Rebuild. Or skip recording and load a saved project.")
                    .font(.caption).foregroundStyle(Theme.dim)
                HStack {
                    Text("Microphone").font(.caption).foregroundStyle(Theme.dim)
                    Spacer()
                    Picker("Microphone", selection: Binding(get: { model.selectedInputUID ?? "" }, set: { model.selectInput($0.isEmpty ? nil : $0) })) {
                        Text("System default").tag("")
                        ForEach(model.host.availableInputs, id: \.uid) { Text($0.portName).tag($0.uid) }
                    }
                    .pickerStyle(.menu).tint(Theme.accent)
                }
                HStack {
                    Text("Audio output").font(.caption).foregroundStyle(Theme.dim)
                    Spacer()
                    Text(model.host.currentOutputName).font(.caption).foregroundStyle(Theme.text)
                    RoutePicker().frame(width: 36, height: 36)
                }
                ParamSlider(label: "Sensitivity", value: Binding(get: { s.settings.sensitivity }, set: { s.settings.sensitivity = $0; s.runAnalysis(); model.changed(program: false) }),
                            range: 0.5...3, step: 0.1, format: { String(format: "%.1f", $0) })
                HStack {
                    labeledPicker("Bars", Binding(get: { s.settings.bars }, set: { s.settings.bars = $0; model.changed(program: false) }),
                                  CaptureSettings.barsOptions.map { ($0, "\($0)") })
                    labeledPicker("Time sig", Binding(get: { s.settings.beatsPerBar }, set: { s.settings.beatsPerBar = $0; model.changed(program: false) }),
                                  CaptureSettings.timeSignatures.map { ($0.value, $0.label) })
                }
                HStack {
                    Text("BPM").font(.caption).foregroundStyle(Theme.dim)
                    TextField("BPM", text: $bpmText)
                        .keyboardType(.decimalPad).textFieldStyle(.roundedBorder).frame(width: 90)
                        .onSubmit(commitBPM)
                        .onChange(of: bpmText) { _ in commitBPM() }
                    Spacer()
                    Picker("BPM mode", selection: Binding(get: { s.settings.bpmMode }, set: { s.settings.bpmMode = $0; model.changed(program: false) })) {
                        ForEach(BPMMode.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.menu).tint(Theme.accent)
                }
                Text("Feel — the whole take is gently time-warped so YOUR hits land on the grid. Nothing is chopped or replaced; the room, buzz and ghost notes travel with it. 0% = exactly as played, 100% = machine.")
                    .font(.caption).foregroundStyle(Theme.dim)
                ParamSlider(label: "Tightness", value: Binding(get: { s.settings.tightness }, set: { s.settings.tightness = $0; model.changed(program: false) }),
                            range: 0...1, step: 0.01, format: pct, onBegin: { s.pushUndo() }, onEnd: { s.setFeel(recordUndo: false); model.changed() })
                labeledPicker("Groove", Binding(get: { s.settings.groovePct }, set: { s.setFeel(groovePct: $0); model.changed() }),
                              CaptureSettings.grooves.map { ($0.value, $0.label) })
                HStack {
                    Button { model.rebuildLoop() } label: { Label("Rebuild loop", systemImage: "arrow.triangle.2.circlepath") }
                        .pill(prominent: true).disabled(s.raw == nil)
                    Button { model.importingProject = true } label: { Label("Load project", systemImage: "folder") }.pill()
                }
            }
            .onAppear { bpmText = s.settings.targetBPM.map(fmtBPM) ?? "" }
            .onChange(of: model.revision) { _ in
                let t = s.settings.targetBPM.map(fmtBPM) ?? ""
                if Double(bpmText) != s.settings.targetBPM { bpmText = t }
            }
        }
    }

    private func commitBPM() {
        let v = Double(bpmText.trimmingCharacters(in: .whitespaces))
        model.session.settings.targetBPM = v
        model.changed(program: false)
    }

    private func labeledPicker(_ label: String, _ sel: Binding<Int>, _ opts: [(Int, String)]) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.caption).foregroundStyle(Theme.dim)
            Picker(label, selection: sel) { ForEach(opts, id: \.0) { Text($0.1).tag($0.0) } }
                .pickerStyle(.menu).tint(Theme.accent)
        }
    }
}

/// System audio route picker (AirPlay, Bluetooth, USB interfaces).
struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = UIColor(Theme.accent)
        v.activeTintColor = UIColor(Theme.green)
        return v
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
