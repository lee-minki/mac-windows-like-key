// Compile this executable with the production input services. Its notification
// center, clock, input source reads and shortcut event sink are process-local.
import Foundation

enum DistributedNotificationCenter {
    private static let center = NotificationCenter()
    static func `default`() -> NotificationCenter { center }
}

private let abc = "com.apple.keylayout.ABC"
private let korean = "com.apple.inputmethod.Korean.2SetKorean"
private let chrome = "com.google.Chrome"
private let store = "com.apple.AppStore"
private let music = "com.apple.Music"
private let french = "com.apple.keylayout.French"

private func phaseName(_ phase: LocalInputShortcut.Edge) -> String {
    switch phase {
    case .controlDown: "Control↓"
    case .spaceDown: "Space↓"
    case .spaceUp: "Space↑"
    case .controlUp: "Control↑"
    }
}
private let completeChord = ["Control↓", "Space↓", "Space↑", "Control↑"]
private func ns(_ ms: Int) -> UInt64 { UInt64(ms) * 1_000_000 }

private final class Inputs: InputSourceManager {
    var selected: String
    var canCreateShortcut = true
    var recover: (() -> Bool)?
    private(set) var recoveryCalls = 0
    var issued: ((String) -> Void)?
    private(set) var localRequests = 0
    private(set) var legacyShortcuts = 0
    private(set) var relays = 0

    init(start: String, pair: [String]) {
        selected = start
        super.init()
        source1ID = pair[0]
        source2ID = pair[1]
    }

    override func currentSourceID() -> String { selected }
    override func currentSourceName() -> String { selected }
    override func currentSourceShortName() -> String { selected }
    override func makeLocalInputShortcut() -> LocalInputShortcut? {
        localRequests += 1
        guard canCreateShortcut else { return nil }
        return LocalInputShortcut { [weak self] edge in self?.issued?(phaseName(edge)) }
    }
    override func toggleViaKeyboardShortcut() { legacyShortcuts += 1 }
    override func selectConfiguredSource(_ target: String, ifCurrent original: String) -> Bool {
        guard selected == original && Set([original, target]) == Set([abc, korean]) else { return false }
        recoveryCalls += 1
        return recover?() ?? false
    }
    override func toggleDirectly() -> Bool { fatalError("Unexpected TIS write") }
    override func emitVDIRelayKey() { relays += 1 }
}

@MainActor
private final class Clock {
    var elapsedMs = 0
    var onTick: ((Int) -> Void)?

    func wait() async {
        elapsedMs += 1
        precondition(elapsedMs < 600, "bounded verification timed out")
        onTick?(elapsedMs)
        await Task.yield()
    }
}

@MainActor
private final class Trial {
    let clock = Clock()
    let inputs: Inputs
    let state: StateManager
    var focused = true
    var onPhase: ((String) -> Void)?
    private(set) var phases: [String] = []
    private(set) var phaseTimes: [Int] = []
    private(set) var completedAt: [Int] = []
    private(set) var unconfirmed = 0

    init(_ start: String, pair: [String] = [abc, korean]) {
        inputs = Inputs(start: start, pair: pair)
        state = StateManager(inputSourceManager: inputs, uptimeNanoseconds: { [clock] in ns(clock.elapsedMs) },
                             waitForNextPoll: { [clock] in await clock.wait() })
        state.secureInputEnabled = { false }
        state.localSwitchFieldIsFocused = { true }
        inputs.issued = { [weak self] phase in
            guard let self else { return }
            phases.append(phase)
            phaseTimes.append(clock.elapsedMs)
            onPhase?(phase)
        }
        state.onSystemInputSourceChanged = { [weak self] in
            guard let self else { return }
            completedAt.append(clock.elapsedMs)
        }
        state.onLocalSwitchUnconfirmed = { [weak self] in self?.unconfirmed += 1 }
        state.onInputSourceToggleVerificationFailed = { fatalError("unexpected legacy grace period") }
    }

    func press(_ bundle: String?, vdi: Bool = false, notBeforeMs: Int = 0) {
        state.handleTrigger(isVdiMode: vdi, localGUIBundleID: bundle, selectNotBefore: ns(notBeforeMs),
                            isRequestFocused: { [weak self] in self?.focused == true })
    }

    func notify() {
        DistributedNotificationCenter.default().post(
            name: .init("com.apple.Carbon.TISNotifySelectedKeyboardInputSourceChanged"), object: nil)
    }

