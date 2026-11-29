import Foundation
import Carbon.HIToolbox
import os.log

/// 시스템에 설치된 입력 소스 정보
struct InputSourceInfo: Identifiable, Codable, Equatable, Hashable {
    let id: String        // "com.apple.inputmethod.Korean.2SetKorean"
    let localizedName: String  // "한국어 (2-Set Korean)"
    
    static func == (lhs: InputSourceInfo, rhs: InputSourceInfo) -> Bool {
        lhs.id == rhs.id
    }
    
    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

/// Each hold is measured from the edge actually posted. Delayed main-run-loop
/// wakeups must not compress the remaining edges into a single instant.
final class LocalInputShortcut {
    enum Edge { case controlDown, spaceDown, spaceUp, controlUp }
    private let post: (Edge) -> Void
    private var next: Edge? = .controlDown
    private var due: UInt64 = 0
    private(set) var didPostSpaceDown = false

    init(post: @escaping (Edge) -> Void) { self.post = post }
    var finished: Bool { next == nil }
    var holdsControl: Bool { next != .controlDown && next != nil }
    var hasSentSpace: Bool { next == .spaceUp || next == .controlUp || next == nil }
    func willPressKey(at now: UInt64) -> Bool { (next == .controlDown || next == .spaceDown) && now >= due }

    func advance(at now: UInt64) {
        guard let edge = next, now >= due else { return }
        switch edge {
        case .controlDown: next = .spaceDown; due = now + 24_000_000
        case .spaceDown:
            didPostSpaceDown = true
            next = .spaceUp; due = now + 23_000_000
        case .spaceUp: next = .controlUp; due = now + 16_000_000
        case .controlUp: next = nil
        }
        post(edge)
    }

    func cancel() {
        let pending = next
        next = nil
        if pending == .spaceUp { post(.spaceUp) }
        if pending == .spaceDown || pending == .spaceUp || pending == .controlUp { post(.controlUp) }
    }
}

/// TIS (Text Input Sources) API 래퍼
/// 범용 언어 페어 토글을 지원합니다 (한/영, 日/英, 中/英 등 모든 조합).
class InputSourceManager {
    
    private let logger = Logger(subsystem: "com.winmackey.app", category: "InputSourceManager")
    private static let syntheticEventMarker: Int64 = 0x57494E4B
    private static let vdiRelayKeyCode = CGKeyCode(kVK_F16)
    
    /// 사용자가 설정한 언어 페어 (Source 1 ↔ Source 2 토글)
    /// UserDefaults에서 로드되며, 비어있으면 자동 감지합니다.
    var source1ID: String = ""
    var source2ID: String = ""
    
    // MARK: - 시스템 입력 소스 조회
    
    /// 시스템에 설치된 모든 키보드 입력 소스 목록
    func getAvailableSources() -> [InputSourceInfo] {
        guard let sourceList = TISCreateInputSourceList(nil, false)?.takeRetainedValue() as? [TISInputSource] else {
            return []
        }
        
        return sourceList.compactMap { source -> InputSourceInfo? in
            let id = getSourceID(source)
            let name = getSourceName(source)
            let category = getSourceCategory(source)
            
            // 키보드 입력 소스만 필터 (키보드 레이아웃 + 입력기)
            guard category == kTISCategoryKeyboardInputSource as String else { return nil }
            guard !id.isEmpty else { return nil }
            
            return InputSourceInfo(id: id, localizedName: name)
        }
    }
    
    /// 현재 활성화된 입력 소스 ID
    func currentSourceID() -> String {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else {
            return ""
        }
        return getSourceID(source)
    }
    
    /// 현재 입력 소스가 source1인지 source2인지 판별
    func currentSourceIndex() -> Int {
        let current = currentSourceID()
        if current == source1ID { return 1 }
        if current == source2ID { return 2 }
        // 패턴 매칭 폴백 — 한국어 등 입력기(inputmethod)는 하위 소스 ID가 달라질 수 있음
        if matchesSource(current, target: source1ID) { return 1 }
        if matchesSource(current, target: source2ID) { return 2 }
        
        logger.warning("Unknown source: '\(current)' (pair: '\(self.source1ID)' / '\(self.source2ID)')")
        return 0  // 알 수 없음
    }
    
    /// 현재 입력 소스의 표시 이름
    func currentSourceName() -> String {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else {
            return "?"
        }
        return getSourceName(source)
    }
    
