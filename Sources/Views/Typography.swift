import AppKit
import SwiftUI

/// Unified 6-tier typography system for SwiftUI Main Window & Settings views.
///
/// Hierarchy:
/// 1. `pageTitle` / `cardHostTitle` — Primary host / page identity anchors
/// 2. `kpiHero` / `kpiCard` / `kpiSpeed` — High-contrast rounded/monospaced live telemetry headlines
/// 3. `sectionTitle` / `subsectionTitle` — Card & group titles clearly stronger than body content
/// 4. `rowPrimary` / `metricValue` — Comfortable 11.5–12pt entity names & monospaced technical values
/// 5. `fieldLabel` / `tableHeader` — Soft secondary labels & structural column headers
/// 6. `microBadge` / `axisTick` — Recessed tags, pills, and chart axis metadata
enum AppTypography {
    // Tier 1: Identity titles
    static let pageTitle = Font.system(size: 20, weight: .bold)
    static let cardHostTitle = Font.system(size: 16, weight: .semibold)

    // Tier 2: KPI headlines
    static let kpiHero = Font.system(size: 31, weight: .bold, design: .rounded)
    static let kpiCard = Font.system(size: 25, weight: .bold, design: .rounded)
    static let kpiSpeed = Font.system(size: 15.5, weight: .semibold, design: .monospaced)

    // Tier 3: Section / module titles
    static let sectionTitle = Font.system(size: 15, weight: .semibold)
    static let subsectionTitle = Font.system(size: 13, weight: .semibold)

    // Tier 4: Primary data rows & numeric values
    static let rowPrimary = Font.system(size: 13.5, weight: .medium)
    static let rowSecondary = Font.system(size: 13, weight: .regular)
    static let metricValue = Font.system(size: 13, weight: .medium, design: .monospaced)
    static let metricValueStrong = Font.system(size: 13, weight: .semibold, design: .monospaced)
    static let codeMeta = Font.system(size: 12.5, weight: .medium, design: .monospaced)

    // Tier 5: Labels & column headers
    static let fieldLabel = Font.system(size: 12.5, weight: .regular)
    static let tableHeader = Font.system(size: 12, weight: .semibold)

    // Tier 6: Micro badges & pills
    static let pillValue = Font.system(size: 12, weight: .semibold, design: .monospaced)
    static let microBadge = Font.system(size: 11.5, weight: .medium)
}

/// Matching 6-tier AppKit typography tokens for the pure-AppKit menu bar popover
/// so the popover shares the exact same visual hierarchy as the Main Window.
@MainActor
enum AppKitTypography {
    static let popoverAppTitle = NSFont.systemFont(ofSize: 15, weight: .semibold)
    static let popoverHostTitle = NSFont.systemFont(ofSize: 16.5, weight: .bold)
    static let popoverHostMeta = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    static let popoverSectionTitle = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let popoverKPI = roundedFont(size: 19.5, weight: .bold)

    static let popoverLabel = NSFont.systemFont(ofSize: 12.5, weight: .regular)
    static let popoverValue = NSFont.monospacedSystemFont(ofSize: 13, weight: .medium)
    static let popoverValueStrong = NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)

    static let popoverRowPrimary = NSFont.systemFont(ofSize: 13, weight: .medium)
    static let popoverRowMetric = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)

    static let popoverBadge = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium)
    static let popoverButton = NSFont.systemFont(ofSize: 12.5, weight: .medium)

    private static func roundedFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        if let descriptor = base.fontDescriptor.withDesign(.rounded),
           let rounded = NSFont(descriptor: descriptor, size: size) {
            return rounded
        }
        return NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    }
}
