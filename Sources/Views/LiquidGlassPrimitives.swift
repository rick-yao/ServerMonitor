import AppKit
import SwiftUI

/// Ambient backdrop behind Liquid Glass cards so glass refraction, specular rim highlights,
/// and depth layering remain crisp and luminous in both Light Mode and Dark Mode.
struct LiquidGlassCanvasBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                // Lightweight tinted canvas without a redundant full-window NSVisualEffectView
                // behind 8+ NSGlassEffectView cards, keeping live window resizing smooth at 60fps.
                Color(nsColor: .windowBackgroundColor)
                    .opacity(colorScheme == .dark ? 0.92 : 0.96)
            } else {
                Rectangle()
                    .fill(.ultraThinMaterial)
            }
            #else
            Rectangle()
                .fill(.ultraThinMaterial)
            #endif

            // Subtle ambient radial depth glow for Liquid Glass refraction
            RadialGradient(
                colors: colorScheme == .dark
                    ? [Color.accentColor.opacity(0.14), Color.cyan.opacity(0.05), Color.clear]
                    : [Color.accentColor.opacity(0.09), Color.blue.opacity(0.04), Color.clear],
                center: .topLeading,
                startRadius: 20,
                endRadius: 560
            )

            RadialGradient(
                colors: colorScheme == .dark
                    ? [Color.indigo.opacity(0.11), Color.clear]
                    : [Color.teal.opacity(0.06), Color.clear],
                center: .bottomTrailing,
                startRadius: 20,
                endRadius: 520
            )
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// Batches sibling Liquid Glass elements inside `GlassEffectContainer` on macOS 26+,
/// falling back cleanly to a plain group on macOS 15 (CI runner compatibility).
struct LiquidGlassGroup<Content: View>: View {
    private let spacing: CGFloat
    private let content: Content

    init(spacing: CGFloat = 12, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

// MARK: - View Modifiers for Native Liquid Glass (macOS 26+) with macOS 15 Fallback

extension View {
    /// Applies a native macOS 26+ Liquid Glass card surface (with optional tint & interactive response),
    /// gracefully falling back to `.regularMaterial` on macOS 15.
    @ViewBuilder
    func liquidGlassCard(
        cornerRadius: CGFloat = 16,
        tint: Color? = nil,
        interactive: Bool = false,
        fallbackOpacity: Double = 1.0
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let baseGlass: Glass = {
                var glass = Glass.regular
                if let tint {
                    glass = glass.tint(tint)
                }
                if interactive {
                    glass = glass.interactive()
                }
                return glass
            }()
            self.background {
                Color.clear
                    .glassEffect(baseGlass, in: shape)
                    .allowsHitTesting(false)
            }
        } else {
            self
                .background(.regularMaterial.opacity(fallbackOpacity), in: shape)
                .overlay(
                    shape.strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.75)
                        .allowsHitTesting(false)
                )
        }
        #else
        self
            .background(.regularMaterial.opacity(fallbackOpacity), in: shape)
            .overlay(
                shape.strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.75)
                    .allowsHitTesting(false)
            )
        #endif
    }

    /// Applies a native macOS 26+ Liquid Glass capsule surface for floating pills and badges.
    @ViewBuilder
    func liquidGlassCapsule(tint: Color? = nil, interactive: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let baseGlass: Glass = {
                var glass = Glass.regular
                if let tint {
                    glass = glass.tint(tint)
                }
                if interactive {
                    glass = glass.interactive()
                }
                return glass
            }()
            self.background {
                Color.clear
                    .glassEffect(baseGlass, in: Capsule())
                    .allowsHitTesting(false)
            }
        } else {
            self
                .background((tint ?? Color.primary.opacity(0.06)), in: Capsule())
                .overlay(
                    Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                )
        }
        #else
        self
            .background((tint ?? Color.primary.opacity(0.06)), in: Capsule())
            .overlay(
                Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
            )
        #endif
    }

    /// Applies a native macOS 26+ Liquid Glass circle surface for compact icon action buttons.
    @ViewBuilder
    func liquidGlassCircle(tint: Color? = nil, interactive: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let baseGlass: Glass = {
                var glass = Glass.regular
                if let tint {
                    glass = glass.tint(tint)
                }
                if interactive {
                    glass = glass.interactive()
                }
                return glass
            }()
            self.background {
                Color.clear
                    .glassEffect(baseGlass, in: Circle())
                    .allowsHitTesting(false)
            }
        } else {
            self
                .background((tint ?? Color.primary.opacity(0.06)), in: Circle())
                .overlay(
                    Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                )
        }
        #else
        self
            .background((tint ?? Color.primary.opacity(0.06)), in: Circle())
            .overlay(
                Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
            )
        #endif
    }

    /// Applies `.buttonStyle(.glass)` / `.buttonStyle(.glassProminent)` on macOS 26+,
    /// falling back to `.bordered` / `.borderedProminent` on macOS 15, with pointing-hand cursor.
    @ViewBuilder
    func liquidGlassButton(prominent: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            if prominent {
                self.buttonStyle(.glassProminent)
                    .pointingHandCursor()
            } else {
                self.buttonStyle(.glass)
                    .pointingHandCursor()
            }
        } else {
            if prominent {
                self.buttonStyle(.borderedProminent)
                    .pointingHandCursor()
            } else {
                self.buttonStyle(.bordered)
                    .pointingHandCursor()
            }
        }
        #else
        if prominent {
            self.buttonStyle(.borderedProminent)
                .pointingHandCursor()
        } else {
            self.buttonStyle(.bordered)
                .pointingHandCursor()
        }
        #endif
    }

    /// Shows the native macOS pointing-hand cursor (`cursor: pointer`) on hover via SwiftUI's
    /// macOS 15+ `.pointerStyle(.link)` — zero `NSView` overhead, never stuck, never blocks clicks/drags.
    func pointingHandCursor(_ enabled: Bool = true) -> some View {
        self.pointerStyle(enabled ? .link : .default)
    }
}