    func finish() async {
        for _ in 0..<10_000 {
            if !state.hasPendingInputSourceVerification { return }
            await Task.yield()
        }
        fatalError("verification did not finish")
    }
}

@main
@MainActor
private enum LocalGUISwitchSmoke {
    static func main() async {
        chordSpacingAndCleanup()
        await bothDirections()
        await coldStoreSearchLeadIn()
        await staleSourceAndRollback()
        await exactEnglishRecovery()
        await musicSearchRecovery()
        await lateMusicReturn()
        await appStoreSearchRecovery()
        await appStoreQueuedReturn(from: abc, to: korean, targetDwell: 23)
        await appStoreQueuedReturn(from: korean, to: abc, targetDwell: 13)
        await queuedStoreChordAfterBusyLeadIn()
        await interruption()
        otherRoutes()
        print("local_gui_switch_smoke: PASS (native chord timing, modifier cleanup, target verification, scope)")
    }

    private static func coldStoreSearchLeadIn() async {
        let coldStore = Trial(abc)
        coldStore.state.firstStoreSearchLeadIn = { ns(120) }
        coldStore.state.prepareSearchRecovery = { bundle, _, _ in bundle == store }
        coldStore.onPhase = { [unowned coldStore] phase in
            if phase == "Space↓" { coldStore.inputs.selected = korean }
        }
        coldStore.press(store)
        await coldStore.finish()
        precondition(coldStore.phases == completeChord && coldStore.phaseTimes.first == 120)
        precondition(coldStore.completedAt.count == 1 && coldStore.inputs.recoveryCalls == 0)

        let changed = Trial(abc)
        changed.state.firstStoreSearchLeadIn = { ns(120) }
        changed.state.prepareSearchRecovery = { _, _, _ in false }
        changed.press(store)
        await changed.finish()
        precondition(changed.phases.isEmpty && changed.unconfirmed == 1 && changed.inputs.recoveryCalls == 0)
    }

    private static func chordSpacingAndCleanup() {
        // A long main-thread stall must not collapse the remaining phases into one tick.
        var emitted: [String] = []
        let late = LocalInputShortcut { emitted.append(phaseName($0)) }
        for (ms, expectedCount) in [(0, 1), (23, 1), (100, 2), (100, 2),
                                  (122, 2), (123, 3), (138, 3), (139, 4), (160, 4)] {
            late.advance(at: ns(ms))
            precondition(emitted.count == expectedCount, "unexpected edge at \(ms)ms: \(emitted)")
        }
        late.cancel()
        precondition(emitted == completeChord)

        // Cancel before emission, at each held-key combination, and after completion.
        let steps = [0, 24, 47, 63]
        let expected = [[], ["Control↓", "Control↑"], completeChord, completeChord, completeChord]
        for count in 0...steps.count {
            var actual: [String] = []
            let shortcut = LocalInputShortcut { actual.append(phaseName($0)) }
            for time in steps.prefix(count) { shortcut.advance(at: ns(time)) }
            shortcut.cancel()
            shortcut.cancel()
            shortcut.advance(at: ns(200))
            precondition(actual == expected[count], "unbalanced shortcut cancelled after \(count) edges: \(actual)")
        }
    }

    private static func bothDirections() async {
        for app in [chrome, store, music] {
            for (start, target) in [(abc, korean), (korean, abc)] {
                for pair in [[abc, korean], [korean, abc]] {
                    let test = Trial(start, pair: pair)
                    test.onPhase = { [unowned test] phase in
                        if phase == "Space↓" { test.inputs.selected = target; test.notify() }
                    }
                    test.press(app)
                    test.notify()
                    await test.finish()
                    precondition(test.phases == completeChord && test.inputs.localRequests == 1 &&
                                 test.inputs.legacyShortcuts == 0 && test.inputs.relays == 0)
                    let ts = test.phaseTimes
                    precondition(ts[1] - ts[0] >= 24 && ts[2] - ts[1] >= 23 && ts[3] - ts[2] >= 16)
                    precondition(test.completedAt.count == 1 && test.completedAt[0] >= max(ts[3], ts[1] + 35) &&
                                 test.unconfirmed == 0 && test.inputs.selected == target)
                }
            }
        }
    }

