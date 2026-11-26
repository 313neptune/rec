import DrumRhingCore
import SwiftUI

struct SoundLabView: View {
    @EnvironmentObject var model: StudioModel

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Text("Audition a slice, change its pitch or pan, then shape the whole mix with effects.")
                    .font(.footnote).foregroundStyle(Theme.dim).frame(maxWidth: .infinity, alignment: .leading)
                VoicesCard()
                EffectsCard()
                KeyboardCard()
            }
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
    }
}

// MARK: - Sample voices

struct VoicesCard: View {
    @EnvironmentObject var model: StudioModel

    var body: some View {
        let s = model.session
        Card(title: "Sample voices", subtitle: s.patternSummary, collapsible: true) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Each sound below is sliced straight from your recording. Duplicate one to layer it (then detune/effect the copy), or remove ones you don't want.")
                    .font(.caption).foregroundStyle(Theme.dim)
                if let w = s.analyzeWarning, s.settings.numVoices >= 4 { MessageText(text: w) }
                HStack {
                    menu("Detect into", Binding(get: { s.settings.numVoices }, set: { v in model.edit { $0.setNumVoices(v) } }), [2, 3, 4, 5, 6].map { ($0, "\($0)") })
                    menu("Grid", Binding(get: { s.settings.subdivision }, set: { v in model.edit { $0.setSubdivision(v) } }),
                         CaptureSettings.subdivisions.map { ($0.value, $0.label) })
                }
                HStack {
                    Text("Hits play").font(.caption).foregroundStyle(Theme.dim)
                    Picker("Hits play", selection: Binding(get: { s.pat.hitSource }, set: { v in
                        s.pushUndo(); s.pat.hitSource = v; model.changed()
                        model.transcript = v == .asplayed ? "→ Each detected hit plays its own recorded audio" : "→ All hits of a sound share one sample"
                    })) {
                        ForEach(HitSource.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                ParamSlider(label: "Groove ↔ Lock (quantize)", value: Binding(get: { s.pat.quantize }, set: { s.pat.quantize = $0; model.changed() }),
                            range: 0...1, step: 0.05, format: pct, onBegin: { s.pushUndo() })
                ParamSlider(label: "Swing", value: Binding(get: { s.pat.swing }, set: { s.pat.swing = $0; model.changed() }),
                            range: 0...1, step: 0.05, format: pct, onBegin: { s.pushUndo() })
                ParamSlider(label: "Humanize", value: Binding(get: { s.pat.humanize }, set: { s.pat.humanize = $0; model.changed() }),
                            range: 0...1, step: 0.02, format: pct, onBegin: { s.pushUndo() })
                if s.loop == nil {
                    Text("Record or import a take to get sounds.").font(.footnote).foregroundStyle(Theme.dim)
                }
                ForEach(Array(s.pat.voiceOrder.enumerated()), id: \.element) { index, id in
                    VoiceCard(id: id, colorIndex: index)
                }
            }
        }
    }

    private func menu(_ label: String, _ sel: Binding<Int>, _ opts: [(Int, String)]) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.caption).foregroundStyle(Theme.dim)
            Picker(label, selection: sel) { ForEach(opts, id: \.0) { Text($0.1).tag($0.0) } }
                .pickerStyle(.menu).tint(Theme.accent)
        }
    }
}

struct VoiceCard: View {
    @EnvironmentObject var model: StudioModel
    let id: Int
    let colorIndex: Int
    @State private var expanded = false

