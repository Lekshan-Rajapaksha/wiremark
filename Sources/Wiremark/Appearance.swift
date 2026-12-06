import AppKit
import SwiftUI

enum Ink {
    static let canvas = Color(white: 0.022)
    static let sidebar = Color(white: 0.037)
    static let panel = Color(white: 0.067)
    static let inset = Color(white: 0.039)
    static let line = Color(white: 0.152)
    static let text = Color(white: 0.961)
    static let muted = Color(white: 0.685)
    static let dim = Color(white: 0.55)
    static let mint = Color(red: 0.39, green: 0.90, blue: 0.74)
    static let amber = Color(red: 1.00, green: 0.75, blue: 0.51)
    static let blue = Color(red: 0.68, green: 0.75, blue: 1.00)
}

struct PanelModifier: ViewModifier {
    var padding: CGFloat
    var tint: Color
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tint, in: RoundedRectangle(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16).strokeBorder(
                    LinearGradient(colors: [Color.white.opacity(0.12), Color.white.opacity(0.062)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1
                )
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    func panel(padding: CGFloat = 20, tint: Color = Ink.panel) -> some View {
        modifier(PanelModifier(padding: padding, tint: tint))
    }
}

struct GlassSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var radius: CGFloat = 11

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        if #available(macOS 26, *), !reduceTransparency {
            content.glassEffect(.regular.tint(Color(white: 0.13).opacity(0.24)), in: shape)
        } else {
            content
                .background(Ink.panel, in: shape)
                .overlay { shape.strokeBorder(Color.white.opacity(0.13)).allowsHitTesting(false) }
        }
    }
}

struct GlassCluster<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ViewBuilder var content: Content

    var body: some View {
        if #available(macOS 26, *), !reduceTransparency {
            GlassEffectContainer(spacing: 5) { content }
        } else {
            content
        }
    }
}

struct FilterTabs<Value: Hashable>: View {
    let title: String
    var values: [Value]
    var selection: Value
    var label: (Value) -> String
    var symbol: ((Value) -> String)? = nil
    var select: (Value) -> Void

    @FocusState private var focused: Value?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(values, id: \.self) { value in
                let selected = value == selection
                Button {
                    select(value)
                } label: {
                    HStack(spacing: 5) {
                        if let symbol {
                            Image(systemName: symbol(value)).font(.system(size: 11, weight: .semibold))
                        }
                        Text(label(value)).font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 27)
                    .foregroundStyle(selected ? Ink.text : Ink.muted)
                    .background(selected ? Color.white.opacity(0.12) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 7))
                    .overlay {
                        if selected {
                            RoundedRectangle(cornerRadius: 7).strokeBorder(Color.white.opacity(0.15))
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .focused($focused, equals: value)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .fixedSize()
        .padding(3)
        .modifier(GlassSurface())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .onMoveCommand { direction in
            guard let index = values.firstIndex(of: focused ?? selection) else { return }
            let step: Int
            switch direction {
            case .left: step = -1
            case .right: step = 1
            default: return
            }
            let next = values[(index + step + values.count) % values.count]
            select(next)
            focused = next
        }
    }
}

struct Eyebrow: View {
    let text: String
    var color: Color = Ink.dim

    init(_ text: String, color: Color = Ink.dim) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .tracking(1.3)
            .foregroundStyle(color)
    }
}

struct PanelHeading: View {
    var title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Ink.text)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle).font(.system(size: 12)).foregroundStyle(Ink.muted)
            }
        }
    }
}

struct Metric: View {
    var title: String
    var value: String
    var icon: String? = nil
    var color: Color = Ink.text
    var valueSize: CGFloat = 26

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon).foregroundStyle(color).accessibilityHidden(true) }
                Text(title).foregroundStyle(Ink.muted)
            }
            .font(.system(size: 11, weight: .medium))
            Text(value)
                .font(.system(size: valueSize, weight: .medium, design: .monospaced))
                .tracking(-0.8)
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .contentTransition(.numericText())
        }
        .accessibilityElement(children: .combine)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct WireButtonStyle: ButtonStyle {
    var highlighted = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(highlighted ? Ink.blue : Ink.text)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(highlighted ? Ink.blue.opacity(configuration.isPressed ? 0.23 : 0.13)
                                      : Color.white.opacity(configuration.isPressed ? 0.13 : 0.045))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(highlighted ? Ink.blue.opacity(0.28) : Color.white.opacity(0.11), lineWidth: 1)
            }
    }
}

struct EmptyState: View {
    var icon: String
    var title: String
    var message: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 23, weight: .light))
                .foregroundStyle(Ink.mint)
                .padding(.bottom, 4)
                .accessibilityHidden(true)
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.text)
            Text(message)
                .font(.system(size: 12)).foregroundStyle(Ink.muted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 26)
        .padding(.horizontal, 15)
    }
}

struct TrafficLegend: View {
    var body: some View {
        HStack(spacing: 14) {
            key("Download", color: Ink.mint)
            key("Upload", color: Ink.amber)
            HStack(spacing: 5) {
                Path { path in
                    path.move(to: CGPoint(x: 0, y: 1))
                    path.addLine(to: CGPoint(x: 12, y: 1))
                }
                .stroke(Ink.muted, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, dash: [3, 3]))
                .frame(width: 12, height: 2)
                .accessibilityHidden(true)
                Text("Gap").foregroundStyle(Ink.muted).font(.system(size: 11, weight: .medium))
            }
            .accessibilityLabel("Missing samples")
            .help("Dashed lines connect measured values across missing samples.")
        }
        .fixedSize()
    }

    private func key(_ name: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Capsule().fill(color).frame(width: 11, height: 3).accessibilityHidden(true)
            Text(name).foregroundStyle(Ink.muted).font(.system(size: 11, weight: .medium))
        }
    }
}

struct StatusDot: View {
    var color: Color

    var body: some View {
        Circle().fill(color)
            .frame(width: 6, height: 6)
            .padding(4)
            .background(color.opacity(0.11), in: Circle())
            .accessibilityHidden(true)
    }
}
