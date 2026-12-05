import Foundation
import AppKit
import Carbon.HIToolbox
import os.log

enum ScrollDirection {
    static let mouseKey = "reverseMouseWheel"
    static let trackpadKey = "reverseTrackpadScroll"

    static func apply(to event: CGEvent, defaults: UserDefaults = .standard) {
        let gesture = event.getIntegerValueField(.scrollWheelEventScrollPhase) != 0 ||
            event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0
        if gesture {
            guard defaults.bool(forKey: trackpadKey) else { return }
        } else {
            // A continuous event without gesture metadata can come from a mouse driver.
            guard event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0,
                  defaults.object(forKey: mouseKey) as? Bool ?? true else { return }
        }

        reverseAxis(of: event, line: .scrollWheelEventDeltaAxis1,
                    point: .scrollWheelEventPointDeltaAxis1, fixed: .scrollWheelEventFixedPtDeltaAxis1)
        reverseAxis(of: event, line: .scrollWheelEventDeltaAxis2,
                    point: .scrollWheelEventPointDeltaAxis2, fixed: .scrollWheelEventFixedPtDeltaAxis2)
    }

    private static func reverseAxis(of event: CGEvent, line: CGEventField, point: CGEventField, fixed: CGEventField) {
        // Setting the line delta may overwrite the other representations on the same axis.
        let pointDelta = event.getIntegerValueField(point)
        let fixedDelta = event.getIntegerValueField(fixed)
        event.setIntegerValueField(line, value: 0 &- event.getIntegerValueField(line))
        event.setIntegerValueField(point, value: 0 &- pointDelta)
        event.setIntegerValueField(fixed, value: 0 &- fixedDelta)
    }
}

/// CGEventTap 기반 키보드 이벤트 인터셉터
/// Right Cmd tap-only 감지 + 기존 키 리매핑 + EventTap 자동 재활성화
class KeyInterceptor: ObservableObject {
    static weak var shared: KeyInterceptor?

    private enum BufferedReplayWindow: String {
        case none
        case inputSourceCommit
        case terminalInputSourceSettle
        case vdiRelayCooldown
    }

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var isRunning = false
    private var tapIncludesFlagsChanged = false
    private var reactivationTimer: Timer?
    private var diagnosticObservation = InputDiagnostics.Observation()

    /// Like the event callback, read on the main run loop. No key contents are retained.
    @MainActor
    var diagnosticSnapshot: InputDiagnostics.TapSnapshot {
        let valid = eventTap.map { CFMachPortIsValid($0) } ?? false
        return InputDiagnostics.TapSnapshot(
            isRunning: isRunning,
            exists: eventTap != nil,
            isValid: valid,
            isEnabled: valid && (eventTap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false),
            observation: diagnosticObservation
        )
    }

    @Published var events: [KeyEvent] = []
    @Published var averageLatencyMs: Double = 0.0
    @Published var totalEventCount: Int = 0

    // 키 매핑 테이블 (fn↔Cmd↔Ctrl 등 기존 매핑)
    private(set) var keyMappings: [Int64: Int64] = [:]

    /// 현재 매핑에 modifier→비modifier 변환이 있는지 여부
    /// true일 때만 flagsChanged 이벤트를 처리합니다.
    /// false이면 flagsChanged를 즉시 패스스루하여 Caps Lock 등 시스템 동작 간섭을 방지합니다.
    private(set) var needsFlagsChangedProcessing: Bool = false

    private var triggerDownPassesThrough: Bool?
    private enum F17Route {
        case system
        case verifiedLocal
        case mapped(Int64?)
    }
    private var heldF17Route: F17Route?