    private static func staleSourceAndRollback() async {
        for final in [korean, french, ""] {
            let test = Trial(korean)
            test.onPhase = { [unowned test] phase in
                if phase == "Space↓" { test.inputs.selected = abc; test.notify() }
                if phase == "Space↑" { test.inputs.selected = final; test.notify() }
            }
            test.press(chrome)
            await test.finish()
            precondition(test.phases == completeChord && test.inputs.localRequests == 1 &&
                         test.inputs.legacyShortcuts == 0 && test.completedAt.isEmpty &&
                         test.unconfirmed == 1 && test.inputs.selected == final)
        }
        let lateTarget = Trial(abc)
        lateTarget.clock.onTick = { [unowned lateTarget] time in
            if time == 85 { lateTarget.inputs.selected = korean; lateTarget.notify() }
        }
        lateTarget.press(store)
        await lateTarget.finish()
        precondition(lateTarget.completedAt.count == 1 && lateTarget.completedAt[0] >= 120 &&
                     lateTarget.phases == completeChord && lateTarget.inputs.legacyShortcuts == 0)

        let stalled = Trial(korean)
        stalled.clock.onTick = { [unowned stalled] _ in stalled.clock.elapsedMs = 200 }
        stalled.press(chrome)
        await stalled.finish()
        precondition(stalled.phases == ["Control↓", "Control↑"] && stalled.inputs.legacyShortcuts == 0 &&
                     stalled.completedAt.isEmpty && stalled.unconfirmed == 1)

        let noField = Trial(korean)
        noField.state.onLocalSwitchStarted = { false }
        noField.press(chrome)
        await noField.finish()
        precondition(noField.phases.isEmpty && noField.inputs.legacyShortcuts == 0 && noField.unconfirmed == 1 &&
                     noField.completedAt.isEmpty, "focused field unavailable")

        let rejected = Trial(abc)
        rejected.inputs.canCreateShortcut = false
        rejected.press(store)
        await rejected.finish()
        precondition(rejected.phases.isEmpty && rejected.inputs.legacyShortcuts == 0 &&
                     rejected.completedAt.isEmpty && rejected.unconfirmed == 1)
    }

    private static func exactEnglishRecovery() async {
        for bounced in [false, true] {
            let t = Trial(korean)
            t.state.prepareEnglishRecovery = { true }
            t.onPhase = { phase in
                if bounced && phase == "Space↓" { t.inputs.selected = abc }
                if phase == "Control↑" { t.inputs.selected = korean }
            }
            t.inputs.recover = {
                precondition(t.phases == completeChord && t.inputs.selected == korean && t.clock.elapsedMs >= 150)
                t.inputs.selected = abc
                return true
            }
            t.press(chrome)
            await t.finish()
            precondition(t.inputs.recoveryCalls == 1 && t.phases == completeChord && t.completedAt.count == 1 && (185...188).contains(t.completedAt[0]), "bounce=\(bounced) repairs=\(t.inputs.recoveryCalls) completed=\(t.completedAt) phases=\(t.phases)")
        }

        for (app, start, ownsField) in [(store, korean, true), (music, korean, true), (chrome, abc, true), (chrome, korean, false)] {
            let t = Trial(start)
            t.state.prepareEnglishRecovery = { ownsField }
            t.press(app)
            await t.finish()
            precondition(t.inputs.recoveryCalls == 0 && t.unconfirmed == 1 && t.phases == completeChord)
        }
        let stillFailed = Trial(korean)
        stillFailed.state.prepareEnglishRecovery = { true }
        stillFailed.inputs.recover = { true } // macOS accepts the call but keeps the old source.
        stillFailed.press(chrome)
        await stillFailed.finish()
        precondition(stillFailed.inputs.recoveryCalls == 1 && stillFailed.clock.elapsedMs >= 205 &&
                     stillFailed.unconfirmed == 1 && stillFailed.phases == completeChord)
        let external = Trial(korean)
        external.state.prepareEnglishRecovery = { true }
        external.clock.onTick = { ms in if ms == 130 { external.inputs.selected = french } }
        external.press(chrome)
        await external.finish()
        precondition(external.inputs.recoveryCalls == 0 && external.inputs.selected == french)
        let veto = Trial(korean)
        veto.state.prepareEnglishRecovery = { veto.focused = false; return true }
        veto.press(chrome)
        await veto.finish()
        precondition(veto.inputs.recoveryCalls == 0)
    }

