import AppKit
import ShiftIMECore

enum ForegroundApplicationInfo {
    static func from(_ runningApplication: NSRunningApplication) -> ApplicationIdentity? {
        guard let bundleIdentifier = runningApplication.bundleIdentifier ?? runningApplication.executableURL?.path,
              bundleIdentifier != Bundle.main.bundleIdentifier else {
            return nil
        }

        let bundleURL = runningApplication.bundleURL
        let appBundle = bundleURL.flatMap(Bundle.init(url:))
        let localizedName = runningApplication.localizedName
            ?? appBundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? appBundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? bundleIdentifier

        return ApplicationIdentity(
            bundleIdentifier: bundleIdentifier,
            localizedName: localizedName,
            bundlePath: bundleURL?.path,
            applicationCategory: appBundle?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String
        )
    }
}