    var body: some View {
        let s = model.session
        let color = Theme.voice(colorIndex)
        let hits = s.pat.classified.filter { $0.voice == id }.count
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Circle().fill(color).frame(width: 10, height: 10)
                Text("\(s.pat.label(for: id)) · \(hits) \(hits == 1 ? "hit" : "hits")")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Spacer(minLength: 4)
                WaveformView(buffer: s.pat.naturalSamples[id], color: color, height: 34).frame(width: 74)
                Button { model.padHit(id) } label: { Image(systemName: "play.fill") }.pill().accessibilityLabel("Preview \(s.pat.label(for: id))")
                Button { s.duplicateVoice(id); model.changed(); model.transcript = "→ Duplicated \(s.pat.label(for: id)) (layer it / detune the copy)" } label: { Image(systemName: "plus.square.on.square") }
                    .pill().accessibilityLabel("Duplicate")
                Button {
                    if s.removeVoice(id) { model.changed(); model.transcript = "→ Removed sound" } else { model.transcript = "Keep at least one sound." }
                } label: { Image(systemName: "xmark") }.pill(danger: true).accessibilityLabel("Remove")
                Button { expanded.toggle() } label: { Image(systemName: "slider.horizontal.3") }.pill().accessibilityLabel("Edit")
            }
            if expanded { params(s) }
        }
        .padding(10)
        .background(Theme.panel2.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder private func params(_ s: DrumSession) -> some View {
        let p = Binding<VoiceParams>(get: { s.pat.params[id] ?? VoiceParams() }, set: { s.pat.params[id] = $0; model.changed() })
        let begin = { s.pushUndo() }
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
            ParamSlider(label: "Pitch", value: p.pitch, range: -12...12, step: 1, format: { String(format: "%+.0f st", $0) }, onBegin: begin)
            ParamSlider(label: "Attack", value: p.atk, range: 0...0.3, step: 0.005, format: { "\(Int($0 * 1000)) ms" }, onBegin: begin)
            ParamSlider(label: "Length", value: p.dec, range: 0.1...3, step: 0.05, format: { String(format: "%.2f×", $0) }, onBegin: begin)
            ParamSlider(label: "Pan L↔R", value: p.pan, range: -1...1, step: 0.05, format: { String(format: "%+.2f", $0) }, onBegin: begin)
            ParamSlider(label: "Drive", value: p.drive, range: 0...1, step: 0.02, format: pct, onBegin: begin)
            ParamSlider(label: "Level", value: p.lvl, range: 0...1.5, step: 0.02, format: pct, onBegin: begin)
        }
        Toggle("Reverse", isOn: Binding(get: { p.wrappedValue.reverse }, set: { s.pushUndo(); p.wrappedValue.reverse = $0 }))
            .tint(Theme.accent).font(.caption)
        if let meta = s.pat.sampleMeta[id] {
            HStack(alignment: .bottom) {
                ParamSlider(label: "Source length", value: Binding(get: { meta.baseLen }, set: { s.setSourceLength(id, $0); model.changed() }),
                            range: 0.04...max(0.1, meta.maxLen), step: 0.01, format: { String(format: "%.2f s", $0) }, onBegin: begin)
                Button {
                    let n = s.forkVoice(id)
                    model.addVoice = n
                    model.changed()
                    model.transcript = "→ Saved lengthened slice as \(s.pat.label(for: n)) — place it with + Add"
                } label: { Label("New", systemImage: "doc.on.doc") }
                    .pill().accessibilityLabel("Save this slice as a new sound")
            }
        }
    }
}

// MARK: - Master effects

struct EffectsCard: View {
    @EnvironmentObject var model: StudioModel
    static let eqLabels = ["60", "150", "400", "1k", "2.4k", "6k", "15k"]

    var body: some View {
        let s = model.session
        Card(title: "Master effects", subtitle: s.mfx.summary, collapsible: true) {
            VStack(alignment: .leading, spacing: 12) {
                Text("One chain on everything. Pick an effect and dial it in; the whole chain runs at once, you just edit one at a time.")
                    .font(.caption).foregroundStyle(Theme.dim)
                HStack {
                    Picker("Effect", selection: $model.fxKind) {
                        ForEach(FXKind.allCases) { k in Text((s.mfx.isOn(k) ? "● " : "") + k.title).tag(k) }
                    }
                    .pickerStyle(.menu).tint(Theme.accent)
                    Spacer()
                    Button(s.mfx.isOn(model.fxKind) ? "On" : "Bypassed") { s.mfx.setOn(model.fxKind, !s.mfx.isOn(model.fxKind)); model.changed() }
                        .pill(active: s.mfx.isOn(model.fxKind))
                    Button("All off") { for k in FXKind.allCases where k != .eq { s.mfx.setOn(k, false) }; s.mfx.eq.gains = [0, 0, 0, 0, 0, 0, 0]; model.changed() }
                        .pill()
                }
                editor(model.fxKind, s)
            }
        }
    }

