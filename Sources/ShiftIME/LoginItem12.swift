import LoginBridge
import Foundation
@preconcurrency import CoreServices

// Only manage the exact app path selected by the user, never other copies.
@MainActor
enum LoginItem12 {
    enum Failure: LocalizedError {
        case unavailable, updateFailed

        var errorDescription: String? {
            "無法存取登入項目。請至「系統偏好設定 → 使用者與群組 → 登入項目」確認。"
        }
    }

    static func update(_ enabled: Bool? = nil) throws -> Bool {
        guard let list = LSSharedFileListCreate(nil, kLSSharedFileListSessionLoginItems.takeUnretainedValue(), nil)?.takeRetainedValue(),
              let items = LSSharedFileListCopySnapshot(list, nil)?.takeRetainedValue() as? [LSSharedFileListItem] else {
            throw Failure.unavailable
        }
        let app = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let matches = items.filter { item in
            let flags = UInt32(kLSSharedFileListNoUserInteraction | kLSSharedFileListDoNotMountVolumes)
            guard let url = LSSharedFileListItemCopyResolvedURL(item, flags, nil)?.takeRetainedValue() else { return false }
            return (url as URL).resolvingSymlinksInPath().path == app.path
        }
        let registered = !matches.isEmpty
        guard let enabled, enabled != registered else { return registered }
        if enabled {
            guard ShiftAddLoginItem(list, app as CFURL) else { throw Failure.updateFailed }
        } else {
            for item in matches {
                guard LSSharedFileListItemRemove(list, item) == noErr else { throw Failure.updateFailed }
            }
        }
        guard try update() == enabled else { throw Failure.updateFailed }
        return enabled
    }
}
