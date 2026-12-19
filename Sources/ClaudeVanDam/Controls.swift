import AppKit
import SwiftUI

extension Font {
    static let caption11 = Font.system(size: 11)
}

extension Color {
    static let clay = Color(red: 0.85, green: 0.47, blue: 0.34)
    /// The same for text, dark enough to read on light.
    static let clayInk = Color(nsColor: .adaptive(light: 0xB04E2E, dark: 0xF09A7C))
}

/// Many accounts on a small screen: the same parts, closer together.
private struct DenseKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var dense: Bool {
        get { self[DenseKey.self] }
        set { self[DenseKey.self] = newValue }
    }
}

/// "Ultra", "Max", "Pro": the account's plan.
struct PlanBadge: View {
    let plan: String

    var body: some View {
        let top = plan.lowercased() == "ultra"
        Text(plan)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(top ? Color.clayInk : Color.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill((top ? Color.clay : Color.primary).opacity(top ? 0.15 : 0.07)))
            .fixedSize()
            .help("\(plan) plan")
    }
}

struct IconButton: View {
    let systemImage: String
    let help: String
    var busy = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Group {
                if busy {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: systemImage).font(.system(size: 11, weight: .medium))
                }
            }
            .frame(width: 24, height: 24)
            .background(Circle().fill(Color.primary.opacity(hover ? 0.08 : 0)))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .onHover { hover = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// A small capsule at the end of a line: Save, Cancel, Log In Again.
struct TextButton: View {
    let title: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.primary.opacity(hover ? 0.14 : 0.08)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hover = $0 }
    }
}

/// A small tag, such as "Auto 95%".
struct Tag: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(Color.primary.opacity(0.07)))
            .padding(.vertical, -1) // doesn't make its line taller
            .fixedSize()
    }
}

struct Banner: View {
    let text: String
    let systemImage: String
    let tint: Color
    let onClose: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: systemImage).foregroundStyle(tint)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let onClose {
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 16, height: 14).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Dismiss")
            }
        }
        .font(.caption11)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint.opacity(0.12)))
        .transition(.opacity)
    }
}

/// As tall as its content until that outgrows the screen: then it tightens, and only then it scrolls.
struct ScrollsWhenTall<Content: View>: View {
    let room: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        CappedHeight(limit: room) {
            ViewThatFits(in: .vertical) {
                content
                content.environment(\.dense, true)
                ScrollView { content.environment(\.dense, true) }
            }
        }
    }
}

/// A popover asks for an ideal size, which offers no height to fit into; this offers the limit.
private struct CappedHeight: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: limit))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: limit))
    }
}
