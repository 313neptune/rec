import DrumRhingCore
import SwiftUI
import UIKit

struct WaveMarker {
    var time: Double
    var color: Color
    var width: CGFloat = 2
}

/// Min/max waveform with vertical hit markers (Drum Rhing's drawWave).
struct WaveformView: View {
    let buffer: AudioBuffer?
    var markers: [WaveMarker] = []
    var color: Color = Theme.wave
    var height: CGFloat = 90

    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Theme.waveBG))
            guard let b = buffer, b.frameCount > 0 else { return }
            let cols = max(1, Int(size.width))
            let pk = b.peaks(columns: cols)
            let mid = size.height / 2
            var path = Path()
            for x in 0..<cols {
                path.move(to: CGPoint(x: CGFloat(x) + 0.5, y: mid - CGFloat(pk.maxs[x]) * mid * 0.88))
                path.addLine(to: CGPoint(x: CGFloat(x) + 0.5, y: mid - CGFloat(pk.mins[x]) * mid * 0.88 + 0.5))
            }
            ctx.stroke(path, with: .color(color), lineWidth: 1)
            let dur = b.duration
            guard dur > 0 else { return }
            for m in markers {
                let x = min(size.width - 1, CGFloat(m.time / dur) * size.width)
                var p = Path(); p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height))
                ctx.stroke(p, with: .color(m.color), lineWidth: m.width)
            }
        }
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// Animated playhead line driven by the engine clock.
struct PlayheadOverlay: View {
    @EnvironmentObject var model: StudioModel
    var color: Color = Theme.accent
    /// Which layer's anchor to follow; nil = whichever drives the clock.
    var follow: KeyPath<EngineStatus, Double?>? = nil

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !model.isPlaying)) { _ in
            Canvas { ctx, size in
                let st = model.engineStatus
                var phase: Double?
                if let kp = follow {
                    if let a = st[keyPath: kp], st.loopFrames > 0 {
                        let v = (Double(st.frame) - a).truncatingRemainder(dividingBy: st.loopFrames)
                        phase = (v < 0 ? v + st.loopFrames : v) / st.loopFrames
                    }
                } else { phase = st.phase }
                guard let ph = phase else { return }
                let x = CGFloat(ph) * size.width
                var p = Path(); p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height))
                ctx.stroke(p, with: .color(color.opacity(0.85)), lineWidth: 2)
            }
        }
        .allowsHitTesting(false)
    }
}

/// The spinning record ("rhythm orbit"): each hit is an arc on its sound's groove ring.
struct OrbitView: View {
    @EnvironmentObject var model: StudioModel

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { tl in
            Canvas { c, size in
                draw(c, size: size, now: tl.date.timeIntervalSinceReferenceDate)
            }
        }
        .accessibilityLabel("Rhythm orbit")
    }

    private func draw(_ c: GraphicsContext, size: CGSize, now: Double) {
        let s = model.session
        let st = model.engineStatus
        let phase = st.phase ?? 0
        let w = size.width, h = size.height
        let r = min(w * 0.423, h * 0.54)
        let tau = 2 * Double.pi
        let rotation = (now / 12).truncatingRemainder(dividingBy: 1) * tau
        var g = c
        g.translateBy(x: w / 2, y: h / 2)
        g.rotate(by: .radians(-0.17))
        g.scaleBy(x: 1, y: 0.72)
        func circle(_ rad: Double) -> Path { Path(ellipseIn: CGRect(x: -rad, y: -rad, width: rad * 2, height: rad * 2)) }
        func arc(_ rad: Double, _ a: Double, _ b: Double) -> Path {
            var p = Path(); p.addArc(center: .zero, radius: rad, startAngle: .radians(a), endAngle: .radians(b), clockwise: false); return p
        }
        let disc = Gradient(stops: [.init(color: Color(hex: 0x14151A), location: 0), .init(color: Color(hex: 0x292C35), location: 0.34),
                                    .init(color: Color(hex: 0x0D0C13), location: 0.48), .init(color: Color(hex: 0x252733), location: 0.72),
                                    .init(color: Color(hex: 0x16171E), location: 1)])
        g.fill(circle(r), with: .linearGradient(disc, startPoint: CGPoint(x: -r, y: -r), endPoint: CGPoint(x: r, y: r)))
        g.stroke(circle(r), with: .color(Color(hex: 0x878997)), lineWidth: 1.1)
        for i in stride(from: 0, to: 90, by: 3) {
            let rad = r * (0.31 + Double(i) * 0.00742)
            let bright = i % 7 == 0
            g.stroke(circle(rad), with: .color(Color(hex: 0x777884).opacity(bright ? 0.4 : 0.2)), lineWidth: max(0.4, r * 0.003))
            for angle in [-1.07, 2.04] {
                let v = angle + 0.07 * sin(rad * 0.07 + rotation)
                g.stroke(arc(rad, v - 0.32, v + 0.32), with: .color(Color(hex: 0xB2AFCC).opacity(bright ? 0.6 : 0.36)), lineWidth: 0.8)
            }
        }
        var label = g
        label.rotate(by: .radians(rotation))
        label.fill(circle(r * 0.301), with: .color(Color(hex: 0xF1B967)))
        var lower = label
        lower.clip(to: circle(r * 0.3))
        lower.fill(Path(CGRect(x: -r * 0.3, y: 0, width: r * 0.6, height: r * 0.32)), with: .color(Color(hex: 0xE76B43)))
        label.draw(Text("DRUM RHING").font(.system(size: max(6, r * 0.079), weight: .bold)).foregroundColor(Color(hex: 0x1F1820)),
                   at: CGPoint(x: 0, y: -r * 0.074))
        label.fill(circle(r * 0.038), with: .color(Color(hex: 0x40392F)))
        label.fill(circle(r * 0.019), with: .color(.black))
        if let lp = s.loop, lp.loopDuration > 0 {
            let voices = s.pat.voiceOrder
            let grid = max(1, s.pat.grid)
            for o in s.pat.classified where !o.muted {
                let j = voices.firstIndex(of: o.voice) ?? 0
                let a = tau * (o.time / lp.loopDuration - phase) - Double.pi / 2
                let rad = r * (0.91 - 0.46 * Double(j) / Double(max(1, voices.count)))
                g.stroke(arc(rad, a, a + min(0.19, tau / Double(grid) * 0.7)), with: .color(Theme.voice(j)), lineWidth: max(1.4, r * 0.014))
            }
        }
    }
}

