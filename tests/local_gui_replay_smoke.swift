// Compiled with WINMACKEY_LOCAL_GUI_REPLAY_TEST. No global event tap or real output destinations.
import AppKit
import Carbon.HIToolbox

@main
enum Probe {
    struct Origin {
        var isActive: Bool { Probe.appActive }
        var bundleIdentifier: String? { Probe.bundle }
        var isTerminated: Bool { false }
        var processIdentifier: pid_t { 4242 }
    }
    struct Focus {
        private var original: String?
        var resolved: Bool { original != nil }
        var verifiedStoreSearch: Bool { bundle == "com.apple.AppStore" && original == "search" }
        var replayVerificationClient: String? {
            guard resolved, !requiresClickFocus else { return nil }
            if bundle == "com.google.Chrome" { return "Chrome" }
            if verifiedStoreSearch { return "App Store search" }
            return bundle == "com.apple.Music" && original == "search" ? "Music search" : nil
        }
        var isForegroundOwner: Bool { Probe.appActive }
        let application = Origin()
        static var clickCount: UInt64 { Probe.clicks }
        let initialClickCount = Self.clickCount
        private var target: String?
        private var captured: KeyInterceptor.AppStoreClick?
        var sameClickEpoch: Bool { captured?.isCurrent ?? (Self.clickCount == initialClickCount) }
        var requiresClickFocus: Bool { target != nil }
        private let readyAt: DispatchTime
        private let available: Bool
        init(_ app: NSRunningApplication, click: KeyInterceptor.AppStoreClick?) {
            available = canIdentify
            readyAt = .now() + .milliseconds(coldDelayMs)
            original = available && coldDelayMs == 0 ? currentField : nil
            if let click, bundle == "com.apple.AppStore", original == "outline" || original == nil {
                captured = click
                target = clickHit ?? "outside search"
                original = nil
            }
        }
        func searchFieldRejection(in bundle: String, timeout: Float) -> String? { Probe.bundle == bundle && original == "search" ? nil : "role-different" }
        func ownsSameField(as other: Self) -> Bool {
            original != nil && original == other.original
        }
        func resolving(timeout: Float, invalidated: inout Bool) -> Self? {
            if available, DispatchTime.now() < readyAt {
                // Model a delayed AX response, including its caller-supplied
                // deadline, without repeatedly spinning the background poller.
                let deadline = DispatchTime.now() + .nanoseconds(Int(timeout * 1_000_000_000))
                _ = DispatchSemaphore(value: 0).wait(timeout: min(readyAt, deadline))
            }
            guard available, DispatchTime.now() >= readyAt,
                  appActive, sameClickEpoch else { return nil }
            var copy = self
            if let target, target != "search" { invalidated = true; return nil }
            if let target, target != currentField {
                invalidated = currentField != "outline"
                return nil
            }
            copy.original = currentField
            return copy
        }
        func replayFieldCheck(timeout: Float) -> KeyInterceptor.ReplayFieldCheck {
            guard isForegroundOwner else { return .owner }
            guard original != nil else { return .unbound }
            if replayReadBusy() { return .init(status: replayUnavailableStatus, sameElement: nil) }
            guard let same = matches(timeout: timeout, requireIdentifiedField: true) else { return .busy }
            return .init(status: .success, sameElement: same)
        }
        func matches(timeout: Float = 0.008, requireIdentifiedField: Bool = false) -> Bool? {
            if requireIdentifiedField, readLock.withLock({
                guard unavailableIdentifiedReads > 0 else { return false }
                unavailableIdentifiedReads -= 1
                return true
            }) { return nil }
            if replayReadBusy() { return nil }
            if delayFieldRead {
                // One slow response completes off the main queue. A later
                // read can then verify the same actual field while replaying.
                if timeout < 0.070 { return nil }
                delayFieldRead = false
            }
            let same = appActive && original == currentField && (!requiresClickFocus || sameClickEpoch)
            if same && requireIdentifiedField && !Thread.isMainThread && redirectAfterWorkerRead {
                DispatchQueue.main.async { Probe.field = "different field" }
            }
            return same
        }
    }
    struct Observed {
        let code: Int
        let type: CGEventType
        let flags: CGEventFlags
        var shifted: Bool { flags.contains(.maskShift) }
        var controlled: Bool { flags.contains(.maskControl) }
        var down: Bool { type == .keyDown }
        let language: String
        let via: String
    }
    static var clicks: UInt64 = 0
    static var coldDelayMs = 0
    static var canIdentify = true
    static var activeUntil: DispatchTime?
    static var appActive: Bool { activeUntil.map { DispatchTime.now() < $0 } ?? true }
    static var secureInputEnabled = false
    static var physicalControlHeld = false
    static var afterDelivery: ((Int, CGEventType, String) -> Void)?
    static var redirectAfterWorkerRead = false
    static var replayUnavailableStatus: AXError = .cannotComplete
    static var delayFieldRead = false
    static var unavailableIdentifiedReads = 0
    private static let readLock = NSLock()
    private static var busyUntil: DispatchTime = .init(uptimeNanoseconds: 0)
    private static var failedReads = 0
    static var unavailableReplayReads: Int { readLock.withLock { failedReads } }
    static func busyReplayReads(for milliseconds: Int) {
        readLock.withLock {
            busyUntil = .now() + .milliseconds(milliseconds)
            failedReads = 0
        }
    }
    static func replayReadBusy() -> Bool {
        readLock.withLock {
            guard DispatchTime.now() < busyUntil else { return false }
            failedReads += 1
            return true
        }
    }
    static var field = "original"
    static var bundle = ""
    static var clickHit: String?
    static var transition: (when: DispatchTime, field: String)?
    static var currentField: String {
        if let transition, DispatchTime.now() >= transition.when { return transition.field }
        return field
    }
    static var language = "A"
    static var out: [Observed] = []
    private static let isolated = CGEventSource(stateID: .privateState)!

    static func record(_ event: CGEvent, via: String) {
        out.append(Observed(code: Int(event.getIntegerValueField(.keyboardEventKeycode)),
                            type: event.type, flags: event.flags, language: language, via: via))
        afterDelivery?(Int(event.getIntegerValueField(.keyboardEventKeycode)), event.type, via)
    }

    static func press(_ app: KeyInterceptor, _ code: Int, down: Bool, autorepeat: Bool = false, flags: CGEventFlags = []) {
        let event = CGEvent(keyboardEventSource: isolated, virtualKey: CGKeyCode(code), keyDown: down)!
        event.flags = code == kVK_F17 ? flags.union(.maskSecondaryFn) : flags
        event.setIntegerValueField(.keyboardEventAutorepeat, value: autorepeat ? 1 : 0)
        app.feed(event)
    }

    static func click(_ app: KeyInterceptor, left: Bool = true) {
        clicks += 1
        app.recordPointerDown(left ? .leftMouseDown : .rightMouseDown, at: CGPoint(x: 30, y: 15),
                              appStorePID: NSRunningApplication.current.processIdentifier,
                              timestamp: DispatchTime.now().uptimeNanoseconds)
    }

    static func tap(_ app: KeyInterceptor, _ code: Int) {
        press(app, code, down: true)
        press(app, code, down: false)
    }