    /// 현재 입력 소스의 짧은 표시 이름 (메뉴바용)
    func currentSourceShortName() -> String {
        let id = currentSourceID()
        // 알려진 패턴에서 짧은 이름 추출
        if id.contains("Korean") { return "한" }
        if id.contains("Japanese") || id.contains("Kotoeri") { return "あ" }
        if id.contains("Chinese") || id.contains("Pinyin") { return "中" }
        if id.contains("ABC") || id.contains(".US") { return "EN" }
        // 범용: 로컬라이즈된 이름의 첫 2글자
        let name = currentSourceName()
        return String(name.prefix(2))
    }
    
    // MARK: - 전환

    /// Control+Space CGEvent를 합성하여 시스템 입력소스 전환을 트리거합니다.
    /// TISSelectInputSource 대신 시스템 단축키를 사용하여:
    /// - CJKV 입력기의 조합 버퍼를 macOS가 자동 commit
    /// - 메뉴바 아이콘을 macOS가 자동 갱신
    /// - 로컬 macOS 및 원격 Mac 세션에서 동일하게 동작
    func toggleViaKeyboardShortcut() {
        guard let controlDown = CGEvent(
                keyboardEventSource: nil,
                virtualKey: CGKeyCode(kVK_Control),
                keyDown: true
        ) else {
            logger.error("Failed to create Control keyDown event")
            return
        }
        controlDown.flags = .maskControl

        guard let spaceDown = CGEvent(
                keyboardEventSource: nil,
                virtualKey: CGKeyCode(kVK_Space),
                keyDown: true
        ) else {
            logger.error("Failed to create Space keyDown event")
            return
        }
        spaceDown.flags = .maskControl

        guard let spaceUp = CGEvent(
                keyboardEventSource: nil,
                virtualKey: CGKeyCode(kVK_Space),
                keyDown: false
        ) else {
            logger.error("Failed to create Space keyUp event")
            return
        }
        spaceUp.flags = .maskControl

        guard let controlUp = CGEvent(
                keyboardEventSource: nil,
                virtualKey: CGKeyCode(kVK_Control),
                keyDown: false
        ) else {
            logger.error("Failed to create Control keyUp event")
            return
        }
        controlUp.flags = []

        // Physical Control+Space is not just "Space with a control flag".
        // A short full chord sequence is more likely to be handled like the real shortcut.
        post(event: controlDown)
        usleep(1_000)
        post(event: spaceDown)
        usleep(1_000)
        post(event: spaceUp)
        usleep(1_000)
        post(event: controlUp)

        logger.info("Toggle: posted Control down + Space down/up + Control up")
    }

