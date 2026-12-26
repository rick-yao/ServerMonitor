import AppKit
import SwiftUI

// MARK: - Menu Bar Label Preview (Used by SettingsView)

struct MenuBarLabelView: View {
    var store: MonitorStore

    @Environment(\.colorScheme) private var colorScheme

    init(store: MonitorStore) {
        self.store = store
    }

    var body: some View {
        HStack(spacing: 4) {
            menuBarIcon
            if !store.menuBarStatusText.isEmpty {
                Text(store.menuBarStatusText)
                    .monospacedDigit()
            }
        }
    }

    @ViewBuilder
    private var menuBarIcon: some View {
        if let pinned = store.explicitlyPinnedServer {
            Image(
                nsImage: MenuBarIconRenderer.badgedServerIcon(
                    isConnected: pinned.connectionState.isConnected,
                    isDarkMode: colorScheme == .dark
                )
            )
            .renderingMode(.original)
        } else {
            Image(systemName: "server.rack")
        }
    }
}

/// Renders fixed-width (`18x18` pt, 2x Retina) menu bar `server.rack` icons with a cutout or
/// embedded bottom-right green/gray connection dot, keeping the status item width unchanged.
@MainActor
enum MenuBarIconRenderer {
    private struct CacheKey: Hashable {
        let isConnected: Bool
        let isDarkMode: Bool
    }

    private static var cache: [CacheKey: NSImage] = [:]
    private static var cachedTemplateCutout: NSImage?

    /// Returns a native macOS template (`isTemplate = true`) 18x18pt `server.rack` icon with a
    /// transparent bottom-right circular cutout so macOS automatically tints the icon white on
    /// dark menu bars / dark wallpapers and black on light menu bars across all displays.
    static func templateServerIconWithCutout() -> NSImage {
        if let cached = cachedTemplateCutout {
            return cached
        }

        let pointSize = NSSize(width: 18, height: 18)
        let scale: CGFloat = 2.0
        let pixelWidth = Int(pointSize.width * scale)
        let pixelHeight = Int(pointSize.height * scale)

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            let fallback = NSImage(systemSymbolName: "server.rack", accessibilityDescription: "ServerMonitor") ?? NSImage()
            fallback.isTemplate = true
            return fallback
        }
        rep.size = pointSize

        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            ctx.imageInterpolation = .high

            let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
            if let symbol = NSImage(systemSymbolName: "server.rack", accessibilityDescription: nil)?
                .withSymbolConfiguration(config) {
                let symSize = symbol.size
                let drawRect = NSRect(
                    x: (pointSize.width - symSize.width) * 0.5,
                    y: (pointSize.height - symSize.height) * 0.5,
                    width: symSize.width,
                    height: symSize.height
                )

                // Draw solid black into the template alpha mask
                symbol.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
                NSColor.black.setFill()
                NSRect(origin: .zero, size: pointSize).fill(using: .sourceIn)
            }

            // Punch a clean circular cutout at bottom-right so the overlaid colored dot sits
            // inside the icon footprint with a crisp Halo separation
            let cutoutRect = NSRect(x: 9.75, y: -0.25, width: 8.5, height: 8.5)
            ctx.compositingOperation = .clear
            NSBezierPath(ovalIn: cutoutRect).fill()
            ctx.compositingOperation = .sourceOver
        }
        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: pointSize)
        image.addRepresentation(rep)
        image.isTemplate = true
        cachedTemplateCutout = image
        return image
    }

    static func badgedServerIcon(isConnected: Bool, isDarkMode: Bool) -> NSImage {
        let key = CacheKey(isConnected: isConnected, isDarkMode: isDarkMode)
        if let cached = cache[key] {
            return cached
        }

        let pointSize = NSSize(width: 18, height: 18)
        let scale: CGFloat = 2.0
        let pixelWidth = Int(pointSize.width * scale)
        let pixelHeight = Int(pointSize.height * scale)

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return NSImage(systemSymbolName: "server.rack", accessibilityDescription: "ServerMonitor") ?? NSImage()
        }
        rep.size = pointSize

        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            ctx.imageInterpolation = .high

            let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
            if let symbol = NSImage(systemSymbolName: "server.rack", accessibilityDescription: nil)?
                .withSymbolConfiguration(config) {
                let symSize = symbol.size
                let drawRect = NSRect(
                    x: (pointSize.width - symSize.width) * 0.5,
                    y: (pointSize.height - symSize.height) * 0.5,
                    width: symSize.width,
                    height: symSize.height
                )

                // Draw tinted server.rack symbol (crisp white on dark menu bar, dark ink on light)
                let tint: NSColor = isDarkMode
                    ? NSColor.white.withAlphaComponent(0.95)
                    : NSColor.black.withAlphaComponent(0.88)

                symbol.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
                tint.setFill()
                NSRect(origin: .zero, size: pointSize).fill(using: .sourceIn)
            }

            // Punch a clean circular cutout at bottom-right so the dot stays crisp inside the 18x18 icon
            let cutoutRect = NSRect(x: 9.75, y: -0.25, width: 8.5, height: 8.5)
            ctx.compositingOperation = .clear
            NSBezierPath(ovalIn: cutoutRect).fill()
            ctx.compositingOperation = .sourceOver

            // Draw the solid status dot (green when connected, gray otherwise)
            let dotRect = NSRect(x: 11.25, y: 1.25, width: 5.5, height: 5.5)
            let dotColor: NSColor = if isConnected {
                NSColor(srgbRed: 0.19, green: 0.82, blue: 0.35, alpha: 1.0)
            } else if isDarkMode {
                NSColor(srgbRed: 0.62, green: 0.64, blue: 0.68, alpha: 1.0)
            } else {
                NSColor(srgbRed: 0.52, green: 0.54, blue: 0.58, alpha: 1.0)
            }
            dotColor.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
        }
        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: pointSize)
        image.addRepresentation(rep)
        image.isTemplate = false
        cache[key] = image
        return image
    }
}
