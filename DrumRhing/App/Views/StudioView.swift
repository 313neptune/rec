import DrumRhingCore
import SwiftUI

struct StudioView: View {
    @EnvironmentObject var model: StudioModel
    @Environment(\.horizontalSizeClass) var sizeClass

    var narrow: Bool { sizeClass == .compact }

    var body: some View {
        let s = model.session
        ScrollView {
            VStack(spacing: 14) {
                header(s)
                transport(s)
                OrbitView().frame(height: narrow ? 220 : 300)
                sequencer(s)
                grooveControls(s)
                PhraseSection()
            }
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    // MARK: Header

    private func header(_ s: DrumSession) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(s.starter ? "STARTER GROOVE" : (s.loop != nil ? "ON THE PLATTER" : "NO TAKE"))
                        .font(.caption2.weight(.bold)).foregroundStyle(Theme.accent)
                    Text(s.loop != nil ? s.title : "Ready to record").font(.title2.weight(.bold)).foregroundStyle(Theme.text)
                    Text("\(s.loop != nil ? fmtBPM(s.bpm) : "—") BPM · \(s.settings.timeSignatureLabel) · \(s.loop.map { "\($0.bars) bar\($0.bars == 1 ? "" : "s")" } ?? "0 bars")")
                        .font(.subheadline.monospacedDigit()).foregroundStyle(Theme.dim)
                }
                Spacer()
                HStack(spacing: 6) {
                    Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                        .pill().disabled(s.undoStack.isEmpty).accessibilityLabel("Undo")
                    Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                        .pill().disabled(s.redoStack.isEmpty).accessibilityLabel("Redo")
                }
            }
            if s.starter {
                HStack {
                    Text("Starter tempo").font(.caption).foregroundStyle(Theme.dim)
                    Stepper(value: Binding(get: { s.bpm }, set: { model.changeStarterTempo($0) }), in: 40...240, step: 1) {
                        Text("\(fmtBPM(s.bpm)) BPM").font(.subheadline.monospacedDigit())
                    }
                    Button("Tap tempo") { model.tapTempo() }.pill()
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Button { model.toggleRecord(.beat) } label: { Label(model.recMode == .beat ? "Finish take" : "Record take", systemImage: "record.circle") }
                        .pill(prominent: true)
                    Button { model.guardTakeChange { model.importingAudio = true } } label: { Label("Import audio", systemImage: "waveform") }.pill()
                    Button { model.importingProject = true } label: { Label("Open project", systemImage: "folder") }.pill()
                    if s.loop == nil { Button { model.loadStarter() } label: { Label("Starter groove", systemImage: "sparkles") }.pill() }
                }
            }
        }
    }

    // MARK: Transport

    private func transport(_ s: DrumSession) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Button { model.togglePlay() } label: {
                    Label(model.isPlaying ? "Stop" : (model.pausePoint != nil ? "Resume" : "Play groove"),
                          systemImage: model.isPlaying ? "stop.fill" : "play.fill").frame(maxWidth: .infinity)
                }
                .pill(prominent: true).disabled(s.loop == nil)
                if model.isPlaying && model.recMode == nil {
                    Button { model.pause() } label: { Label("Pause", systemImage: "pause.fill") }.pill()
                }
            }
            Picker("Monitor", selection: Binding(get: { model.source }, set: { model.setSource($0) })) {
                ForEach(DeskSource.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(s.loop == nil)
        }
    }

    // MARK: Step sequencer

    private func sequencer(_ s: DrumSession) -> some View {
        Card(title: "Step sequencer") {
            if let lp = s.loop, s.pat.grid > 0 {
                let size = s.pageSize(narrow: narrow)
                let total = s.pat.grid
                let lastPage = max(0, (total + size - 1) / size - 1)
                let page = min(max(0, s.page), lastPage)
                let first = page * size
                let count = min(total - first, size)
                let group = max(1, s.settings.subdivision)
                VStack(spacing: 6) {
                    HStack {
                        Text("Tap a step to edit. Tap a sound to play it.").font(.caption).foregroundStyle(Theme.dim)
                        Spacer()
                        Button { model.edit { $0.page = max(0, page - 1) } } label: { Image(systemName: "chevron.left") }
                            .pill().disabled(page == 0).accessibilityLabel("Previous steps")
                        Text("\(first + 1)–\(first + count) / \(total)").font(.caption.monospacedDigit()).foregroundStyle(Theme.dim)
                        Button { model.edit { $0.page = min(lastPage, page + 1) } } label: { Image(systemName: "chevron.right") }
                            .pill().disabled(page >= lastPage).accessibilityLabel("Next steps")
                    }
                    StepHeader(first: first, count: count, group: group, beatsPerBar: lp.beatsPerBar)
                    VStack(spacing: 6) {
                        ForEach(Array(s.pat.voiceOrder.enumerated()), id: \.element) { index, id in
                            StepRow(voice: id, colorIndex: index, first: first, count: count, group: group)
                        }
                    }
                    .overlay(alignment: .topLeading) { StepPlayhead(first: first, count: count) }
                }
            } else {
                Text("Record or import a beat in Capture to build a pattern.").font(.footnote).foregroundStyle(Theme.dim)
            }
        }
    }

    // MARK: Groove

    private func grooveControls(_ s: DrumSession) -> some View {
        Card(title: "Groove controls") {
            VStack(spacing: 10) {
                ParamSlider(label: "Swing", value: Binding(get: { s.pat.swing }, set: { s.pat.swing = $0; model.changed() }),
                            range: 0...1, step: 0.01, format: pct, onBegin: { s.pushUndo() })
                ParamSlider(label: "Humanize", value: Binding(get: { s.pat.humanize }, set: { s.pat.humanize = $0; model.changed() }),
                            range: 0...1, step: 0.01, format: pct, onBegin: { s.pushUndo() })
                HStack(spacing: 8) {
                    Button { model.writeFill(narrow: narrow) } label: { Label("Add a fill", systemImage: "sparkle") }.pill()
                    Button { model.returnFill() } label: { Label("Return", systemImage: "arrow.uturn.left") }.pill().disabled(!s.hasFill)
                    Button { model.toggleRansom() } label: { Label("Ransom Note", systemImage: "scissors") }.pill(active: s.pat.ransomNote)
                }
                .disabled(s.loop == nil)
            }
        }
    }
}