    private static func musicSearchRecovery() async {
        // Reproduce the observed Music trace: ABC for 10ms after Ctrl+Space,
        // then Korean for the rest of the verification window.
        func bounced(_ start: String = korean) -> Trial {
            let t = Trial(start)
            let target = start == korean ? abc : korean
            t.clock.onTick = { [unowned t] ms in
                if ms == 27 { t.inputs.selected = target }
                if ms == 37 { t.inputs.selected = start }
            }
            t.state.prepareSearchRecovery = { app, _, _ in app == music }
            return t
        }
        for acceptsCorrection in [true, false] {
            let t = bounced()
            t.inputs.recover = {
                precondition(t.phases == completeChord && t.clock.elapsedMs == 150 && t.inputs.selected == korean)
                if acceptsCorrection { t.inputs.selected = abc }
                return true
            }
            t.press(music)
            await t.finish()
            precondition(t.inputs.recoveryCalls == 1 && t.phases == completeChord)
            if acceptsCorrection {
                precondition(t.completedAt.count == 1 && t.completedAt[0] >= 185 && t.inputs.selected == abc)
            } else {
                precondition(t.unconfirmed == 1 && t.inputs.selected == korean)
            }
        }

        let differentField = bounced()
        differentField.state.prepareSearchRecovery = { _, _, _ in false }
        let foregroundChanged = bounced()
        foregroundChanged.state.prepareSearchRecovery = { _, _, _ in foregroundChanged.focused = false; return true }
        let reverse = bounced(abc)
        let neverSelectedABC = Trial(korean)
        neverSelectedABC.state.prepareSearchRecovery = { app, _, _ in app == music }
        let unstableReturn = bounced()
        unstableReturn.clock.onTick = { [unowned unstableReturn] ms in
            if ms == 130 { unstableReturn.inputs.selected = abc }
            if ms == 140 { unstableReturn.inputs.selected = korean }
        }
        let external = bounced()
        external.clock.onTick = { [unowned external] ms in
            if ms == 27 { external.inputs.selected = abc }
            if ms == 37 { external.inputs.selected = korean }
            if ms == 80 { external.inputs.selected = french }
        }
        for t in [differentField, foregroundChanged, reverse, neverSelectedABC, unstableReturn, external] {
            t.press(music)
            await t.finish()
            precondition(t.inputs.recoveryCalls == 0 && t.completedAt.isEmpty && t.phases == completeChord)
        }
        let otherApp = bounced()
        otherApp.press(store)
        await otherApp.finish()
        precondition(otherApp.inputs.recoveryCalls == 0)
        print("PASS Music search: one exact ABC repair after observed rollback, stable target confirmation and focus/source vetoes")
    }

    private static func lateMusicReturn() async {
        func trial(start: String = korean, returnedAt: Int = 120) -> Trial {
            let t = Trial(start)
            t.clock.onTick = { ms in
                if ms == 104 { t.inputs.selected = start == korean ? abc : korean }
                if ms == returnedAt { t.inputs.selected = start }
            }
            return t
        }
        let late = trial()
        var checks: [Int] = []
        var reserved: [Bool] = []
        late.state.prepareSearchRecovery = { app, reserve, _ in
            checks.append(late.clock.elapsedMs)
            reserved.append(reserve)
            return app == music
        }
        late.inputs.recover = { late.inputs.selected = abc; return true }
        late.press(music)
        await late.finish()
        precondition(checks == [150,155] && reserved == [false,true] &&
                     late.inputs.recoveryCalls == 1 && late.phases == completeChord &&
                     late.completedAt.count == 1 && late.completedAt[0] >= 190)

        let moved = trial()
        moved.state.prepareSearchRecovery = { _, reserve, _ in !reserve }
        let override = trial()
        override.state.prepareSearchRecovery = { _, reserve, _ in
            if reserve { override.inputs.selected = french }
            return true
        }
        let stale = trial()
        stale.state.prepareSearchRecovery = { _, reserve, _ in
            if reserve { stale.clock.elapsedMs = 166 }
            return true
        }
        let oscillates = trial()
        oscillates.state.prepareSearchRecovery = { app, _, _ in app == music }
        let originalTick = oscillates.clock.onTick
        oscillates.clock.onTick = { ms in
            originalTick?(ms)
            if ms == 152 { oscillates.inputs.selected = abc }
            if ms == 154 { oscillates.inputs.selected = korean }
        }
        let reverse = trial(start: abc)
        reverse.state.prepareSearchRecovery = { app, _, _ in app == music }
        let tooLate = trial(returnedAt: 132)
        tooLate.state.prepareSearchRecovery = { app, _, _ in app == music }
        for t in [moved, override, stale, oscillates, reverse, tooLate] {
            t.press(music)
            await t.finish()
            precondition(t.inputs.recoveryCalls == 0 && t.phases == completeChord &&
                         t.completedAt.isEmpty && t.unconfirmed == 1)
        }
        print("PASS Music late rollback: one 5ms dwell, field reverified, original write cutoff retained")
    }

