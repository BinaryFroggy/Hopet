import Foundation

/// App identity shown in the UI. `scripts/build-release.sh` reads `version` from this file,
/// so the About tab and the bundle's Info.plist cannot disagree.
enum AppInfo {
    static let version = "0.1.0"
    static let issuesURL = URL(string: "https://github.com/acc-aqt/Hopet/issues")!
}