private struct StepHeader: View {
    let first: Int, count: Int, group: Int, beatsPerBar: Int
    var body: some View {
        HStack(spacing: 3) {
            Color.clear.frame(width: 74, height: 12)
            ForEach(first..<(first + count), id: \.self) { s in
                Text(s % group == 0 ? String(1 + (s / group) % max(1, beatsPerBar)) : "·")
                    .font(.caption2.monospacedDigit()).foregroundStyle(Theme.dim).frame(maxWidth: .infinity)
            }
        }
    }
}

private struct StepRow: View {
    @EnvironmentObject var model: StudioModel
    let voice: Int, colorIndex: Int, first: Int, count: Int, group: Int

    var body: some View {
        let s = model.session
        let color = Theme.voice(colorIndex)
        let enabled = s.pat.naturalSamples[voice] != nil
        HStack(spacing: 3) {
            Button { model.padHit(voice) } label: {
                HStack(spacing: 5) {
                    Circle().fill(color).frame(width: 8, height: 8)
                    Text(s.pat.label(for: voice)).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                }
                .frame(width: 74, height: 34, alignment: .leading).padding(.leading, 6)
                .background(Theme.panel2, in: RoundedRectangle(cornerRadius: 7))
                .foregroundStyle(Theme.text)
            }
            .buttonStyle(.plain).disabled(!enabled)
            .accessibilityLabel("Play \(s.pat.label(for: voice))")
            ForEach(first..<(first + count), id: \.self) { step in
                StepCell(on: s.cellIsOn(voice: voice, step: step), color: color, shaded: (step / group) % 2 == 1, step: step) {
                    model.editStep(voice: voice, step: step)
                }
                .disabled(!enabled)
                .accessibilityLabel("\(s.pat.label(for: voice)) step \(step + 1)")
            }
        }
    }
}

