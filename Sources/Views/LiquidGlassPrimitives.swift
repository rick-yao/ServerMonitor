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
