import ShiftIMECore
import Testing

@Suite("FocusHandoffPolicy")
struct FocusHandoffPolicyTests {
    @Test("Blocks Finder, Spotlight, Raycast, Alfred, and NotificationCenter")
    func blocksProtectedApps() {
        for bundleID in [
            "com.apple.finder",
            "com.apple.Spotlight",
            "com.raycast.macos",
            "com.runningwithcrayons.Alfred",
            "com.apple.notificationcenterui",
            "com.apple.controlcenter"
        ] {
            let ctx = FocusContextSnapshot(
                targetPID: 10,
                frontmostPID: 10,
                frontmostBundleID: bundleID,
                focusedElementPID: 10,
                focusedRole: "AXTextField",
                focusedSubrole: nil,
                ancestorRoles: [],
                textStatus: .editable
            )
            let decision = FocusHandoffPolicy.evaluate(ctx)
            #expect(decision != .allow)
        }
    }

    @Test("Blocks Popovers, Menus, Sheets, SecureTextFields, PID mismatches, and nonEditable controls")
    func blocksTransientContainersAndNonEditable() {
        let popoverCtx = FocusContextSnapshot(
            targetPID: 10, frontmostPID: 10, frontmostBundleID: "com.apple.Safari",
            focusedElementPID: 10, focusedRole: "AXTextField", focusedSubrole: nil,
            ancestorRoles: ["AXGroup", "AXPopover"], textStatus: .editable
        )
        #expect(FocusHandoffPolicy.evaluate(popoverCtx) == .skip(.transientContainer))

        let secureCtx = FocusContextSnapshot(
            targetPID: 10, frontmostPID: 10, frontmostBundleID: "com.apple.Safari",
            focusedElementPID: 10, focusedRole: "AXTextField", focusedSubrole: "AXSecureTextField",
            ancestorRoles: [], textStatus: .editable
        )
        #expect(FocusHandoffPolicy.evaluate(secureCtx) == .skip(.secureField))

        let pidMismatchCtx = FocusContextSnapshot(
            targetPID: 10, frontmostPID: 10, frontmostBundleID: "com.apple.Safari",
            focusedElementPID: 20, focusedRole: "AXTextField", focusedSubrole: nil,
            ancestorRoles: [], textStatus: .editable
        )
        #expect(FocusHandoffPolicy.evaluate(pidMismatchCtx) == .skip(.pidMismatch))

        let buttonCtx = FocusContextSnapshot(
            targetPID: 10, frontmostPID: 10, frontmostBundleID: "com.apple.Safari",
            focusedElementPID: 10, focusedRole: "AXButton", focusedSubrole: nil,
            ancestorRoles: [], textStatus: .nonEditable
        )
        #expect(FocusHandoffPolicy.evaluate(buttonCtx) == .skip(.nonEditableControl))
    }

    @Test("Allows editable native fields and unknown custom surfaces like Muse")
    func allowsEditableAndUnknownNormalApps() {
        let museCtx = FocusContextSnapshot(
            targetPID: 31509, frontmostPID: 31509, frontmostBundleID: "com.meta.endo",
            focusedElementPID: nil, focusedRole: nil, focusedSubrole: nil,
            ancestorRoles: [], textStatus: .unknown
        )
        #expect(FocusHandoffPolicy.evaluate(museCtx) == .allow)

        let textEditCtx = FocusContextSnapshot(
            targetPID: 50, frontmostPID: 50, frontmostBundleID: "com.apple.TextEdit",
            focusedElementPID: 50, focusedRole: "AXTextArea", focusedSubrole: nil,
            ancestorRoles: ["AXScrollArea", "AXWindow"], textStatus: .editable
        )
        #expect(FocusHandoffPolicy.evaluate(textEditCtx) == .allow)
    }
}
