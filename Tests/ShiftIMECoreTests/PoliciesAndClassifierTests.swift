import ShiftIMECore
import Testing

@Suite("Policies and Classifiers")
struct PoliciesAndClassifierTests {
    @Test("PinyinInputSourceClassifier recognizes only Apple standard Pinyin")
    func pinyinClassifier() {
        #expect(PinyinInputSourceClassifier.isApplePinyin(
            id: "com.apple.inputmethod.TCIM.Pinyin",
            localizedName: "Pinyin – Traditional"
        ))
        #expect(PinyinInputSourceClassifier.isApplePinyin(
            id: "com.apple.inputmethod.SCIM.ITABC",
            localizedName: "Pinyin – Simplified"
        ))
        #expect(PinyinInputSourceClassifier.isApplePinyin(
            id: "com.apple.keylayout.TraditionalPinyinKeyboard",
            localizedName: "Pinyin – Traditional"
        ))
        #expect(!PinyinInputSourceClassifier.isApplePinyin(
            id: "com.apple.inputmethod.TCIM.Zhuyin",
            localizedName: "Zhuyin – Traditional"
        ))
        #expect(!PinyinInputSourceClassifier.isApplePinyin(
            id: "com.apple.inputmethod.SCIM.Shuangpin",
            localizedName: "Shuangpin – Simplified"
        ))
        #expect(!PinyinInputSourceClassifier.isApplePinyin(
            id: "im.rime.inputmethod.Squirrel.Hans",
            localizedName: "Pinyin"
        ))
    }

    @Test("InputSourceSelectionPolicy handles confirmed, activating, missing, and retry states")
    func selectionPolicy() {
        #expect(InputSourceSelectionPolicy.decision(
            expectedID: "com.apple.inputmethod.TCIM.Pinyin",
            currentID: "com.apple.inputmethod.TCIM.Pinyin",
            isSelected: true
        ) == .confirmed)
        #expect(InputSourceSelectionPolicy.decision(
            expectedID: "com.apple.inputmethod.TCIM.Pinyin",
            currentID: "com.apple.inputmethod.TCIM.Pinyin",
            isSelected: false
        ) == .waitForSelection)
        #expect(InputSourceSelectionPolicy.decision(
            expectedID: "com.apple.inputmethod.TCIM.Pinyin",
            currentID: "com.apple.inputmethod.TCIM.Pinyin",
            isSelected: nil
        ) == .waitForSelection)
        #expect(InputSourceSelectionPolicy.decision(
            expectedID: "com.apple.inputmethod.TCIM.Pinyin",
            currentID: nil,
            isSelected: true
        ) == .waitForSelection)
        #expect(InputSourceSelectionPolicy.decision(
            expectedID: "com.apple.inputmethod.TCIM.Pinyin",
            currentID: "com.apple.keylayout.ABC",
            isSelected: true
        ) == .retrySelection)
    }

    @Test("ApplicationBypassPolicy detects remote apps, game categories, and game paths")
    func applicationBypassPolicy() {
        #expect(ApplicationBypassPolicy.isAutomaticallyBypassed(
            bundleIdentifier: "com.parsecgaming.parsec",
            localizedName: "Parsec",
            bundlePath: "/Applications/Parsec.app",
            applicationCategory: nil
        ))
        #expect(ApplicationBypassPolicy.isAutomaticallyBypassed(
            bundleIdentifier: "com.netease.uuremote",
            localizedName: "UU远程",
            bundlePath: "/Applications/UURemote.app",
            applicationCategory: nil
        ))
        #expect(ApplicationBypassPolicy.isAutomaticallyBypassed(
            bundleIdentifier: "com.example.game",
            localizedName: "Example Game",
            bundlePath: "/Users/test/Library/Application Support/Steam/steamapps/common/Example/Example.app",
            applicationCategory: nil
        ))
        #expect(ApplicationBypassPolicy.isAutomaticallyBypassed(
            bundleIdentifier: "com.example.arcade",
            localizedName: "Example Arcade",
            bundlePath: "/Applications/Example Arcade.app",
            applicationCategory: "public.app-category.games"
        ))
        #expect(ApplicationBypassPolicy.isAutomaticallyBypassed(
            bundleIdentifier: "com.example.rpg",
            localizedName: "Example RPG",
            bundlePath: "/Applications/Example RPG.app",
            applicationCategory: "public.app-category.role-playing-games"
        ))
        #expect(!ApplicationBypassPolicy.isAutomaticallyBypassed(
            bundleIdentifier: "com.apple.Safari",
            localizedName: "Safari",
            bundlePath: "/Applications/Safari.app",
            applicationCategory: "public.app-category.productivity"
        ))

        let safari = ApplicationIdentity(
            bundleIdentifier: "com.apple.Safari",
            localizedName: "Safari",
            bundlePath: "/Applications/Safari.app",
            applicationCategory: "public.app-category.productivity"
        )
        #expect(!ApplicationBypassPolicy.shouldBypass(application: safari, excludedBundleIDs: [], automaticallyBypassRemoteAppsAndGames: true))
        #expect(ApplicationBypassPolicy.shouldBypass(application: safari, excludedBundleIDs: ["com.apple.Safari"], automaticallyBypassRemoteAppsAndGames: false))
    }

    @Test("InputSourceDescriptor computes shortLabel for Chinese, English, and other languages")
    func descriptorShortLabel() {
        #expect(InputSourceDescriptor(id: "zh", name: "注音", languages: ["zh-Hant"]).shortLabel == "中")
        #expect(InputSourceDescriptor(id: "en", name: "ABC", languages: ["en"]).shortLabel == "英")
        #expect(InputSourceDescriptor(id: "ja", name: "Hiragana", languages: ["ja"]).shortLabel == "H")
    }
}