/// Vertical fader (for the 7-band EQ and the mod wheels).
struct VerticalSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var tint: Color = Theme.accent
    var onBegin: (() -> Void)? = nil
    @State private var dragging = false

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let f = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
            ZStack(alignment: .bottom) {
                Capsule().fill(Theme.panel2).frame(width: 6)
                Capsule().fill(tint).frame(width: 6, height: max(0, CGFloat(f) * h))
                Circle().fill(Theme.text).frame(width: 22, height: 22)
                    .offset(y: -CGFloat(f) * (h - 22))
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                if !dragging { dragging = true; onBegin?() }
                let frac = 1 - min(1, max(0, (g.location.y - 11) / max(1, h - 22)))
                value = range.lowerBound + Double(frac) * (range.upperBound - range.lowerBound)
            }.onEnded { _ in dragging = false })
        }
    }
}

/// 25-key on-screen piano (C to C two octaves up).
struct PianoView: View {
    let root: Int
    let labels: [Int: String]
    let lit: Int?
    let tap: (Int) -> Void

    private static let whiteSteps = [0, 2, 4, 5, 7, 9, 11]
    private static let blackSteps: [Int: Int] = [1: 0, 3: 1, 6: 3, 8: 4, 10: 5]

    var body: some View {
        GeometryReader { geo in
            let whites = (0..<25).filter { Self.whiteSteps.contains($0 % 12) }
            let ww = geo.size.width / CGFloat(whites.count)
            ZStack(alignment: .topLeading) {
                HStack(spacing: 0) {
                    ForEach(whites, id: \.self) { k in
                        key(root + k, white: true).frame(width: ww, height: geo.size.height)
                    }
                }
                ForEach(0..<25, id: \.self) { k in
                    if let before = Self.blackSteps[k % 12] {
                        let octave = k / 12
                        let whiteIndex = octave * 7 + before
                        key(root + k, white: false)
                            .frame(width: ww * 0.62, height: geo.size.height * 0.6)
                            .offset(x: ww * CGFloat(whiteIndex + 1) - ww * 0.31)
                    }
                }
            }
        }
    }

    private func fill(label: String?, lit: Bool, white: Bool) -> Color {
        if lit { return Theme.accent }
        guard let label else { return white ? Color(hex: 0xEDEAE2) : Color(hex: 0x1C1B1F) }
        let transport = label.hasPrefix("▶") || label.hasPrefix("■")
        let base = transport ? Color(hex: 0x5FD0FF) : Theme.pink
        return base.opacity(white ? 0.55 : 0.85)
    }

    @ViewBuilder private func key(_ note: Int, white: Bool) -> some View {
        let label = labels[note]
        let isLit = lit == note
        Button { tap(note) } label: {
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(fill(label: label, lit: isLit, white: white))
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.black.opacity(0.6), lineWidth: 1))
                Text(label ?? (note % 12 == 0 ? MIDINote.name(note) : ""))
                    .font(.system(size: 8, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.5)
                    .foregroundStyle(white ? Color.black.opacity(0.75) : Color.white.opacity(0.85))
                    .padding(.bottom, 4).padding(.horizontal, 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(MIDINote.name(note) + (label.map { " " + $0 } ?? ""))
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

struct StatTile: View {
    let value: String
    let label: String
    var body: some View {
        VStack(spacing: 2) {
            Text(value).font(.title3.monospacedDigit().weight(.semibold)).foregroundStyle(Theme.text)
            Text(label).font(.caption2).foregroundStyle(Theme.dim)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Theme.panel2, in: RoundedRectangle(cornerRadius: 8))
    }
}

struct MessageText: View {
    let text: String
    var error = false
    var body: some View {
        Text(text).font(.footnote)
            .foregroundStyle(error ? Theme.pink : Theme.dim)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background((error ? Theme.pink : Theme.accent).opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}