    // MARK: - Buffered Replay State (Main-Thread-Only Contract · v1.7.0)
    //
    // 아래 4개 state 와 그것을 조작하는 begin*/complete*/fail*/bufferKeyEvent/start*/schedule*/flush*/cancel*
    // 메서드는 모두 **main thread 에서만** 호출되어야 한다. 강제 수단:
    //   1. CGEventTap 콜백은 `CFRunLoopAddSource(CFRunLoopGetCurrent(), ...)` 로 등록되어
    //      start() 가 호출된 thread (= 항상 main) 의 RunLoop 에서 발화 → 콜백 path 자동 main.
    //   2. DispatchQueue.main async 의 work item / Timer 도 main.
    //   3. StateManager 의 입력소스 변경 observer → completeInputSourceCommitWindow() 호출도 main.
    //   4. 위 메서드 각각의 시작부에 `assert(Thread.isMainThread, ...)` 로 contract 명문화 — DEBUG 에서
    //      위반 시 즉시 crash. RELEASE 에선 무시(성능 영향 0).
    // 향후 `@MainActor` 격리로 컴파일러 enforce 하는 것은 별도 Swift 6 마이그레이션 PR (audit B).
    // Preserve the old IME until Chrome can consume ordinary keys that were
    // passed through or replayed immediately before the next F16.
    private(set) var localSwitchNotBefore: UInt64 = 0
    // Hold only the focused accessibility object, never its value, selection
    // or title. A changed object can be another field in the very same window.
    // Keep only the last App Store click for a short handoff. The pointer may
    // move before F16. A later mouse-down invalidates even an in-flight worker.
    final class AppStoreClick {
        let position: CGPoint
        let pid: pid_t
        let timestamp: UInt64
        private let lock = NSLock()
        private var valid = true
        var isCurrent: Bool { lock.withLock { valid } }
        func invalidate() { lock.withLock { valid = false } }
        init(position: CGPoint, pid: pid_t, timestamp: UInt64) {
            self.position = position
            self.pid = pid
            self.timestamp = timestamp
        }
    }
    private var lastAppStoreClick: AppStoreClick?
    private weak var activeAppStoreClick: AppStoreClick?
    func recordPointerDown(_ type: CGEventType, at position: CGPoint, appStorePID: pid_t?, timestamp: UInt64) {
        if waitingForVerifiedReplayField { abandonLocalField() }
        checkLocalFieldAfterClick = localReplayFocus != nil
        activeAppStoreClick?.invalidate()
        lastAppStoreClick = nil
        guard type == .leftMouseDown, let pid = appStorePID else { return }
        let click = AppStoreClick(position: position, pid: pid, timestamp: timestamp)
        lastAppStoreClick = click
        activeAppStoreClick = click
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.120) { [weak self, weak click] in
            if self?.lastAppStoreClick === click { self?.lastAppStoreClick = nil }
        }
    }

    // Only categorical AX results are recorded. An element must be observed
    // and compare equal to the captured owner before a withheld down is sent.
    enum ReplayFieldCheck: String {
        case same, different, owner, unbound, busy, noValue, empty, invalid

        init(status: AXError, sameElement: Bool?) {
            switch status {
            case .success:
                self = sameElement.map { $0 ? .same : .different } ?? .empty
            case .cannotComplete: self = .busy
            case .noValue: self = .noValue
            default: self = .invalid
            }
        }

        var match: Bool? {
            switch self {
            case .same: return true
            case .busy, .noValue, .empty: return nil
            default: return false
            }
        }
    }

    #if WINMACKEY_LOCAL_GUI_REPLAY_TEST
    private typealias LocalReplayFocus = Probe.Focus
    #else
    private struct LocalReplayFocus {
        let application: NSRunningApplication
        private var element: AXUIElement?
        private var previousOutline: AXUIElement?
        private var clickedSearch: AXUIElement?
        private(set) var verifiedStoreSearch = false
        private var verifiedMusicSearch = false
        var replayVerificationClient: String? {
            guard resolved, !requiresClickFocus else { return nil }
            if application.bundleIdentifier == "com.google.Chrome" { return "Chrome" }
            if verifiedStoreSearch { return "App Store search" }
            return verifiedMusicSearch ? "Music search" : nil
        }
        private var click: AppStoreClick?
        var requiresClickFocus: Bool { click != nil }
        var sameClickEpoch: Bool { click?.isCurrent ?? (Self.clickCount == initialClickCount) }
        var resolved: Bool { element != nil }
        var isForegroundOwner: Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier }
        let initialClickCount: UInt64

        static var clickCount: UInt64 {
            [.leftMouseDown, .rightMouseDown, .otherMouseDown].reduce(0) {
                $0 + UInt64(CGEventSource.counterForEventType(.hidSystemState, eventType: $1))
            }
        }

        private static func attribute(_ name: CFString, of element: AXUIElement) -> CFTypeRef? {
            AXUIElementSetMessagingTimeout(element, 0.008)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, name, &value) == .success else { return nil }
            return value
        }

        private static func searchField(_ element: AXUIElement, contains point: CGPoint) -> Bool? {
            AXUIElementSetMessagingTimeout(element, 0.008)
            let keys = [kAXRoleAttribute, kAXSubroleAttribute, kAXPositionAttribute, kAXSizeAttribute] as CFArray
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, keys, [], &values) == .success,
                  let result = values as? [AnyObject], result.count == 4,
                  let role = result[0] as? String else { return nil }
            guard role == kAXTextFieldRole, result[1] as? String == kAXSearchFieldSubrole else { return false }
            guard CFGetTypeID(result[2]) == AXValueGetTypeID(), CFGetTypeID(result[3]) == AXValueGetTypeID() else { return nil }
            var origin = CGPoint.zero, size = CGSize.zero
            guard AXValueGetValue(unsafeDowncast(result[2], to: AXValue.self), .cgPoint, &origin),
                  AXValueGetValue(unsafeDowncast(result[3], to: AXValue.self), .cgSize, &size) else { return nil }
            return CGRect(origin: origin, size: size).contains(point)
        }

        private static func clickedSearchField(_ click: AppStoreClick, deadline: UInt64, invalidated: inout Bool) -> AXUIElement? {
            let root = AXUIElementCreateApplication(click.pid)
            AXUIElementSetMessagingTimeout(root, 0.008)
            var value: AXUIElement?
            guard AXUIElementCopyElementAtPosition(root, Float(click.position.x), Float(click.position.y), &value) == .success,
                  let hit = value else { return nil }
            var pid: pid_t = 0
            guard AXUIElementGetPid(hit, &pid) == .success else { return nil }
            guard pid == click.pid else { invalidated = true; return nil }
            guard let direct = searchField(hit, contains: click.position) else { return nil }
            if direct { return hit }
            guard let role = attribute(kAXRoleAttribute as CFString, of: hit) as? String else { return nil }
            guard role == kAXSplitGroupRole else { invalidated = true; return nil }
            // App Store returns the split group for this point. Its search box
            // is a direct child. Require exactly one matching field in this group.
            var childCount = 0
            guard AXUIElementGetAttributeValueCount(hit, kAXChildrenAttribute as CFString, &childCount) == .success,
                  (1...8).contains(childCount) else { return nil }
            var list: CFArray?
            guard AXUIElementCopyAttributeValues(hit, kAXChildrenAttribute as CFString, 0, childCount, &list) == .success,
                  let children = list as? [AXUIElement] else { return nil }
            var search: AXUIElement?
            for child in children {
                guard click.isCurrent, DispatchTime.now().uptimeNanoseconds < deadline else { return nil }
                guard let contains = searchField(child, contains: click.position) else { return nil }
                if contains {
                    guard search == nil else { invalidated = true; return nil }
                    search = child
                }
            }
            if search == nil { invalidated = true }
            return search
        }

        static func focusedElement(pid: pid_t, timeout: Float) -> (AXError, AXUIElement?) {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, timeout)
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value)
            guard status == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
                return (status, nil)
            }
            return (status, unsafeDowncast(value, to: AXUIElement.self))
        }

        init(_ application: NSRunningApplication, click: AppStoreClick?) {
            self.application = application
            initialClickCount = Self.clickCount
            element = Self.focusedElement(pid: application.processIdentifier, timeout: 0.008).1
            if let click, click.pid == application.processIdentifier, application.bundleIdentifier == "com.apple.AppStore" {
                let role = element.flatMap { Self.attribute(kAXRoleAttribute as CFString, of: $0) as? String }
                if role == nil || role == kAXOutlineRole {
                    previousOutline = role == kAXOutlineRole ? element : nil
                    self.click = click
                    element = nil
                }
            }
            rememberNativeSearch()
        }

        // Establish the role while AX is available. A later unavailable read
        // never promotes an unidentified field to the longer search-field wait.
        private mutating func rememberNativeSearch() {
            guard resolved, !requiresClickFocus else { return }
            switch application.bundleIdentifier {
            case "com.apple.AppStore":
                verifiedStoreSearch = searchFieldRejection(in: "com.apple.AppStore", timeout: 0.008) == nil
            case "com.apple.Music":
                verifiedMusicSearch = searchFieldRejection(in: "com.apple.Music", timeout: 0.008) == nil
            default:
                break
            }
        }

        func searchFieldRejection(in bundle: String, timeout: Float) -> String? {
            guard application.bundleIdentifier == bundle, let element else { return "origin" }
            let keys = [kAXRoleAttribute, kAXSubroleAttribute] as CFArray
            AXUIElementSetMessagingTimeout(element, timeout)
            var result: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, keys, [], &result) == .success,
                  let roles = result as? [Any], roles.count == 2, let role = roles[0] as? String else { return "role-unavailable" }
            guard role == kAXTextFieldRole else { return "role-different" }
            guard let subrole = roles[1] as? String else { return "subrole-unavailable" }
            return subrole == kAXSearchFieldSubrole ? nil : "subrole-different"
        }

        // Chromium posts AXFocusedUIElementChanged on the element that gained
        // focus. Checking the event's object preserves a departure even when the
        // original field is focused again by the time a replay worker replies.
        func notifiedOfDifferentEditor(_ candidate: AXUIElement) -> Bool {
            guard let element, !CFEqual(element, candidate),
                  let role = Self.attribute(kAXRoleAttribute as CFString, of: candidate) as? String else { return false }
            return role == kAXTextAreaRole || role == kAXTextFieldRole || role == kAXComboBoxRole
        }

        func ownsSameField(as other: Self) -> Bool {
            guard application.processIdentifier == other.application.processIdentifier,
                  let element, let otherElement = other.element else { return false }
            return CFEqual(element, otherElement)
        }

        mutating func resolving(timeout: Float, invalidated: inout Bool) -> Self? {
            guard (requiresClickFocus ? isForegroundOwner : application.isActive), sameClickEpoch else { invalidated = true; return nil }
            let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(Double(timeout) * 1_000_000_000)
            if let click, clickedSearch == nil {
                guard let hit = Self.clickedSearchField(click, deadline: deadline, invalidated: &invalidated) else { return nil }
                clickedSearch = hit
            }
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { return nil }
            var copy = self
            copy.element = Self.focusedElement(pid: application.processIdentifier, timeout: Float(deadline - now) / 1_000_000_000).1
            guard let current = copy.element, (requiresClickFocus ? isForegroundOwner : application.isActive), sameClickEpoch else { return nil }
            if let clickedSearch, !CFEqual(clickedSearch, current) {
                if let previousOutline, CFEqual(previousOutline, current) { return nil }
                // A busy attribute, or an intermediate container of this search
                // field, is not positive evidence that another editor owns input.
                guard let role = Self.attribute(kAXRoleAttribute as CFString, of: current) as? String else { return nil }
                if role == kAXOutlineRole && previousOutline == nil { return nil }
                if role == kAXWindowRole || role == kAXSplitGroupRole {
                    let key = role == kAXWindowRole ? kAXWindowAttribute : kAXParentAttribute
                    guard let ancestor = Self.attribute(key as CFString, of: clickedSearch) else { return nil }
                    if CFEqual(ancestor, current) { return nil }
                }
                invalidated = true
                return nil
            }
            copy.rememberNativeSearch()
            return copy
        }

        func replayFieldCheck(timeout: Float) -> ReplayFieldCheck {
            guard isForegroundOwner, !application.isTerminated else { return .owner }
            guard let element else { return .unbound }
            let (status, current) = Self.focusedElement(pid: application.processIdentifier, timeout: timeout)
            return ReplayFieldCheck(status: status, sameElement: current.map { CFEqual($0, element) })
        }

        func matches(timeout: Float = 0.008, requireIdentifiedField: Bool = false) -> Bool? {
            guard application.isActive, !application.isTerminated, let element, !requiresClickFocus || sameClickEpoch else { return false }
            let (status, current) = Self.focusedElement(pid: application.processIdentifier, timeout: timeout)
            if status == .cannotComplete || (requireIdentifiedField && current == nil) { return nil }
            if requiresClickFocus && (status == .noValue || (status == .success && current == nil)) { return nil }
            guard let current else { return false }
            return CFEqual(current, element)
        }
    }
    #endif
    // The result is published once by the worker before DispatchGroup.leave.
    // The first physical key can wait briefly for the very same AX request.
    private final class InitialFocusRead {
        private let group = DispatchGroup()
        private var result: LocalReplayFocus?

        init(focus: LocalReplayFocus, budget: UInt64) {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                defer { group.leave() }
                let deadline = DispatchTime.now().uptimeNanoseconds + budget
                var focus = focus
                while (focus.requiresClickFocus ? focus.isForegroundOwner : focus.application.isActive) && focus.sameClickEpoch {
                    let now = DispatchTime.now().uptimeNanoseconds
                    guard now < deadline else { break }
                    let remaining = Float(deadline - now) / 1_000_000_000
                    var invalidated = false
                    if let match = focus.resolving(timeout: remaining, invalidated: &invalidated) {
                        result = match
                        break
                    }
                    if invalidated { break }
                    Thread.sleep(forTimeInterval: 0.004)
                }
            }
        }

        var finished: Bool { group.wait(timeout: .now()) == .success }

        func resolved(within wait: DispatchTimeInterval) -> LocalReplayFocus? {
            guard group.wait(timeout: .now() + wait) == .success else { return nil }
            return result
        }
    }
    // A physical key held across an AX lookup still belongs to the app that
    // received its down. Keep its repeats and matching up with the same PID.
    private struct DelayedKey {
        let focus: LocalReplayFocus
        let release: CGEvent?
    }
    private var delayedKeys: [Int64: DelayedKey] = [:]
    // If a field changes before replay, its withheld downs still own their
    // physical repeats and ups, even when the mapping changed their keycode.
    private var bufferedPhysicalKeyCodes: [ObjectIdentifier: Int64] = [:]
    var localFocusWaitNanos: UInt64 { localReplayFocus?.requiresClickFocus == true ? 750_000_000 : 80_000_000 }
    private var initialFocusRead: InitialFocusRead?
    private var checkLocalFieldAfterClick = false
    private var pendingFocusRead = false
    private var waitingForVerifiedReplayField: Bool {
        pendingFocusRead && localReplayFocus?.replayVerificationClient != nil
    }
    private var replayFieldDeadline: UInt64?
    #if !WINMACKEY_LOCAL_GUI_REPLAY_TEST
    // Bound to one Chrome PID and to the lifetime of its input-source buffer.
    private var chromeFocusObserver: AXObserver?
    #endif
    private var localReplayFocus: LocalReplayFocus?
    private var preparedAppStoreSearch: (window: UInt64, focus: LocalReplayFocus)?
    private var previousAppStoreSearch: LocalReplayFocus?
    private var bufferedReplayWindow: BufferedReplayWindow = .none
    private var bufferedReplayStartedAt: UInt64 = 0

    /// 트리거 키 릴리즈 후 버퍼링된 키 이벤트 (VDI 릴레이 쿨다운 / 입력소스 commit 윈도우 동안 보관)
    private var bufferedKeyEvents: ArraySlice<CGEvent> = []
    private var terminalBufferedDowns: Set<Int64> = []
    // Keep accepting physical events at the tail while a paced local replay
    // delivers from the head. The window timestamp identifies scheduled work.
    private var localReplayEventCount: Int?
    private var checkAfterNavigation = false
    private var replayedDowns: [Int64: CGEvent] = [:]
    private var bufferedFlushWorkItem: DispatchWorkItem?

    private static let inputSourceCommitMinimumHoldNanos: UInt64 = 20_000_000  // 20ms

    // MARK: - Adaptive commit window timeout (v1.7.0)
    //
    // 앱 카테고리별 다른 timeout 적용:
    //  - **일반 앱** (Notes/TextEdit/Safari 일반 입력 등): 0.100 (100ms) — TIS notification 빠르게 옴
    //  - **IME-sensitive 앱** (Word/Pages/Keynote/PowerPoint 등): 0.180 (180ms) — TIS notification 늦어
    //    풀 타임아웃까지 대기 빈도 높음. v1.6.2 의 단일 0.150 보다 안정적.
    //  - VDI: 별도 cooldown (`beginVdiRelayCooldownWindow`, 30ms)
    //  - Remote Mac: 일반 앱과 동일 (필요 시 별도 카테고리 도입 가능)
    // (internal 가시성 — 스모크 테스트 `buffered_replay_smoke.swift` 가 값 검증)
    let inputSourceCommitTimeoutDefault: TimeInterval = 0.100   // 일반
    let inputSourceCommitTimeoutIMESensitive: TimeInterval = 0.180  // Word/Pages 등
    let terminalInputSourceSettleTimeout: TimeInterval = 0.120
    var currentInputSourceCommitTimeout: TimeInterval {
        isIMESensitiveAppFocused ? inputSourceCommitTimeoutIMESensitive : inputSourceCommitTimeoutDefault
    }

    private let vdiRelayCooldownTimeout: TimeInterval = 0.030
    private let maxBufferedEventCount = 8
    private let maxTerminalSettleBufferedEventCount = 24

    /// 합성 이벤트 식별자 — 재진입 방지용 (탭이 자신이 주입한 이벤트를 재처리하지 않도록)
    private static let syntheticEventMarker: Int64 = 0x57494E4B  // "WINK"

    // 한영 전환 트리거 키 (HID remap 후 CGEventTap에 도달하는 키: F16)
    // VDI에서는 F16이 패스스루되어 Horizon이 Right Alt로 직접 변환
    var triggerKeyCode: Int64 = Int64(kVK_F16)

    /// Allow registration in System Settings before macOS has a shortcut to read back.
    static func shouldEnableNativeLocalKey(requested: Bool, frontmostBundleId: String?, shortcutConfigured: Bool) -> Bool {
        guard requested, let bundle = frontmostBundleId, !bundle.isEmpty else { return false }
        return shortcutConfigured || bundle == "com.apple.systempreferences"
    }

    var nativeLocalInputSourceKey = false
    var nativeTriggerHasControlSpace = false
    var nativeTriggerFrontmostBundleID: () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
    var nativeTriggerSecureInputEnabled: () -> Bool = { KeyInterceptor.secureInputEnabled }
    static func verifiesNativeTrigger(in bundle: String?) -> Bool {
        bundle == "com.google.Chrome" || bundle == "com.apple.AppStore" || bundle == "com.apple.Music"
    }
    private var usesNativeLocalInputSourceKey: Bool {
        nativeLocalInputSourceKey && !isVdiAppFocused && !isRemoteMacAppFocused
    }
    var inputSourceHIDKeyCode: Int64 {
        usesNativeLocalInputSourceKey ? Int64(kVK_F17) : triggerKeyCode
    }

    // VDI 앱 포커스 여부 (ContextManager가 자동 갱신)
    var isVdiAppFocused: Bool = false

    // 터미널 앱 포커스 여부 (Ghostty/iTerm2/Terminal/Warp/Alacritty/kitty 등 — ContextManager 화이트리스트).
    var isTerminalAppFocused: Bool = false

    var activeBufferedReplayWindowForTesting: String {
        bufferedReplayWindow.rawValue
    }

    // IME-sensitive 앱 포커스 여부 (Microsoft Word/Pages/Keynote/PowerPoint 등 — ContextManager 화이트리스트).
    // true 면 `currentInputSourceCommitTimeout` 이 180ms 로 길어진다 (일반 100ms).
    // 이유: 이런 앱들은 TIS notification 을 느리게 발화해 짧은 타임아웃에선 매번 풀 대기 → 체감 지연
    // + replay burst 가 IME 처리 속도 초과 → 글자 drop. v1.6.2 의 단일 0.150 보다 안정적.
    // (P13 후속 / v1.7.0 adaptive timeout — Word for Mac 등 IME-sensitive 앱 호환성 강화)
    var isIMESensitiveAppFocused: Bool = false

    // Mac 원격접속 앱 포커스 여부 (Screen Sharing, ARD, Jump Desktop 등).
    // true 면 F16 패스스루 — 원격 Mac 의 WinMacKey 가 자체적으로 한영전환 처리.
    // 로컬에서는 입력소스 합성 안 함 (로컬 입력소스 변경 부작용 방지).
    var isRemoteMacAppFocused: Bool = false
    
    // 이벤트 로그 최대 개수
    private let maxEventLogCount = 1000

    // 로거
    private let logger = Logger(subsystem: "com.winmackey.app", category: "KeyInterceptor")

    // 한영전환 콜백
    var onLocalSwitchBufferTimeout: (() -> Void)?
    var localShortcutHoldsControl: (() -> Bool)?
    var onInputSourceToggle: (() -> Void)?

    // 이벤트 콜백
    var onKeyEvent: ((KeyEvent) -> Void)?
    
    // ContextManager가 앱 전환 시 갱신 — 콜백 내 NSWorkspace 동기 호출 제거용
    var cachedBundleId: String? = nil
    
    // Modifier Flags Mapping
    private let modifierKeyToFlag: [Int64: CGEventFlags] = [
        Int64(kVK_Command): .maskCommand,
        Int64(kVK_RightCommand): .maskCommand,
        Int64(kVK_Control): .maskControl,
        Int64(kVK_RightControl): .maskControl,
        Int64(kVK_Shift): .maskShift,
        Int64(kVK_RightShift): .maskShift,
        Int64(kVK_Option): .maskAlternate,
        Int64(kVK_RightOption): .maskAlternate,
        Int64(kVK_Function): .maskSecondaryFn,
        // CapsLock은 의도적으로 제외 — 앱이 Caps Lock을 절대 건드리지 않음
        // Int64(kVK_CapsLock): .maskAlphaShift
    ]
    
    init() {
        KeyInterceptor.shared = self
        // Lifecycle invariant: init에서는 HID 시스템 상태를 절대 건드리지 않음.
        // keyMappings는 내부 메모리에만 계산해 두고, 실제 hidutil 적용은
        // engine ON path (toggleEngine → refreshActiveProfileForCurrentContext) 에서만 수행.
        computeKeyMappings()
    }
    
    // 활성화된 프로파일 ID (AppStorage와 동기화)
    // NOTE: didSet에서 setupDefaultMappings를 호출하지 않음.
    // applyCustomMappings가 HID 매핑을 설정한 후 didSet이 async로 setupDefaultMappings를
    // 호출하여 HID 매핑을 덮어쓰는 레이스 컨디션을 방지합니다.
    var activeProfileID: String = "standardMac"
    
    // MARK: - Setup
    
    /// 활성 프로필을 keyMappings dictionary에 로드만 한다. HID 시스템 상태는 건드리지 않음.
    /// init 시점·UI 갱신 시점처럼 engine OFF에서도 호출 가능한 안전 경로.
    func computeKeyMappings() {
        logger.info("Computing mappings for profile: \(self.activeProfileID)")

        keyMappings.removeAll()

        // 이름 기반 매칭 (기본 프로파일)
        let selectedProfile: MappingProfile?
        switch activeProfileID {
        case "standardMac":      selectedProfile = .standardMac
        case "windowsBluetooth": selectedProfile = .windowsBluetooth
        case "winMacKeyOriginal": selectedProfile = .winMacKeyOriginal
        default:                 selectedProfile = nil
        }

        if let profile = selectedProfile {
            for (src, dst) in profile.mappings {
                keyMappings[src] = dst
            }
        } else {
            // 저장된 프로필 UUID 또는 visualCustomProfile — UserDefaults에서 매핑 로드
            if let data = UserDefaults.standard.data(forKey: "visualCustomMappings"),
               let dict = try? JSONDecoder().decode([String: Int64].self, from: data) {
                for (key, value) in dict {
                    if let k = Int64(key) {
                        keyMappings[k] = value
                    }
                }
                logger.info("Loaded custom mappings from UserDefaults for profile: \(self.activeProfileID)")
            } else {
                logger.warning("No saved mappings found for profile: \(self.activeProfileID)")
            }
        }
        ensureCapsLockUntouched()
        updateNeedsFlagsChangedProcessing()
    }

    /// keyMappings를 계산하고 HID 시스템에 적용.
    /// engine OFF 면 HID 적용 skip (dictionary 만 갱신) — ownership 모델과 일관.
    func setupDefaultMappings() {
        computeKeyMappings()
        guard HIDRemapper.shared.isOwnedByEngine else {
            logger.info("setupDefaultMappings: engine OFF, skipping HID apply")
            return
        }
        // HID 레벨 리매핑 적용 (Fn/Globe 포함)
        HIDRemapper.shared.applyMappings(keyMappings)
    }
    
    /// 매핑 dictionary 갱신 + HID 적용. ownership 없으면 dictionary 만 갱신하고 HID 호출 skip.
    /// 위저드가 엔진 OFF 상태에서 부르면 시스템 상태는 안 바뀌지만 다음 engine ON 시 정확한 매핑 사용.
    func applyCustomMappings(_ mappings: [Int64: Int64]) {
        loadCustomMappings(mappings)

        guard HIDRemapper.shared.isOwnedByEngine else {
            logger.info("applyCustomMappings: engine OFF, skipping HID apply (dictionary updated)")
            return
        }
        HIDRemapper.shared.applyMappings(keyMappings)
    }

    func loadCustomMappings(_ mappings: [Int64: Int64]) {
        keyMappings.removeAll()
        for (src, dst) in mappings {
            keyMappings[src] = dst
        }
        ensureCapsLockUntouched()
        updateNeedsFlagsChangedProcessing()
    }

    /// 동기 버전 — 위저드 Step 3 등 완료 보장이 필요할 때.
    /// engine OFF 면 동일하게 dictionary 만 갱신.
    func applyCustomMappingsSync(_ mappings: [Int64: Int64]) {
        loadCustomMappings(mappings)

        guard HIDRemapper.shared.isOwnedByEngine else {
            logger.info("applyCustomMappingsSync: engine OFF, skipping HID apply (dictionary updated)")
            return
        }
        HIDRemapper.shared.applyMappingsSync(keyMappings)
    }
    
    func updateMappings(from profileId: String) {
        self.activeProfileID = profileId
        setupDefaultMappings()
    }

    /// Caps Lock은 앱이 절대 건드리지 않습니다.
    /// 프로필에 Caps Lock 매핑이 포함되어 있더라도 제거합니다.
    private func ensureCapsLockUntouched() {
        keyMappings.removeValue(forKey: Int64(kVK_CapsLock))
    }

    /// 현재 매핑 테이블에서 modifier→비modifier 변환이 있는지 계산합니다.
    /// 이런 매핑이 없으면 CGEventTap에서 flagsChanged를 이벤트 마스크에서 제외하여
    /// Caps Lock 등 시스템 modifier 동작 간섭을 원천 방지합니다.
    private func updateNeedsFlagsChangedProcessing() {
        var needed = false
        for (src, dst) in keyMappings {
            guard src != dst else { continue }
            let srcIsModifier = modifierKeyToFlag[src] != nil
            let dstIsModifier = modifierKeyToFlag[dst] != nil
            if srcIsModifier && !dstIsModifier {
                needed = true
                logger.info("flagsChanged processing ENABLED (modifier→key mapping found: \(src)→\(dst))")
                break
            }
        }
        if !needed {
            logger.info("flagsChanged processing DISABLED (no modifier→key mappings, Caps Lock safe)")
        }
        let changed = (needsFlagsChangedProcessing != needed)
        needsFlagsChangedProcessing = needed
        if changed {
            restartTapIfNeeded()
        }
    }

    /// flagsChanged 포함 여부가 바뀌면 EventTap을 재생성합니다.
    /// HID 매핑은 보존 — EventTap 만 재생성하므로 RightCmd→F16 같은 트리거 매핑이 풀리지 않음.
    /// 재시작 윈도우(수십 ms) 동안 한영전환 침묵 가능성 차단.
    private func restartTapIfNeeded() {
        guard isRunning else { return }
        guard self.tapIncludesFlagsChanged != self.needsFlagsChangedProcessing else { return }
        logger.info("Restarting event tap (flagsChanged mask changed: \(self.tapIncludesFlagsChanged) → \(self.needsFlagsChangedProcessing))")
        stop(clearHIDMappings: false)
        start()
    }
    
    // MARK: - Engine Control
    
    @discardableResult
    func start() -> Bool {
        guard !isRunning else { return true }
        
        logger.info("Attempting to start engine...")
        
        let eventMask: CGEventMask = {
            var mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) |
                (1 << CGEventType.keyUp.rawValue) | (1 << CGEventType.scrollWheel.rawValue) |
                (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.rightMouseDown.rawValue) |
                (1 << CGEventType.otherMouseDown.rawValue)
            if needsFlagsChangedProcessing {
                mask |= (1 << CGEventType.flagsChanged.rawValue)
            }
            return mask
        }()

        let callback: CGEventTapCallBack = { proxy, type, event, refcon in
            KeyInterceptor.handleEvent(proxy: proxy, type: type, event: event, refcon: refcon)
        }

        let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: callback,
            userInfo: nil
        ) ?? CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: callback,
            userInfo: nil
        )

        guard let tap else {
            logger.error("Failed to create HID and session event taps. Check Accessibility permissions.")
            return false
        }

        eventTap = tap
        tapIncludesFlagsChanged = needsFlagsChangedProcessing

        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), runLoopSource, .commonModes)

        CGEvent.tapEnable(tap: tap, enable: true)
        
        isRunning = true
        diagnosticObservation = InputDiagnostics.Observation()
        logger.info("Engine started successfully (CGEventTap).")
        DispatchQueue.main.async {
            LogService.shared.info(
                "Engine started (CGEventTap trigger suppression active)",
                category: "Engine"
            )
        }
        startReactivationTimer()
        
        return true
    }
    
    /// EventTap 정지. 기본 동작은 HID 매핑도 함께 해제하지만,
    /// 내부 restart (`restartTapIfNeeded`) 처럼 매핑 보존이 필요한 경우 `clearHIDMappings: false`.
    func stop(clearHIDMappings: Bool = true) {
        guard isRunning else { return }

        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .commonModes)
        }

        reactivationTimer?.invalidate()
        reactivationTimer = nil

        eventTap = nil
        runLoopSource = nil
        isRunning = false
        triggerDownPassesThrough = nil
        heldF17Route = nil
        cancelPendingBufferedReplay(dropBufferedEvents: true)
        for owner in delayedKeys.values {
            if let release = owner.release { postToOrigin(release, owner.focus) }
        }
        delayedKeys.removeAll()

        if clearHIDMappings {
            // HID 매핑 해제 (동기 — 완료 보장)
            HIDRemapper.shared.clearMappingsSync()
            logger.info("Engine stopped (HID mappings cleared).")
        } else {
            logger.info("Engine stopped (HID mappings preserved for restart).")
        }
    }

    private static var secureInputEnabled: Bool {
        #if WINMACKEY_LOCAL_GUI_REPLAY_TEST
        return Probe.secureInputEnabled
        #else
        return IsSecureEventInputEnabled()
        #endif
    }

    func cancelForSecureInput() {
        triggerDownPassesThrough = nil
        heldF17Route = nil
        onLocalSwitchBufferTimeout?()
        cancelPendingBufferedReplay(dropBufferedEvents: true)
    }

    func finishBufferedReplayForRouteChange() {
        guard bufferedReplayWindow != .none else { return }
        cancelPendingBufferedReplay(dropBufferedEvents: true)
    }

    func beginInputSourceCommitWindow() {
        assert(Thread.isMainThread, "beginInputSourceCommitWindow must run on main thread (buffered replay contract)")
        guard !isVdiAppFocused, !usesNativeLocalInputSourceKey ||
              (nativeTriggerHasControlSpace && Self.verifiesNativeTrigger(in: cachedBundleId)) else { return }
        // P10 fix (v1.6.1): 터미널은 toggleDirectly() 가 직접 TIS 토글하므로 commit window 불필요.
        // 220ms 동안 ESC/Backspace/paste 가 buffer 됐다가 replay 되면 SSH escape sequence 와 충돌해 화면 깨짐.
        // (참고: 정상 분기는 WinMacKeyApp.onInputSourceToggle 에서 isTerminalMode 일 때 handleTerminalTrigger 로 보내지만,
        //  focus race 시 풀리는 사례가 있어 KeyInterceptor 측에서도 방어 — double-defense.)
        guard !isTerminalAppFocused else { return }
        // v1.7.0: adaptive timeout — IME-sensitive 앱(Word/Pages 등)이면 180ms, 그 외 100ms.
        startBufferedReplayWindow(.inputSourceCommit, timeout: currentInputSourceCommitTimeout, timeoutReason: "timeout")
    }

    func beginVdiRelayCooldownWindow() {
        assert(Thread.isMainThread, "beginVdiRelayCooldownWindow must run on main thread (buffered replay contract)")
        guard isVdiAppFocused else { return }
        startBufferedReplayWindow(.vdiRelayCooldown, timeout: vdiRelayCooldownTimeout, timeoutReason: "vdi-relay-settle")
    }

    func beginTerminalInputSourceSettleWindow() {
        assert(Thread.isMainThread, "beginTerminalInputSourceSettleWindow must run on main thread (buffered replay contract)")
        guard isTerminalAppFocused, !isVdiAppFocused, !usesNativeLocalInputSourceKey else { return }
        startBufferedReplayWindow(
            .terminalInputSourceSettle,
            timeout: terminalInputSourceSettleTimeout,
            timeoutReason: "terminal-input-source-settle"
        )
    }

    func cancelTerminalInputSourceSettleWindow() {
        assert(Thread.isMainThread, "cancelTerminalInputSourceSettleWindow must run on main thread (buffered replay contract)")
        guard bufferedReplayWindow == .terminalInputSourceSettle else { return }
        cancelPendingBufferedReplay(dropBufferedEvents: true)
    }

    func completeInputSourceCommitWindow() {
        assert(Thread.isMainThread, "completeInputSourceCommitWindow must run on main thread (buffered replay contract)")
        guard bufferedReplayWindow == .inputSourceCommit else { return }

        let now = DispatchTime.now().uptimeNanoseconds
        let elapsed = now - bufferedReplayStartedAt
        if elapsed >= Self.inputSourceCommitMinimumHoldNanos {
            flushBufferedKeyEvents(reason: "input-source-changed")
            return
        }

        let remainingNanos = Self.inputSourceCommitMinimumHoldNanos - elapsed
        scheduleBufferedReplayFlush(
            after: TimeInterval(remainingNanos) / 1_000_000_000,
            reason: "input-source-min-hold"
        )
    }

    #if !WINMACKEY_LOCAL_GUI_REPLAY_TEST
    private func observeChromeFocus(in application: NSRunningApplication) {
        guard application.bundleIdentifier == "com.google.Chrome" else { return }
        let pid = application.processIdentifier
        var candidate: AXObserver?
        let status = AXObserverCreate(pid, { observer, element, _, context in
            guard let context else { return }
            let engine = Unmanaged<KeyInterceptor>.fromOpaque(context).takeUnretainedValue()
            guard engine.chromeFocusObserver === observer, let focus = engine.localReplayFocus,
                  focus.isForegroundOwner, focus.notifiedOfDifferentEditor(element) else { return }
            engine.cancelForChromeEditorChange()
        }, &candidate)
        guard status == .success, let observer = candidate else { return }
        let applicationElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(applicationElement, 0.008)
        guard AXObserverAddNotification(observer, applicationElement, kAXFocusedUIElementChangedNotification as CFString,
                                        Unmanaged.passUnretained(self).toOpaque()) == .success else { return }
        chromeFocusObserver = observer
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }
    #endif

    func cancelForChromeEditorChange() {
        guard bufferedReplayWindow == .inputSourceCommit,
              localReplayFocus?.replayVerificationClient == "Chrome" else { return }
        abandonLocalField()
    }

    func bindLocalInputBuffer(to application: NSRunningApplication?) -> Bool {
        guard bufferedReplayWindow == .inputSourceCommit,
              let application else { return false }
        let now = DispatchTime.now().uptimeNanoseconds
        let click = lastAppStoreClick.flatMap {
            $0.isCurrent && now >= $0.timestamp && now - $0.timestamp < 120_000_000 ? $0 : nil
        }
        preparedAppStoreSearch = nil
        replayFieldDeadline = nil
        let focus = LocalReplayFocus(application, click: click)
        localReplayFocus = focus
        #if !WINMACKEY_LOCAL_GUI_REPLAY_TEST
        observeChromeFocus(in: application)
        #endif
        checkLocalFieldAfterClick = false
        let wait = focus.resolved ? 0 : localFocusWaitNanos
        initialFocusRead = focus.resolved ? nil : InitialFocusRead(focus: focus, budget: wait)
        if !focus.resolved {
            logger.info("Local switch waiting for first field: anchoredClick=\(focus.requiresClickFocus) budgetMs=\(wait / 1_000_000)")
        }
        scheduleBufferedReplayFlush(after: 0.165 + Double(wait) / 1_000_000_000, reason: "local-switch-timeout")
        return true
    }

    func localBufferIsStillFocused() -> Bool? {
        guard let focus = localReplayFocus,
              focus.requiresClickFocus ? focus.isForegroundOwner : focus.application.isActive else { return false }
        if !focus.resolved {
            guard focus.sameClickEpoch else { return false }
            guard let lookup = initialFocusRead, lookup.finished else { return nil }
            guard let resolved = lookup.resolved(within: .nanoseconds(0)) else { return false }
            if resolved.requiresClickFocus {
                logger.info("App Store clicked search became focused; starting shortcut and replay budgets")
                scheduleBufferedReplayFlush(after: 0.165, reason: "local-switch-timeout")
            }
            localReplayFocus = resolved
            initialFocusRead = nil
            return true
        }
        // While the keyboard is held, no buffered navigation key has reached
        // the app. A pointer action may already have moved the insertion point.
        if focus.requiresClickFocus {
            guard focus.sameClickEpoch else { return false }
            return focus.matches()
        }
        if focus.sameClickEpoch { return true }
        return focus.matches(requireIdentifiedField: true)
    }

    func prepareLocalSourceRecovery(searchIn bundle: String? = nil, reserveVerificationWindow: Bool = true, before cutoff: UInt64? = nil) -> Bool? {
        let start = DispatchTime.now().uptimeNanoseconds
        let store = bundle == "com.apple.AppStore"
        func remainingAXTime(_ maximum: Float) -> Float? {
            guard store, let cutoff else { return maximum }
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < cutoff else { return nil }
            return min(maximum, Float(cutoff - now) / 1_000_000_000)
        }
        func reject(_ reason: String, unavailable: Bool = false) -> Bool? {
            if bundle == "com.apple.AppStore" {
                let elapsed = (DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                logger.info("App Store recovery field gate: reason=\(reason, privacy: .public) axMs=\(elapsed)")
            }
            return unavailable ? nil : false
        }
        guard bufferedReplayWindow == .inputSourceCommit, let focus = localReplayFocus, focus.resolved else { return reject("origin") }
        guard focus.isForegroundOwner else { return reject("foreground") }
        guard focus.sameClickEpoch else { return reject("click") }
        if let bundle {
            // An intervening navigation or source shortcut can own the next
            // input. Do not apply an older request in either native search.
            guard !hasRecoveryIntervention(includingTrigger: false) else { return reject("intervention") }
            let prepared = store && preparedAppStoreSearch.map {
                $0.window == bufferedReplayStartedAt && focus.ownsSameField(as: $0.focus)
            } == true
            if !prepared {
                if store {
                    guard let time = remainingAXTime(reserveVerificationWindow ? 0.012 : 0.008) else { return reject("ax-budget") }
                    let same = focus.matches(timeout: time, requireIdentifiedField: true)
                    guard same == true else {
                        return reject(same == nil ? "before-role-unavailable" : "before-role-different", unavailable: same == nil)
                    }
                }
                guard let time = remainingAXTime(0.008) else { return reject("ax-budget") }
                if let reason = focus.searchFieldRejection(in: bundle, timeout: time) {
                    return reject(reason, unavailable: reason == "role-unavailable" || reason == "subrole-unavailable")
                }
            }
            if store && !reserveVerificationWindow {
                // Identity and search role belong to this exact buffer. A fresh
                // read of the same element is still required at the write.
                preparedAppStoreSearch = (bufferedReplayStartedAt, focus)
                return true
            }
        }
        guard let time = remainingAXTime(store ? 0.012 : 0.008) else { return reject("ax-budget") }
        let same = focus.matches(timeout: time, requireIdentifiedField: store)
        guard same == true else { return reject(same == nil ? "final-field-unavailable" : "final-field-different", unavailable: same == nil) }
        guard focus.isForegroundOwner else { return reject("final-foreground") }
        guard focus.sameClickEpoch else { return reject("final-click") }
        if reserveVerificationWindow {
            scheduleBufferedReplayFlush(after: 0.070, reason: "local-switch-timeout")
        }
        return true
    }

    func firstStoreSearchLeadIn() -> UInt64 {
        guard let focus = localReplayFocus, focus.verifiedStoreSearch, focus.isForegroundOwner, focus.sameClickEpoch,
              previousAppStoreSearch.map({ focus.ownsSameField(as: $0) }) != true else { return 0 }
        previousAppStoreSearch = focus
        let delay: UInt64 = 120_000_000
        scheduleBufferedReplayFlush(after: 0.165 + Double(delay) / 1_000_000_000, reason: "local-switch-timeout")
        return delay
    }

    private func hasRecoveryIntervention(includingTrigger: Bool) -> Bool {
        bufferedKeyEvents.contains { event in
            guard event.type == .keyDown else { return false }
            let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
            return (includingTrigger && code == triggerKeyCode) ||
                !event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskSecondaryFn]).isEmpty ||
                [kVK_Tab, kVK_Return, kVK_ANSI_KeypadEnter, kVK_Escape].contains(code)
        }
    }

    var hasQueuedStoreReturn: Bool {
        guard let focus = localReplayFocus, focus.verifiedStoreSearch, focus.isForegroundOwner, focus.sameClickEpoch,
              !hasRecoveryIntervention(includingTrigger: false) else { return false }
        var hasText = false
        var hasReturn = false
        for event in bufferedKeyEvents where event.type == .keyDown {
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            if code == triggerKeyCode {
                guard hasText, !hasReturn else { return false }
                hasReturn = true
            } else if !hasReturn, code != kVK_Delete, code != kVK_Space,
                      isTerminalSettleBufferEligible(event, mappedKeyCode: code) {
                hasText = true
            }
        }
        return hasReturn
    }

    private func canContinueStoreRecovery(queuedReturn: Bool) -> Bool {
        queuedReturn ? hasQueuedStoreReturn : !hasRecoveryIntervention(includingTrigger: true)
    }

    func reserveStoreReturnWindow(until deadline: UInt64) -> Bool {
        let now = DispatchTime.now().uptimeNanoseconds
        guard hasQueuedStoreReturn, now < deadline, deadline - now <= 150_000_000 else { return false }
        scheduleBufferedReplayFlush(after: Double(deadline - now) / 1_000_000_000 + 0.015, reason: "local-switch-timeout")
        return true
    }

    func verifyBusyAppStoreSearch(before cutoff: UInt64, queuedReturn: Bool, ready: @escaping (Bool) -> Void) -> Bool {
        let start = DispatchTime.now().uptimeNanoseconds
        guard start < cutoff, bufferedReplayWindow == .inputSourceCommit,
              let focus = localReplayFocus, focus.resolved, focus.isForegroundOwner, focus.sameClickEpoch,
              canContinueStoreRecovery(queuedReturn: queuedReturn) else { return false }
        let window = bufferedReplayStartedAt
        scheduleBufferedReplayFlush(after: Double(cutoff - start) / 1_000_000_000 + 0.010, reason: "local-switch-timeout")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let proven = Self.verifyOriginalSearch(focus, before: cutoff)
            let readAt = DispatchTime.now().uptimeNanoseconds
            DispatchQueue.main.async {
                guard let self, self.bufferedReplayWindow == .inputSourceCommit, self.bufferedReplayStartedAt == window,
                      let current = self.localReplayFocus, current.ownsSameField(as: focus) else { ready(false); return }
                let now = DispatchTime.now().uptimeNanoseconds
                // The same PID can move keyboard focus programmatically after
                // the worker replies. Re-read the actual element immediately
                // before committing, without waiting out another slow AX call.
                let canCheck = proven && now < cutoff && now - readAt < 8_000_000 &&
                    focus.isForegroundOwner && focus.sameClickEpoch && self.canContinueStoreRecovery(queuedReturn: queuedReturn)
                let same = canCheck && focus.matches(timeout: min(0.002, Float(cutoff - now) / 1_000_000_000),
                                                      requireIdentifiedField: true) == true &&
                    DispatchTime.now().uptimeNanoseconds < cutoff && focus.isForegroundOwner && focus.sameClickEpoch &&
                    self.canContinueStoreRecovery(queuedReturn: queuedReturn)
                if same { self.scheduleBufferedReplayFlush(after: 0.070, reason: "local-switch-timeout") }
                self.logger.info("App Store recovery after an unavailable field read: verified=\(same) waitMs=\((now - start) / 1_000_000)")
                ready(same)
            }
        }
        return true
    }

    private static func verifyOriginalSearch(_ focus: LocalReplayFocus, before cutoff: UInt64) -> Bool {
        func remaining() -> Float? {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < cutoff else { return nil }
            return min(0.040, Float(cutoff - now) / 1_000_000_000)
        }
        // Read metadata from the original AX object. Only a fresh, positive
        // equality with the current focused element completes this verification.
        var isSearch = false
        while focus.isForegroundOwner && focus.sameClickEpoch, let time = remaining() {
            if !isSearch {
                if let reason = focus.searchFieldRejection(in: "com.apple.AppStore", timeout: time) {
                    if reason != "role-unavailable" && reason != "subrole-unavailable" { return false }
                } else { isSearch = true }
            }
            if isSearch, let time = remaining(),
               let same = focus.matches(timeout: time, requireIdentifiedField: true) { return same }
            Thread.sleep(forTimeInterval: 0.003)
        }
        return false
    }

    func cancelLocalInputBufferIfAppChanged() {
        guard let focus = localReplayFocus else { return }
        if focus.requiresClickFocus && (!focus.isForegroundOwner || !focus.sameClickEpoch) {
            onLocalSwitchBufferTimeout?()
            flushBufferedKeyEvents(reason: "local-click-owner-changed", verifiedFocus: false)
        } else if !focus.application.isActive {
            flushBufferedKeyEvents(reason: "local-focus-changed")
        }
    }

    // Only sample physical downs during a scoped switch. A click or another
    // F16 always starts a new sample, even in the same process.
    private func checkIncomingField(trigger: Bool, newDown: Bool) {
        guard let focus = localReplayFocus else { return }
        guard trigger || newDown || checkLocalFieldAfterClick else { return }
        let boundary = trigger || checkLocalFieldAfterClick
        checkLocalFieldAfterClick = false
        guard focus.isForegroundOwner && (focus.resolved || focus.sameClickEpoch) else { abandonLocalField(); return }
        guard focus.resolved else { return }
        // The anchored search has its own asynchronous 750ms validation. Its
        // click token detects a departure without polling AX on every letter.
        if focus.requiresClickFocus && focus.sameClickEpoch && !trigger { return }
        // Ordinary downs get a short read only while a switch owns this
        // buffer. A busy result keeps this particular key with its original
        // editor. The next independent down has its own ownership check.
        if focus.matches(timeout: boundary ? 0.008 : 0.004, requireIdentifiedField: true) == false {
            abandonLocalField()
        }
    }

    private func abandonLocalField() {
        onLocalSwitchBufferTimeout?() // balance any Control/Space edges first
        cancelPendingBufferedReplay(dropBufferedEvents: true)
        logger.info("Local input resumed after its field changed or became unavailable")
    }

    func endUnconfirmedInputSourceCommitWindow() {
        guard bufferedReplayWindow == .inputSourceCommit else { return }
        flushBufferedKeyEvents(reason: "local-switch-unconfirmed")
    }

    func failInputSourceCommitWindow() {
        assert(Thread.isMainThread, "failInputSourceCommitWindow must run on main thread (buffered replay contract)")
        guard bufferedReplayWindow == .inputSourceCommit else { return }
        scheduleBufferedReplayFlush(after: 0.100, reason: "verification-failed-grace")
    }
    
    // MARK: - EventTap Reactivation
    
    /// macOS는 CGEventTap 콜백이 ~3초 이상 응답하지 않으면 자동으로 비활성화합니다.
    /// 5초 간격으로 모니터링하여 자동 재활성화합니다.
    private func startReactivationTimer() {
        reactivationTimer?.invalidate()
        reactivationTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            guard let self = self, let tap = self.eventTap else { return }
            if !CGEvent.tapIsEnabled(tap: tap) {
                CGEvent.tapEnable(tap: tap, enable: true)
                self.logger.warning("EventTap was disabled, re-enabled by timer.")
            }
        }
    }
    
    /// C-style CGEventTap 콜백.
    /// 탭/합성-이벤트 admin만 처리하고, 실제 로직은 interceptor 인스턴스 메서드에 위임한다.
    #if WINMACKEY_LOCAL_GUI_REPLAY_TEST
    func feed(_ event: CGEvent) {
        if let result = Self.handleEvent(proxy: OpaquePointer(bitPattern: 1)!, type: event.type, event: event, refcon: nil) {
            Probe.record(result.takeUnretainedValue(), via: "pass")
        }
    }
    #endif
    private static func handleEvent(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent,
        refcon: UnsafeMutableRawPointer?
    ) -> Unmanaged<CGEvent>? {
        let startTime = DispatchTime.now()

        // 탭 재활성화 (콜백 내 즉시 처리)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = shared?.eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
                shared?.logger.warning("Tap re-enabled in callback.")
            }
            return Unmanaged.passUnretained(event)
        }

        // 합성 이벤트(자신이 주입한 이벤트)는 재처리 없이 통과
        if event.getIntegerValueField(.eventSourceUserData) == syntheticEventMarker {
            return Unmanaged.passUnretained(event)
        }

        guard let interceptor = shared else {
            return Unmanaged.passUnretained(event)
        }

        if type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown {
            var pid: pid_t?
            if type == .leftMouseDown {
                let target = event.getIntegerValueField(.eventTargetUnixProcessID)
                let app = target > 0 && target <= Int64(Int32.max)
                    ? NSRunningApplication(processIdentifier: pid_t(target)) : NSWorkspace.shared.frontmostApplication
                if app?.bundleIdentifier == "com.apple.AppStore" { pid = app?.processIdentifier }
            }
            interceptor.recordPointerDown(type, at: event.location, appStorePID: pid, timestamp: event.timestamp)
            return Unmanaged.passUnretained(event)
        }

        if type == .scrollWheel {
            ScrollDirection.apply(to: event)
            return Unmanaged.passUnretained(event)
        }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        if !interceptor.isVdiAppFocused &&
            (keyCode == interceptor.triggerKeyCode || interceptor.bufferedReplayWindow != .none || !interceptor.delayedKeys.isEmpty) &&
            Self.secureInputEnabled {
            interceptor.cancelForSecureInput()
            if type == .keyUp, let owner = interceptor.delayedKeys.removeValue(forKey: keyCode) {
                if let release = owner.release { interceptor.postToOrigin(release, owner.focus) }
                return nil
            }
            if type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) == 0,
               let owner = interceptor.delayedKeys.removeValue(forKey: keyCode), let release = owner.release {
                interceptor.postToOrigin(release, owner.focus)
            }
            return Unmanaged.passUnretained(event)
        }
        return interceptor.handleKeyboardEvent(type: type, event: event, startTime: startTime)
    }

    func handleKeyboardEvent(type: CGEventType, event: CGEvent, startTime: DispatchTime = .now()) -> Unmanaged<CGEvent>? {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        var destination = keyMappings[keyCode]
        if keyCode == Int64(kVK_F17), type == .keyDown || type == .keyUp {
            if !isVdiAppFocused, nativeTriggerSecureInputEnabled() {
                cancelForSecureInput()
                return Unmanaged.passUnretained(event)
            }
            let newPress = type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) == 0
            let fallback: F17Route = usesNativeLocalInputSourceKey ? .system : .mapped(destination)
            if newPress {
                if usesNativeLocalInputSourceKey, nativeTriggerHasControlSpace, !isTerminalAppFocused,
                   nativeTriggerIsUnmodified(event),
                   Self.verifiesNativeTrigger(in: cachedBundleId), cachedBundleId == nativeTriggerFrontmostBundleID() {
                    heldF17Route = .verifiedLocal
                } else {
                    heldF17Route = fallback
                }
            }
            let route = heldF17Route ?? fallback
            if type == .keyUp { heldF17Route = nil }
            switch route {
            case .system: return Unmanaged.passUnretained(event)
            case .verifiedLocal:
                if newPress {
                    logger.info("F17 routed to verified local input-source switch")
                    enqueueOrHandleLocalTrigger(event)
                }
                return nil
            case .mapped(let originalDestination): destination = originalDestination
            }
        }
        diagnosticObservation.record(
            isKeyboardEvent: type == .keyDown || type == .keyUp || type == .flagsChanged,
            isOwnSyntheticEvent: false, // The synthetic marker guard above already excluded our events.
            isTriggerPress: !usesNativeLocalInputSourceKey && keyCode == triggerKeyCode && type == .keyDown,
            isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
            uptime: startTime.uptimeNanoseconds
        )

        // 트리거 키(F16)는 매핑/버퍼링과 무관한 별도 경로
        if keyCode == triggerKeyCode && (type == .keyDown || type == .keyUp) {
            return handleTriggerKey(event: event, type: type, startTime: startTime, keyCode: keyCode)
        }

        return handleMappedKey(event: event, type: type, startTime: startTime, keyCode: keyCode, destination: destination)
    }

    // MARK: - Event Handling Pipeline (split from handleEvent)

    /// F16 트리거 키 처리.
    /// 두 가지 분기:
    ///   - VDI 모드: 패스스루 → Horizon 이 F16 → Right Alt 변환 (Windows VDI 처리)
    ///   - 그 외 (로컬 Mac · Mac 원격접속 · Terminal 등):
    ///     F16 suppress → AppState 의 onInputSourceToggle 콜백에서 로컬 macOS 의
    ///     입력소스 전환. Mac 원격 (Screen Sharing) 의 경우 character forwarding 모델이라
    ///     로컬 입력소스 토글만으로 원격 화면에 올바른 문자가 들어감.
    private func handleTriggerKey(
        event: CGEvent,
        type: CGEventType,
        startTime: DispatchTime,
        keyCode: Int64
    ) -> Unmanaged<CGEvent>? {
        let passThrough = usesNativeLocalInputSourceKey || isVdiAppFocused
        if type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
            // Secure Input can hide a release. A fresh down starts a new press.
            triggerDownPassesThrough = passThrough
            if !usesNativeLocalInputSourceKey {
                logger.info("⚡️ Trigger key (F16) detected (VDI=\(self.isVdiAppFocused), Remote=\(self.isRemoteMacAppFocused))")
                enqueueOrHandleLocalTrigger(event)
            }
        }
        let forward = triggerDownPassesThrough ?? passThrough
        if type == .keyUp { triggerDownPassesThrough = nil }
        logEvent(event, startTime: startTime, originalKey: keyCode, mappedKey: keyCode)
        return forward ? Unmanaged.passUnretained(event) : nil
    }

    private func enqueueOrHandleLocalTrigger(_ event: CGEvent) {
        checkIncomingField(trigger: true, newDown: true)
        if localReplayFocus != nil {
            // The local replay queue consumes this internal marker as a switch
            // after preceding text. Never enqueue a system-owned F17 to post.
            if event.getIntegerValueField(.keyboardEventKeycode) != triggerKeyCode {
                event.setIntegerValueField(.keyboardEventKeycode, value: triggerKeyCode)
                event.flags = []
            }
            bufferedKeyEvents.append(event)
        } else {
            onInputSourceToggle?()
        }
    }

    private func nativeTriggerIsUnmodified(_ event: CGEvent) -> Bool {
        let modifiers = event.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])
        return modifiers.isEmpty || (modifiers == .maskControl && localSwitchOwnsControl())
    }

    private func localSwitchOwnsControl() -> Bool {
        guard localReplayFocus != nil, localShortcutHoldsControl?() == true else { return false }
        #if WINMACKEY_LOCAL_GUI_REPLAY_TEST
        return !Probe.physicalControlHeld
        #else
        return !CGEventSource.keyState(.hidSystemState, key: CGKeyCode(kVK_Control)) &&
               !CGEventSource.keyState(.hidSystemState, key: CGKeyCode(kVK_RightControl))
        #endif
    }

    /// 일반 키 매핑 + 버퍼링 + 검증 콜백 디스패치.
    private func handleMappedKey(
        event: CGEvent,
        type: CGEventType,
        startTime: DispatchTime,
        keyCode: Int64,
        destination: Int64?
    ) -> Unmanaged<CGEvent>? {
        var mappedKeyCode = keyCode
        var finalEvent = event

        if let newKeyCode = destination {
            let (translated, newMapped) = translateMapping(
                event: event,
                type: type,
                sourceKey: keyCode,
                destKey: newKeyCode
            )
            if let translated {
                finalEvent = translated
            }
            mappedKeyCode = newMapped
        }

        logEvent(finalEvent, startTime: startTime, originalKey: keyCode, mappedKey: mappedKeyCode)

        if finalEvent.flags.contains(.maskControl), localSwitchOwnsControl() {
            finalEvent.flags.subtract([.maskControl, CGEventFlags(rawValue: 0x00000001)])
        }
        let newDown = finalEvent.type == .keyDown && finalEvent.getIntegerValueField(.keyboardEventAutorepeat) == 0
        let flags = finalEvent.flags
        let windowCommand = mappedKeyCode == kVK_ANSI_Grave &&
            flags.intersection([.maskCommand, .maskControl, .maskAlternate]) == .maskCommand
        let changesInputContext = newDown && localReplayFocus != nil && (
            mappedKeyCode == kVK_Tab ||
            (flags.contains(.maskCommand) && [kVK_ANSI_L, kVK_ANSI_F, kVK_ANSI_Grave, kVK_ANSI_W,
                                              kVK_ANSI_T, kVK_ANSI_N, kVK_ANSI_Q].contains(Int(mappedKeyCode))) ||
            (mappedKeyCode == kVK_Space && !flags.intersection([.maskControl, .maskCommand]).isEmpty)
        )
        if waitingForVerifiedReplayField && changesInputContext { abandonLocalField() }
        if localReplayFocus != nil, newDown, windowCommand || (localReplayEventCount != nil && changesInputContext) {
            // Finish verified old-field input before passing a physical window,
            // field or input-source shortcut through. Replaying that shortcut
            // later would bind new keystrokes to the field it is about to leave.
            onLocalSwitchBufferTimeout?()
            if let focus = localReplayFocus, focus.matches() == true,
               !bufferedKeyEvents.contains(where: { $0.getIntegerValueField(.keyboardEventKeycode) == triggerKeyCode }) {
                flushBufferedKeyEvents(reason: "window-command", verifiedFocus: true)
            } else {
                cancelPendingBufferedReplay(dropBufferedEvents: true)
            }
        } else {
            checkIncomingField(trigger: false, newDown: newDown)
        }
        cancelLocalInputBufferIfAppChanged()
        if finishDelayedKey(finalEvent, physicalCode: keyCode) { return nil }
        if shouldBufferMappedEvent(finalEvent, mappedKeyCode: mappedKeyCode),
           let focus = localReplayFocus, !focus.resolved, !focus.requiresClickFocus {
            // If the click already changed before this physical event arrived,
            // it belongs to the current target and can continue immediately.
            let sameClickOnArrival = focus.sameClickEpoch
            if sameClickOnArrival, let resolved = initialFocusRead?.resolved(within: .milliseconds(80)),
               resolved.application.isActive, focus.sameClickEpoch {
                localReplayFocus = resolved
                initialFocusRead = nil
            } else {
                let reason: String
                if !focus.application.isActive { reason = "foreground PID changed" }
                else if !focus.sameClickEpoch { reason = "pointer changed" }
                else { reason = "AX field unavailable at first key deadline" }
                logger.warning("Local switch cancelled before buffering first physical key: \(reason, privacy: .public)")
                onLocalSwitchBufferTimeout?()
                flushBufferedKeyEvents(reason: "local-focus-unavailable", verifiedFocus: false)
                if sameClickOnArrival, finalEvent.type == .keyDown || finalEvent.type == .keyUp {
                    // Returning this delayed event to the global queue can type
                    // it into a new foreground app, even when AppKit is still
                    // reporting the old one. Address its origin explicitly.
                    let deliver = finalEvent.type == .keyUp || (focus.isForegroundOwner && focus.sameClickEpoch)
                    if finalEvent.type == .keyDown {
                        let release = deliver ? finalEvent.copy() : nil
                        release?.type = .keyUp
                        release?.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
                        delayedKeys[keyCode] = DelayedKey(focus: focus, release: release)
                    }
                    if deliver { postToOrigin(finalEvent, focus) }
                    return nil
                }
            }
        }
        let settlingTerminal = bufferedReplayWindow == .terminalInputSourceSettle
        let terminalTypingEvent = settlingTerminal && isTerminalAppFocused &&
            isTerminalSettleBufferEligible(finalEvent, mappedKeyCode: mappedKeyCode)
        let alreadyDeliveredTerminalKey = terminalTypingEvent && !newDown && !terminalBufferedDowns.contains(keyCode)
        if !alreadyDeliveredTerminalKey && shouldBufferMappedEvent(finalEvent, mappedKeyCode: mappedKeyCode) {
            if terminalTypingEvent {
                if newDown {
                    terminalBufferedDowns.insert(keyCode)
                } else if finalEvent.type == .keyUp {
                    terminalBufferedDowns.remove(keyCode)
                }
            }
            if localReplayFocus != nil, finalEvent.type == .keyDown || finalEvent.type == .keyUp {
                bufferedPhysicalKeyCodes[ObjectIdentifier(finalEvent)] = keyCode
            }
            bufferKeyEvent(finalEvent)
            return nil
        }

        // A key pressed before this window is already held by the app. Let its
        // repeats and release reach the app even if the window is cancelled.
        if settlingTerminal && !alreadyDeliveredTerminalKey {
            flushBufferedKeyEvents(reason: "terminal-settle-bypass")
        }

        noteTypingDelivery(finalEvent, mappedKeyCode: mappedKeyCode)
        if finalEvent !== event {
            return Unmanaged.passRetained(finalEvent)
        }
        return Unmanaged.passUnretained(finalEvent)
    }

    /// HID가 처리할 수 없는 매핑만 CGEventTap 레벨에서 변환.
    /// - Returns: (재구성된 이벤트 or nil, 매핑된 키코드).
    ///   nil이면 원본 이벤트를 그대로 사용해야 한다.
    private func translateMapping(
        event: CGEvent,
        type: CGEventType,
        sourceKey: Int64,
        destKey: Int64
    ) -> (event: CGEvent?, mappedKeyCode: Int64) {
        let isSourceModifier = modifierKeyToFlag[sourceKey] != nil
        let isDestModifier = modifierKeyToFlag[destKey] != nil

        // HID가 이미 처리한 modifier→modifier 매핑은 스킵 (이중 변환 방지)
        let hidCanHandle = isSourceModifier && isDestModifier
            && HIDRemapper.keycodeToHIDUsage[sourceKey] != nil
            && HIDRemapper.keycodeToHIDUsage[destKey] != nil

        guard !hidCanHandle else {
            return (nil, sourceKey)
        }

        if type == .flagsChanged {
            // Modifier → General Key: 새 keyDown/keyUp 이벤트로 변환
            if isSourceModifier && !isDestModifier,
               let srcFlag = modifierKeyToFlag[sourceKey],
               let newEvent = CGEvent(
                    keyboardEventSource: CGEventSource(event: event),
                    virtualKey: CGKeyCode(destKey),
                    keyDown: event.flags.contains(srcFlag)
               )
            {
                var newFlags = event.flags
                newFlags.remove(srcFlag)
                newEvent.flags = newFlags
                return (newEvent, destKey)
            }
            // modifier→modifier는 HID가 처리, 여기서는 패스
            return (nil, sourceKey)
        }

        // keyDown / keyUp: 원본 이벤트의 키코드 in-place 교체
        event.setIntegerValueField(.keyboardEventKeycode, value: destKey)
        return (nil, destKey)
    }

    private func bufferKeyEvent(_ event: CGEvent) {
        assert(Thread.isMainThread, "bufferKeyEvent must run on main thread (buffered replay contract)")
        bufferedKeyEvents.append(event)
        // The deadline limits this queue. Flushing an eight-event typing burst
        // before our synthetic Control is released would expose shortcuts.
        if localReplayFocus != nil { return }
        let limit = bufferedReplayWindow == .terminalInputSourceSettle
            ? maxTerminalSettleBufferedEventCount : maxBufferedEventCount
        if bufferedKeyEvents.count >= limit {
            flushBufferedKeyEvents(reason: "buffer-limit")
        }
    }

    private func shouldBufferMappedEvent(_ event: CGEvent, mappedKeyCode: Int64) -> Bool {
        switch bufferedReplayWindow {
        case .none:
            return false
        case .inputSourceCommit, .vdiRelayCooldown:
            return !isTerminalAppFocused
        case .terminalInputSourceSettle:
            return isTerminalAppFocused && isTerminalSettleBufferEligible(event, mappedKeyCode: mappedKeyCode)
        }
    }

    private func noteTypingDelivery(_ event: CGEvent, mappedKeyCode: Int64) {
        if isTerminalSettleBufferEligible(event, mappedKeyCode: mappedKeyCode) {
            localSwitchNotBefore = DispatchTime.now().uptimeNanoseconds + 25_000_000
        }
    }

    private func isTerminalSettleBufferEligible(_ event: CGEvent, mappedKeyCode: Int64) -> Bool {
        guard event.type == .keyDown || event.type == .keyUp else { return false }

        let disallowedFlags: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskSecondaryFn]
        guard event.flags.intersection(disallowedFlags).isEmpty else { return false }

        let code = Int(mappedKeyCode)
        if code == Int(kVK_Return) || code == Int(kVK_Tab) || code == Int(kVK_Escape) {
            return false
        }

        return (0...Int(kVK_ANSI_Grave)).contains(code) || code == Int(kVK_Delete)
    }

    private func startBufferedReplayWindow(
        _ window: BufferedReplayWindow,
        timeout: TimeInterval,
        timeoutReason: String
    ) {
        assert(Thread.isMainThread, "startBufferedReplayWindow must run on main thread (buffered replay contract)")
        if bufferedReplayWindow != .none {
            flushBufferedKeyEvents(reason: "superseded")
        }
        cancelPendingBufferedReplay(dropBufferedEvents: true)
        bufferedReplayWindow = window
        bufferedReplayStartedAt = DispatchTime.now().uptimeNanoseconds
        scheduleBufferedReplayFlush(after: timeout, reason: timeoutReason)
    }

    private func scheduleBufferedReplayFlush(after timeout: TimeInterval, reason: String) {
        assert(Thread.isMainThread, "scheduleBufferedReplayFlush must run on main thread (buffered replay contract)")
        bufferedFlushWorkItem?.cancel()

        let workItem = DispatchWorkItem { [weak self] in
            self?.flushBufferedKeyEvents(reason: reason)
        }
        bufferedFlushWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: workItem)
    }

    private func flushBufferedKeyEvents(reason: String, verifiedFocus: Bool? = nil) {
        assert(Thread.isMainThread, "flushBufferedKeyEvents must run on main thread (buffered replay contract)")
        let finishImmediately = reason == "window-command" || reason == "superseded"
        if bufferedReplayWindow != .vdiRelayCooldown && Self.secureInputEnabled {
            cancelForSecureInput()
            return
        }
        if let focus = localReplayFocus, !focus.isForegroundOwner || verifiedFocus == false {
            cancelPendingBufferedReplay(dropBufferedEvents: true)
            return
        }
        // A second input-source notification must not run ahead of the next
        // scheduled edge. A completed AX worker resumes this same queue below.
        if localReplayEventCount != nil && verifiedFocus == nil && !finishImmediately { return }
        bufferedFlushWorkItem?.cancel()
        bufferedFlushWorkItem = nil
        if reason == "local-switch-timeout", localReplayFocus != nil, verifiedFocus == nil {
            logger.warning("Local switch input buffer reached its watchdog deadline")
            onLocalSwitchBufferTimeout?()
        }

        if let focus = localReplayFocus, !bufferedKeyEvents.isEmpty {
            if pendingFocusRead && verifiedFocus == nil {
                if finishImmediately { cancelPendingBufferedReplay(dropBufferedEvents: true) }
                return
            }
            if verifiedFocus == nil {
                let start = DispatchTime.now().uptimeNanoseconds
                let firstMatch: Bool?
                if let client = focus.replayVerificationClient {
                    let check = focus.replayFieldCheck(timeout: 0.008)
                    firstMatch = check.match
                    if firstMatch != true {
                        logger.info("\(client, privacy: .public) buffered field at first replay: result=\(check.rawValue, privacy: .public)")
                    }
                } else {
                    firstMatch = focus.matches()
                }
                guard let firstMatch else {
                    if finishImmediately { cancelPendingBufferedReplay(dropBufferedEvents: true) }
                    else { awaitReplayField(focus, reason: reason, started: start) }
                    return
                }
                guard firstMatch else {
                    cancelPendingBufferedReplay(dropBufferedEvents: true)
                    return
                }
            }
            pendingFocusRead = false
            initialFocusRead = nil
            if localReplayEventCount == nil { localReplayEventCount = 0 }
            deliverLocalBufferedEvents(to: focus, reason: reason, recheckFirst: verifiedFocus != nil,
                                       finishImmediately: finishImmediately)
            return
        }

        // Terminal, remote Mac and VDI retain their original replay pacing.
        let window = bufferedReplayWindow
        let events = bufferedKeyEvents
        cancelPendingBufferedReplay()
        for (i, event) in events.enumerated() {
            if window != .vdiRelayCooldown && Self.secureInputEnabled { cancelForSecureInput(); return }
            postBufferedEvent(event, window: window)
            if i + 1 < events.count { usleep(5_000) }
        }
        if !events.isEmpty {
            logger.info("Replayed \(events.count) buffered key events (\(window.rawValue), \(reason))")
        }
    }

    private func deliverLocalBufferedEvents(to focus: LocalReplayFocus, reason: String,
                                           recheckFirst: Bool, finishImmediately: Bool) {
        var recheck = recheckFirst
        while let event = bufferedKeyEvents.first {
            guard !Self.secureInputEnabled else { cancelForSecureInput(); return }
            guard focus.isForegroundOwner, !focus.requiresClickFocus || focus.sameClickEpoch else {
                cancelPendingBufferedReplay(dropBufferedEvents: true)
                return
            }
            // Never carry a positive background AX reply across the main queue
            // boundary without checking the original field immediately before a down.
            if checkAfterNavigation || (event.type == .keyDown && recheck) {
                guard let same = focus.matches(timeout: 0.004, requireIdentifiedField: true) else {
                    if finishImmediately { cancelPendingBufferedReplay(dropBufferedEvents: true) }
                    else { awaitReplayField(focus, reason: reason, started: DispatchTime.now().uptimeNanoseconds) }
                    return
                }
                guard same else { cancelPendingBufferedReplay(dropBufferedEvents: true); return }
            }
            guard !Self.secureInputEnabled else { cancelForSecureInput(); return }
            guard focus.isForegroundOwner else { cancelPendingBufferedReplay(dropBufferedEvents: true); return }
            replayFieldDeadline = nil
            bufferedKeyEvents.removeFirst()
            // A continuously replenished slice would otherwise retain the
            // already delivered CGEvents behind its advancing start index.
            if bufferedKeyEvents.startIndex >= 128 && bufferedKeyEvents.startIndex >= bufferedKeyEvents.count {
                bufferedKeyEvents = Array(bufferedKeyEvents)[...]
            }
            let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
            if event.type == .keyDown && code == triggerKeyCode {
                let following = bufferedKeyEvents
                let held = replayedDowns
                cancelPendingBufferedReplay()
                onInputSourceToggle?()
                if bufferedReplayWindow == .inputSourceCommit,
                   localReplayFocus.map({ !$0.resolved || focus.ownsSameField(as: $0) }) ?? true {
                    localReplayFocus = focus
                    initialFocusRead = nil
                    bufferedKeyEvents.append(contentsOf: following)
                    replayedDowns = held
                } else {
                    onLocalSwitchBufferTimeout?()
                    cancelPendingBufferedReplay(dropBufferedEvents: true)
                    replayedDowns = held
                    releaseOnlyPreviouslyDeliveredKeys(following, in: focus)
                }
                return
            }
            if event.type == .keyDown {
                checkAfterNavigation = !event.flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty ||
                    [kVK_Tab, kVK_Return, kVK_ANSI_KeypadEnter, kVK_Escape].contains(code)
            }
            if let physical = bufferedPhysicalKeyCodes.removeValue(forKey: ObjectIdentifier(event)) {
                if event.type == .keyDown { replayedDowns[physical] = event }
                else if event.type == .keyUp { replayedDowns.removeValue(forKey: physical) }
            }
            localReplayEventCount? += 1
            postBufferedEvent(event, window: .inputSourceCommit)
            if bufferedKeyEvents.isEmpty {
                let count = localReplayEventCount ?? 0
                logger.info("Replayed \(count) buffered key events (inputSourceCommit, \(reason))")
                cancelPendingBufferedReplay()
                return
            }

            // Retain the established minimum spacing for IMEs. During ordinary
            // replay the event tap can accept the next physical key in order.
            if !finishImmediately {
                let window = bufferedReplayStartedAt
                let next = DispatchWorkItem { [weak self] in
                    guard let self, self.localReplayEventCount != nil, self.bufferedReplayStartedAt == window else { return }
                    self.deliverLocalBufferedEvents(to: focus, reason: reason, recheckFirst: true,
                                                   finishImmediately: false)
                }
                bufferedFlushWorkItem = next
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(5), execute: next)
                return
            }
            // A window-navigation command must follow the old field's pending
            // keys before macOS processes it and changes windows.
            usleep(5_000)
            recheck = true
        }
    }

    private func postBufferedEvent(_ event: CGEvent, window: BufferedReplayWindow) {
        event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMarker)
        #if WINMACKEY_LOCAL_GUI_REPLAY_TEST
        Probe.record(event, via: "replay")
        #else
        event.post(tap: .cgSessionEventTap)
        #endif
        if window == .inputSourceCommit {
            noteTypingDelivery(event, mappedKeyCode: event.getIntegerValueField(.keyboardEventKeycode))
        }
    }

    private func awaitReplayField(_ focus: LocalReplayFocus, reason: String, started: UInt64) {
        let anchored = focus.requiresClickFocus && focus.resolved
        // Chrome and native search fields can stop answering AX for
        // over half a second after switching, then report the identical field.
        let client = focus.replayVerificationClient
        let budget: UInt64 = client != nil ? 800_000_000 : (anchored ? 750_000_000 : 80_000_000)
        let deadline = replayFieldDeadline ?? (started + budget)
        guard started < deadline else {
            flushBufferedKeyEvents(reason: reason, verifiedFocus: false)
            return
        }
        replayFieldDeadline = deadline
        pendingFocusRead = true
        let window = bufferedReplayStartedAt
        let clicks = LocalReplayFocus.clickCount
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var match: Bool?
            var result = "deadline"
            while focus.isForegroundOwner && LocalReplayFocus.clickCount == clicks {
                let now = DispatchTime.now().uptimeNanoseconds
                guard now < deadline else { break }
                let timeout = min(0.080, Float(deadline - now) / 1_000_000_000)
                if client != nil {
                    let check = focus.replayFieldCheck(timeout: timeout)
                    match = check.match
                    result = check.rawValue
                } else {
                    match = focus.matches(timeout: timeout, requireIdentifiedField: true)
                }
                if match != nil { break }
                Thread.sleep(forTimeInterval: client != nil ? 0.020 : 0.006)
            }
            let lastResult = result
            let verified = match == true && DispatchTime.now().uptimeNanoseconds < deadline
            DispatchQueue.main.async {
                guard let self, self.bufferedReplayStartedAt == window, self.localReplayFocus != nil else { return }
                self.pendingFocusRead = false
                let same = verified && focus.isForegroundOwner && LocalReplayFocus.clickCount == clicks &&
                    (!anchored || focus.sameClickEpoch) && DispatchTime.now().uptimeNanoseconds < deadline
                if let client {
                    self.logger.info("\(client, privacy: .public) buffered field after retry: result=\(lastResult, privacy: .public) verified=\(same) delayMs=\((DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)")
                } else if anchored {
                    self.logger.info("App Store replay focus after an unavailable read: verified=\(same) delayMs=\((DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)")
                }
                self.flushBufferedKeyEvents(reason: reason, verifiedFocus: same)
            }
        }
    }

    private func finishDelayedKey(_ event: CGEvent, physicalCode: Int64) -> Bool {
        guard let owner = delayedKeys[physicalCode] else { return false }
        if event.type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
            if owner.release != nil && owner.focus.isForegroundOwner {
                postToOrigin(event, owner.focus)
            }
            return true
        }
        guard event.type == .keyDown || event.type == .keyUp else { return false }
        delayedKeys.removeValue(forKey: physicalCode)
        if let release = owner.release {
            postToOrigin(event.type == .keyUp ? event : release, owner.focus)
        }
        return event.type == .keyUp
    }

    private func postToOrigin(_ event: CGEvent, _ focus: LocalReplayFocus) {
        guard !focus.application.isTerminated, event.type == .keyUp || !Self.secureInputEnabled else { return }
        event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMarker)
        #if WINMACKEY_LOCAL_GUI_REPLAY_TEST
        Probe.record(event, via: "origin")
        #else
        event.postToPid(focus.application.processIdentifier)
        #endif
    }

    // Discard text aimed at a field which is no longer focused. An up whose
    // down passed before we began buffering still belongs to the original app.
    private func releaseOnlyPreviouslyDeliveredKeys(_ events: ArraySlice<CGEvent>, in focus: LocalReplayFocus) {
        var withheld = Set<Int64>()
        for event in events {
            guard let physical = bufferedPhysicalKeyCodes.removeValue(forKey: ObjectIdentifier(event)) else { continue }
            if event.type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                withheld.insert(physical)
            } else if event.type == .keyUp, withheld.remove(physical) == nil {
                replayedDowns.removeValue(forKey: physical)
                postToOrigin(event, focus)
            }
        }
        // A physical release can still be on its way when focus changes between
        // paced edges. Balance an already posted down at its original PID now.
        for (physical, down) in replayedDowns {
            if let up = down.copy() {
                up.type = .keyUp
                up.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
                postToOrigin(up, focus)
            }
            delayedKeys[physical] = DelayedKey(focus: focus, release: nil)
        }
        replayedDowns.removeAll()
        for physical in withheld {
            delayedKeys[physical] = DelayedKey(focus: focus, release: nil)
        }
        logger.info("Discarded withheld input because its original field could not be verified")
    }

    private func cancelPendingBufferedReplay(dropBufferedEvents: Bool = false) {
        assert(Thread.isMainThread, "cancelPendingBufferedReplay must run on main thread (buffered replay contract)")
        bufferedFlushWorkItem?.cancel()
        bufferedFlushWorkItem = nil
        #if !WINMACKEY_LOCAL_GUI_REPLAY_TEST
        if let observer = chromeFocusObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            chromeFocusObserver = nil
        }
        #endif
        if dropBufferedEvents, let focus = localReplayFocus {
            releaseOnlyPreviouslyDeliveredKeys(bufferedKeyEvents[...], in: focus)
        }
        pendingFocusRead = false
        replayFieldDeadline = nil
        initialFocusRead = nil
        localReplayFocus = nil
        preparedAppStoreSearch = nil
        bufferedReplayWindow = .none
        bufferedReplayStartedAt = 0
        localReplayEventCount = nil
        checkAfterNavigation = false
        replayedDowns.removeAll()
        terminalBufferedDowns.removeAll()
        bufferedKeyEvents = []
    }
    
    // MARK: - Synthetic Event Injection (reserved for future use)

    // MARK: - Logging
    
    private func logEvent(_ event: CGEvent, startTime: DispatchTime, originalKey: Int64, mappedKey: Int64) {
        let endTime = DispatchTime.now()
        let latencyMicros = UInt64((endTime.uptimeNanoseconds - startTime.uptimeNanoseconds) / 1000)
        
        // 이벤트 타입 판별
        let eventType: KeyEventType
        switch event.type {
        case .keyDown:
            eventType = .down
        case .keyUp:
            eventType = .up
        case .flagsChanged:
            // flagsChanged에서는 매핑된 키의 플래그를 확인하여 down/up 판별
            if let flag = modifierKeyToFlag[mappedKey] {
                eventType = event.flags.contains(flag) ? .down : .up
            } else {
                // 매핑 대상이 일반 키인 경우 (Modifier→General 매핑)
                // 새 이벤트가 keyDown/keyUp으로 변환되었을 수 있으므로 event.type으로 판단
                eventType = .down
            }
        default:
            eventType = .up
        }
        
        let keyboardType = event.getIntegerValueField(.keyboardEventKeyboardType)
        
        let keyEvent = KeyEvent(
            type: eventType,
            rawKey: UInt32(originalKey),
            mappedKey: UInt32(mappedKey),
            latencyMicroseconds: latencyMicros,
            bundleId: self.cachedBundleId,
            keyboardType: keyboardType
        )
        
        DispatchQueue.main.async { [weak self] in
            self?.recordEvent(keyEvent)
        }
    }
    
    private func recordEvent(_ event: KeyEvent) {
        events.append(event)
        totalEventCount += 1
        if events.count > maxEventLogCount {
            events.removeFirst(events.count - maxEventLogCount)
        }
        
        let recentEvents = events.suffix(100)
        if !recentEvents.isEmpty {
            let totalLatency = recentEvents.reduce(0.0) { $0 + $1.latencyMs }
            averageLatencyMs = totalLatency / Double(recentEvents.count)
        }
        
        onKeyEvent?(event)
    }
    
    func clearEvents() {
        events.removeAll()
        totalEventCount = 0
        averageLatencyMs = 0.0
    }
    
    func exportEventsAsJSON() -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(events) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
