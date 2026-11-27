import SwiftUI

enum Theme {
    static let bg = Color(hex: 0x000000)
    static let panel = Color(hex: 0x0B0B0C)
    static let panel2 = Color(hex: 0x19191B)
    static let border = Color(hex: 0x38373A)
    static let text = Color(hex: 0xEAE7DF)
    static let dim = Color(hex: 0xAAA7A2)
    static let accent = Color(hex: 0xE8BD86)
    static let pink = Color(hex: 0xF28259)
    static let green = Color(hex: 0xC9BA8A)
    static let wave = Color(hex: 0xB4CEAC)
    static let waveBG = Color(hex: 0x111610)
    static let downbeat = Color(hex: 0xFFB300)
    static let marker = Color(hex: 0xFF2D78)
    static let phrase = Color(hex: 0xB86BFF)
    static let voiceColors: [Color] = ([0xFF895E, 0xE4BA72, 0x9BC7AB, 0x90B6CD, 0xB86BFF, 0xFF8C42, 0xFF5FA2, 0x5FD0FF] as [UInt32]).map { Color(hex: $0) }

    static func voice(_ index: Int) -> Color { voiceColors[((index % voiceColors.count) + voiceColors.count) % voiceColors.count] }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// A titled card, optionally collapsible, like the accordion sections of the web version.
struct Card<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    var collapsible = false
    @State var expanded = true
    /// When given, open/closed lives here (e.g. in the model) instead of view-local state, so it can
    /// never be reset by a re-render.
    var isOpen: Binding<Bool>? = nil
    @ViewBuilder var content: () -> Content

    private var open: Bool { isOpen?.wrappedValue ?? expanded }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                guard collapsible else { return }
                withAnimation(.easeInOut(duration: 0.15)) {
                    if let b = isOpen { b.wrappedValue.toggle() } else { expanded.toggle() }
                }
            } label: {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.headline).foregroundStyle(Theme.text)
                    if let subtitle { Text(subtitle).font(.caption).foregroundStyle(Theme.dim).lineLimit(1) }
                    Spacer()
                    if collapsible {
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                            .rotationEffect(.degrees(open ? 90 : 0)).foregroundStyle(Theme.dim)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!collapsible)
            if open { content() }
        }
        .padding(14)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.border, lineWidth: 1))
    }
}

struct PillButtonStyle: ButtonStyle {
    var prominent = false
    var active = false
    var danger = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 12).padding(.vertical, 9)
            .frame(minHeight: 40)
            .foregroundStyle(prominent ? Color.black : (danger ? Theme.pink : (active ? Color.black : Theme.text)))
            .background(prominent ? Theme.accent : (active ? Theme.green : Theme.panel2), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(danger ? Theme.pink.opacity(0.6) : Theme.border, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

extension View {
    func pill(prominent: Bool = false, active: Bool = false, danger: Bool = false) -> some View {
        buttonStyle(PillButtonStyle(prominent: prominent, active: active, danger: danger))
    }
}

/// Label + value readout + slider. `onBegin` fires once at the start of a drag (for undo).
struct ParamSlider: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 0.01
    var format: (Double) -> String = { String(format: "%.2f", $0) }
    var onBegin: (() -> Void)? = nil
    var onEnd: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label).font(.caption).foregroundStyle(Theme.dim)
                Spacer()
                Text(format(value)).font(.caption.monospacedDigit()).foregroundStyle(Theme.text)
            }
            Slider(value: $value, in: range, step: step, onEditingChanged: { editing in
                if editing { onBegin?() } else { onEnd?() }
            })
            .tint(Theme.accent)
        }
    }
}

func pct(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
