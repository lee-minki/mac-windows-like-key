import Carbon.HIToolbox
import CoreGraphics
import Foundation

@main
struct NativeInputSourceSmoke {
    static func verifySetupRouting(_ interceptor: KeyInterceptor) {
        let settings = "com.apple.systempreferences"
        let codex = "com.openai.codex"
        func hotKey(_ enabled: Bool, _ parameters: [Int]) -> [String: Any] {
            ["enabled": enabled, "value": ["parameters": parameters]]
        }
        let functionKeyFlag = 0x800000 // Observed in the macOS symbolic hotkey for bare F17.
        let configured = NativeInputSourceShortcut.isConfigured(hotKey(true, [65535, kVK_F17, functionKeyFlag]))
        precondition(configured, "bare F17 with the intrinsic function-key flag should be recognized")
        precondition(NativeInputSourceShortcut.isConfigured(hotKey(true, [65535, kVK_F17, 0])))
        let unusableEntries: [[String: Any]?] = [
            nil, [:], hotKey(false, [65535, kVK_F17, 0]), hotKey(true, [65535, kVK_F16, 0]),
            hotKey(true, [65535, kVK_F17, 262144]), hotKey(true, [65535, kVK_F17]),
            hotKey(false, [65535, kVK_F17, functionKeyFlag]), hotKey(true, [65535, kVK_F16, functionKeyFlag])
        ]
        precondition(unusableEntries.allSatisfy { !NativeInputSourceShortcut.isConfigured($0) })
        for modifier: CGEventFlags in [.maskShift, .maskControl, .maskAlternate, .maskCommand] {
            let parameters = [65535, kVK_F17, functionKeyFlag | Int(modifier.rawValue)]
            precondition(!NativeInputSourceShortcut.isConfigured(hotKey(true, parameters)), "modified F17 must be rejected")
        }
        let control = Int(CGEventFlags.maskControl.rawValue)
        precondition(NativeInputSourceShortcut.hasManagedControlSpace(hotKey(true, [32, kVK_Space, control])))
        let unusableControlSpace: [[String: Any]?] = [
            nil, [:], hotKey(false, [32, kVK_Space, control]), hotKey(true, [32, kVK_Space]),
            hotKey(true, [32, kVK_Space, control | Int(CGEventFlags.maskShift.rawValue)]),
            hotKey(true, [65535, kVK_F17, control])
        ]
        precondition(unusableControlSpace.allSatisfy { !NativeInputSourceShortcut.hasManagedControlSpace($0) })
        let scenarios: [(Bool, String?, Bool, Int)] = [
            (false, settings, configured, kVK_F16), (false, codex, configured, kVK_F16),
            (true, settings, false, kVK_F17), (true, codex, false, kVK_F16),
            (true, codex, configured, kVK_F17), (true, nil, configured, kVK_F16), (true, "", false, kVK_F16)
        ]
        for (requested, frontmost, enabled, expectedKey) in scenarios {
            interceptor.nativeLocalInputSourceKey = KeyInterceptor.shouldEnableNativeLocalKey(
                requested: requested, frontmostBundleId: frontmost, shortcutConfigured: enabled
            )
            precondition(interceptor.inputSourceHIDKeyCode == Int64(expectedKey), "unexpected route for \(frontmost ?? "unknown")")
        }
    }

    static func main() {
        HIDRemapper.skipExternalHidutilCallsForTesting = true
        let interceptor = KeyInterceptor()
        var triggers = 0
        interceptor.onInputSourceToggle = { triggers += 1 }

        // Exercise the tap's keyboard handler in process. No event is posted.
        func deliver(_ key: Int, _ type: CGEventType, forwarded: Bool, isRepeat: Bool = false,
                     output: Int? = nil, flags: CGEventFlags = []) {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: type == .keyDown)!
            event.flags = flags
            event.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
            let result = interceptor.handleKeyboardEvent(type: type, event: event)
            precondition((result != nil) == forwarded, "unexpected delivery for key \(key), type \(type)")
            if let result {
                precondition(result.takeUnretainedValue() === event, "must forward the original event")
                precondition(event.getIntegerValueField(.keyboardEventKeycode) == Int64(output ?? key), "unexpected output key")
            }
        }
        func press(_ key: Int, forwarded: Bool, triggersOnce: Bool, flags: CGEventFlags = []) {
            let previousTriggers = triggers
            for (type, isRepeat) in [(CGEventType.keyDown, false), (.keyDown, true), (.keyUp, false)] {
                deliver(key, type, forwarded: forwarded, isRepeat: isRepeat, flags: flags)
                precondition(triggers - previousTriggers == (triggersOnce ? 1 : 0), "incorrect toggle count")
            }
        }

        precondition(!interceptor.nativeLocalInputSourceKey && interceptor.inputSourceHIDKeyCode == Int64(kVK_F16))
        verifySetupRouting(interceptor)
        press(kVK_F16, forwarded: false, triggersOnce: true)
        press(kVK_F17, forwarded: true, triggersOnce: false)
        interceptor.isTerminalAppFocused = true
        press(kVK_F16, forwarded: false, triggersOnce: true)
        interceptor.isTerminalAppFocused = false
        let beforeGap = triggers
        deliver(kVK_F16, .keyDown, forwarded: false)
        deliver(kVK_F16, .keyDown, forwarded: false) // A fresh physical press after the previous release was missed.
        deliver(kVK_F16, .keyDown, forwarded: false, isRepeat: true)
        deliver(kVK_F16, .keyUp, forwarded: false)
        precondition(triggers == beforeGap + 2, "a missed release must not swallow the next press")

