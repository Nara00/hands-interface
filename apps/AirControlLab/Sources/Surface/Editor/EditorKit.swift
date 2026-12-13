// The editor's own small parts: a colour per region kind (the same on the desk and in every list), and rows,
// chips, fields and switches built for a projector at three metres rather than the system's grey forms.
import ACSurface
import SwiftUI

extension Region.Kind {
    var editorTint: Color {
        switch self {
        case .trackpad: return Color(red: 0.42, green: 0.62, blue: 1.0)
        case .button: return Color(red: 1.0, green: 0.64, blue: 0.28)
        case .slider: return Color(red: 0.36, green: 0.92, blue: 0.58)
        case .pad: return Color(red: 0.76, green: 0.56, blue: 1.0)
        case .canvas: return Color(red: 1.0, green: 0.42, blue: 0.66)
        }
    }

    var editorTitle: String {
        switch self {
        case .trackpad: return "Trackpad"
        case .button: return "Button"
        case .slider: return "Slider"
        case .pad: return "Pad"
        case .canvas: return "Canvas"
        }
    }

    var editorSymbol: String {
        switch self {
        case .trackpad: return "hand.point.up.left"
        case .button: return "smallcircle.filled.circle"
        case .slider: return "slider.horizontal.3"
        case .pad: return "square.grid.3x3"
        case .canvas: return "scribble"
        }
    }

    var editorBlurb: String {
        switch self {
        case .trackpad: return "Pointer, click, scroll, and three- and four-finger gestures"
        case .button: return "Taps, knocks, holds and swipes, each its own action"
        case .slider: return "A value from where a finger is along it"
        case .pad: return "Two values from where a finger is"
        case .canvas: return "Draw on it with a finger or a pen"
        }
    }
}

enum EditorStyle {
    static let thing = Color(red: 0.32, green: 0.9, blue: 0.92)
    static let unknown = Color.white
    static let warning = Color(red: 1.0, green: 0.72, blue: 0.25)
    static let danger = Color(red: 1.0, green: 0.36, blue: 0.34)
    static let ok = Color(red: 0.4, green: 0.95, blue: 0.6)
    static let card = Color.white.opacity(0.055)
    static let cardHi = Color.white.opacity(0.09)
    static let field = Color.black.opacity(0.32)
    static let hairline = Color.white.opacity(0.1)
    static let dim = Color.white.opacity(0.55)

    static func title(_ size: CGFloat = 20) -> Font { .system(size: size, weight: .bold, design: .rounded) }
    static func body(_ size: CGFloat = 15, _ weight: Font.Weight = .medium) -> Font { .system(size: size, weight: weight, design: .rounded) }
    static let caption = Font.system(size: 11, weight: .heavy, design: .rounded)
}

/// A small caps heading over a group.
struct EditorSectionLabel: View {
    let text: String
    var trailing: String? = nil
    init(_ text: String, trailing: String? = nil) { self.text = text; self.trailing = trailing }
    var body: some View {
        HStack {
            Text(text.uppercased()).font(EditorStyle.caption).tracking(1.4).foregroundStyle(EditorStyle.dim)
            Spacer()
            if let trailing { Text(trailing).font(EditorStyle.caption).foregroundStyle(EditorStyle.dim) }
        }
    }
}

/// A rounded card.
struct EditorCardBackground: ViewModifier {
    var highlighted = false
    var tint: Color? = nil
    func body(content: Content) -> some View {
        content
            .background(highlighted ? EditorStyle.cardHi : EditorStyle.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder((tint ?? .white).opacity(highlighted ? 0.45 : 0.08), lineWidth: highlighted ? 1.5 : 1))
    }
}

extension View {
    func editorCard(highlighted: Bool = false, tint: Color? = nil) -> some View { modifier(EditorCardBackground(highlighted: highlighted, tint: tint)) }
}

/// A tinted square with a symbol: the kind's badge.
struct EditorBadge: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 30
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).strokeBorder(tint.opacity(0.35)))
    }
}

/// A clickable pill: the editor's button.
struct EditorPill: View {
    let title: String
    var symbol: String? = nil
    var tint: Color = .white
    var filled = false
    var size: CGFloat = 14
    var action: () -> Void

    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).font(.system(size: size - 1, weight: .semibold)) }
                Text(title).font(EditorStyle.body(size, .semibold)).lineLimit(1)
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .foregroundStyle(filled ? Color.black.opacity(0.85) : tint)
            .background(filled ? tint : tint.opacity(hover ? 0.18 : 0.1), in: Capsule())
            .overlay(Capsule().strokeBorder(tint.opacity(filled ? 0 : 0.3)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// A menu whose face is a pill: the editor's picker.
struct EditorPillMenu<Content: View>: View {
    let title: String
    var symbol: String? = nil
    var tint: Color = .white
    var size: CGFloat = 14
    @ViewBuilder var content: Content

    var body: some View {
        Menu {
            content
        } label: {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).font(.system(size: size - 1, weight: .semibold)) }
                Text(title).font(EditorStyle.body(size, .semibold)).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: size - 4, weight: .bold)).opacity(0.6)
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .foregroundStyle(tint)
            .background(tint.opacity(0.1), in: Capsule())
            .overlay(Capsule().strokeBorder(tint.opacity(0.3)))
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

/// An on/off switch drawn to be seen.
struct EditorSwitch: View {
    let isOn: Bool
    var tint: Color = EditorStyle.ok
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(isOn ? tint.opacity(0.85) : Color.white.opacity(0.14)).frame(width: 46, height: 26)
                Circle().fill(.white).frame(width: 20, height: 20).padding(3).shadow(color: .black.opacity(0.3), radius: 2, y: 1)
            }
            .animation(.snappy(duration: 0.18), value: isOn)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// A text field in a dark well.
struct EditorField: View {
    let placeholder: String
    @Binding var text: String
    var size: CGFloat = 15
    var mono = false
    var onCommit: () -> Void = {}

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(mono ? .system(size: size, weight: .regular, design: .monospaced) : EditorStyle.body(size))
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(EditorStyle.field, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(EditorStyle.hairline))
            .onSubmit(onCommit)
    }
}

/// A labelled number with a slider, for a curve's numbers.
struct EditorNumberRow: View {
    let label: String
    let value: Double
    let range: ClosedRange<Double>
    var format = "%.2f"
    var unit = ""
    var tint: Color = .white
    var set: (Double) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(label).font(EditorStyle.body(13, .semibold)).foregroundStyle(EditorStyle.dim).frame(width: 82, alignment: .leading)
            Slider(value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) }, set: set), in: range)
                .tint(tint)
                .controlSize(.small)
            Text(String(format: format, value) + unit).font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.85)).frame(width: 58, alignment: .trailing)
        }
    }
}

/// A row of choices shown side by side, one chosen.
struct EditorChoices<T: Hashable>: View {
    let items: [T]
    let selected: T?
    var tint: Color = .white
    let label: (T) -> String
    let pick: (T) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(items, id: \.self) { it in
                let on = it == selected
                Button { pick(it) } label: {
                    Text(label(it)).font(EditorStyle.body(13, .semibold)).lineLimit(1)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .frame(maxWidth: .infinity)
                        .foregroundStyle(on ? Color.black.opacity(0.85) : .white.opacity(0.8))
                        .background(on ? tint : Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Use “\(label(it))” when this action runs.")
            }
        }
    }
}