    private static func appStoreSearchRecovery() async {
        for start in [abc, korean] {
            let target = start == abc ? korean : abc
            for writeTakesEffect in [true, false] {
                let t = Trial(start, pair: [korean, abc])
                t.state.prepareSearchRecovery = { app, _, _ in app == store }
                t.inputs.recover = {
                    precondition(t.clock.elapsedMs == 150 && t.phases == completeChord && t.inputs.selected == start)
                    if writeTakesEffect { t.inputs.selected = target }
                    return true
                }
                t.press(store)
                await t.finish()
                precondition(t.inputs.recoveryCalls == 1 && t.inputs.localRequests == 1 && t.phases == completeChord)
                if writeTakesEffect {
                    precondition(t.completedAt.count == 1 && t.completedAt[0] >= 185 && t.inputs.selected == target)
                } else {
                    precondition(t.completedAt.isEmpty && t.unconfirmed == 1 && t.inputs.selected == start)
                }
            }
        }

        for start in [abc, korean] {
            let target = start == abc ? korean : abc
            for interruption in [target, ""] {
                let t = Trial(start)
                t.state.prepareSearchRecovery = { app, _, _ in app == store }
                t.clock.onTick = { ms in
                    // Between SpaceDown and ControlUp. The original later stays
                    // selected for much longer than the recovery dwell time.
                    if ms == 28 { t.inputs.selected = interruption }
                    if ms == 38 { t.inputs.selected = start }
                }
                t.press(store)
                await t.finish()
                precondition(t.phases == completeChord && t.inputs.recoveryCalls == 0 &&
                             t.completedAt.isEmpty && t.unconfirmed == 1 && t.inputs.selected == start)
            }
        }
        // The cold native Store timed out the first focused-element read in
        // 8–9ms. Keep the same absolute deadline and demand a positive final read.
        for start in [abc, korean] {
            for (preflight, final) in [(nil, true), (nil, nil), (nil, false), (true, false), (false, true)] as [(Bool?, Bool?)] {
                let t = Trial(start)
                let target = start == abc ? korean : abc
                var checks: [Int] = []
                t.state.prepareSearchRecovery = { app, reserve, _ in
                    precondition(app == store)
                    checks.append(t.clock.elapsedMs)
                    if !reserve, preflight == nil { t.clock.elapsedMs += 9 }
                    return reserve ? final : preflight
                }
                t.inputs.recover = { t.inputs.selected = target; return true }
                t.press(store)
                await t.finish()
                let success = preflight != false && final == true
                precondition(checks == (preflight == false ? [120] : [120, 150]))
                precondition(t.phases == completeChord && t.inputs.localRequests == 1 &&
                             t.inputs.recoveryCalls == (success ? 1 : 0) && t.completedAt.count == (success ? 1 : 0))
            }
        }

        for start in [abc, korean] {
            let target = start == abc ? korean : abc
            for scenario in ["ready", "different", "timeout", "source-change", "foreground", "declined"] {
                let t = Trial(start)
                t.state.prepareSearchRecovery = { _, _, _ in nil }
                var response: ((Bool) -> Void)?
                var jobs = 0
                t.state.verifyBusyAppStoreSearch = { deadline, queuedReturn, ready in
                    precondition(!queuedReturn)
                    precondition(deadline == ns(225))
                    jobs += 1; response = ready
                    return scenario != "declined"
                }
                t.clock.onTick = { ms in
                    if scenario == "source-change", ms == 172 { t.inputs.selected = target }
                    if scenario == "source-change", ms == 176 { t.inputs.selected = start }
                    if scenario == "foreground", ms == 172 { t.focused = false }
                    if ms == 196, scenario != "timeout" { response?(scenario != "different") }
                }
                t.inputs.recover = { t.inputs.selected = target; return true }
                t.press(store)
                await t.finish()
                response?(true) // A late worker cannot revive this request.
                precondition(jobs == 1 && t.inputs.recoveryCalls == (scenario == "ready" ? 1 : 0) &&
                             t.completedAt.count == (scenario == "ready" ? 1 : 0) && t.phases == completeChord)
            }
        }
        let otherField = Trial(abc)
        otherField.state.prepareSearchRecovery = { _, _, _ in false }
        let lostOwner = Trial(abc)
        lostOwner.state.prepareSearchRecovery = { _, _, _ in lostOwner.focused = false; return true }
        let stalledCheck = Trial(abc)
        stalledCheck.state.prepareSearchRecovery = { _, _, _ in stalledCheck.clock.elapsedMs += 20; return true }
        let menuChanged = Trial(abc)
        menuChanged.state.prepareSearchRecovery = { _, _, _ in menuChanged.inputs.selected = french; return true }
        let unstableOriginal = Trial(abc)
        unstableOriginal.state.prepareSearchRecovery = { app, _, _ in app == store }
        unstableOriginal.clock.onTick = { ms in
            if ms == 128 { unstableOriginal.inputs.selected = "" }
            if ms == 132 { unstableOriginal.inputs.selected = abc }
        }
        let cancelledChord = Trial(abc)
        cancelledChord.state.prepareSearchRecovery = { app, _, _ in app == store }
        cancelledChord.clock.onTick = { ms in
            if ms == 8 { cancelledChord.inputs.selected = korean }
            if ms == 17 { cancelledChord.inputs.selected = abc }
        }
        for t in [otherField, lostOwner, stalledCheck, menuChanged, unstableOriginal, cancelledChord] {
            t.press(store)
            await t.finish()
            precondition(t.inputs.recoveryCalls == 0 && t.completedAt.isEmpty && t.inputs.localRequests == 1)
        }
        print("PASS App Store search: one exact target after four ignored edges in both directions; source changes, unknown reads, field changes and late checks veto writes")
    }