        interceptor.nativeLocalInputSourceKey = true
        precondition(interceptor.inputSourceHIDKeyCode == Int64(kVK_F17))
        interceptor.loadCustomMappings([Int64(kVK_F17): Int64(kVK_ANSI_A)])
        interceptor.nativeTriggerHasControlSpace = true
        interceptor.nativeTriggerSecureInputEnabled = { false }
        // Activation notifications can arrive after a physical key; a stale
        // Chrome or Store association must never replay into the new owner.
        for (cached, actual) in [("com.google.Chrome", "com.apple.Music"),
                                 ("com.apple.AppStore", "com.openai.codex"),
                                 ("com.apple.Music", "com.google.Chrome")] {
            interceptor.cachedBundleId = cached
            interceptor.nativeTriggerFrontmostBundleID = { actual }
            press(kVK_F17, forwarded: true, triggersOnce: false)
        }
        interceptor.nativeTriggerFrontmostBundleID = { nil }
        interceptor.cachedBundleId = "com.google.Chrome"
        press(kVK_F17, forwarded: true, triggersOnce: false)
        for managed in ["com.google.Chrome", "com.apple.Music", "com.apple.AppStore"] {
            interceptor.cachedBundleId = managed
            interceptor.nativeTriggerFrontmostBundleID = { managed }
            interceptor.nativeTriggerHasControlSpace = false
            press(kVK_F17, forwarded: true, triggersOnce: false)
            interceptor.nativeTriggerHasControlSpace = true
            interceptor.nativeTriggerSecureInputEnabled = { true }
            press(kVK_F17, forwarded: true, triggersOnce: false)
            interceptor.nativeTriggerSecureInputEnabled = { false }
            press(kVK_F17, forwarded: false, triggersOnce: true)
            for modifier: CGEventFlags in [.maskShift, .maskCommand, .maskAlternate, .maskControl] {
                press(kVK_F17, forwarded: true, triggersOnce: false, flags: modifier.union(.maskSecondaryFn))
            }
            press(kVK_F17, forwarded: false, triggersOnce: true, flags: [.maskSecondaryFn, .maskAlphaShift])
        }
        deliver(kVK_F17, .keyDown, forwarded: false)
        interceptor.cachedBundleId = "com.apple.TextEdit"
        interceptor.nativeTriggerFrontmostBundleID = { "com.apple.TextEdit" }
        deliver(kVK_F17, .keyDown, forwarded: false, isRepeat: true)
        deliver(kVK_F17, .keyUp, forwarded: false)
        deliver(kVK_F17, .keyDown, forwarded: true)
        interceptor.cachedBundleId = "com.apple.AppStore"
        interceptor.nativeTriggerFrontmostBundleID = { "com.apple.AppStore" }
        deliver(kVK_F17, .keyUp, forwarded: true)
        interceptor.cachedBundleId = nil
        for isTerminal in [false, true] {
            interceptor.isTerminalAppFocused = isTerminal
            press(kVK_F17, forwarded: true, triggersOnce: false)
            press(kVK_F16, forwarded: true, triggersOnce: false)
            precondition(interceptor.activeBufferedReplayWindowForTesting == "none", "native keys must not start a replay")
        }
        interceptor.isTerminalAppFocused = false
        deliver(kVK_F17, .keyDown, forwarded: true)
        interceptor.isRemoteMacAppFocused = true
        deliver(kVK_F17, .keyUp, forwarded: true)
        deliver(kVK_F17, .keyDown, forwarded: true, output: kVK_ANSI_A)
        interceptor.isRemoteMacAppFocused = false
        interceptor.loadCustomMappings([:])
        deliver(kVK_F17, .keyDown, forwarded: true, isRepeat: true, output: kVK_ANSI_A)
        deliver(kVK_F17, .keyUp, forwarded: true, output: kVK_ANSI_A)

        interceptor.isRemoteMacAppFocused = true
        precondition(interceptor.inputSourceHIDKeyCode == Int64(kVK_F16))
        press(kVK_F16, forwarded: false, triggersOnce: true)
        deliver(kVK_F16, .keyDown, forwarded: false)
        interceptor.isRemoteMacAppFocused = false
        interceptor.finishBufferedReplayForRouteChange()
        deliver(kVK_F16, .keyUp, forwarded: false) // Pair with the suppressed press from Screen Sharing.
        press(kVK_F16, forwarded: true, triggersOnce: false)

        interceptor.isVdiAppFocused = true
        precondition(interceptor.inputSourceHIDKeyCode == Int64(kVK_F16))
        press(kVK_F16, forwarded: true, triggersOnce: true)
        interceptor.beginVdiRelayCooldownWindow()
        interceptor.isVdiAppFocused = false
        precondition(interceptor.inputSourceHIDKeyCode == Int64(kVK_F17))
        press(kVK_F17, forwarded: true, triggersOnce: false)  // Even with a pending VDI cooldown.

        interceptor.nativeLocalInputSourceKey = false
        precondition(interceptor.inputSourceHIDKeyCode == Int64(kVK_F16))
        press(kVK_F16, forwarded: false, triggersOnce: true)
        print("native_input_source_smoke: PASS (in-process events only)")
    }
}