    /// Binding into the FX settings; any edit also switches a bypassed effect on.
    private func fx<T>(_ kp: WritableKeyPath<MasterFXSettings, T>, _ kind: FXKind) -> Binding<T> {
        Binding(get: { model.session.mfx[keyPath: kp] }, set: {
            model.session.mfx[keyPath: kp] = $0
            model.session.mfx.setOn(kind, true)
            model.changed()
        })
    }

    @ViewBuilder private func editor(_ k: FXKind, _ s: DrumSession) -> some View {
        switch k {
        case .eq:
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(0..<7, id: \.self) { i in
                    VStack(spacing: 4) {
                        Text(String(format: "%+.0f", s.mfx.eq.gains[i])).font(.caption2.monospacedDigit()).foregroundStyle(Theme.text)
                        VerticalSlider(value: Binding(get: { s.mfx.eq.gains[i] }, set: { s.mfx.eq.gains[i] = ($0 * 2).rounded() / 2; s.mfx.eq.on = true; model.changed() }),
                                       range: -12...12).frame(height: 140)
                        Text(Self.eqLabels[i]).font(.caption2).foregroundStyle(Theme.dim)
                    }
                }
            }
            Button("Flatten") { s.mfx.eq.gains = [0, 0, 0, 0, 0, 0, 0]; model.changed() }.pill()
        case .comp:
            ParamSlider(label: "Threshold", value: fx(\.comp.thresh, k), range: -60...0, step: 1, format: { "\(Int($0)) dB" })
            ParamSlider(label: "Ratio", value: fx(\.comp.ratio, k), range: 1...20, step: 0.5, format: { String(format: "%.1f:1", $0) })
            ParamSlider(label: "Attack", value: fx(\.comp.atk, k), range: 0.001...0.3, step: 0.001, format: { "\(Int($0 * 1000)) ms" })
            ParamSlider(label: "Release", value: fx(\.comp.rel, k), range: 0.05...1, step: 0.01, format: { "\(Int($0 * 1000)) ms" })
            ParamSlider(label: "Makeup", value: fx(\.comp.makeup, k), range: 0...24, step: 0.5, format: { String(format: "+%.1f dB", $0) })
        case .filter:
            Picker("Type", selection: fx(\.filter.type, k)) {
                ForEach(MasterFXSettings.FilterType.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            ParamSlider(label: "Cutoff", value: Binding(get: { log(s.mfx.filter.freq / 120) / log(150) }, set: {
                s.mfx.filter.freq = 120 * pow(150, $0); s.mfx.filter.on = true; model.changed()
            }), range: 0...1, step: 0.005, format: { "\(Int(120 * pow(150, $0))) Hz" })
        case .drive:
            ParamSlider(label: "Amount", value: fx(\.drive.amt, k), range: 0...1, format: pct)
        case .delay:
            ParamSlider(label: "Time", value: fx(\.delay.time, k), range: 0.02...1.2, step: 0.005, format: { "\(Int($0 * 1000)) ms" })
            ParamSlider(label: "Feedback", value: fx(\.delay.fb, k), range: 0...0.9, format: pct)
            ParamSlider(label: "Mix", value: fx(\.delay.mix, k), range: 0...1, format: pct)
            Text("Ping-pong — echoes bounce L ↔ R").font(.caption2).foregroundStyle(Theme.dim)
        case .reverb:
            ParamSlider(label: "Size", value: fx(\.reverb.size, k), range: 0...1, format: pct)
            ParamSlider(label: "Mix", value: fx(\.reverb.mix, k), range: 0...1, format: pct)
        case .width:
            ParamSlider(label: "Width", value: fx(\.width.amt, k), range: 0...2, format: pct)
            Text("0% mono · 100% original · above 100% spreads centered sounds").font(.caption2).foregroundStyle(Theme.dim)
        case .pan:
            ParamSlider(label: "Rate", value: fx(\.pan.rate, k), range: 0.05...8, step: 0.05, format: { String(format: "%.2f Hz", $0) })
            ParamSlider(label: "Depth", value: fx(\.pan.depth, k), range: 0...1, format: pct)
        }
    }
}

// MARK: - Performance keyboard

struct KeyboardCard: View {
    @EnvironmentObject var model: StudioModel