/// Native macOS 26+ Liquid Glass segmented pill control with a clean capsule trough
/// and a razor-sharp optical glass selection pill (high-clarity `Glass.clear.interactive()`
/// without double-blurring over parent glass cards).
struct LiquidGlassSegmentedControl<Option: Identifiable & Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let label: (Option) -> String
    var controlSize: ControlSize = .regular

    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var layoutNamespace
    @State private var hoveredID: Option.ID?

    private var fontSize: CGFloat {
        switch controlSize {
        case .mini: return 10.5
        case .small: return 11.5
        default: return 12.5
        }
    }

    private var horizontalPadding: CGFloat {
        switch controlSize {
        case .mini: return 7
        case .small: return 10
        default: return 12
        }
    }

    private var verticalPadding: CGFloat {
        switch controlSize {
        case .mini: return 2.5
        case .small: return 3.5
        default: return 4.5
        }
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = selection == option
                let isHovered = hoveredID == option.id && !isSelected
                Button {
                    guard selection != option else { return }
                    withAnimation(.snappy(duration: 0.22, extraBounce: 0.03)) {
                        selection = option
                    }
                } label: {
                    Text(label(option))
                        .font(.system(size: fontSize, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(
                            isSelected
                                ? Color.primary
                                : (isHovered ? Color.primary.opacity(0.85) : Color.secondary)
                        )
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, horizontalPadding)
                        .padding(.vertical, verticalPadding)
                        .background {
                            if isSelected {
                                activeSelectionLens
                            } else if isHovered {
                                Capsule()
                                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.05))
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .onHover { hovering in
                    if hovering {
                        hoveredID = option.id
                    } else if hoveredID == option.id {
                        hoveredID = nil
                    }
                }
            }
        }
        .padding(2.5)
        .background {
            Capsule()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.06))
                .overlay(
                    Capsule()
                        .strokeBorder(
                            Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.08),
                            lineWidth: 0.5
                        )
                )
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private var activeSelectionLens: some View {
        let baseBody = Capsule()
            .fill(
                LinearGradient(
                    colors: colorScheme == .dark
                        ? [Color.white.opacity(0.24), Color.white.opacity(0.14)]
                        : [Color.white.opacity(0.96), Color.white.opacity(0.84)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: colorScheme == .dark
                                ? [Color.white.opacity(0.36), Color.white.opacity(0.08)]
                                : [Color.white, Color.black.opacity(0.10)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
            )
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.32 : 0.10),
                radius: 1.5,
                x: 0,
                y: 0.75
            )

        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            baseBody
                .glassEffect(.clear.interactive(), in: Capsule())
                .matchedGeometryEffect(id: "activeSegment", in: layoutNamespace)
        } else {
            baseBody
                .matchedGeometryEffect(id: "activeSegment", in: layoutNamespace)
        }
        #else
        baseBody
            .matchedGeometryEffect(id: "activeSegment", in: layoutNamespace)
        #endif
    }
}
