import DrumRhingCore
import SwiftUI

struct ProjectsView: View {
    @EnvironmentObject var model: StudioModel

    var body: some View {
        let s = model.session
        ScrollView {
            VStack(spacing: 14) {
                Text("Save an editable session, render a WAV, or collect patterns in your loop bank.")
                    .font(.footnote).foregroundStyle(Theme.dim).frame(maxWidth: .infinity, alignment: .leading)
                exportCard(s)
                projectCard(s)
                bankCard(s)
                Button(role: .destructive) { model.clearTake() } label: { Label("Clear current take", systemImage: "trash") }
                    .pill(danger: true).frame(maxWidth: .infinity, alignment: .leading)
                    .disabled(s.loop == nil && s.raw == nil)
            }
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func exportCard(_ s: DrumSession) -> some View {
        Card(title: "Export & render", collapsible: true) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Button("Loop WAV") { model.export(.loop) }.pill()
                    Button("Pattern WAV") { model.export(.pattern) }.pill()
                    Button("Mix WAV") { model.export(.mix) }.pill(prominent: true)
                }
                .disabled(s.loop == nil || model.busy != nil)
                Divider().overlay(Theme.border)
                Text("Performance render — a long take of the whole mix. Pick a length, retarget the BPM, and set how much the pattern evolves: Static repeats the loop exactly; higher settings let hits drop out, ghost notes appear, dynamics breathe and timing drift. Density and dynamics only, never pitch.")
                    .font(.caption).foregroundStyle(Theme.dim)
                HStack {
                    Text("Length").font(.caption).foregroundStyle(Theme.dim)
                    Picker("Length", selection: $model.perfSeconds) {
                        ForEach([30, 60, 120, 180, 240], id: \.self) { Text(timeString(Double($0))).tag($0) }
                    }
                    .pickerStyle(.menu).tint(Theme.accent)
                    Spacer()
                    Text("BPM").font(.caption).foregroundStyle(Theme.dim)
                    TextField(fmtBPM(s.bpm), text: $model.perfBPMText)
                        .keyboardType(.decimalPad).textFieldStyle(.roundedBorder).frame(width: 80)
                }
                ParamSlider(label: "Static ↔ Evolve", value: $model.perfComplexity, range: 0...1, step: 0.02, format: pct)
                Button { model.renderPerformance() } label: { Label("Render performance WAV", systemImage: "waveform.badge.plus") }
                    .pill(prominent: true).disabled(s.loop == nil || model.busy != nil)
                if let p = model.progress { ProgressView(value: p).tint(Theme.accent) }
                if let m = model.perfMessage { MessageText(text: m) }
            }
        }
    }

    private func projectCard(_ s: DrumSession) -> some View {
        Card(title: "Project file", collapsible: true) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Save the whole project (recording, sounds, pattern, FX, saved loops & key assignments) to one file you can reload later — the same .drhing.json format as the web version.")
                    .font(.caption).foregroundStyle(Theme.dim)
                TextField("My Project", text: $model.projectName).textFieldStyle(.roundedBorder)
                HStack(spacing: 8) {
                    Button { model.saveProject() } label: { Label("Save project", systemImage: "square.and.arrow.down") }
                        .pill(prominent: true).disabled(model.busy != nil)
                    Button { model.importingProject = true } label: { Label("Load project", systemImage: "folder") }.pill()
                }
                if let m = model.projectMessage { MessageText(text: m, error: m.contains("failed")) }
            }
        }
    }

    private func bankCard(_ s: DrumSession) -> some View {
        Card(title: "Loop bank", subtitle: "\(s.savedLoops.count) saved", collapsible: true) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Saved loops are the full mix through the master chain. Assign a MIDI key to fire one; with sync on, a new loop waits for the current one to finish its cycle.")
                    .font(.caption).foregroundStyle(Theme.dim)
                HStack {
                    TextField("Loop \(s.savedLoops.count + 1)", text: $model.loopName).textFieldStyle(.roundedBorder)
                    Button("Save current pattern") { model.saveToBank() }.pill(prominent: true).disabled(s.loop == nil || model.busy != nil)
                }
                if s.savedLoops.isEmpty { Text("No loops saved yet.").font(.caption).foregroundStyle(Theme.dim) }
                ForEach(s.savedLoops) { lp in BankRow(loop: lp) }
            }
        }
    }
}

private struct BankRow: View {
    @EnvironmentObject var model: StudioModel
    let loop: SavedLoop
    @State private var keyText = ""

    var body: some View {
        let learning = model.learningLoop == loop.id
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(loop.name).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Spacer()
                Text(timeString(loop.buffer.duration)).font(.caption.monospacedDigit()).foregroundStyle(Theme.dim)
            }
            HStack(spacing: 6) {
                TextField("Key", text: $keyText)
                    .textFieldStyle(.roundedBorder).frame(width: 64)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    .onSubmit { model.setLoopKey(loop.id, text: keyText) }
                Button(learning ? "Play key…" : "Learn") { model.learningLoop = learning ? nil : loop.id; model.transcript = learning ? "MIDI learn off" : "Play a MIDI key to assign it to \"\(loop.name)\"" }
                    .pill(active: learning).disabled(model.midiDevices.isEmpty)
                Button {
                    if let i = model.session.savedLoops.firstIndex(where: { $0.id == loop.id }) {
                        model.session.savedLoops[i].syncLaunch.toggle(); model.changed(program: false)
                    }
                } label: { Image(systemName: loop.syncLaunch ? "arrow.triangle.2.circlepath" : "bolt") }
                    .pill(active: loop.syncLaunch)
                    .accessibilityLabel(loop.syncLaunch ? "Sync launch on" : "Sync launch off")
                Spacer()
                Button { model.playBank(loop.id) } label: { Image(systemName: "play.fill") }.pill().accessibilityLabel("Play \(loop.name)")
                Button { model.stopBank() } label: { Image(systemName: "stop.fill") }.pill().accessibilityLabel("Stop")
                Button { model.exportBank(loop.id) } label: { Image(systemName: "square.and.arrow.up") }.pill().accessibilityLabel("Export \(loop.name)")
                Button { model.deleteBank(loop.id) } label: { Image(systemName: "xmark") }.pill(danger: true).accessibilityLabel("Delete \(loop.name)")
            }
        }
        .padding(10)
        .background(Theme.panel2.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
        .onAppear { keyText = loop.midiKey ?? "" }
        .onChange(of: loop.midiNote) { _ in keyText = loop.midiKey ?? "" }
    }
}
