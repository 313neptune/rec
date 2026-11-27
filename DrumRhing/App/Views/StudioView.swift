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
        Card(title: "Phrase punch", subtitle: "\(s.phrase.phraseOrder.count) sample\(s.phrase.phraseOrder.count == 1 ? "" : "s") · \(s.phrase.hits.count) placed", collapsible: true, isOpen: $model.phraseOpen) {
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
                Toggle(isOn: $model.cleanBleed) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Remove beat bleed").font(.subheadline)
                        Text("Playing through the speaker? The mic hears the beat. After you punch out, the exact beat the app played is subtracted from your phrase. Playback isn't touched.")
                            .font(.caption2).foregroundStyle(Theme.dim)
                    }
                }
                .tint(Theme.accent)
                .disabled(model.recMode == .phrase)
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
    /// Clip being dragged: its index and where it started.
    @State private var drag: (index: Int, start: Double)?

    static let top: CGFloat = 23, rowH: CGFloat = 48

    var body: some View {
        GeometryReader { geo in
            let s = model.session
            ZStack {
                Canvas { ctx, size in draw(ctx, size, s) }
                // Follows whatever is playing (beat or phrases), so it always moves with the groove.
                PlayheadOverlay(color: Theme.phrase)
            }
            .contentShape(Rectangle())
            .onTapGesture { p in
                model.phraseLaneTap(time: time(p.x, geo.size.width), row: row(p.y))
            }
            .highPriorityGesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { g in dragChanged(g, width: geo.size.width) }
                    .onEnded { _ in drag = nil }
            )
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityLabel("Phrase lane. Tap a clip to select it, drag it to move it.")
    }

    private func row(_ y: CGFloat) -> Int { Int(((y - Self.top) / Self.rowH).rounded(.down)) }

    private func time(_ x: CGFloat, _ width: CGFloat) -> Double {
        (model.session.loop?.loopDuration ?? 1) * Double(max(0, min(1, x / max(1, width))))
    }

    private func dragChanged(_ g: DragGesture.Value, width: CGFloat) {
        guard let lp = model.session.loop, model.phraseMode == .select else { return }
        if drag == nil {
            let r = row(g.startLocation.y)
            guard model.session.phrase.hits.indices.contains(r) else { return }
            model.selectedClip = r
            drag = (r, model.session.phrasePosition(model.session.phrase.hits[r].time))
        }
        guard let d = drag else { return }
        let dx = g.location.x - g.startLocation.x
        model.movePhrase(d.index, to: d.start + Double(dx / max(1, width)) * lp.loopDuration)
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
        if s.phrase.hits.isEmpty {
            ctx.draw(Text("Punch in to record a phrase over the beat").font(.caption).foregroundColor(Theme.dim),
                     at: CGPoint(x: w / 2, y: (size.height + 16) / 2))
            return
        }
        let dur = lp.loopDuration
        for (i, hit) in s.phrase.hits.enumerated() {
            guard let ph = s.phrase.phrases[hit.id] else { continue }
            let par = s.phrase.params[hit.id] ?? PhraseParams()
            let y = Self.top + CGFloat(i) * Self.rowH
            let x = CGFloat(s.phrasePosition(hit.time) / dur) * w
            let len = min(w, max(22, CGFloat(s.phraseRegionLen(hit.id) / dur) * w))
            let selected = model.selectedClip == i
            let fill = selected ? Color(hex: 0xFFD3A1) : Color(hex: 0x90A6EC)
            // Waveform of the trimmed region, drawn across the clip.
            let src = ph.buffer
            let a = Int(Double(src.frameCount) * max(0, min(0.95, par.startOff)))
            let bEnd = Int(Double(src.frameCount) * max(par.startOff + 0.02, min(1, par.dec)))
            let region = src.slice(start: a, count: max(1, bEnd - a))
            let cols = max(1, Int(len))
            let pk = region.peaks(columns: cols)
            func block(_ left: CGFloat, _ width: CGFloat, from col0: Int) {
                guard width > 0 else { return }
                let r = CGRect(x: left, y: y, width: width, height: 42)
                ctx.fill(Path(roundedRect: r, cornerRadius: 5), with: .color(fill.opacity(0.35)))
                var c = ctx
                c.clip(to: Path(r))
                var wave = Path()
                let mid = y + 21
                for k in 0..<Int(width) where col0 + k < cols {
                    let px = left + CGFloat(k) + 0.5
                    wave.move(to: CGPoint(x: px, y: mid - CGFloat(pk.maxs[col0 + k]) * 19))
                    wave.addLine(to: CGPoint(x: px, y: mid - CGFloat(pk.mins[col0 + k]) * 19 + 0.5))
                }
                c.stroke(wave, with: .color(fill), lineWidth: 1)
                c.stroke(Path(roundedRect: r, cornerRadius: 5), with: .color(fill), lineWidth: selected ? 2 : 1)
            }
            let first = min(len, w - x)
            block(x, first, from: 0)
            if x + len > w { block(0, x + len - w, from: Int(first)) }
            // Start handle + name: the part you grab and move.
            ctx.fill(Path(roundedRect: CGRect(x: x, y: y, width: 5, height: 42), cornerRadius: 2), with: .color(fill))
            ctx.draw(Text(ph.name).font(.system(size: 11, weight: .bold)).foregroundColor(Theme.text),
                     at: CGPoint(x: min(x + 9, w - 60), y: y + 8), anchor: .leading)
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
