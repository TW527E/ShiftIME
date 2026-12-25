import ShiftIMECore
import Testing

@Suite("PermissionStatePolicy")
struct PermissionStatePolicyTests {
    @Test("Detects macOS 27.3+ modern permission model vs legacy 12..27.2")
    func detectsOSPermissionModel() {
        #expect(PermissionStatePolicy.model(major: 12, minor: 0) == .legacyMacOS13To27_2)
        #expect(PermissionStatePolicy.model(major: 12, minor: 7) == .legacyMacOS13To27_2)
        #expect(PermissionStatePolicy.model(major: 13, minor: 0) == .legacyMacOS13To27_2)
        #expect(PermissionStatePolicy.model(major: 15, minor: 4) == .legacyMacOS13To27_2)
        #expect(PermissionStatePolicy.model(major: 27, minor: 1) == .legacyMacOS13To27_2)
        #expect(PermissionStatePolicy.model(major: 27, minor: 2) == .legacyMacOS13To27_2)
        #expect(PermissionStatePolicy.model(major: 27, minor: 3) == .modernMacOS27_3Plus)
        #expect(PermissionStatePolicy.model(major: 28, minor: 0) == .modernMacOS27_3Plus)
    }

    @Test("Distinguishes granted, firstTimeSetup, staleAfterUpdate, and revokedOrIncomplete")
    func recoveryStates() {
        let granted = PermissionSnapshot(accessibility: true, postEvent: true, inputMonitoring: true, isEventTapRunning: true)
        #expect(PermissionStatePolicy.recoveryState(
            snapshot: granted,
            hadGrantedBefore: true,
            previousCodeIdentity: "abc",
            currentCodeIdentity: "def"
        ) == .granted)

        let missing = PermissionSnapshot(accessibility: false, postEvent: false, inputMonitoring: false)
        #expect(PermissionStatePolicy.recoveryState(
            snapshot: missing,
            hadGrantedBefore: false,
            previousCodeIdentity: nil,
            currentCodeIdentity: "def"
        ) == .firstTimeSetup)

        #expect(PermissionStatePolicy.recoveryState(
            snapshot: missing,
            hadGrantedBefore: true,
            previousCodeIdentity: "old-cdhash",
            currentCodeIdentity: "new-cdhash"
        ) == .staleAfterUpdate)

        #expect(PermissionStatePolicy.recoveryState(
            snapshot: missing,
            hadGrantedBefore: true,
            previousCodeIdentity: "same-cdhash",
            currentCodeIdentity: "same-cdhash"
        ) == .revokedOrIncomplete)
    }

    @Test("Accessibility requires both AX trust and postEvent access")
    func accessibilityRequiresBothFlags() {
        let partial = PermissionSnapshot(accessibility: true, postEvent: false, inputMonitoring: true)
        #expect(!partial.isAccessibilityGranted)
        #expect(!partial.isFullyGranted)
        #expect(partial.missingDescription == "輔助使用")
    }
}