private struct StepCell: View {
    let on: Bool, color: Color, shaded: Bool, step: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            RoundedRectangle(cornerRadius: 5)
                .fill(on ? color : (shaded ? Theme.panel2.opacity(0.65) : Theme.panel2))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Theme.border, lineWidth: 1))
                .frame(height: 34)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Outlines the step column that is currently sounding.
private struct StepPlayhead: View {
    @EnvironmentObject var model: StudioModel
    let first: Int, count: Int

    var body: some View {
        GeometryReader { geo in
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !model.isPlaying)) { _ in
                let grid = max(1, model.session.pat.grid)
                let step = model.isPlaying ? (model.engineStatus.phase.map { Int($0 * Double(grid)) } ?? -1) : -1
                let cellW = (geo.size.width - 77 - CGFloat(count) * 3) / CGFloat(max(1, count))
                if step >= first && step < first + count {
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(Theme.text, lineWidth: 2)
                        .frame(width: cellW, height: geo.size.height)
                        .offset(x: 77 + CGFloat(step - first) * (cellW + 3))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Phrase punch

struct PhraseSection: View {
    @EnvironmentObject var model: StudioModel

    var body: some View {
        let s = model.session
        Card(title: "Phrase punch", subtitle: "\(s.phrase.phraseOrder.count) sample\(s.phrase.phraseOrder.count == 1 ? "" : "s") · \(s.phrase.hits.count) placed", collapsible: true, expanded: false) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Punch in and out as the beat rolls. Drag a clip to move it, or select it and nudge with − / +.")
                    .font(.caption).foregroundStyle(Theme.dim)
                HStack {
                    Button { model.toggleRecord(.phrase) } label: {
                        Label(model.recMode == .phrase ? "Punch out" : "Punch in", systemImage: model.recMode == .phrase ? "stop.circle.fill" : "record.circle")
                    }
                    .pill(prominent: model.recMode != .phrase, danger: model.recMode == .phrase)
                    .disabled(s.loop == nil || model.recMode == .beat)
                    Text(model.recMode == .phrase ? "Recording phrase… \(timeString(model.recSeconds))" : "Record a phrase")
                        .font(.caption.monospacedDigit()).foregroundStyle(Theme.dim)
                }
                if let e = model.phraseError { MessageText(text: e, error: true) }
                if s.loop != nil {
                    PhraseLaneView().frame(height: max(90, 26 + CGFloat(max(1, s.phrase.hits.count)) * 48))
                    HStack {
                        Button { model.nudgeClip(-1) } label: { Image(systemName: "minus") }.pill().disabled(model.selectedClip == nil)
                        Text(clipLabel(s)).font(.caption.monospacedDigit()).foregroundStyle(Theme.dim).frame(maxWidth: .infinity)
                        Button { model.nudgeClip(1) } label: { Image(systemName: "plus") }.pill().disabled(model.selectedClip == nil)
                    }
                    controls(s)
                }
                ForEach(s.phrase.phraseOrder, id: \.self) { id in PhraseCard(id: id) }
                if s.phrase.phraseOrder.isEmpty { Text("No phrases yet — record one above.").font(.caption).foregroundStyle(Theme.dim) }
            }
        }
    }

    private func clipLabel(_ s: DrumSession) -> String {
        guard let i = model.selectedClip, s.phrase.hits.indices.contains(i), let ph = s.phrase.phrases[s.phrase.hits[i].id] else { return "Select a clip" }
        return "\(ph.name) · " + String(format: "%.2f s", s.phrasePosition(s.phrase.hits[i].time))
    }

    @ViewBuilder private func controls(_ s: DrumSession) -> some View {
        VStack(spacing: 8) {
            HStack {
                Text("Snap").font(.caption).foregroundStyle(Theme.dim)
                Picker("Snap", selection: Binding(get: { s.phrase.grid }, set: { s.phrase.grid = $0; model.changed() })) {
                    ForEach(CaptureSettings.phraseGrids, id: \.value) { Text($0.label).tag($0.value) }
                }
                .pickerStyle(.menu).tint(Theme.accent)
                Spacer()
                Picker("Phrase", selection: Binding(get: { model.phraseAddId ?? s.phrase.phraseOrder.last ?? -1 }, set: { model.phraseAddId = $0 })) {
                    ForEach(s.phrase.phraseOrder, id: \.self) { Text(s.phrase.phrases[$0]?.name ?? "Phrase").tag($0) }
                }
                .pickerStyle(.menu).tint(Theme.accent).disabled(s.phrase.phraseOrder.isEmpty)
            }
            HStack(spacing: 8) {
                Button(model.phraseMode == .add ? "Adding…" : "+ Add") { model.phraseMode = model.phraseMode == .add ? .select : .add }
                    .pill(active: model.phraseMode == .add).disabled(s.phrase.phraseOrder.isEmpty)
                Button(model.phraseMode == .erase ? "Erasing…" : "Erase") { model.phraseMode = model.phraseMode == .erase ? .select : .erase }
                    .pill(active: model.phraseMode == .erase)
                Spacer()
                Button { model.playPhrasesOnly() } label: { Label("Phrase", systemImage: "play.fill") }.pill().disabled(s.phrase.hits.isEmpty)
                Button { model.stopPhrasesOnly() } label: { Image(systemName: "stop.fill") }.pill()
            }
            ParamSlider(label: "Phrase level", value: Binding(get: { s.settings.phraseLevel }, set: { s.settings.phraseLevel = $0; model.changed() }), range: 0...1.5, step: 0.05, format: pct)
            ParamSlider(label: "Duck beat", value: Binding(get: { s.duckDepth }, set: { s.duckDepth = $0; model.changed() }), range: 0...1, step: 0.02, format: pct)
        }
    }
}

struct PhraseLaneView: View {
    @EnvironmentObject var model: StudioModel
    @State private var drag: (index: Int, start: Double, moved: Bool)?

