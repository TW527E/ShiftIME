import AppKit
import CoreGraphics
import Foundation

struct SymbolicHotkeySpec: Equatable, Sendable {
    let keyCode: UInt16
    let modifierFlagsRaw: UInt64
    let displayTitle: String
}

enum SymbolicHotkeyReader {
    private static let hotkeyDomain = "com.apple.symbolichotkeys"
    private static let hotKeysKey = "AppleSymbolicHotKeys"
    private static let previousInputSourceID = "60"

    static func readPreviousInputSourceHotkey() -> SymbolicHotkeySpec? {
        guard let defaults = UserDefaults(suiteName: hotkeyDomain),
              let hotKeys = defaults.dictionary(forKey: hotKeysKey),
              let entry = hotKeys[previousInputSourceID] as? [String: Any],
              let enabled = entry["enabled"] as? Bool,
              enabled,
              let value = entry["value"] as? [String: Any],
              let type = value["type"] as? String,
              type == "standard",
              let params = value["parameters"] as? [NSNumber],
              params.count >= 3 else {
            return nil
        }

        let keyCodeInt = params[1].intValue
        let flagsRaw = UInt64(truncating: params[2])
        guard keyCodeInt >= 0, keyCodeInt <= Int(UInt16.max) else { return nil }
        let keyCode = UInt16(keyCodeInt)

        let relevantMask: UInt64 = CGEventFlags.maskCommand.rawValue
            | CGEventFlags.maskControl.rawValue
            | CGEventFlags.maskAlternate.rawValue
            | CGEventFlags.maskShift.rawValue
        let maskedFlags = flagsRaw & relevantMask
        // Require at least one modifier so a plain printable key is never injected.
        guard maskedFlags != 0 else { return nil }

        return SymbolicHotkeySpec(
            keyCode: keyCode,
            modifierFlagsRaw: maskedFlags,
            displayTitle: formatHotkey(keyCode: keyCode, flagsRaw: maskedFlags)
        )
    }

    static var statusDescription: String {
        if let spec = readPreviousInputSourceHotkey() {
            return "\(spec.displayTitle)（系統已啟用）"
        }
        return "系統未啟用或自訂格式"
    }

    private static func formatHotkey(keyCode: UInt16, flagsRaw: UInt64) -> String {
        let flags = CGEventFlags(rawValue: flagsRaw)
        var parts: [String] = []
        if flags.contains(.maskControl) { parts.append("⌃") }
        if flags.contains(.maskAlternate) { parts.append("⌥") }
        if flags.contains(.maskShift) { parts.append("⇧") }
        if flags.contains(.maskCommand) { parts.append("⌘") }

        let keyName: String
        switch keyCode {
        case 49: keyName = "Space"
        default: keyName = "Key(\(keyCode))"
        }
        parts.append(keyName)
        return parts.joined(separator: " ")
    }
}
