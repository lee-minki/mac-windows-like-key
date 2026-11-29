// Compiled with WINMACKEY_LOCAL_GUI_REPLAY_TEST. No global event tap or real output destinations.
import AppKit
import Carbon.HIToolbox

@main
enum Probe {
    struct Origin {
        var isActive: Bool { appActive }
        var isTerminated: Bool { false }
        var processIdentifier: pid_t { 4242 }
    }
    struct Focus {
        private var original: String?
        var resolved: Bool { original != nil }
        let application = Origin()
        static var clickCount: UInt64 { Probe.clicks }
        let initialClickCount = Self.clickCount
        private let readyAt: DispatchTime
        private let available: Bool
        init(_ app: NSRunningApplication) {
            available = canIdentify
            readyAt = .now() + .milliseconds(coldDelayMs)
            original = available && coldDelayMs == 0 ? field : nil
        }
        func ownsSameField(as other: Self) -> Bool {
            original != nil && original == other.original
        }
        func resolving(timeout: Float) -> Self? {
            guard available, DispatchTime.now() >= readyAt,
                  appActive, initialClickCount == Self.clickCount else { return nil }
            var copy = self
            copy.original = field
            return copy
        }
        func matches(timeout: Float = 0.008) -> Bool? {
            if delayFieldRead && timeout < 0.08 { return nil }
            return appActive && original == field
        }
    }
    struct Observed {
        let code: Int
        let down: Bool
        let language: String
        let via: String
    }
    static var clicks: UInt64 = 0
    static var coldDelayMs = 0
    static var canIdentify = true
    static var appActive = true
    static var delayFieldRead = false
    static var field = "original"
    static var language = "A"
    static var out: [Observed] = []
    private static let isolated = CGEventSource(stateID: .privateState)!

    static func record(_ event: CGEvent, via: String) {
        out.append(Observed(code: Int(event.getIntegerValueField(.keyboardEventKeycode)),
                            down: event.type == .keyDown, language: language, via: via))
    }

    static func press(_ app: KeyInterceptor, _ code: Int, down: Bool) {
        let event = CGEvent(keyboardEventSource: isolated, virtualKey: CGKeyCode(code), keyDown: down)!
        event.flags = []
        app.feed(event)
    }

    static func tap(_ app: KeyInterceptor, _ code: Int) {
        press(app, code, down: true)
        press(app, code, down: false)
    }

    static func waitUntil(_ condition: () -> Bool) {
        let deadline = Date(timeIntervalSinceNow: 3)
        while !condition() && Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.001))
        }
        precondition(condition(), "timed out waiting for replay")
    }

    @MainActor static func main() {
        HIDRemapper.skipExternalHidutilCallsForTesting = true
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
        precondition(out.map(\.via) == ["pass", "pass"] && unavailable.inputs.toggles == 0 &&
                     unavailable.inputs.legacy == 0)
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
        print("local_gui_replay_smoke: PASS (queued F16, focus change, burst and fallback)")
    }
}

private final class Inputs: InputSourceManager {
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
            if case .spaceDown = edge { self.toggles += 1; Probe.language = Probe.language == "A" ? "K" : "A" }
        }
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

    init(_ start: String, _ bundle: String) {
        Probe.language = start
        Probe.out = []
        Probe.field = "original"
        Probe.appActive = true
        Probe.delayFieldRead = false
        Probe.canIdentify = true
        Probe.clicks = 0
        Probe.coldDelayMs = 0
        state = StateManager(inputSourceManager: inputs, observeSystemChanges: false)
        app.cachedBundleId = bundle
        app.loadCustomMappings([:])
        state.onLocalSwitchStarted = { [weak self] in
            self?.beforeBind?()
            return self?.app.bindLocalInputBuffer(to: .current) == true
        }
        state.localSwitchFieldIsFocused = { [weak self] in self?.app.localBufferIsStillFocused() }
        app.onLocalSwitchBufferTimeout = { [weak self] in self?.state.cancelPendingInputSourceVerification() }
        app.onInputSourceToggle = { [unowned self] in
            app.beginInputSourceCommitWindow()
            state.handleTrigger(isVdiMode: false, localGUIBundleID: bundle, selectNotBefore: app.localSwitchNotBefore,
                                isRequestFocused: { Probe.appActive })
        }
        state.onSystemInputSourceChanged = { [weak self] in
            self?.completed += 1
            self?.app.completeInputSourceCommitWindow()
        }
        state.onLocalSwitchUnconfirmed = { [weak self] in self?.app.endUnconfirmedInputSourceCommitWindow() }
    }
}