    static func waitUntil(line: UInt = #line, _ condition: () -> Bool) {
        let deadline = Date(timeIntervalSinceNow: 3)
        while !condition() && Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.001))
        }
        precondition(condition(), "timed out waiting for replay at line \(line)")
    }

    @MainActor private static func testDelayedChromeReplay() {
        typealias Check = KeyInterceptor.ReplayFieldCheck
        precondition(Check(status: .success, sameElement: true).match == true)
        precondition(Check(status: .success, sameElement: false).match == false)
        precondition(Check(status: .invalidUIElement, sameElement: nil).match == false)
        for status in [AXError.noValue, .success, .cannotComplete] {
            precondition(Check(status: status, sameElement: nil).match == nil)
        }

        for (status, delay) in [(AXError.cannotComplete, 650), (.noValue, 550), (.success, 120)] {
            let f = Fixture("A", "com.google.Chrome")
            f.beforeReplay = {
                replayUnavailableStatus = status
                busyReplayReads(for: delay)
            }
            tap(f.app, kVK_F16)
            tap(f.app, kVK_ANSI_R)
            waitUntil { unavailableReplayReads >= 2 }
            precondition(out.isEmpty)
            // A second switch and its following key arrive in the same field
            // during the first wait. Their language boundary must stay ordered.
            tap(f.app, kVK_ANSI_K)
            tap(f.app, kVK_F16)
            tap(f.app, kVK_ANSI_J)
            f.beforeReplay = nil
            waitUntil { out.count == 6 }
            precondition(out.map(\.code) == [kVK_ANSI_R, kVK_ANSI_R, kVK_ANSI_K, kVK_ANSI_K, kVK_ANSI_J, kVK_ANSI_J])
            precondition(out.map(\.language) == ["K", "K", "K", "K", "A", "A"])
            precondition(out.allSatisfy { $0.via == "replay" } && f.completed == 2 && !f.inputs.controlHeld)
        }

        let redirected = Fixture("A", "com.google.Chrome")
        redirected.beforeReplay = {
            unavailableIdentifiedReads = 1
            redirectAfterWorkerRead = true
        }
        tap(redirected.app, kVK_F16)
        tap(redirected.app, kVK_ANSI_R)
        tap(redirected.app, kVK_ANSI_K)
        waitUntil { field == "different field" && redirected.app.activeBufferedReplayWindowForTesting == "none" }
        precondition(out.isEmpty, "a field change after the worker reply must cancel even the first buffered down")
        tap(redirected.app, kVK_ANSI_J)
        precondition(out.map(\.via) == ["pass", "pass"] && !redirected.inputs.controlHeld)

        for flags: CGEventFlags in [[], .maskShift, .maskCommand] {
            let f = Fixture("A", "com.google.Chrome")
            f.beforeReplay = { busyReplayReads(for: 150) }
            tap(f.app, kVK_F16)
            tap(f.app, kVK_ANSI_X)
            waitUntil { unavailableReplayReads >= 2 }
            for down in [true, false] {
                let arrow = CGEvent(keyboardEventSource: isolated, virtualKey: CGKeyCode(kVK_LeftArrow), keyDown: down)!
                arrow.flags = flags
                f.app.feed(arrow)
            }
            tap(f.app, kVK_ANSI_J)
            waitUntil { out.count == 6 }
            precondition(out.map(\.code) == [kVK_ANSI_X, kVK_ANSI_X, kVK_LeftArrow, kVK_LeftArrow, kVK_ANSI_J, kVK_ANSI_J])
            precondition(out[2].shifted == flags.contains(.maskShift))
            precondition(out.allSatisfy { $0.via == "replay" } && !f.inputs.controlHeld)
        }

        // A programmatic focus departure can take place entirely between
        // AX polls. Once another editor is positively identified, returning to
        // the first editor must not deliver that previous generation's key.
        let roundTrip = Fixture("A", "com.google.Chrome")
        roundTrip.beforeReplay = { busyReplayReads(for: 320) }
        tap(roundTrip.app, kVK_F16)
        tap(roundTrip.app, kVK_ANSI_X)
        waitUntil { unavailableReplayReads >= 2 }
        field = "second field"
        roundTrip.app.cancelForChromeEditorChange()
        field = "original"
        tap(roundTrip.app, kVK_ANSI_P)
        waitUntil { roundTrip.app.activeBufferedReplayWindowForTesting == "none" }
        precondition(out.map(\.code) == [kVK_ANSI_P, kVK_ANSI_P] && out.allSatisfy { $0.via == "pass" })

        for interruption in ["different field", "click", "tab", "secure", "different app", "deadline"] {
            let f = Fixture("A", "com.google.Chrome")
            press(f.app, kVK_ANSI_J, down: true)
            f.beforeReplay = { busyReplayReads(for: interruption == "deadline" ? 1_200 : 180) }
            tap(f.app, kVK_F16)
            press(f.app, kVK_ANSI_J, down: false)
            tap(f.app, kVK_ANSI_R)
            waitUntil { unavailableReplayReads >= 2 }
            switch interruption {
            case "different field": field = "replacement"
            case "click": click(f.app)
            case "tab": tap(f.app, kVK_Tab)
            case "secure": secureInputEnabled = true
            case "different app": activeUntil = .now()
            default: break
            }
            waitUntil { out.contains { $0.code == kVK_ANSI_J && !$0.down } }
            precondition(out.filter { $0.code == kVK_ANSI_J }.map(\.via) == ["pass", "origin"])
            precondition(!out.contains { $0.code == kVK_ANSI_R })
            if interruption == "tab" { precondition(out.filter { $0.code == kVK_Tab }.map(\.via) == ["pass", "pass"]) }
            precondition(!f.inputs.controlHeld)
        }
    }

    @MainActor private static func testDelayedNativeSearchReplay(in bundle: String) {
        for end in ["same", "return to Korean", "other field", "non-search", "secure"] {
            let start = end == "return to Korean" ? "A" : "K"
            let f = Fixture(start, bundle)
            field = end == "non-search" ? "a text field outside search" : "search"
            // Model the native suggestion refresh after the first committed B.
            // Keep the physical B keyup, Z and period in their original order.
            afterDelivery = { code, type, via in
                if via == "replay", type == .keyDown, code == kVK_ANSI_B {
                    busyReplayReads(for: 610)
                }
            }
            tap(f.app, kVK_F16)
            for down in [true, false] {
                let b = CGEvent(keyboardEventSource: isolated, virtualKey: CGKeyCode(kVK_ANSI_B), keyDown: down)!
                b.flags = .maskShift
                f.app.feed(b)
            }
            tap(f.app, kVK_ANSI_Z)
            tap(f.app, kVK_ANSI_Period)
            waitUntil { unavailableReplayReads >= 2 }
            if end == "other field" { field = "replacement" }
            if end == "secure" { secureInputEnabled = true }
            let shouldReplay = end == "same" || end == "return to Korean"
            if shouldReplay {
                waitUntil { out.count == 6 }
                precondition(out.map(\.code) == [kVK_ANSI_B, kVK_ANSI_B, kVK_ANSI_Z, kVK_ANSI_Z, kVK_ANSI_Period, kVK_ANSI_Period])
                precondition(out[0].shifted && out[1].shifted && out.allSatisfy { $0.via == "replay" })
                precondition(out.allSatisfy { $0.language == (start == "K" ? "A" : "K") })
            } else {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.850))
                precondition(out.map(\.code) == [kVK_ANSI_B, kVK_ANSI_B])
            }
            precondition(!f.inputs.controlHeld && f.inputs.toggles == 1)
        }
    }

    @MainActor private static func testInputArrivingDuringReplay() {
        let fixture = Fixture("A", "com.google.Chrome")
        let backlog = [kVK_ANSI_R, kVK_ANSI_K, kVK_Space, kVK_ANSI_J, kVK_ANSI_D]
        var eventsAtNextMainTurn: Int?
        afterDelivery = { _, type, via in
            guard via == "replay", type == .keyDown else { return }
            afterDelivery = nil
            DispatchQueue.main.async {
                eventsAtNextMainTurn = out.count
                tap(fixture.app, kVK_F16)
                tap(fixture.app, kVK_ANSI_P)
            }
        }

        tap(fixture.app, kVK_F16)
        for code in backlog { tap(fixture.app, code) }
        waitUntil { out.count == (backlog.count + 1) * 2 }
        let expected = (backlog + [kVK_ANSI_P]).flatMap { [$0, $0] }
        precondition(out.map(\.code) == expected)
        precondition(out.map(\.down) == expected.indices.map { $0.isMultiple(of: 2) })
        precondition(out.dropLast(2).allSatisfy { $0.language == "K" })
        precondition(out.suffix(2).allSatisfy { $0.language == "A" } && !fixture.inputs.controlHeld)
        precondition((eventsAtNextMainTurn ?? expected.count) < backlog.count * 2,
                     "the main queue must service new input before the previous burst completes")
    }

    @MainActor private static func testPhysicalShortcutsDuringReplay() {
        for (shortcut, flags) in [(kVK_Tab, CGEventFlags.maskCommand), (kVK_ANSI_L, .maskCommand),
                                  (kVK_Space, .maskControl)] {
            let fixture = Fixture("A", "com.google.Chrome")
            let backlog = [kVK_ANSI_R, kVK_ANSI_K, kVK_ANSI_R, kVK_ANSI_K]
            let modifier = shortcut == kVK_Space ? kVK_Control : kVK_Command
            var injected = false
            afterDelivery = { code, type, via in
                if code == shortcut && type == .keyDown {
                    if shortcut == kVK_Space { language = "A" }
                    else { field = "new input target" }
                }
                guard !injected, code == backlog.first, type == .keyDown, via == "replay" else { return }
                injected = true
                DispatchQueue.main.async {
                    @MainActor func holdModifier(_ down: Bool) {
                        let edge = CGEvent(keyboardEventSource: isolated, virtualKey: CGKeyCode(modifier), keyDown: down)!
                        edge.type = .flagsChanged
                        edge.flags = down ? flags : []
                        fixture.app.feed(edge)
                    }
                    holdModifier(true)
                    for down in [true, false] {
                        let edge = CGEvent(keyboardEventSource: isolated, virtualKey: CGKeyCode(shortcut), keyDown: down)!
                        edge.flags = flags
                        fixture.app.feed(edge)
                    }
                    holdModifier(false)
                    tap(fixture.app, kVK_ANSI_J)
                }
            }
            tap(fixture.app, kVK_F16)
            for code in backlog { tap(fixture.app, code) }
            waitUntil { injected && fixture.app.activeBufferedReplayWindowForTesting == "none" &&
                out.contains { $0.code == kVK_ANSI_J && !$0.down } }
            let expected = backlog.flatMap { [$0, $0] } + [modifier, shortcut, shortcut, modifier, kVK_ANSI_J, kVK_ANSI_J]
            precondition(out.map(\.code) == expected)
            precondition(out.filter { $0.code == modifier }.allSatisfy { $0.type == .flagsChanged })
            precondition(out.suffix(5).allSatisfy { $0.via == "pass" } && !fixture.inputs.controlHeld,
                         "a focus/source shortcut and subsequent typing must stay on the native input path")
            precondition(out.suffix(2).allSatisfy { $0.language == (shortcut == kVK_Space ? "A" : "K") })
        }
    }

    @MainActor private static func testEditingShortcutsDuringReplay() {
        let shortcuts: [(Int, CGEventFlags)] = [(kVK_ANSI_A, .maskCommand), (kVK_ANSI_Z, .maskCommand),
                                                (kVK_ANSI_Z, [.maskCommand, .maskShift])]
        for (key, flags) in shortcuts {
            let fixture = Fixture("A", "com.google.Chrome")
            let prior = [kVK_ANSI_R, kVK_ANSI_K, kVK_ANSI_Q, kVK_ANSI_T, kVK_ANSI_Period]
            var chord: [(Int, CGEventType, CGEventFlags)] = [(kVK_Command, .flagsChanged, .maskCommand)]
            if flags.contains(.maskShift) { chord.append((kVK_Shift, .flagsChanged, flags)) }
            chord += [(key, .keyDown, flags), (key, .keyUp, flags)]
            if flags.contains(.maskShift) { chord.append((kVK_Shift, .flagsChanged, .maskCommand)) }
            chord.append((kVK_Command, .flagsChanged, []))
            afterDelivery = { [chord] code, type, via in
                guard code == kVK_ANSI_Period, type == .keyDown, via == "replay" else { return }
                afterDelivery = nil
                DispatchQueue.main.async {
                    for (code, type, flags) in chord {
                        let event = CGEvent(keyboardEventSource: isolated, virtualKey: CGKeyCode(code),
                                            keyDown: type != .keyUp)!
                        event.type = type
                        event.flags = flags
                        fixture.app.feed(event)
                    }
                    tap(fixture.app, kVK_ANSI_X)
                }
            }
            tap(fixture.app, kVK_F16)
            for code in prior { tap(fixture.app, code) }
            waitUntil { out.last?.code == kVK_ANSI_X && out.last?.type == .keyUp }
            let expected = prior.flatMap { [$0, $0] } + chord.map { $0.0 } + [kVK_ANSI_X, kVK_ANSI_X]
            precondition(out.map(\.code) == expected)
            for (observed, edge) in zip(out.dropFirst(prior.count * 2), chord) {
                precondition(observed.type == edge.1 && observed.flags == edge.2)
            }
            precondition(out.suffix(2).allSatisfy { $0.language == "K" && $0.flags.isEmpty })
            precondition(!fixture.inputs.controlHeld)
        }
    }

    @MainActor private static func testNativeShortcutTyping() {
        for bundle in ["com.google.Chrome", "com.apple.Music", "com.apple.AppStore"] {
            let fixture = Fixture("A", bundle)
            field = "search"
            fixture.app.nativeLocalInputSourceKey = true
            fixture.app.nativeTriggerHasControlSpace = true
            fixture.app.nativeTriggerFrontmostBundleID = { Probe.bundle }

            // F17 and the next letter overlap. The vowel arrives before the
            // consonant is released, the way fast two-set Korean is typed.
            let firstKeys = [kVK_ANSI_G, kVK_ANSI_O, kVK_ANSI_Q, kVK_ANSI_H, kVK_ANSI_K, kVK_Space]
            press(fixture.app, kVK_F17, down: true)
            press(fixture.app, kVK_ANSI_G, down: true)
            press(fixture.app, kVK_F17, down: true, autorepeat: true)
            press(fixture.app, kVK_F17, down: false)
            press(fixture.app, kVK_ANSI_O, down: true)
            press(fixture.app, kVK_ANSI_G, down: false)
            press(fixture.app, kVK_ANSI_O, down: false)
            for key in firstKeys.dropFirst(2) { tap(fixture.app, key) }
            tap(fixture.app, kVK_F17)
            tap(fixture.app, kVK_ANSI_A)
            precondition(out.isEmpty, "F17 and following keys must wait for managed source verification")
            let expected = [kVK_ANSI_G, kVK_ANSI_O, kVK_ANSI_G, kVK_ANSI_O]
                + firstKeys.dropFirst(2).flatMap { [$0, $0] } + [kVK_ANSI_A, kVK_ANSI_A]
            waitUntil { out.count >= expected.count }
            precondition(out.map(\.code) == expected && out.prefix(4).map(\.down) == [true, true, false, false])
            precondition(out.dropLast(2).allSatisfy { $0.language == "K" } && out.suffix(2).allSatisfy { $0.language == "A" },
                         "\(bundle) must deliver each fragment under the source selected by its own F17 press")
            precondition(fixture.completed == 2 && fixture.inputs.toggles == 2 && !fixture.inputs.controlHeld)
        }
        let passCases = [("com.google.Chrome", true), ("com.apple.Music", true), ("com.apple.AppStore", true),
                         ("com.apple.TextEdit", false), ("com.openai.codex", false), ("com.apple.systempreferences", false)]
        for (bundle, secure) in passCases {
            let fixture = Fixture("A", bundle)
            fixture.app.nativeLocalInputSourceKey = true
            fixture.app.nativeTriggerHasControlSpace = true
            fixture.app.nativeTriggerFrontmostBundleID = { Probe.bundle }
            secureInputEnabled = secure
            tap(fixture.app, kVK_F17)
            precondition(out.map(\.code) == [kVK_F17, kVK_F17] && out.map(\.down) == [true, false] &&
                         out.allSatisfy { $0.via == "pass" && $0.flags == .maskSecondaryFn })
            precondition(fixture.inputs.requests == 0 && fixture.app.activeBufferedReplayWindowForTesting == "none")
        }
        // A returning F17 can carry Control from our still-active synthetic
        // chord. A physical Control+F17 pressed at that same moment is separate.
        for physical in [false, true] {
            let fixture = Fixture("A", "com.google.Chrome")
            fixture.app.nativeLocalInputSourceKey = true
            fixture.app.nativeTriggerHasControlSpace = true
            fixture.app.nativeTriggerFrontmostBundleID = { Probe.bundle }
            tap(fixture.app, kVK_F17)
            tap(fixture.app, kVK_ANSI_R)
            waitUntil { fixture.inputs.controlHeld }
            physicalControlHeld = physical
            press(fixture.app, kVK_F17, down: true, flags: .maskControl)
            press(fixture.app, kVK_F17, down: false, flags: .maskControl)
            physicalControlHeld = false
            tap(fixture.app, kVK_ANSI_A)
            waitUntil { out.filter { $0.code == kVK_ANSI_A }.count == 2 }
            let forwardedF17 = out.filter { $0.code == kVK_F17 }
            precondition(forwardedF17.count == (physical ? 2 : 0))
            precondition(forwardedF17.allSatisfy { $0.flags == [.maskControl, .maskSecondaryFn] && $0.via == "pass" })
            precondition(fixture.inputs.toggles == (physical ? 1 : 2))
            let typed = out.filter { $0.code != kVK_F17 }
            precondition(typed.map(\.code) == [kVK_ANSI_R, kVK_ANSI_R, kVK_ANSI_A, kVK_ANSI_A])
            let lastLanguage = physical ? "K" : "A"
            precondition(typed.map(\.language) == ["K", "K", lastLanguage, lastLanguage])
        }
    }

    @MainActor private static func testQueuedStoreReturnAfterTransientKorean() {
        for end in ["same field", "other field", "secure"] {
            let f = Fixture("A", "com.apple.AppStore")
            field = "search"
            var workerStarted = false
            f.didStartBusyRecovery = {
                workerStarted = true
                if end == "other field" { field = "replacement" }
                if end == "secure" { secureInputEnabled = true }
            }
            tap(f.app, kVK_F16)
            let koreanKeys = [kVK_ANSI_G, kVK_ANSI_O, kVK_ANSI_Q, kVK_ANSI_H, kVK_ANSI_K, kVK_Space]
            for code in koreanKeys { tap(f.app, code) }
            tap(f.app, kVK_F16)
            tap(f.app, kVK_ANSI_A)
            waitUntil { language == "K" }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(23)) {
                language = "A"
                busyReplayReads(for: 460)
            }
            waitUntil { workerStarted }
            if end != "same field" {
                waitUntil { f.app.activeBufferedReplayWindowForTesting == "none" }
                precondition(f.inputs.exactKoreanWrites == 0 && out.isEmpty && !f.inputs.controlHeld)
                continue
            }
            waitUntil { out.count == (koreanKeys.count + 1) * 2 }
            precondition(out.map(\.code) == (koreanKeys + [kVK_ANSI_A]).flatMap { [$0, $0] })
            precondition(out.dropLast(2).allSatisfy { $0.language == "K" } && out.suffix(2).allSatisfy { $0.language == "A" },
                         "a 23ms Korean-to-ABC return must preserve the language on both sides of the queued Store switch")
            precondition(f.inputs.exactKoreanWrites == 1 && f.inputs.toggles == 2 && f.completed == 2 && !f.inputs.controlHeld,
                         "Store rollback: Korean writes=\(f.inputs.exactKoreanWrites), toggles=\(f.inputs.toggles), confirmed=\(f.completed), Control held=\(f.inputs.controlHeld)")
        }
    }

    @MainActor private static func testStoreReturnWhileShiftOverlapsSpace() {
        let fixture = Fixture("K", "com.apple.AppStore")
        field = "search"
        let english: [(Int, CGEventType, CGEventFlags)] = [
            (kVK_Shift, .flagsChanged, .maskShift), (kVK_ANSI_G, .keyDown, .maskShift),
            (kVK_ANSI_G, .keyUp, .maskShift), (kVK_Shift, .flagsChanged, []),
            (kVK_ANSI_O, .keyDown, []), (kVK_ANSI_O, .keyUp, []),
            (kVK_Shift, .flagsChanged, .maskShift), (kVK_ANSI_Slash, .keyDown, .maskShift),
            (kVK_ANSI_Slash, .keyUp, .maskShift), (kVK_Space, .keyDown, .maskShift),
            (kVK_Shift, .flagsChanged, []), (kVK_Space, .keyUp, [])
        ]
        // Two-set physical positions for "값을 읽고 해봐." following "Go? ".
        let korean = [kVK_ANSI_R, kVK_ANSI_K, kVK_ANSI_Q, kVK_ANSI_T, kVK_ANSI_D, kVK_ANSI_M, kVK_ANSI_F, kVK_Space,
                      kVK_ANSI_D, kVK_ANSI_L, kVK_ANSI_F, kVK_ANSI_R, kVK_ANSI_R, kVK_ANSI_H, kVK_Space,
                      kVK_ANSI_G, kVK_ANSI_O, kVK_ANSI_Q, kVK_ANSI_H, kVK_ANSI_K, kVK_ANSI_Period]
        tap(fixture.app, kVK_F16)
        for (code, type, flags) in english {
            let event = CGEvent(keyboardEventSource: isolated, virtualKey: CGKeyCode(code), keyDown: type != .keyUp)!
            event.type = type
            event.flags = flags
            fixture.app.feed(event)
        }
        tap(fixture.app, kVK_F16)
        for code in korean { tap(fixture.app, code) }
        waitUntil { language == "A" }
        DispatchQueue.main.asyncAfter(deadline: .now() + .microseconds(12_600)) { language = "K" }
        waitUntil { out.count == english.count + korean.count * 2 }
        for (event, expected) in zip(out, english) {
            precondition(event.code == expected.0 && event.type == expected.1 && event.flags == expected.2 && event.language == "A")
        }
        let tail = out.dropFirst(english.count)
        precondition(tail.map(\.code) == korean.flatMap { [$0, $0] })
        precondition(tail.allSatisfy { $0.language == "K" && $0.flags.isEmpty })
        precondition(fixture.inputs.exactABCWrites == 1 && fixture.inputs.toggles == 2 && !fixture.inputs.controlHeld)
    }

    @MainActor static func main() {
        // This fixture exercises real 2–165ms run-loop deadlines. A background
        // command can otherwise get tens of milliseconds of timer coalescing.
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical],
                                                             reason: "Testing keyboard replay deadlines")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        HIDRemapper.skipExternalHidutilCallsForTesting = true
        testNativeShortcutTyping()
        testQueuedStoreReturnAfterTransientKorean()
        testStoreReturnWhileShiftOverlapsSpace()
        testInputArrivingDuringReplay()
        testPhysicalShortcutsDuringReplay()
        testEditingShortcutsDuringReplay()
        for bundle in ["com.google.Chrome", "com.apple.AppStore"] {
            for start in ["A", "K"] {
                let next = start == "A" ? "K" : "A"
                let f = Fixture(start, bundle)
                tap(f.app, kVK_F16)
                tap(f.app, kVK_ANSI_R)
                tap(f.app, kVK_Space)
                tap(f.app, kVK_F16)
                tap(f.app, kVK_ANSI_J)
                precondition(out.isEmpty)
                waitUntil { out.count == 6 }
                precondition(out.map(\.code) == [kVK_ANSI_R, kVK_ANSI_R, kVK_Space, kVK_Space, kVK_ANSI_J, kVK_ANSI_J])
                precondition(out.map(\.down) == [true, false, true, false, true, false])
                precondition(out.map(\.language) == [next, next, next, next, start, start])
                precondition(f.inputs.requests == 2 && f.inputs.legacy == 0 && f.completed == 2)
            }
        }

        // The final Korean D is still down at the switch. Shift overlaps the
        // first English letter, then a second F16 overlaps the last letter.
        let rollover = Fixture("K", "com.google.Chrome")
        let strokes: [(Int, CGEventType, Bool)] = [
            (kVK_ANSI_D, .keyDown, false),
            (kVK_F16, .keyDown, false),
            (kVK_Shift, .flagsChanged, true),
            (kVK_ANSI_A, .keyDown, true),
            (kVK_F16, .keyUp, true),
            (kVK_ANSI_D, .keyUp, true),
            (kVK_Shift, .flagsChanged, false),
            (kVK_ANSI_B, .keyDown, false),
            (kVK_ANSI_A, .keyUp, false),
            (kVK_F16, .keyDown, false),
            (kVK_ANSI_R, .keyDown, false),
            (kVK_ANSI_B, .keyUp, false),
            (kVK_ANSI_K, .keyDown, false),
            (kVK_F16, .keyUp, false),
            (kVK_ANSI_R, .keyUp, false),
            (kVK_ANSI_K, .keyUp, false)
        ]
        for (code, type, shifted) in strokes {
            let event = CGEvent(keyboardEventSource: isolated, virtualKey: CGKeyCode(code), keyDown: type != .keyUp)!
            event.type = type
            event.flags = shifted ? .maskShift : []
            rollover.app.feed(event)
        }
        let delivered = strokes.filter { $0.0 != kVK_F16 }
        waitUntil { out.count == delivered.count }
        for (actual, expected) in zip(out, delivered) {
            precondition(actual.code == expected.0 && actual.type == expected.1 && actual.shifted == expected.2,
                         "overlapping Shift, F16 and printable keys must retain their order and original flags")
        }
        precondition(out.filter(\.down).map(\.language) == ["K", "A", "A", "K", "K"])
        precondition(rollover.inputs.toggles == 2 && rollover.completed == 2)

        let drift = Fixture("K", "com.google.Chrome")
        press(drift.app, kVK_ANSI_J, down: true)
        tap(drift.app, kVK_F16)
        tap(drift.app, kVK_ANSI_R)
        press(drift.app, kVK_ANSI_J, down: false)
        field = "another field"
        waitUntil { out.count >= 2 }
        precondition(out.map(\.code) == [kVK_ANSI_J, kVK_ANSI_J] && out.map(\.down) == [true, false])
        precondition(out.map(\.via) == ["pass", "origin"])

        let burst = Fixture("A", "com.google.Chrome")
        tap(burst.app, kVK_F16)
        for _ in 0..<6 { tap(burst.app, kVK_ANSI_R) }
        precondition(out.isEmpty, "fast input was submitted before Control was released")
        waitUntil { out.count == 12 }
        precondition(out.allSatisfy { $0.language == "K" })
        precondition(out.map(\.down) == Array(repeating: [true, false], count: 6).flatMap { $0 })

        let repaired = Fixture("K", "com.google.Chrome")
        repaired.inputs.rollBackNextEnglish = true
        tap(repaired.app, kVK_F16)
        tap(repaired.app, kVK_ANSI_W)
        tap(repaired.app, kVK_F16)
        tap(repaired.app, kVK_ANSI_R)
        waitUntil { out.count == 4 }
        precondition(out.map(\.code) == [kVK_ANSI_W,kVK_ANSI_W,kVK_ANSI_R,kVK_ANSI_R] &&
                     out.map(\.language) == ["A","A","K","K"] && out.allSatisfy { $0.via == "replay" } &&
                     repaired.inputs.exactABCWrites == 1 && repaired.inputs.toggles == 2 && repaired.completed == 2,
                     "a repaired English switch must deliver its buffered letters before the next F16")

        for editor in ["search", "lyrics"] {
            let music = Fixture("K", "com.apple.Music")
            field = editor
            music.inputs.rollBackNextEnglish = true
            tap(music.app, kVK_F16)
            tap(music.app, kVK_ANSI_P)
            waitUntil { out.count == 2 && !music.state.hasPendingInputSourceVerification }
            let allowed = editor == "search"
            precondition(music.inputs.exactABCWrites == (allowed ? 1 : 0) &&
                         out.allSatisfy { $0.language == (allowed ? "A" : "K") })
        }
        for start in ["A", "K"] {
            for editor in ["search", "other"] {
                let f = Fixture(start, "com.apple.AppStore")
                field = editor
                f.inputs.ignoreChord = true
                tap(f.app, kVK_F16)
                tap(f.app, kVK_ANSI_R)
                waitUntil { out.count == 2 && !f.state.hasPendingInputSourceVerification }
                let expected = editor == "search" ? (start == "A" ? "K" : "A") : start
                precondition(f.inputs.requests == 1 && f.inputs.toggles == 1 &&
                             out.allSatisfy { $0.language == expected } && f.completed == (editor == "search" ? 1 : 0))
            }
        }
        for unavailable in [1, 2, 1_000] {
            let f = Fixture("A", "com.apple.AppStore")
            field = "search"
            f.beforeSearchRecovery = { [inputs = f.inputs] reserveWindow in
                // Model a busy field after the unanswered chord, once the initial search focus is bound.
                if !reserveWindow && inputs.toggles > 0 { unavailableIdentifiedReads = unavailable }
            }
            f.inputs.ignoreChord = true
            let recovers = unavailable < 1_000
            if !recovers { press(f.app, kVK_ANSI_J, down: true) }
            tap(f.app, kVK_F16)
            tap(f.app, kVK_ANSI_R)
            if !recovers { press(f.app, kVK_ANSI_J, down: false) }
            waitUntil { out.count == 2 && !f.state.hasPendingInputSourceVerification }
            if recovers {
                precondition(out.allSatisfy { $0.code == kVK_ANSI_R && $0.language == "K" })
            } else {
                // The field stayed inaccessible during both source recovery and
                // replay. Only balance the physical down already delivered.
                precondition(out.allSatisfy { $0.code == kVK_ANSI_J } &&
                             out.map(\.via) == ["pass", "origin"] && out.map(\.down) == [true, false])
            }
            precondition(f.completed == (recovers ? 1 : 0) && f.inputs.requests == 1)
        }
        let redirected = Fixture("K", "com.apple.AppStore")
        field = "search"
        redirected.inputs.ignoreChord = true
        redirected.beforeSearchRecovery = { reserve in
            if !reserve { unavailableIdentifiedReads = 2; redirectAfterWorkerRead = true }
        }
        press(redirected.app, kVK_ANSI_J, down: true)
        tap(redirected.app, kVK_F16)
        tap(redirected.app, kVK_ANSI_R)
        press(redirected.app, kVK_ANSI_J, down: false)
        waitUntil { out.count >= 2 && !redirected.state.hasPendingInputSourceVerification }
        precondition(field == "different field" && redirected.inputs.exactABCWrites == 0 && redirected.completed == 0)
        precondition(out.map(\.code) == [kVK_ANSI_J, kVK_ANSI_J] && out.map(\.down) == [true,false] &&
                     out.map(\.via) == ["pass", "origin"])

        let superseded = Fixture("K", "com.apple.AppStore")
        field = "search"
        superseded.inputs.ignoreChord = true
        superseded.beforeSearchRecovery = { reserve in if !reserve { unavailableIdentifiedReads = 2 } }
        var enteredWorker = false
        superseded.didStartBusyRecovery = {
            enteredWorker = true
            superseded.inputs.ignoreChord = false
            tap(superseded.app, kVK_F16)
            tap(superseded.app, kVK_ANSI_R)
        }
        tap(superseded.app, kVK_F16)
        tap(superseded.app, kVK_ANSI_J)
        waitUntil { enteredWorker && out.count == 4 && !superseded.state.hasPendingInputSourceVerification }
        precondition(superseded.inputs.exactABCWrites == 0 && superseded.inputs.requests == 2 && superseded.completed == 1)
        precondition(out.map(\.language) == ["K", "K", "A", "A"])
        for change in ["other-field", "secure", "busy", "same"] {
            let f = Fixture("K", "com.google.Chrome")
            var replayed: [Int] = []
            afterDelivery = { code, type, via in
                if via == "replay", type == .keyDown {
                    replayed.append(code)
                    if replayed.count == 1 {
                        switch change {
                        case "other-field": field = "automation destination"
                        case "secure": secureInputEnabled = true
                        case "busy": busyReplayReads(for: 20)
                        default: break
                        }
                    }
                }
            }
            tap(f.app, kVK_F16)
            tap(f.app, kVK_ANSI_R)
            tap(f.app, kVK_ANSI_J)
            tap(f.app, kVK_ANSI_K)
            let interrupted = change == "other-field" || change == "secure"
            waitUntil { !f.state.hasPendingInputSourceVerification && out.count >= (interrupted ? 2 : 6) }
            precondition(replayed == (interrupted ? [kVK_ANSI_R] : [kVK_ANSI_R,kVK_ANSI_J,kVK_ANSI_K]))
            precondition(out.filter { $0.code == kVK_ANSI_R }.map(\.down) == [true,false])
            if change == "busy" { precondition(unavailableReplayReads > 0) }
            if change == "secure" { precondition(out.last?.via == "origin") }
        }
        testDelayedChromeReplay()
        testDelayedNativeSearchReplay(in: "com.apple.AppStore")
        testDelayedNativeSearchReplay(in: "com.apple.Music")
        let secureStart = Fixture("A", "com.google.Chrome")
        secureInputEnabled = true
        tap(secureStart.app, kVK_F16)
        precondition(secureStart.inputs.requests == 0 && secureStart.inputs.toggles == 0)
        secureInputEnabled = false
        let overrides: [(Int, CGEventFlags)] = [(kVK_Space, .maskControl), (kVK_ANSI_L, .maskCommand), (kVK_Tab, [])]
        for (start, bundle) in [("A", "com.apple.AppStore"), ("K", "com.apple.Music")] {
            for (code, flags) in overrides {
                let overridden = Fixture(start, bundle)
                field = "search"
                overridden.inputs.ignoreChord = start == "A"
                overridden.inputs.rollBackNextEnglish = start == "K"
                tap(overridden.app, kVK_F16)
                waitUntil { overridden.inputs.toggles == 1 && !overridden.inputs.controlHeld }
                // These flags describe a separate physical shortcut, arriving after
                // all four WinMacKey edges, while the selector is still pending.
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: isolated, virtualKey: CGKeyCode(code), keyDown: down)!
                    event.flags = flags
                    overridden.app.feed(event)
                }
                waitUntil { out.count == 2 && !overridden.state.hasPendingInputSourceVerification }
                precondition(overridden.completed == 0 && language == start)
            }
        }
        let menu = Fixture("A", "com.apple.AppStore")
        field = "search"
        menu.inputs.ignoreChord = true
        tap(menu.app, kVK_F16)
        tap(menu.app, kVK_ANSI_R)
        waitUntil { menu.inputs.toggles == 1 && !menu.inputs.controlHeld }
        click(menu.app)
        waitUntil { out.count == 2 && !menu.state.hasPendingInputSourceVerification }
        precondition(menu.completed == 0 && language == "A")
        let slow = Fixture("A", "com.apple.AppStore")
        delayFieldRead = true
        tap(slow.app, kVK_F16)
        tap(slow.app, kVK_ANSI_J)
        waitUntil { out.count == 2 }
        precondition(out.map(\.via) == ["replay", "replay"] && out.allSatisfy { $0.language == "K" })

        for bundle in ["com.google.Chrome", "com.apple.AppStore"] {
            let cold = Fixture("K", bundle)
            coldDelayMs = 30
            tap(cold.app, kVK_F16)
            tap(cold.app, kVK_ANSI_R)
            tap(cold.app, kVK_ANSI_K)
            waitUntil { out.count == 4 }
            precondition(cold.inputs.legacy == 0 && cold.inputs.toggles == 1 && cold.completed == 1)
            precondition(out.allSatisfy { $0.language == "A" && $0.via == "replay" })
            precondition(out.map(\.code) == [kVK_ANSI_R, kVK_ANSI_R, kVK_ANSI_K, kVK_ANSI_K])
        }
        let afterClick = Fixture("K", "com.apple.AppStore")
        field = "outline"
        clickHit = "search"
        transition = (.now() + .milliseconds(600), "search")
        click(afterClick.app)
        tap(afterClick.app, kVK_F16)
        tap(afterClick.app, kVK_ANSI_A)
        tap(afterClick.app, kVK_Space)
        precondition(out.isEmpty && afterClick.inputs.toggles == 0 && currentField=="outline",
                     "the real keys must return immediately, before a cold search field acquires focus")
        waitUntil { out.count == 4 }
        precondition(afterClick.inputs.toggles == 1 && afterClick.inputs.legacy == 0 &&
                     out.allSatisfy { $0.via == "replay" && $0.language == "A" })
        // Only after the source settled and the click's exact search field was
        // authenticated, simulate repeated AX timeouts during replay.
        let lateReplay = Fixture("K", "com.apple.AppStore")
        field = "outline"; clickHit = "search"
        transition = (.now() + .milliseconds(15), "search")
        click(lateReplay.app)
        lateReplay.beforeReplay = { busyReplayReads(for: 165) }
        tap(lateReplay.app, kVK_F16)
        tap(lateReplay.app, kVK_ANSI_A)
        waitUntil { unavailableReplayReads >= 3 }
        tap(lateReplay.app, kVK_Space)
        precondition(out.isEmpty, "new physical events remain queued while AX is unavailable")
        waitUntil { out.count == 4 }
        precondition(out.map(\.code) == [kVK_ANSI_A,kVK_ANSI_A,kVK_Space,kVK_Space] &&
                     out.map(\.down) == [true,false,true,false] &&
                     out.allSatisfy { $0.via == "replay" && $0.language == "A" } && lateReplay.inputs.toggles == 1)

        for interruption in ["field","click","foreground","deadline"] {
            let interrupted = Fixture("K", "com.apple.AppStore")
            field = "outline"; clickHit = "search"
            transition = (.now() + .milliseconds(15), "search")
            click(interrupted.app)
            press(interrupted.app, kVK_ANSI_J, down: true)
            interrupted.beforeReplay = { busyReplayReads(for: interruption == "field" ? 145 : 1500) }
            tap(interrupted.app, kVK_F16)
            tap(interrupted.app, kVK_ANSI_A)
            press(interrupted.app, kVK_ANSI_J, down: false)
            waitUntil { unavailableReplayReads >= 3 }
            switch interruption {
            case "field": transition = nil; field = "another editor"
            case "click": click(interrupted.app, left: false)
            case "foreground": activeUntil = .now()
            default: break
            }
            waitUntil { out.count >= 2 }
            precondition(out.map(\.code) == [kVK_ANSI_J,kVK_ANSI_J] && out.map(\.via) == ["pass","origin"],
                         "only the previous physical key's release can reach its original PID: \(interruption)")
        }
        let outside = Fixture("K", "com.apple.AppStore")
        field = "outline"
        coldDelayMs = 35
        transition = (.now() + .milliseconds(15), "search")
        click(outside.app)
        tap(outside.app, kVK_F16)
        tap(outside.app, kVK_ANSI_A)
        waitUntil { !outside.state.hasPendingInputSourceVerification }
        precondition(outside.inputs.toggles == 0 && out.isEmpty, "an unproven click never delivers withheld text")
        let otherField = Fixture("K", "com.apple.AppStore")
        field = "outline"
        clickHit = "search"
        transition = (.now() + .milliseconds(20), "different field")
        click(otherField.app)
        tap(otherField.app, kVK_F16)
        tap(otherField.app, kVK_ANSI_A)
        waitUntil { !otherField.state.hasPendingInputSourceVerification }
        precondition(otherField.inputs.toggles == 0 && out.isEmpty, "an unrelated editor never receives the original down")
        let asyncDeparture = Fixture("K", "com.apple.AppStore")
        field = "outline"
        clickHit = "search"
        click(asyncDeparture.app)
        tap(asyncDeparture.app, kVK_F16)
        press(asyncDeparture.app, kVK_ANSI_R, down: true)
        precondition(out.isEmpty)
        activeUntil = .now()
        press(asyncDeparture.app, kVK_ANSI_R, down: false)
        precondition(out.isEmpty && asyncDeparture.inputs.toggles == 0,
                     "a withheld click-owned down, its later up, and repeats cannot follow foreground focus")
        tap(asyncDeparture.app, kVK_ANSI_R)
        precondition(out.map(\.via) == ["pass","pass"], "the next independent key belongs to the new field")
        let otherClick = Fixture("K", "com.apple.AppStore")
        field = "outline"
        clickHit = "search"
        click(otherClick.app)
        tap(otherClick.app, kVK_F16)
        click(otherClick.app, left: false)
        field = "different field"
        tap(otherClick.app, kVK_ANSI_A)
        precondition(otherClick.inputs.toggles == 0 && out.map(\.via) == ["pass", "pass"])
        let moved = Fixture("K", "com.apple.AppStore")
        coldDelayMs = 35
        tap(moved.app, kVK_F16)
        clicks += 1
        field = "new field"
        tap(moved.app, kVK_ANSI_R)
        precondition(out.map(\.via) == ["pass", "pass"] && moved.inputs.toggles == 0 &&
                     moved.inputs.legacy == 0 && moved.completed == 0)
        let unavailable = Fixture("K", "com.google.Chrome")
        canIdentify = false
        tap(unavailable.app, kVK_F16)
        tap(unavailable.app, kVK_ANSI_R)
        precondition(out.map(\.via) == ["origin", "origin"] && unavailable.inputs.toggles == 0 &&
                     unavailable.inputs.legacy == 0)
        let departure = Fixture("K", "com.apple.AppStore")
        coldDelayMs = 60
        tap(departure.app, kVK_F16)
        activeUntil = .now() + .milliseconds(12)
        press(departure.app, kVK_ANSI_R, down: true)
        press(departure.app, kVK_ANSI_R, down: false)
        precondition(out.isEmpty && departure.inputs.toggles == 0,
                     "a key caught before another app became active cannot follow focus during the AX wait")
        tap(departure.app, kVK_ANSI_R)
        precondition(out.map(\.via) == ["pass", "pass"], "the next fresh press belongs to the new foreground")
        // Both windows belong to the same PID. A fresh F16 in B starts a
        // new request even if A's (partially posted) chord still has a buffer.
        for useMouse in [false, true] {
            let windows = Fixture("A", "com.google.Chrome")
            tap(windows.app, kVK_F16)
            press(windows.app, kVK_ANSI_J, down: true)
            precondition(windows.inputs.controlHeld)
            field = "second window"
            if useMouse { click(windows.app) }
            tap(windows.app, kVK_F16)
            press(windows.app, kVK_ANSI_J, down: false)
            tap(windows.app, kVK_ANSI_X)
            tap(windows.app, kVK_ANSI_P)
            waitUntil { out.count == 4 }
            precondition(out.map(\.code) == [kVK_ANSI_X,kVK_ANSI_X,kVK_ANSI_P,kVK_ANSI_P] &&
                         out.map(\.down) == [true,false,true,false] && out.allSatisfy { $0.language == "K" })
            precondition(windows.inputs.requests == 2 && windows.inputs.toggles == 1 &&
                         windows.completed == 1 && !windows.inputs.controlHeld)
        }
        for busyMilliseconds in [0, 40] {
            let sameEditor = Fixture("A", "com.google.Chrome")
            tap(sameEditor.app, kVK_F16)
            tap(sameEditor.app, kVK_ANSI_X)
            click(sameEditor.app) // still the same AX field
            busyReplayReads(for: busyMilliseconds)
            tap(sameEditor.app, kVK_F16)
            tap(sameEditor.app, kVK_ANSI_P)
            waitUntil { out.count == 4 }
            precondition(out.map(\.language) == ["K","K","A","A"] && sameEditor.completed == 2)
        }
        let uncertain = Fixture("A", "com.google.Chrome")
        tap(uncertain.app, kVK_F16)
        busyReplayReads(for: 24)
        tap(uncertain.app, kVK_ANSI_X) // still in A; its AX query is busy
        field = "second window"       // programmatic focus move, no click
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.034))
        tap(uncertain.app, kVK_ANSI_P)
        waitUntil { !uncertain.state.hasPendingInputSourceVerification }
        precondition(out.map(\.code) == [kVK_ANSI_P,kVK_ANSI_P],
                     "a later AX result must never retarget A's uncertain X to B")
        let firstDown = Fixture("A", "com.google.Chrome")
        tap(firstDown.app, kVK_F16)
        tap(firstDown.app, kVK_ANSI_J) // prior field was positively sampled at the preceding key
        field = "second window"
        tap(firstDown.app, kVK_ANSI_X)
        tap(firstDown.app, kVK_ANSI_P)
        precondition(out.map(\.code) == [kVK_ANSI_X,kVK_ANSI_X,kVK_ANSI_P,kVK_ANSI_P] &&
                     firstDown.inputs.toggles == 0 && !firstDown.inputs.controlHeld)
        let navigate = Fixture("A", "com.google.Chrome")
        tap(navigate.app, kVK_F16)
        tap(navigate.app, kVK_ANSI_J)
        for down in [true, false] {
            let nav = CGEvent(keyboardEventSource: isolated, virtualKey: CGKeyCode(kVK_ANSI_Grave), keyDown: down)!
            nav.flags = [.maskCommand]
            navigate.app.feed(nav)
            if down {
                precondition(out.last?.via == "pass" && out.last?.code == kVK_ANSI_Grave &&
                             !navigate.inputs.controlHeld, "the macOS window command must dispatch immediately")
                field = "next window"
            }
        }
        tap(navigate.app, kVK_ANSI_X)
        tap(navigate.app, kVK_ANSI_P)
        precondition(out.map(\.code) == [kVK_ANSI_J,kVK_ANSI_J,kVK_ANSI_Grave,kVK_ANSI_Grave,
                                       kVK_ANSI_X,kVK_ANSI_X,kVK_ANSI_P,kVK_ANSI_P])
        let externallyControlled = Fixture("A", "com.google.Chrome")
        tap(externallyControlled.app, kVK_ANSI_J) // defer the shortcut so it has not pressed Control
        tap(externallyControlled.app, kVK_F16)
        precondition(!externallyControlled.inputs.controlHeld)
        field = "second window"
        click(externallyControlled.app)
        let controlled = CGEvent(keyboardEventSource: isolated, virtualKey: CGKeyCode(kVK_ANSI_L), keyDown: true)!
        controlled.flags = [.maskControl]
        externallyControlled.app.feed(controlled)
        precondition(out.last?.controlled == true && out.last?.via == "pass")
        press(externallyControlled.app, kVK_ANSI_L, down: false)
        let clickedEditor = Fixture("A", "com.google.Chrome")
        tap(clickedEditor.app, kVK_F16)
        tap(clickedEditor.app, kVK_ANSI_J)
        field = "second window"
        click(clickedEditor.app)
        tap(clickedEditor.app, kVK_ANSI_X)
        tap(clickedEditor.app, kVK_ANSI_P)
        precondition(out.map(\.via) == ["pass","pass","pass","pass"] &&
                     out.map(\.code) == [kVK_ANSI_X,kVK_ANSI_X,kVK_ANSI_P,kVK_ANSI_P] &&
                     !clickedEditor.inputs.controlHeld && clickedEditor.inputs.toggles == 0)
        let queuedDrift = Fixture("K", "com.google.Chrome")
        tap(queuedDrift.app, kVK_F16)
        tap(queuedDrift.app, kVK_ANSI_J)
        tap(queuedDrift.app, kVK_F16)
        tap(queuedDrift.app, kVK_ANSI_R)
        queuedDrift.beforeBind = { field = "replacement" }
        waitUntil { queuedDrift.inputs.requests == 2 && !queuedDrift.state.hasPendingInputSourceVerification }
        precondition(out.map(\.code) == [kVK_ANSI_J, kVK_ANSI_J] && queuedDrift.inputs.toggles == 1 &&
                     queuedDrift.inputs.legacy == 0)
        let fallback = Fixture("K", "com.google.Chrome")
        tap(fallback.app, kVK_F16)
        tap(fallback.app, kVK_ANSI_J)
        tap(fallback.app, kVK_F16)
        tap(fallback.app, kVK_ANSI_R)
        canIdentify = false  // The second F16 cannot obtain a fresh AX identity.
        waitUntil { out.count == 4 }
        precondition(out.map(\.code) == [kVK_ANSI_J, kVK_ANSI_J, kVK_ANSI_R, kVK_ANSI_R])
        precondition(out.map(\.down) == [true, false, true, false] && fallback.inputs.legacy == 0 && fallback.inputs.toggles == 2 && fallback.completed == 2)
        let terminal = KeyInterceptor()
        terminal.isTerminalAppFocused = true
        terminal.cachedBundleId = "com.openai.codex"
        out = []
        press(terminal, kVK_Space, down: true)
        terminal.beginTerminalInputSourceSettleWindow()
        tap(terminal, kVK_ANSI_J)
        press(terminal, kVK_Space, down: true, autorepeat: true)
        press(terminal, kVK_Space, down: false)
        terminal.cancelTerminalInputSourceSettleWindow()
        precondition(out.map(\.code) == [kVK_Space, kVK_Space, kVK_Space] &&
                     out.map(\.down) == [true, true, false] && out.allSatisfy { $0.via == "pass" },
                     "a passed Space down must keep its repeat and release when the terminal buffer is cancelled")

        out = []
        terminal.beginTerminalInputSourceSettleWindow()
        press(terminal, kVK_Space, down: true)
        press(terminal, kVK_Space, down: true, autorepeat: true)
        press(terminal, kVK_Space, down: false)
        precondition(out.isEmpty, "a newly buffered key's repeat and release must wait for the down")
        waitUntil { out.count == 3 }
        precondition(out.map(\.code) == [kVK_Space, kVK_Space, kVK_Space] &&
                     out.map(\.down) == [true, true, false] && out.allSatisfy { $0.via != "pass" })
        print("local_gui_replay_smoke: PASS (queued F16, focus change, burst, fallback and paired terminal key edges)")
    }
}