    private static func appStoreQueuedReturn(from original: String, to target: String, targetDwell: Int) async {
        for scenario in ["complete", "no second F16", "navigation", "other source", "menu before chord",
                         "target returned again", "new field", "new app", "secure", "late return", "interrupted dwell"] {
            let t = Trial(original)
            let late = scenario == "late return" || scenario == "interrupted dwell"
            let firstTarget = scenario == "menu before chord" ? 80 : (late ? 200 : 109)
            t.state.localSwitchFieldIsFocused = { t.clock.elapsedMs >= 72 ? true : nil }
            t.state.hasQueuedStoreReturn = {
                scenario != "no second F16" && !(scenario == "navigation" && t.clock.elapsedMs >= 165) &&
                    !(scenario == "interrupted dwell" && t.clock.elapsedMs >= 240)
            }
            t.state.reserveStoreReturnWindow = { until in
                precondition(late && until == ns(firstTarget + targetDwell + 35))
                return true
            }
            t.state.prepareSearchRecovery = { bundle, _, _ in bundle == store && scenario != "new field" }
            t.state.secureInputEnabled = { scenario == "secure" && t.clock.elapsedMs >= 165 }
            t.clock.onTick = { ms in
                if ms == firstTarget { t.inputs.selected = target }
                if ms == firstTarget + targetDwell { t.inputs.selected = original }
                if scenario == "new app", ms == 165 { t.focused = false }
                if scenario == "other source", ms == 140 { t.inputs.selected = french }
                if scenario == "target returned again", ms == 141 { t.inputs.selected = target }
                if scenario == "target returned again", ms == 151 { t.inputs.selected = original }
            }
            t.inputs.recover = { t.inputs.selected = target; return true }
            t.press(store)
            await t.finish()
            let expected = scenario == "complete" || scenario == "late return" ? 1 : 0
            precondition(t.inputs.recoveryCalls == expected && t.completedAt.count == expected, scenario)
            if expected == 1 {
                precondition(t.phases == completeChord && t.inputs.selected == target)
            }
        }
        let settled = Trial(original)
        settled.state.hasQueuedStoreReturn = { true }
        settled.state.prepareSearchRecovery = { bundle, _, _ in bundle == store }
        settled.onPhase = { [unowned settled] edge in if edge == "Space↓" { settled.inputs.selected = target } }
        settled.press(store)
        await settled.finish()
        precondition(settled.completedAt.count == 1 && settled.inputs.selected == target)
        settled.inputs.selected = original
        settled.notify()
        await Task.yield()
        precondition(settled.inputs.selected == original && settled.inputs.recoveryCalls == 0)
        print("PASS App Store queued return: transient target repaired once; interruptions and post-confirmation selection respected")
    }

