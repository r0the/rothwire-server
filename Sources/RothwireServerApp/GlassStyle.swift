import SwiftUI

// MARK: - Liquid Glass helpers

@available(macOS 26.0, *)
private func glassValue(tint: Color?, interactive: Bool) -> Glass {
    var glass = Glass.regular
    if interactive { glass = glass.interactive() }
    if let tint { glass = glass.tint(tint) }
    return glass
}

extension View {
    /// Applies a Liquid Glass surface on macOS 26+, with a material fallback on older systems.
    @ViewBuilder
    func glassSurface(cornerRadius: CGFloat = 20, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(
                glassValue(tint: tint, interactive: interactive),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
        } else {
            self
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
        }
    }

    /// Native Liquid Glass button style on macOS 26+, with a bordered fallback.
    @ViewBuilder
    func glassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            if prominent {
                self.buttonStyle(.glassProminent)
            } else {
                self.buttonStyle(.glass)
            }
        } else if prominent {
            self.buttonStyle(.borderedProminent)
        } else {
            self.buttonStyle(.bordered)
        }
    }

    /// Wraps sibling glass shapes so Liquid Glass can merge and animate them on macOS 26+.
    @ViewBuilder
    func glassGroup(spacing: CGFloat? = nil) -> some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { self }
        } else {
            self
        }
    }
}

/// Shared metrics so action buttons (sidebar action, dialog actions) have the same size.
enum ActionButtonMetrics {
    static let height: CGFloat = 32
    static let dialogWidth: CGFloat = 200
}

extension View {
    /// Single-line, optional fixed-width label for uniform action buttons.
    func actionButtonLabel(width: CGFloat? = nil) -> some View {
        self
            .lineLimit(1)
            .minimumScaleFactor(0.9)
            .frame(width: width, alignment: .center)
    }
}

/// Liquid Glass action button with a fixed height, so prominent and regular
/// actions in a row always have exactly the same size.
struct UniformGlassButtonStyle: ButtonStyle {
    var prominent: Bool = false
    var tint: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        let shape = Capsule(style: .continuous)
        let useWhiteText = prominent || tint != nil
        Group {
            if #available(macOS 26.0, *) {
                configuration.label
                    .font(.callout.weight(.medium))
                    .foregroundStyle(useWhiteText ? Color.white : Color.primary)
                    .padding(.horizontal, 16)
                    .frame(minHeight: ActionButtonMetrics.height)
                    .glassEffect(
                        glassValue(tint: prominent ? (tint ?? .accentColor) : tint, interactive: true),
                        in: shape
                    )
                    .opacity(configuration.isPressed ? 0.75 : 1)
            } else {
                configuration.label
                    .font(.callout.weight(.medium))
                    .foregroundStyle(useWhiteText ? Color.white : Color.primary)
                    .padding(.horizontal, 16)
                    .frame(minHeight: ActionButtonMetrics.height)
                    .background(prominent || tint != nil ? (tint ?? Color.accentColor) : Color.primary.opacity(0.08), in: shape)
                    .overlay(shape.strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
                    .opacity(configuration.isPressed ? 0.75 : 1)
            }
        }
        .contentShape(shape)
    }
}

// MARK: - Background

struct AppBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        ZStack {
            LinearGradient(
                colors: dark
                    ? [
                        Color(red: 0.05, green: 0.07, blue: 0.13),
                        Color(red: 0.10, green: 0.06, blue: 0.14),
                        Color(red: 0.04, green: 0.09, blue: 0.12),
                    ]
                    : [
                        Color(red: 0.92, green: 0.95, blue: 1.00),
                        Color(red: 0.98, green: 0.92, blue: 0.97),
                        Color(red: 0.90, green: 0.98, blue: 0.98),
                    ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Circle()
                .fill(Color(red: 0.36, green: 0.45, blue: 0.95).opacity(dark ? 0.42 : 0.32))
                .frame(width: 540, height: 540)
                .blur(radius: 120)
                .offset(x: -300, y: -250)
            Circle()
                .fill(Color(red: 0.95, green: 0.32, blue: 0.38).opacity(dark ? 0.30 : 0.22))
                .frame(width: 480, height: 480)
                .blur(radius: 120)
                .offset(x: 340, y: 270)
            Circle()
                .fill(Color(red: 0.20, green: 0.78, blue: 0.80).opacity(dark ? 0.26 : 0.20))
                .frame(width: 400, height: 400)
                .blur(radius: 110)
                .offset(x: 220, y: -290)
        }
        .ignoresSafeArea()
    }
}

// MARK: - Building blocks

struct GlassPanel<Content: View>: View {
    let cornerRadius: CGFloat
    let padding: CGFloat
    let content: Content

    init(cornerRadius: CGFloat = 20, padding: CGFloat = 16, @ViewBuilder content: () -> Content) {
        self.cornerRadius = cornerRadius
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassSurface(cornerRadius: cornerRadius)
    }
}

struct BannerView: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(color)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(cornerRadius: 14, tint: color.opacity(0.18))
    }
}

struct PageHeaderCard: View {
    @EnvironmentObject private var model: AppModel
    let symbol: String
    let title: String
    let subtitle: String
    let tint: Color

    var body: some View {
        GlassPanel {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 44, height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(tint.opacity(0.16))
                    )
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.localized(title)).font(.largeTitle.bold())
                    Text(model.localized(subtitle))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
        }
    }
}

struct InfoRow: View {
    @EnvironmentObject private var model: AppModel
    let label: String
    let value: String
    var monospaced = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(model.localized(label))
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 130, alignment: .leading)
            Text(value)
                .font(.system(.caption, design: monospaced ? .monospaced : .default))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