private final class Inputs: InputSourceManager {
    var controlHeld = false
    var ignoreChord = false
    var rollBackNextEnglish = false
    var exactABCWrites = 0
    var exactKoreanWrites = 0
    var requests = 0
    var toggles = 0
    var legacy = 0
    override init() {
        super.init()
        source1ID = "com.apple.keylayout.ABC"
        source2ID = "com.apple.inputmethod.Korean.2SetKorean"
    }
    override func currentSourceID() -> String { Probe.language == "A" ? source1ID : source2ID }
    override func currentSourceName() -> String { Probe.language }
    override func currentSourceShortName() -> String { Probe.language }
    override func toggleViaKeyboardShortcut() { legacy += 1 }
    override func makeLocalInputShortcut() -> LocalInputShortcut? {
        requests += 1
        return LocalInputShortcut { edge in
            if case .controlDown = edge { self.controlHeld = true }
            if case .controlUp = edge { self.controlHeld = false }
            if case .spaceDown = edge {
                self.toggles += 1
                if !self.ignoreChord { Probe.language = Probe.language == "A" ? "K" : "A" }
            }
            if case .controlUp = edge, self.rollBackNextEnglish {
                self.rollBackNextEnglish = false
                Probe.language = "K"
            }
        }
    }
    override func selectConfiguredSource(_ target: String, ifCurrent original: String) -> Bool {
        guard original == currentSourceID(), [source1ID, source2ID].contains(target) else { return false }
        if target == source1ID { exactABCWrites += 1 }
        else { exactKoreanWrites += 1 }
        Probe.language = target == source1ID ? "A" : "K"
        return true
    }
    override func toggleDirectly() -> Bool { fatalError("unexpected TIS selection") }
    override func emitVDIRelayKey() { fatalError("unexpected VDI relay") }
}