    var body: some View {
        GeometryReader { geo in
            let s = model.session
            ZStack {
                Canvas { ctx, size in draw(ctx, size, s) }
                PlayheadOverlay(color: Theme.phrase, follow: \.phraseAnchor)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in changed(g, width: geo.size.width) }
                .onEnded { g in ended(g, width: geo.size.width) })
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityLabel("Phrase lane")
    }

    private func time(_ x: CGFloat, _ width: CGFloat) -> Double {
        (model.session.loop?.loopDuration ?? 1) * Double(max(0, min(1, x / max(1, width))))
    }

    private func changed(_ g: DragGesture.Value, width: CGFloat) {
        guard let lp = model.session.loop else { return }
        if drag == nil {
            let row = Int((g.startLocation.y - 23) / 48)
            if model.phraseMode == .select, model.session.phrase.hits.indices.contains(row) {
                model.phraseLaneTap(time: time(g.startLocation.x, width), row: row)
                if model.selectedClip == row {
                    drag = (row, model.session.phrasePosition(model.session.phrase.hits[row].time), false)
                }
            }
            if drag == nil { drag = (-1, 0, false) }
            return
        }
        guard let d = drag, d.index >= 0 else { return }
        let dx = g.location.x - g.startLocation.x
        if abs(dx) < 2 && !d.moved { return }
        drag = (d.index, d.start, true)
        model.movePhrase(d.index, to: d.start + Double(dx / max(1, width)) * lp.loopDuration)
    }

