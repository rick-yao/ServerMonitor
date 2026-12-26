import Foundation

/// Application version metadata read from `Info.plist` (`CFBundleShortVersionString` & `CFBundleVersion`).
struct AppVersion: Equatable, Sendable {
    let shortVersion: String
    let buildNumber: String

    init(shortVersion: String, buildNumber: String) {
        self.shortVersion = shortVersion
        self.buildNumber = buildNumber
    }

    init(bundle: Bundle = .main) {
        let info = bundle.infoDictionary ?? [:]
        let short = (info["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let build = (info["CFBundleVersion"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.shortVersion = (short?.isEmpty == false) ? short! : "1.0"
        self.buildNumber = (build?.isEmpty == false) ? build! : "1"
    }

    static var current: AppVersion {
        AppVersion(bundle: .main)
    }

    /// Compact tag format, e.g. `"v1.0"`.
    var shortTag: String {
        "v\(shortVersion)"
    }

    /// Detailed version string, e.g. `"1.0 (Build 1)"`.
    var detailedString: String {
        "\(shortVersion) (Build \(buildNumber))"
    }
}
