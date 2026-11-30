import Foundation
import Combine
import Carbon.HIToolbox
import os.log

/// 직렬 큐 기반 입력 소스 상태 관리자
/// 빠른 연속 전환 시 순서를 보장합니다.
@MainActor
class StateManager: ObservableObject {
    
    let inputSourceManager: InputSourceManager
    var onSystemInputSourceChanged: (() -> Void)?
    var onInputSourceToggleVerificationFailed: (() -> Void)?
    var onLocalSwitchStarted: (() -> Bool)?
    var localSwitchFieldIsFocused: (() -> Bool?)?
    var localFocusWaitNanos: (() -> UInt64)?
    var onSecureInputInterruption: (() -> Void)?
    var secureInputEnabled: () -> Bool = { IsSecureEventInputEnabled() }
    var onLocalSwitchUnconfirmed: (() -> Void)?
    var hasQueuedStoreReturn: (() -> Bool)?
    var reserveStoreReturnWindow: ((_ until: UInt64) -> Bool)?
    var verifyBusyAppStoreSearch: ((_ cutoff: UInt64, _ queuedReturn: Bool, _ ready: @escaping (Bool) -> Void) -> Bool)?
    var prepareEnglishRecovery: (() -> Bool)?
    var prepareSearchRecovery: ((_ bundle: String, _ reserveVerificationWindow: Bool, _ cutoff: UInt64) -> Bool?)?
    var firstStoreSearchLeadIn: (() -> UInt64)?
    
    /// 현재 입력 소스 표시 이름 (UI 바인딩용)
    @Published var currentSourceName: String = ""
    @Published var currentSourceShortName: String = "?"
    @Published var isSource1Active: Bool = true
    
    /// 전환 횟수 카운터 (디버깅용)
    @Published var switchCount: Int = 0
    
    private let logger = Logger(subsystem: "com.winmackey.app", category: "StateManager")
    private var inputSourceObserver: NSObjectProtocol?
    private var inputSourcePollTask: Task<Void, Never>?
    private enum SourceRecovery: String {
        case chrome = "com.google.Chrome"
        case musicSearch = "com.apple.Music"
        case appStoreSearch = "com.apple.AppStore"
    }
    private struct LocalSwitch {
        let target: String
        let original: String
        var deadline: UInt64
        var recovery: SourceRecovery?
        var returnedToOriginalAt: UInt64?
        var musicDwellOriginalDeadline: UInt64?
        var appStoreOriginalSince: UInt64?
        var appStoreExclusion: String?
        var sawTargetWithQueuedReturn = false
        var checkedAppStoreField = false
        var awaitingStoreField = false
        let focusDeadline: UInt64?
        var beginAt: UInt64
        let isFocused: () -> Bool
        let shortcut: LocalInputShortcut
        var shouldCheckStoreLeadIn: Bool
        var waitingForStoreLeadIn = false
        var acquiredFocus = false
        var targetSince: UInt64?
    }
    private var localSwitch: LocalSwitch?
    var localShortcutHoldsControl: Bool { localSwitch?.shortcut.holdsControl == true }
    private let uptimeNanoseconds: () -> UInt64
    // Chrome and App Store previously reattached their old IME within 7–33ms.
    private static let settleNanos: UInt64 = 35_000_000
    private static let initialFocusBudgetNanos: UInt64 = 80_000_000
    private static let localTimeoutNanos: UInt64 = 150_000_000
    var hasPendingInputSourceVerification: Bool { inputSourcePollTask != nil }
    private var verificationGeneration: UInt64 = 0
    private let pollIterations: Int
    private let waitForNextPoll: @MainActor () async -> Void
    private let toggleRetryLimit = 2
    /// 전환 검증 폴링 반복 횟수 (× 2ms). P9 fix: 20(40ms) → 40(80ms).
    /// DistributedNotification(TIS 변경 알림)이 IPC 지연으로 40ms 를 넘겨 도착하면 폴이 성급히
    /// timeout → 재시도가 Control+Space(토글)를 되돌려(oscillation) 씹힘을 유발하던 문제.
    /// 창을 넓혀 느린 전환/알림을 성공으로 인식 → 불필요한 재시도 자체를 줄인다.
    private nonisolated static let inputSourcePollIterations = 40
    /// 입력 소스 변경이 이미 확인되어 commitWindow가 완료된 경우 true
    /// 폴링과 DistributedNotification의 이중 호출을 방지합니다.
    private var commitWindowCompleted = false
    