    var body: some View {
        let s = model.session
        Card(title: "Performance keyboard", subtitle: keySummary(s), collapsible: true, expanded: false) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Play loops, transport and sounds without a physical keyboard. Pink keys = a saved loop, blue keys = a transport action. To assign: pick a target, tap Assign, then tap a key. A connected MIDI keyboard plays the same keys.")
                    .font(.caption).foregroundStyle(Theme.dim)
                HStack {
                    Picker("Target", selection: $model.assignTarget) {
                        Text("Clear key").tag(AssignTarget.clear)
                        ForEach(TransportAction.allCases, id: \.self) { Text($0.label).tag(AssignTarget.transport($0)) }
                        ForEach(s.savedLoops) { Text("Loop: \($0.name)").tag(AssignTarget.loop($0.id)) }
                    }
                    .pickerStyle(.menu).tint(Theme.accent)
                    Button(model.assignMode ? "Tap a key…" : "Assign") { model.assignMode.toggle(); model.transcript = model.assignMode ? "Assign mode: tap a piano key to bind it." : "Assign mode off" }
                        .pill(active: model.assignMode)
                    Spacer()
                    Picker("Octave", selection: Binding(get: { s.keyboard.rootNote }, set: { s.keyboard.rootNote = $0; model.changed(program: false) })) {
                        Text("C2").tag(36); Text("C3").tag(48); Text("C4").tag(60)
                    }
                    .pickerStyle(.menu).tint(Theme.accent)
                }
                HStack {
                    Text("Empty keys play").font(.caption).foregroundStyle(Theme.dim)
                    Picker("Keys sound", selection: Binding(get: { s.keyboard.sound ?? -1 }, set: { s.keyboard.sound = $0 < 0 ? nil : $0; model.changed(program: false) })) {
                        Text("Nothing").tag(-1)
                        ForEach(s.pat.voiceOrder, id: \.self) { Text(s.pat.label(for: $0)).tag($0) }
                    }
                    .pickerStyle(.menu).tint(Theme.accent)
                }
                PianoView(root: s.keyboard.rootNote, labels: labels(s), lit: model.litKey) { model.performKey($0) }
                    .frame(height: 120)
                HStack(alignment: .bottom, spacing: 10) {
                    ForEach(0..<4, id: \.self) { i in wheel(i, s) }
                }
                Text(model.midiDevices.isEmpty ? "No MIDI keyboard detected. Plug in a USB MIDI keyboard (or pair a Bluetooth one) and it connects automatically."
                     : "MIDI connected — \(model.midiDevices.joined(separator: ", "))")
                    .font(.caption).foregroundStyle(model.midiDevices.isEmpty ? Theme.dim : Theme.green)
            }
        }
    }

    private func keySummary(_ s: DrumSession) -> String {
        let n = s.keyboard.transportKeys.count + s.savedLoops.filter { $0.midiNote != nil }.count
        return n == 0 ? "virtual piano" : "\(n) key\(n == 1 ? "" : "s") assigned"
    }

    private func labels(_ s: DrumSession) -> [Int: String] {
        var out: [Int: String] = [:]
        for (n, t) in s.keyboard.transportKeys { out[n] = t.label }
        for lp in s.savedLoops { if let n = lp.midiNote { out[n] = String(lp.name.prefix(6)) } }
        return out
    }

    private func wheel(_ i: Int, _ s: DrumSession) -> some View {
        VStack(spacing: 4) {
            Text(i < 2 ? "Wheel \(i + 1)" : "Dial \(i - 1)").font(.caption2.weight(.semibold)).foregroundStyle(Theme.dim)
            Picker("Target", selection: Binding(get: { s.keyboard.wheelTargets[i] }, set: { s.keyboard.wheelTargets[i] = $0; model.changed(program: false) })) {
                ForEach(WheelTarget.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.menu).tint(Theme.accent).font(.caption2).labelsHidden()
            VerticalSlider(value: Binding(get: { model.wheelValues[i] }, set: { model.setWheel(i, $0) }), range: 0...1, tint: Theme.pink)
                .frame(height: 90)
        }
        .frame(maxWidth: .infinity)
    }
}