    private func ended(_ g: DragGesture.Value, width: CGFloat) {
        defer { drag = nil }
        if let d = drag, d.index >= 0 { return }
        let row = Int((g.location.y - 23) / 48)
        model.phraseLaneTap(time: time(g.location.x, width), row: row)
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize, _ s: DrumSession) {
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(hex: 0x101015)))
        guard let lp = s.loop else { return }
        let beats = lp.bars * lp.beatsPerBar
        let w = size.width
        for b in 0..<beats {
            let x = w * CGFloat(b) / CGFloat(beats)
            ctx.fill(Path(CGRect(x: x, y: 16, width: 1, height: size.height - 16)),
                     with: .color(b % lp.beatsPerBar == 0 ? Color(hex: 0x676573) : Color(hex: 0x353640)))
            if w / CGFloat(beats) > 25 || b % lp.beatsPerBar == 0 {
                ctx.draw(Text("\(b + 1)").font(.system(size: 10, design: .monospaced)).foregroundColor(Color(hex: 0xB8B7C3)),
                         at: CGPoint(x: x + 3, y: 8), anchor: .leading)
            }
        }
        let dur = lp.loopDuration
        for (i, hit) in s.phrase.hits.enumerated() {
            let y = 23 + CGFloat(i) * 48
            let t = s.phrasePosition(hit.time)
            let x = CGFloat(t / dur) * w
            let len = min(w, max(22, CGFloat(s.phraseRegionLen(hit.id) / dur) * w))
            let color = model.selectedClip == i ? Color(hex: 0xFFD3A1) : Color(hex: 0x90A6EC)
            let name = s.phrase.phrases[hit.id]?.name ?? "Phrase"
            func block(_ left: CGFloat, _ width: CGFloat) {
                let r = CGRect(x: left, y: y, width: width, height: 42)
                ctx.fill(Path(roundedRect: r, cornerRadius: 4), with: .color(color))
                ctx.fill(Path(CGRect(x: left + 2, y: y + 3, width: 2, height: 36)), with: .color(Color(hex: 0x161119)))
                if width > 34 {
                    var c = ctx; c.clip(to: Path(r))
                    c.draw(Text(name).font(.system(size: 12, weight: .bold)).foregroundColor(Color(hex: 0x161119)), at: CGPoint(x: left + 9, y: y + 21), anchor: .leading)
                }
            }
            block(x, min(len, w - x))
            if x + len > w { block(0, x + len - w) }
        }
    }
}

struct PhraseCard: View {
    @EnvironmentObject var model: StudioModel
    let id: Int
    @State private var expanded = false

    var body: some View {
        let s = model.session
        if let ph = s.phrase.phrases[id] {
            let index = s.phrase.phraseOrder.firstIndex(of: id) ?? 0
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Circle().fill(Theme.voice(index)).frame(width: 10, height: 10)
                    TextField("Name", text: Binding(get: { ph.name }, set: { s.phrase.phrases[id]?.name = $0.isEmpty ? ph.name : $0; model.changed(program: false) }))
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                    WaveformView(buffer: ph.buffer, color: Theme.voice(index), height: 34).frame(width: 90)
                    Button { model.previewPhrase(id) } label: { Image(systemName: "play.fill") }.pill().accessibilityLabel("Audition \(ph.name)")
                    Button { expanded.toggle() } label: { Image(systemName: "slider.horizontal.3") }.pill().accessibilityLabel("Edit \(ph.name)")
                    Button { s.removePhrase(id); model.selectedClip = nil; model.changed() } label: { Image(systemName: "xmark") }.pill(danger: true).accessibilityLabel("Remove \(ph.name)")
                }
                if expanded {
                    let p = Binding<PhraseParams>(get: { s.phrase.params[id] ?? PhraseParams() }, set: { s.phrase.params[id] = $0; model.changed() })
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        ParamSlider(label: "Trim start", value: p.startOff, range: 0...0.9, format: pct)
                        ParamSlider(label: "Trim end", value: p.dec, range: 0.1...1, format: pct)
                        ParamSlider(label: "Pitch", value: p.pitch, range: -12...12, step: 1, format: { String(format: "%+.0f st", $0) })
                        ParamSlider(label: "Attack", value: p.atk, range: 0...0.3, step: 0.005, format: { "\(Int($0 * 1000)) ms" })
                        ParamSlider(label: "Pan L↔R", value: p.pan, range: -1...1, step: 0.05, format: { String(format: "%+.2f", $0) })
                        ParamSlider(label: "Level", value: p.lvl, range: 0...1.5, step: 0.02, format: pct)
                    }
                    Toggle("Reverse", isOn: p.reverse).tint(Theme.accent).font(.caption)
                }
            }
            .padding(10)
            .background(Theme.panel2.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

func timeString(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