    init(
        inputSourceManager: InputSourceManager = InputSourceManager(),
        observeSystemChanges: Bool = true,
        pollIterations: Int = StateManager.inputSourcePollIterations,
        uptimeNanoseconds: @escaping () -> UInt64 = { DispatchTime.now().uptimeNanoseconds },
        waitForNextPoll: @escaping @MainActor () async -> Void = {
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    ) {
        precondition(pollIterations > 0)
        self.inputSourceManager = inputSourceManager
        self.pollIterations = pollIterations
        self.uptimeNanoseconds = uptimeNanoseconds
        self.waitForNextPoll = waitForNextPoll
        refreshCurrentSource()
        if observeSystemChanges {
            observeSystemInputSourceChanges()
        }
    }

    /// Invalidate delayed retries before another request, focus change or engine stop.
    /// A cancelled task may still resume from its wait; the generation also prevents
    /// it from posting a shortcut or clearing a newer request's task/callback state.
    func cancelPendingInputSourceVerification() {
        verificationGeneration &+= 1
        inputSourcePollTask?.cancel()
        inputSourcePollTask = nil
        localSwitch?.shortcut.cancel()
        localSwitch = nil
        commitWindowCompleted = true
    }
    
    func handleApplicationActivation() {
        if let request = localSwitch {
            // AppKit may report activation after F16 already captured the new
            // frontmost PID. This notification does not transfer that request.
            if request.isFocused() {
                logger.info("Local switch kept after activation of its foreground owner")
                return
            }
            logger.info("Local switch cancelled on activation of a different foreground owner")
        }
        cancelPendingInputSourceVerification()
    }

    /// 언어 페어 설정 (AppState에서 호출)
    func configurePair(source1: String, source2: String) {
        cancelPendingInputSourceVerification()
        inputSourceManager.source1ID = source1
        inputSourceManager.source2ID = source2
        refreshCurrentSource()
    }
    
    /// - 로컬 Chrome·App Store·음악의 ABC/두벌식: 왼쪽 Control+Space의 눌림·해제를 전달하고 목표 소스를 검증
    /// - 그 외 GUI: Control+Space
    /// - Windows VDI: F16 릴레이 키
    /// 실제 상태 갱신은 macOS 입력소스 변경 알림에서 처리됩니다.
    private func stopForSecureInput() -> Bool {
        guard secureInputEnabled() else { return false }
        cancelPendingInputSourceVerification()
        onSecureInputInterruption?()
        return true
    }

    func handleTrigger(isVdiMode: Bool, localGUIBundleID: String? = nil, selectNotBefore: UInt64 = 0,
                       isRequestFocused: @escaping () -> Bool = { true }) {
        if !isVdiMode && stopForSecureInput() { return }
        cancelPendingInputSourceVerification()
        let beforeName = inputSourceManager.currentSourceShortName()

        switchCount += 1
        commitWindowCompleted = false  // 새 토글 시작 시 리셋

        if isVdiMode {
            inputSourceManager.emitVDIRelayKey()
            logger.info("Toggle triggered: was \(beforeName), posted F16 relay for VDI")
            return
        }
        if let app = localGUIBundleID, ["com.google.Chrome", "com.apple.AppStore", "com.apple.Music"].contains(app),
                  Set([inputSourceManager.source1ID, inputSourceManager.source2ID]) ==
                    ["com.apple.keylayout.ABC", "com.apple.inputmethod.Korean.2SetKorean"] {
            let source = inputSourceManager.currentSourceID()
            if source == inputSourceManager.source1ID || source == inputSourceManager.source2ID {
                let target = source == inputSourceManager.source1ID ? inputSourceManager.source2ID : inputSourceManager.source1ID
                let recovery = target == "com.apple.keylayout.ABC" || app == "com.apple.AppStore"
                    ? SourceRecovery(rawValue: app) : nil
                beginLocalSwitch(from: source, to: target, bundle: app, selectNotBefore: selectNotBefore,
                                 recovery: recovery, isFocused: isRequestFocused)
                return
            }
        }
        let beforeIndex = inputSourceManager.currentSourceIndex()
        inputSourceManager.toggleViaKeyboardShortcut()
        startPollingForInputSourceChange(from: beforeIndex, generation: verificationGeneration)
        logger.info("Toggle triggered: was \(beforeName), posted Control+Space (state update via notification)")
    }

    @discardableResult
    func handleTerminalTrigger() -> Bool {
        guard !stopForSecureInput() else { return false }
        cancelPendingInputSourceVerification()
        let beforeName = inputSourceManager.currentSourceShortName()

        switchCount += 1
        commitWindowCompleted = true

        if inputSourceManager.toggleDirectly() {
            refreshCurrentSource()
            onSystemInputSourceChanged?()
            logger.info("Toggle triggered: was \(beforeName), switched directly for terminal context")
            return true
        } else {
            logger.warning("Terminal toggle failed via direct TIS toggle")
            onInputSourceToggleVerificationFailed?()
            return false
        }
    }

    /// 현재 상태 새로고침
    func refreshCurrentSource() {
        let idx = inputSourceManager.currentSourceIndex()
        currentSourceName = inputSourceManager.currentSourceName()
        currentSourceShortName = inputSourceManager.currentSourceShortName()
        isSource1Active = (idx == 1)
    }
    
    // MARK: - System Input Source Observer
    
    /// 시스템 입력소스 변경 감지 (Ctrl+Space, 메뉴바 클릭 등 외부 전환 시에도 동기화)
    private func observeSystemInputSourceChanges() {
        inputSourceObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.Carbon.TISNotifySelectedKeyboardInputSourceChanged"),
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                if self.localSwitch != nil {
                    self.updateLocalSwitch(generation: self.verificationGeneration)
                    return
                }
                let shouldComplete = !self.commitWindowCompleted
                self.cancelPendingInputSourceVerification()
                self.refreshCurrentSource()
                if shouldComplete {
                    self.onSystemInputSourceChanged?()
                }
            }
        }
    }

    private func beginLocalSwitch(from source: String, to target: String, bundle: String, selectNotBefore: UInt64,
                                  recovery: SourceRecovery?, isFocused: @escaping () -> Bool) {
        guard isFocused(), let shortcut = inputSourceManager.makeLocalInputShortcut() else {
            finishLocalSwitch(confirmed: false)
            return
        }
        let generation = verificationGeneration
        let canBuffer = onLocalSwitchStarted?() ?? true
        guard generation == verificationGeneration else { return }
        guard isFocused() else {
            logger.info("Local switch cancelled while binding the foreground owner")
            finishLocalSwitch(confirmed: false)
            return
        }
        guard canBuffer else {
            finishLocalSwitch(confirmed: false)
            return
        }
        let now = uptimeNanoseconds()
        let cold = localSwitchFieldIsFocused.map { $0() == nil } ?? false
        let focusDeadline = cold ? now + (localFocusWaitNanos?() ?? Self.initialFocusBudgetNanos) : nil
        localSwitch = LocalSwitch(target: target, original: source,
                                  deadline: (focusDeadline ?? now) + Self.localTimeoutNanos,
                                  recovery: recovery,
                                  focusDeadline: focusDeadline,
                                  beginAt: min(selectNotBefore, now + 25_000_000),
                                  isFocused: isFocused, shortcut: shortcut,
                                  shouldCheckStoreLeadIn: bundle == "com.apple.AppStore" && source == "com.apple.keylayout.ABC")
        logger.info("Local GUI switch requested: from=\(source, privacy: .public) target=\(target, privacy: .public) coldFocus=\(cold)")
        updateLocalSwitch(generation: generation)
        guard generation == verificationGeneration else { return }
        inputSourcePollTask = Task { @MainActor [weak self] in
            while let self, self.isCurrentVerification(generation) {
                await self.waitForNextPoll()
                self.updateLocalSwitch(generation: generation)
            }
        }
    }

    private func prepareRecovery(_ recovery: SourceRecovery, for request: LocalSwitch, at now: UInt64) -> Bool? {
        switch recovery {
        case .chrome:
            return prepareEnglishRecovery?() == true
        case .musicSearch:
            // Music briefly selected ABC and then stayed in Korean. An ignored
            // shortcut or an unidentifiable search field does not justify a write.
            guard let returned = request.returnedToOriginalAt,
                  now - returned >= Self.settleNanos else { return false }
            return prepareSearchRecovery?(recovery.rawValue, true, (request.musicDwellOriginalDeadline ?? request.deadline) + 15_000_000) == true
        case .appStoreSearch:
            // A complete chord can leave the newly focused search in its old
            // language. Require repeated positive reads of that exact source.
            guard let since = request.appStoreOriginalSince, now - since >= Self.settleNanos else { return false }
            return prepareSearchRecovery?(recovery.rawValue, true, (request.musicDwellOriginalDeadline ?? request.deadline) + 15_000_000)
        }
    }

    private func waitForMusicReturnDwell(_ request: LocalSwitch, generation: UInt64, now: UInt64) -> Bool {
        guard request.recovery == .musicSearch, request.musicDwellOriginalDeadline == nil,
              let returned = request.returnedToOriginalAt, request.acquiredFocus,
              request.shortcut.didPostSpaceDown, request.shortcut.finished else { return false }
        let readyAt = returned + Self.settleNanos
        // The existing 165ms input buffer already covers up to 10ms beyond
        // the 150ms source deadline. Keep both the old watchdog and cutoff.
        guard now < readyAt, readyAt <= request.deadline + 10_000_000,
              inputSourceManager.currentSourceID() == request.original,
              prepareSearchRecovery?(SourceRecovery.musicSearch.rawValue, false, request.deadline + 15_000_000) == true,
              isCurrentVerification(generation), request.isFocused(),
              uptimeNanoseconds() < request.deadline + 15_000_000,
              inputSourceManager.currentSourceID() == request.original else { return false }
        localSwitch?.musicDwellOriginalDeadline = request.deadline
        localSwitch?.deadline = readyAt
        return true
    }

    private func attemptExpiredRecovery(_ request: LocalSwitch, generation: UInt64, now: UInt64) -> Bool {
        let deadline = request.musicDwellOriginalDeadline ?? request.deadline
        let cutoff = deadline + 15_000_000
        func reject(_ reason: String) -> Bool {
            if request.recovery == .appStoreSearch || request.appStoreExclusion != nil {
                let late = (now - deadline) / 1_000_000
                let gate = (uptimeNanoseconds() - now) / 1_000_000
                logger.info("App Store recovery declined: reason=\(reason, privacy: .public) deadlineLateMs=\(late) gateMs=\(gate)")
            }
            return false
        }
        guard !request.awaitingStoreField else { return reject("worker-timeout") }
        guard let recovery = request.recovery else { return reject(request.appStoreExclusion ?? "ineligible") }
        guard request.acquiredFocus else { return reject("unbound") }
        guard request.shortcut.didPostSpaceDown, request.shortcut.finished else { return reject("incomplete-chord") }
        guard now < cutoff else { return reject("late-before-gate") }
        guard inputSourceManager.currentSourceID() == request.original else { return reject("source-changed") }
        let queuedReturn = request.sawTargetWithQueuedReturn
        if queuedReturn {
            guard let returned = request.returnedToOriginalAt, now - returned >= Self.settleNanos,
                  hasQueuedStoreReturn?() == true else { return reject("queued-return-unverified") }
        }
        let verified = prepareRecovery(recovery, for: request, at: now)
        if recovery == .appStoreSearch, verified == nil, isCurrentVerification(generation), request.isFocused(),
           let verify = verifyBusyAppStoreSearch {
            // In a double switch the Store can be busy updating search results
            // for the whole first fragment. Bound this wait to that request.
            let expires = deadline + (queuedReturn ? 650_000_000 : 75_000_000)
            guard uptimeNanoseconds() < expires else { return reject("worker-timeout") }
            localSwitch?.checkedAppStoreField = true
            localSwitch?.awaitingStoreField = true
            localSwitch?.deadline = expires
            let started = verify(expires, queuedReturn) { [weak self] ready in
                guard let self, isCurrentVerification(generation), let current = localSwitch,
                      current.awaitingStoreField else { return }
                localSwitch?.awaitingStoreField = false
                // The ordinary source poll continues throughout the AX read. If
                // the target appeared, let it settle without another selection.
                guard current.recovery == .appStoreSearch else { return }
                let eligible = ready && (!queuedReturn || hasQueuedStoreReturn?() == true) &&
                    uptimeNanoseconds() < expires && current.isFocused() &&
                    inputSourceManager.currentSourceID() == current.original
                if eligible && selectRecoveryTarget(.appStoreSearch, for: current) { return }
                logger.info("App Store delayed recovery declined: owner, source or field unavailable")
                finishLocalSwitch(confirmed: false)
            }
            if started { return true }
            return reject("worker-ineligible")
        }
        guard verified == true else {
            if recovery == .appStoreSearch, request.appStoreOriginalSince.map({ now - $0 >= Self.settleNanos }) != true {
                return reject("original-not-settled")
            }
            return reject("gate-rejected")
        }
        guard isCurrentVerification(generation), request.isFocused() else { return reject("owner-changed") }
        if queuedReturn && hasQueuedStoreReturn?() != true { return reject("queued-return-interrupted") }
        guard recovery == .chrome || uptimeNanoseconds() < cutoff else { return reject("late-after-gate") }
        return selectRecoveryTarget(recovery, for: request)
    }

    private func waitForStoreReturnDwell(_ request: LocalSwitch, now: UInt64) -> Bool {
        guard request.recovery == .appStoreSearch, request.sawTargetWithQueuedReturn,
              !request.awaitingStoreField, request.acquiredFocus, request.shortcut.finished,
              now < request.deadline + 15_000_000, inputSourceManager.currentSourceID() == request.original else { return false }
        // The original source can first reappear on the deadline tick itself.
        let returned: UInt64
        if let since = request.returnedToOriginalAt { returned = since }
        else if let since = request.targetSince, now - since < Self.settleNanos { returned = now }
        else { return false }
        let ready = returned + Self.settleNanos
        guard now < ready, reserveStoreReturnWindow?(ready) == true else { return false }
        localSwitch?.returnedToOriginalAt = returned
        localSwitch?.appStoreOriginalSince = returned
        localSwitch?.targetSince = nil
        localSwitch?.deadline = ready
        return true
    }

    private func selectRecoveryTarget(_ recovery: SourceRecovery, for request: LocalSwitch) -> Bool {
        guard !stopForSecureInput() else { return false }
        localSwitch?.recovery = nil
        localSwitch?.deadline = uptimeNanoseconds() + 55_000_000
        localSwitch?.targetSince = nil
        guard inputSourceManager.selectConfiguredSource(request.target, ifCurrent: request.original) else {
            if recovery == .appStoreSearch {
                let reason = inputSourceManager.exactSelectionFailure ?? "write-rejected"
                logger.info("App Store recovery declined: reason=\(reason, privacy: .public)")
            }
            return false
        }
        switch recovery {
        case .appStoreSearch:
            localSwitch?.appStoreExclusion = "write-not-settled"
            if request.sawTargetWithQueuedReturn {
                logger.info("App Store search returned to its original source before a queued switch; selected \(request.target, privacy: .public) for the preceding text")
            } else {
                logger.info("App Store search kept its original source after the complete chord; selected its exact target once")
            }
        case .musicSearch:
            logger.info("Music search returned to Korean after ABC; requested its exact ABC target once")
        case .chrome:
            logger.info("Chrome Korean-to-ABC shortcut timed out; requested its exact ABC target once")
        }
        return true
    }

    private func updateLocalSwitch(generation: UInt64) {
        guard isCurrentVerification(generation), let request = localSwitch, !stopForSecureInput() else { return }
        guard request.isFocused() else {
            logger.info("Local switch cancelled after foreground PID changed during polling")
            cancelPendingInputSourceVerification()
            return
        }
        let now = uptimeNanoseconds()
        guard now < request.deadline else {
            if waitForMusicReturnDwell(request, generation: generation, now: now) { return }
            if waitForStoreReturnDwell(request, now: now) { return }
            guard isCurrentVerification(generation) else { return }
            if attemptExpiredRecovery(request, generation: generation, now: now) { return }
            if isCurrentVerification(generation) { finishLocalSwitch(confirmed: false) }
            return
        }
        guard now >= request.beginAt else { return }
        if !request.shortcut.hasSentSpace {
            if request.shortcut.willPressKey(at: now), let fieldIsFocused = localSwitchFieldIsFocused {
                guard let focused = fieldIsFocused() else {
                    if !request.acquiredFocus, let deadline = request.focusDeadline, now >= deadline {
                        logger.warning("Local switch cancelled at initial AX focus deadline")
                        finishLocalSwitch(confirmed: false)
                    }
                    return
                }
                guard focused else {
                    logger.info("Local switch cancelled on field or pointer change before shortcut press")
                    finishLocalSwitch(confirmed: false)
                    return
                }
                if !request.acquiredFocus, request.focusDeadline != nil,
                   (localFocusWaitNanos?() ?? 0) > Self.initialFocusBudgetNanos {
                    localSwitch?.deadline = min(request.deadline, now + Self.localTimeoutNanos)
                }
                localSwitch?.acquiredFocus = true
            }
            // A source selected from the menu during the lead-in must not be
            // toggled away by our still-pending Space. Foreground PID alone
            // also cannot detect focus moving to another field in the same app.
            let pendingSource = inputSourceManager.currentSourceID()
            if pendingSource == request.target {
                if request.recovery == .appStoreSearch {
                    localSwitch?.appStoreExclusion = "target-observed"
                    localSwitch?.recovery = nil
                }
                request.shortcut.cancel()
            } else if pendingSource != request.original {
                finishLocalSwitch(confirmed: false)
                return
            } else if request.shouldCheckStoreLeadIn {
                localSwitch?.shouldCheckStoreLeadIn = false
                if let delay = firstStoreSearchLeadIn?(), delay > 0 {
                    localSwitch?.beginAt = now + delay
                    localSwitch?.deadline = now + delay + Self.localTimeoutNanos
                    localSwitch?.waitingForStoreLeadIn = true
                    return
                }
            }
            if request.waitingForStoreLeadIn, pendingSource == request.original {
                let sameSearch = prepareSearchRecovery?(SourceRecovery.appStoreSearch.rawValue, false, request.deadline)
                guard isCurrentVerification(generation), request.isFocused() else { return }
                if sameSearch == nil { return }
                guard sameSearch == true else {
                    finishLocalSwitch(confirmed: false)
                    return
                }
                localSwitch?.waitingForStoreLeadIn = false
                // A busy Store AX read can consume the chord's budget before
                // Control-down. Give a verified pair one full 150ms window
                // from the first actual edge, once and within the old deadline.
                let ready = uptimeNanoseconds()
                let chordDeadline = ready + Self.localTimeoutNanos
                if ready < request.deadline, hasQueuedStoreReturn?() == true,
                   reserveStoreReturnWindow?(chordDeadline) == true {
                    localSwitch?.deadline = chordDeadline
                    logger.info("App Store queued switch: search verified after lead-in; starting 150ms chord budget")
                }
            }
        }
        guard !stopForSecureInput() else { return }
        request.shortcut.advance(at: uptimeNanoseconds())
        guard isCurrentVerification(generation) else { return }
        let observed = inputSourceManager.currentSourceID()
        if request.recovery == .appStoreSearch {
            if observed != request.original {
                // Keep a short appearance of the requested source eligible only after our Space
                // down, with text and a second physical F16 already in this field.
                if observed == request.target,
                   request.shortcut.didPostSpaceDown, request.returnedToOriginalAt == nil,
                   !request.awaitingStoreField, hasQueuedStoreReturn?() == true {
                    localSwitch?.sawTargetWithQueuedReturn = true
                } else {
                    localSwitch?.appStoreExclusion = observed == request.target ? "target-observed" : "unconfirmed-source"
                    localSwitch?.recovery = nil
                }
            } else if request.sawTargetWithQueuedReturn, let since = request.targetSince {
                if now - since < Self.settleNanos {
                    localSwitch?.returnedToOriginalAt = now
                    localSwitch?.appStoreOriginalSince = now
                } else {
                    localSwitch?.appStoreExclusion = "stable-target-replaced"
                    localSwitch?.recovery = nil
                }
            } else if request.shortcut.didPostSpaceDown && request.shortcut.finished {
                let since = request.appStoreOriginalSince ?? now
                localSwitch?.appStoreOriginalSince = since
                // Only an otherwise unanswered, complete Store shortcut reaches this
                // branch. Start the AX identity/role check before the write deadline
                // so a busy first lookup can be retried once in the original budget.
                if !request.checkedAppStoreField, now - since >= Self.settleNanos,
                   now + 30_000_000 >= request.deadline, now + 12_000_000 < request.deadline {
                    localSwitch?.checkedAppStoreField = true
                    let ready = prepareSearchRecovery?(SourceRecovery.appStoreSearch.rawValue, false, request.deadline)
                    guard isCurrentVerification(generation) else { return }
                    if ready == false {
                        localSwitch?.recovery = nil
                        localSwitch?.appStoreExclusion = "field-veto-before-deadline"
                    }
                }
            }
        }
        if observed != request.target {
            if request.recovery == .musicSearch {
                if observed != request.original {
                    localSwitch?.returnedToOriginalAt = nil
                } else if request.targetSince != nil && request.shortcut.didPostSpaceDown {
                    localSwitch?.returnedToOriginalAt = now
                }
            }
            localSwitch?.targetSince = nil
            if !observed.isEmpty && observed != request.original {
                finishLocalSwitch(confirmed: false)
            }
            return
        }
        localSwitch?.returnedToOriginalAt = nil
        guard let since = request.targetSince else {
            localSwitch?.targetSince = now
            return
        }
        guard request.shortcut.finished, now - since >= Self.settleNanos else { return }
        refreshCurrentSource()
        guard isCurrentVerification(generation) else { return }
        guard inputSourceManager.currentSourceID() == request.target else {
            localSwitch?.targetSince = nil
            return
        }
        finishLocalSwitch(confirmed: true)
    }

    private func finishLocalSwitch(confirmed: Bool) {
        cancelPendingInputSourceVerification() // release a partially posted chord
        if confirmed {
            logger.info("Local GUI switch confirmed after chord release and target settling")
            onSystemInputSourceChanged?()
        } else {
            let generation = verificationGeneration
            refreshCurrentSource()
            guard generation == verificationGeneration else { return }
            logger.warning("Local GUI switch ended without a stable target")
            onLocalSwitchUnconfirmed?()
        }
    }

    private func startPollingForInputSourceChange(from previousIndex: Int, generation: UInt64) {
        inputSourcePollTask = Task { @MainActor [weak self] in
            guard let self = self else { return }

            for retryCount in 0...self.toggleRetryLimit {
                for _ in 0..<self.pollIterations {
                    guard self.isCurrentVerification(generation) else { return }
                    await self.waitForNextPoll()
                    guard self.isCurrentVerification(generation), !self.stopForSecureInput() else { return }

                    let currentIndex = self.inputSourceManager.currentSourceIndex()
                    if currentIndex != 0 && currentIndex != previousIndex {
                        self.completeInputSourceVerification(generation: generation)
                        return
                    }
                }

                // Re-read before a retry: a delayed change must not be toggled back.
                guard self.isCurrentVerification(generation) else { return }
                let settledIndex = self.inputSourceManager.currentSourceIndex()
                if settledIndex != 0 && settledIndex != previousIndex {
                    self.completeInputSourceVerification(generation: generation)
                    return
                }

                guard self.isCurrentVerification(generation) else { return }
                if retryCount < self.toggleRetryLimit {
                    self.logger.warning("Toggle verification timeout; source still unchanged, retrying Control+Space (attempt \(retryCount + 1)/\(self.toggleRetryLimit))")
                    self.inputSourceManager.toggleViaKeyboardShortcut()
                    continue
                }

                self.logger.warning("Toggle verification timeout after retry; falling back to direct TIS toggle")
                if self.inputSourceManager.toggleDirectly() {
                    self.completeInputSourceVerification(generation: generation)
                } else {
                    guard self.isCurrentVerification(generation) else { return }
                    self.inputSourcePollTask = nil
                    self.logger.warning("Toggle verification timeout after retry")
                    self.onInputSourceToggleVerificationFailed?()
                }
            }
        }
    }

    private func isCurrentVerification(_ generation: UInt64) -> Bool {
        !Task.isCancelled && generation == verificationGeneration
    }

    private func completeInputSourceVerification(generation: UInt64) {
        guard isCurrentVerification(generation) else { return }
        inputSourcePollTask = nil
        let shouldComplete = !commitWindowCompleted
        commitWindowCompleted = true
        refreshCurrentSource()
        guard isCurrentVerification(generation) else { return }
        if shouldComplete {
            onSystemInputSourceChanged?()
        }
    }
    
    deinit {
        inputSourcePollTask?.cancel()
        if let observer = inputSourceObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
    }
}