    /// Prepare all four edges before sending any modifier. The device-specific
    /// left Control bit accompanies the generic Control flag on a physical Mac.
    func makeLocalInputShortcut() -> LocalInputShortcut? {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let ctrlDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Control), keyDown: true),
              let spaceDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Space), keyDown: true),
              let spaceUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Space), keyDown: false),
              let ctrlUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Control), keyDown: false)
        else { return nil }
        let leftControl = CGEventFlags.maskControl.union(CGEventFlags(rawValue: 0x00000001))
        ctrlDown.type = .flagsChanged
        ctrlUp.type = .flagsChanged
        ctrlDown.flags = leftControl
        spaceDown.flags = leftControl
        spaceUp.flags = leftControl
        ctrlUp.flags = []
        return LocalInputShortcut { edge in
            let event: CGEvent
            switch edge {
            case .controlDown: event = ctrlDown
            case .spaceDown: event = spaceDown
            case .spaceUp: event = spaceUp
            case .controlUp: event = ctrlUp
            }
            event.timestamp = DispatchTime.now().uptimeNanoseconds
            self.post(event: event)
        }
    }

    // The requesting editor was verified before this call. Recheck the source
    // at the write since the user or another client can still change it.
    private(set) var exactSelectionFailure: String?
    func selectConfiguredSource(_ target: String, ifCurrent original: String) -> Bool {
        exactSelectionFailure = nil
        let pair: Set<String> = ["com.apple.keylayout.ABC", "com.apple.inputmethod.Korean.2SetKorean"]
        guard Set([original, target]) == pair, Set([source1ID, source2ID]) == pair else {
            exactSelectionFailure = "pair"
            return false
        }
        let query = [kTISPropertyInputSourceID as String: target]
        guard let sources = TISCreateInputSourceList(query as CFDictionary, false)?.takeRetainedValue() as? [TISInputSource],
              sources.count == 1, let source = sources.first else {
            exactSelectionFailure = "lookup"
            return false
        }
        guard currentSourceID() == original else {
            exactSelectionFailure = "source-changed"
            return false
        }
        let status = TISSelectInputSource(source)
        if status != noErr { exactSelectionFailure = "tis-\(status)" }
        return status == noErr
    }

    @discardableResult
    func toggleDirectly() -> Bool {
        guard let target = targetSourceForDirectToggle() else {
            logger.error("Toggle fallback: failed to resolve target input source")
            return false
        }

        let status = TISSelectInputSource(target)
        if status == noErr {
            logger.info("Toggle fallback: switched input source via TISSelectInputSource")
            return true
        }

        logger.error("Toggle fallback: TISSelectInputSource failed with status \(status)")
        return false
    }

    /// Windows VDI 클라이언트가 Right Alt(AltGr)로 매핑할 수 있는 릴레이 키를 보냅니다.
    /// 현재 기본값은 F16입니다.
    func emitVDIRelayKey() {
        guard let keyDown = CGEvent(
                keyboardEventSource: nil,
                virtualKey: Self.vdiRelayKeyCode,
                keyDown: true
        ) else {
            logger.error("Failed to create F16 relay keyDown event")
            return
        }

        guard let keyUp = CGEvent(
                keyboardEventSource: nil,
                virtualKey: Self.vdiRelayKeyCode,
                keyDown: false
        ) else {
            logger.error("Failed to create F16 relay keyUp event")
            return
        }

        post(event: keyDown)
        post(event: keyUp)
        logger.info("Toggle: posted VDI relay key F16")
    }
    
    // MARK: - 자동 감지
    
    /// 시스템에 설치된 입력 소스에서 자동으로 언어 페어를 추론
    func autoDetectPair() -> (source1: String, source2: String)? {
        let sources = getAvailableSources()
        
        // 영어 계열 찾기 (source1 후보)
        let english = sources.first { $0.id.contains("ABC") || $0.id.contains(".US") }
        
        // 비영어 입력기 찾기 (source2 후보) — 우선순위: Korean > Japanese > Chinese > 기타
        let nonEnglish = sources.first { $0.id.contains("Korean") }
            ?? sources.first { $0.id.contains("Japanese") || $0.id.contains("Kotoeri") }
            ?? sources.first { $0.id.contains("Chinese") || $0.id.contains("Pinyin") }
            ?? sources.first { src in
                !src.id.contains("ABC") && !src.id.contains(".US") && !src.id.contains("keylayout.Unicode")
            }
        
        guard let eng = english, let other = nonEnglish else { return nil }
        return (source1: eng.id, source2: other.id)
    }
    
    // MARK: - Private Helpers
    
    private func getSourceID(_ source: TISInputSource) -> String {
        guard let idPtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return "" }
        return Unmanaged<CFString>.fromOpaque(idPtr).takeUnretainedValue() as String
    }
    
    private func getSourceName(_ source: TISInputSource) -> String {
        guard let namePtr = TISGetInputSourceProperty(source, kTISPropertyLocalizedName) else { return "" }
        return Unmanaged<CFString>.fromOpaque(namePtr).takeUnretainedValue() as String
    }
    
    private func getSourceCategory(_ source: TISInputSource) -> String {
        guard let catPtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceCategory) else { return "" }
        return Unmanaged<CFString>.fromOpaque(catPtr).takeUnretainedValue() as String
    }
    
    /// 부분 매칭 — 한국어 입력기는 하위 모드에 따라 ID가 달라질 수 있음
    /// 예: "com.apple.inputmethod.Korean.2SetKorean" vs "com.apple.inputmethod.Korean"
    private func matchesSource(_ sourceID: String, target: String) -> Bool {
        if sourceID == target { return true }
        // 한쪽이 다른 쪽의 prefix인 경우 (Korean 입력기 하위 모드)
        if sourceID.hasPrefix(target) || target.hasPrefix(sourceID) { return true }
        // 같은 패밀리인지 확인 (예: Korean.2Set vs Korean.3Set)
        let sourceParts = sourceID.split(separator: ".")
        let targetParts = target.split(separator: ".")
        if sourceParts.count >= 3 && targetParts.count >= 3 {
            return sourceParts.prefix(3).joined(separator: ".") == targetParts.prefix(3).joined(separator: ".")
        }
        return false
    }

    private func post(event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMarker)
        event.post(tap: .cgSessionEventTap)
    }

    private func targetSourceForDirectToggle() -> TISInputSource? {
        let currentIndex = currentSourceIndex()
        let targetID: String

        switch currentIndex {
        case 1:
            targetID = source2ID
        case 2:
            targetID = source1ID
        default:
            targetID = source2ID.isEmpty ? source1ID : source2ID
        }

        guard !targetID.isEmpty,
              let sourceList = TISCreateInputSourceList(nil, false)?.takeRetainedValue() as? [TISInputSource] else {
            return nil
        }

        return sourceList.first { source in
            matchesSource(getSourceID(source), target: targetID)
        }
    }
}