@MainActor
private final class Fixture {
    let app = KeyInterceptor()
    let inputs = Inputs()
    let state: StateManager
    var completed = 0
    var beforeBind: (() -> Void)?
    var beforeReplay: (() -> Void)?
    var didStartBusyRecovery: (() -> Void)?
    var beforeSearchRecovery: ((Bool) -> Void)?

    init(_ start: String, _ bundle: String) {
        Probe.language = start
        Probe.out = []
        Probe.field = "original"
        Probe.bundle = bundle
        Probe.clickHit = nil
        Probe.transition = nil
        Probe.activeUntil = nil
        Probe.secureInputEnabled = false
        Probe.physicalControlHeld = false
        Probe.afterDelivery = nil
        Probe.replayUnavailableStatus = .cannotComplete
        Probe.delayFieldRead = false
        Probe.redirectAfterWorkerRead = false
        Probe.unavailableIdentifiedReads = 0
        Probe.busyReplayReads(for: 0)
        Probe.canIdentify = true
        Probe.clicks = 0
        Probe.coldDelayMs = 0
        state = StateManager(inputSourceManager: inputs, observeSystemChanges: false)
        state.secureInputEnabled = { Probe.secureInputEnabled }
        state.onSecureInputInterruption = { [weak self] in self?.app.cancelForSecureInput() }
        app.cachedBundleId = bundle
        app.loadCustomMappings([:])
        state.onLocalSwitchStarted = { [weak self] in
            self?.beforeBind?()
            return self?.app.bindLocalInputBuffer(to: .current) == true
        }
        state.localFocusWaitNanos = { [weak self] in self?.app.localFocusWaitNanos ?? 80_000_000 }
        state.localSwitchFieldIsFocused = { [weak self] in self?.app.localBufferIsStillFocused() }
        state.prepareSearchRecovery = { [weak self] bundle, reserveWindow, cutoff in
            self?.beforeSearchRecovery?(reserveWindow)
            return self?.app.prepareLocalSourceRecovery(searchIn: bundle, reserveVerificationWindow: reserveWindow, before: cutoff)
        }
        state.firstStoreSearchLeadIn = { [weak self] in self?.app.firstStoreSearchLeadIn() ?? 0 }
        state.hasQueuedStoreReturn = { [weak self] in self?.app.hasQueuedStoreReturn == true }
        state.reserveStoreReturnWindow = { [weak self] in self?.app.reserveStoreReturnWindow(until: $0) == true }
        state.verifyBusyAppStoreSearch = { [weak self] cutoff, queuedReturn, ready in
            guard let self, app.verifyBusyAppStoreSearch(before: cutoff, queuedReturn: queuedReturn, ready: ready) else { return false }
            didStartBusyRecovery?()
            return true
        }
        state.prepareEnglishRecovery = { [weak self] in self?.app.prepareLocalSourceRecovery() == true }
        app.localShortcutHoldsControl = { [weak self] in self?.state.localShortcutHoldsControl == true }
        app.onLocalSwitchBufferTimeout = { [weak self] in self?.state.cancelPendingInputSourceVerification() }
        app.onInputSourceToggle = { [unowned self] in
            app.beginInputSourceCommitWindow()
            state.handleTrigger(isVdiMode: false, localGUIBundleID: bundle, selectNotBefore: app.localSwitchNotBefore,
                                isRequestFocused: { Probe.appActive })
        }
        state.onSystemInputSourceChanged = { [weak self] in
            self?.completed += 1
            self?.beforeReplay?()
            self?.app.completeInputSourceCommitWindow()
        }
        state.onLocalSwitchUnconfirmed = { [weak self] in self?.app.endUnconfirmedInputSourceCommitWindow() }
    }
}
