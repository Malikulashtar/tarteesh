import SwiftUI
import AppKit
import TarteeshCore

/// Section with a small heading, separated from its neighbours by space and a hairline.
struct PanelSection<Content: View>: View {
    let title: String
    var trailing: AnyView?
    @ViewBuilder let content: Content
    init(_ title: String, trailing: AnyView? = nil, @ViewBuilder content: () -> Content) { self.title = title; self.trailing = trailing; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.tText)
                Spacer()
                if let trailing { trailing }
            }
            content
        }
        .padding(.horizontal, 16).padding(.vertical, 15)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.tLine).frame(height: 1) }
    }
}

/// Labelled slider. The whole drag is one undo step.
struct LabelledSlider: View {
    let title: String
    let help: String
    let value: Double
    var range: ClosedRange<Double> = 0...1
    var text: (Double) -> String = { "\(Int(($0 * 100).rounded()))" }
    let begin: () -> Void
    let set: (Double) -> Void
    var body: some View {
        VStack(spacing: 3) {
            HStack {
                Text(title).font(.system(size: 11.5)).foregroundStyle(Color.tText)
                Spacer()
                Text(text(value)).font(.system(size: 11).monospacedDigit()).foregroundStyle(Color.tDim)
            }
            Slider(value: Binding(get: { value }, set: set), in: range) { Text(title) } onEditingChanged: { if $0 { begin() } }
                .labelsHidden().controlSize(.small).tint(Color.tGold)
        }
        .help(help)
    }
}

struct SmallButton: ButtonStyle {
    var prominent = false
    func makeBody(configuration c: Configuration) -> some View {
        c.label
            .font(.system(size: 11.5, weight: .medium)).lineLimit(1)
            .padding(.horizontal, 11).padding(.vertical, 6)
            .foregroundStyle(prominent ? Color.tCanvas : Color.tText)
            .background(RoundedRectangle(cornerRadius: 6).fill(prominent ? Color.tGold : Color.tRaised))
            .opacity(c.isPressed ? 0.72 : 1)
            .contentShape(Rectangle())
    }
}

/// Row of choices with one selected.
struct ChoiceRow<T: Hashable>: View {
    let items: [(T, String)]
    let selected: T?
    let pick: (T) -> Void
    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.0) { item in
                let on = item.0 == selected
                Button { pick(item.0) } label: {
                    Text(item.1).font(.system(size: 11, weight: on ? .semibold : .regular)).lineLimit(1).minimumScaleFactor(0.8)
                        .foregroundStyle(on ? Color.tCanvas : Color.tText)
                        .frame(maxWidth: .infinity).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 5).fill(on ? Color.tGold : Color.clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.tCanvas))
    }
}

struct SwitchRow: View {
    let title: String
    var help = ""
    let on: Bool
    let set: (Bool) -> Void
    var body: some View {
        Toggle(isOn: Binding(get: { on }, set: set)) { Text(title).font(.system(size: 11.5)).foregroundStyle(Color.tText).frame(maxWidth: .infinity, alignment: .leading) }
            .toggleStyle(.switch).controlSize(.mini).tint(Color.tGold).help(help)
    }
}

struct ValueRow: View {
    let title: String
    let value: String
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(Color.tDim)
            Spacer()
            Text(value).monospacedDigit().foregroundStyle(Color.tText)
        }
        .font(.system(size: 11.5))
    }
}