    private static func queuedStoreChordAfterBusyLeadIn() async {
        for scenario in ["paired typing", "single switch", "unavailable search", "different search"] {
            let t = Trial(abc)
            t.state.hasQueuedStoreReturn = { scenario != "single switch" }
            t.state.firstStoreSearchLeadIn = { ns(120) }
            t.state.reserveStoreReturnWindow = { _ in true }
            t.state.prepareSearchRecovery = { _, _, _ in
                if scenario == "different search" { return false }
                if scenario == "unavailable search" || t.clock.elapsedMs < 215 { return nil }
                return true
            }
            t.clock.onTick = { ms in
                // AX only identifies the original search at 215ms. At the old
                // 270ms deadline even Control-up (278ms) has not been posted.
                if ms == 281 { t.inputs.selected = korean }
                if ms == 304 { t.inputs.selected = abc }
            }
            t.inputs.recover = { t.inputs.selected = korean; return true }
            t.press(store)
            await t.finish()
            let expected = scenario == "paired typing" ? 1 : 0
            precondition(t.inputs.recoveryCalls == expected && t.completedAt.count == expected, scenario)
            if expected == 1 { precondition(t.phaseTimes == [215, 239, 262, 278]) }
        }
    }

    private static func interruption() async {
        let secure = Trial(abc)
        var isSecure = false
        secure.state.secureInputEnabled = { isSecure }
        secure.clock.onTick = { ms in if ms == 10 { isSecure = true } }
        secure.press(store)
        await secure.finish()
        precondition(secure.phases == ["Control↓", "Control↑"] && secure.inputs.recoveryCalls == 0)

        let delayed = Trial(abc)
        delayed.onPhase = { [unowned delayed] phase in
            if phase == "Space↑" { delayed.inputs.selected = korean }
        }
        delayed.press(chrome, notBeforeMs: 20)
        precondition(delayed.phases.isEmpty)
        await delayed.finish()
        precondition(delayed.phaseTimes.first == 20 && delayed.phases == completeChord &&
                     delayed.completedAt.count == 1)

        let cold = Trial(korean)
        cold.state.localSwitchFieldIsFocused = { cold.clock.elapsedMs < 79 ? nil : true }
        cold.onPhase = { [unowned cold] phase in
            if phase == "Control↑" { cold.inputs.selected = abc }
        }
        cold.press(store)
        await cold.finish()
        precondition(cold.phases == completeChord && cold.phaseTimes.first == 79 &&
                     cold.completedAt == [177] && cold.inputs.legacyShortcuts == 0)
        let clicked = Trial(korean)
        clicked.state.localFocusWaitNanos = { 750_000_000 }
        clicked.state.localSwitchFieldIsFocused = { clicked.clock.elapsedMs < 160 ? nil : true }
        clicked.onPhase = { [unowned clicked] phase in if phase == "Control↑" { clicked.inputs.selected = abc } }
        clicked.press(store)
        await clicked.finish()
        precondition(clicked.phaseTimes.first == 160 && clicked.completedAt == [258], "the chord gets its budget after the actual clicked field resolves")
        let failedChord = Trial(korean)
        failedChord.state.localFocusWaitNanos = { 750_000_000 }
        failedChord.state.localSwitchFieldIsFocused = { failedChord.clock.elapsedMs < 150 ? nil : true }
        failedChord.press(store)
        await failedChord.finish()
        precondition(failedChord.clock.elapsedMs == 300 && failedChord.unconfirmed == 1, "the acquisition allowance never extends a started chord")
        let lateActivation = Trial(korean)
        lateActivation.state.localSwitchFieldIsFocused = { lateActivation.clock.elapsedMs < 15 ? nil : true }
        lateActivation.clock.onTick = { ms in
            if ms == 6 || ms == 27 { lateActivation.state.handleApplicationActivation() }
        }
        lateActivation.onPhase = { [unowned lateActivation] phase in
            if phase == "Space↓" { lateActivation.inputs.selected = abc }
        }
        lateActivation.press(store)
        await lateActivation.finish()
        precondition(lateActivation.phases == completeChord && lateActivation.completedAt.count == 1)
        let differentActivation = Trial(korean)
        differentActivation.clock.onTick = { ms in
            if ms == 8 {
                differentActivation.focused = false
                differentActivation.state.handleApplicationActivation()
            }
        }
        differentActivation.press(store)
        await differentActivation.finish()
        precondition(differentActivation.phases == ["Control↓", "Control↑"] &&
                     differentActivation.completedAt.isEmpty && differentActivation.inputs.legacyShortcuts == 0)
        let coldDrift = Trial(abc)
        coldDrift.state.localSwitchFieldIsFocused = { coldDrift.clock.elapsedMs < 10 ? nil : false }
        coldDrift.press(chrome)
        await coldDrift.finish()
        precondition(coldDrift.phases.isEmpty && coldDrift.unconfirmed == 1 &&
                     coldDrift.inputs.legacyShortcuts == 0)
        let field = Trial(abc)
        field.state.localSwitchFieldIsFocused = { field.clock.elapsedMs == 0 }
        field.press(store)
        await field.finish()
        precondition(field.phases == ["Control↓", "Control↑"] && field.completedAt.isEmpty &&
                     field.unconfirmed == 1)

        for menuSource in [korean, french] {
            let menu = Trial(abc)
            menu.clock.onTick = { [unowned menu] time in
                if time == 8 { menu.inputs.selected = menuSource; menu.notify() }
            }
            menu.press(chrome)
            await menu.finish()
            precondition(menu.phases == ["Control↓", "Control↑"] && menu.inputs.selected == menuSource &&
                         menu.inputs.legacyShortcuts == 0 && menu.completedAt.count == (menuSource == korean ? 1 : 0))
        }

        let changeBeforeStart = Trial(korean)
        changeBeforeStart.clock.onTick = { [unowned changeBeforeStart] time in
            if time == 5 { changeBeforeStart.focused = false }
        }
        changeBeforeStart.press(store, notBeforeMs: 20)
        await changeBeforeStart.finish()
        precondition(changeBeforeStart.phases.isEmpty && changeBeforeStart.inputs.legacyShortcuts == 0)

        for (ms, expected) in [(5, ["Control↓", "Control↑"]), (30, completeChord), (52, completeChord)] {
            let leave = Trial(korean)
            leave.clock.onTick = { [unowned leave] time in
                if time == ms { leave.focused = false }
            }
            leave.press(store)
            await leave.finish()
            precondition(leave.phases == expected && leave.phaseTimes.last == ms && leave.completedAt.isEmpty &&
                         leave.inputs.localRequests == 1 && leave.inputs.legacyShortcuts == 0)
        }

        let replacement = Trial(korean)
        replacement.clock.onTick = { [unowned replacement] time in
            if time == 30 { replacement.press(chrome, vdi: true) }
        }
        replacement.press(chrome)
        await replacement.finish()
        precondition(replacement.phases == completeChord && replacement.phaseTimes.last == 30 &&
                     replacement.inputs.relays == 1 && replacement.completedAt.isEmpty)
    }

    private static func otherRoutes() {
        for app in [nil, "com.apple.TextEdit", "com.apple.ScreenSharing"] as [String?] {
            let test = Trial(abc)
            test.press(app)
            precondition(test.phases.isEmpty && test.inputs.legacyShortcuts == 1)
            test.state.cancelPendingInputSourceVerification()
        }
        for app in [chrome, music] {
            for (start, pair) in [(french, [abc, korean]), ("", [abc, korean]), (abc, [abc, french])] {
                let test = Trial(start, pair: pair)
                test.press(app)
                precondition(test.inputs.localRequests == 0 && test.inputs.legacyShortcuts == 1 &&
                             test.inputs.recoveryCalls == 0)
                test.state.cancelPendingInputSourceVerification()
            }
        }
        let vdi = Trial(abc)
        vdi.press(chrome, vdi: true)
        precondition(vdi.inputs.relays == 1 && vdi.inputs.localRequests == 0 && vdi.inputs.legacyShortcuts == 0)
    }
}
