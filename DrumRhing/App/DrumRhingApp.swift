import DrumRhingCore
import SwiftUI
import UniformTypeIdentifiers

@main
struct DrumRhingApp: App {
    @StateObject private var model = StudioModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
        .onChange(of: phase) { p in
            UIApplication.shared.isIdleTimerDisabled = p == .active
            if p == .active { model.host.restart() }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: StudioModel

    var body: some View {
        TabView(selection: $model.tab) {
            StudioView().withTopBar().tabItem { Label("Studio", systemImage: "circle.circle") }.tag(AppTab.studio)
            CaptureView().withTopBar().tabItem { Label("Capture", systemImage: "mic") }.tag(AppTab.capture)
            SoundLabView().withTopBar().tabItem { Label("Sound lab", systemImage: "slider.vertical.3") }.tag(AppTab.sound)
            ProjectsView().withTopBar().tabItem { Label("Projects", systemImage: "folder") }.tag(AppTab.projects)
        }
        .background(Theme.bg.ignoresSafeArea())
        .fileImporter(isPresented: $model.importingAudio, allowedContentTypes: [.audio]) { result in
            if case .success(let url) = result { model.importAudio(url) }
        }
        .background(EmptyView().fileImporter(isPresented: $model.importingProject, allowedContentTypes: [.json, UTType(filenameExtension: "drhing") ?? .data, .data]) { result in
            if case .success(let url) = result { model.loadProject(url) }
        })
        .sheet(item: $model.share) { item in ShareSheet(url: item.url).ignoresSafeArea() }
        .alert(model.confirm?.title ?? "", isPresented: Binding(get: { model.confirm != nil }, set: { if !$0 { model.confirm = nil } }), presenting: model.confirm) { c in
            Button(c.action, role: .destructive) { c.run() }
            Button("Cancel", role: .cancel) {}
        } message: { c in Text(c.message) }
        .overlay {
            if let b = model.busy {
                VStack(spacing: 10) {
                    ProgressView().tint(Theme.accent)
                    Text(b).font(.subheadline).foregroundStyle(Theme.text)
                }
                .padding(20)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.border))
            }
        }
    }
}

/// Persistent strip: wordmark, transport, voice commands and the status / transcript line.
struct TopBar: View {
    @EnvironmentObject var model: StudioModel

    var body: some View {
        let s = model.session
        VStack(spacing: 4) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image("Logo").resizable().interpolation(.high).frame(width: 30, height: 30)
                        .clipShape(Circle())
                        .accessibilityHidden(true)
                    Text("Drum Rhing")
                        .font(.custom("Georgia-Italic", size: 21))
                        .kerning(-0.8)
                        .foregroundStyle(Theme.text)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Drum Rhing")
                if s.loop != nil {
                    Text("\(fmtBPM(s.bpm)) BPM").font(.caption.monospacedDigit()).foregroundStyle(Theme.dim)
                }
                Spacer()
                Button {
                    if model.recMode != nil { model.stopRecording() } else { model.togglePlay() }
                } label: {
                    Label(model.recMode != nil ? "Finish" : (model.isPlaying ? "Stop" : "Play"),
                          systemImage: model.recMode != nil ? "stop.circle.fill" : (model.isPlaying ? "stop.fill" : "play.fill"))
                        .font(.caption.weight(.semibold))
                }
                .pill(danger: model.recMode != nil)
                .disabled(s.loop == nil && model.recMode == nil)
                Button { model.toggleVoice() } label: {
                    Image(systemName: model.voiceActive ? "waveform.circle.fill" : "mic.circle")
                        .font(.title3).foregroundStyle(model.voiceActive ? Theme.green : Theme.text)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.voiceActive ? "Stop voice commands" : "Voice commands")
            }
            HStack {
                Text(model.statusLine)
                    .font(.caption2).foregroundStyle(Theme.dim).lineLimit(2)
                Spacer()
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }
}

extension View {
    /// Pins the shared top bar above this tab's own scroll view, so content starts below it
    /// instead of sliding underneath.
    func withTopBar() -> some View {
        safeAreaInset(edge: .top, spacing: 0) { TopBar() }
    }
}
