import Foundation
import Carbon.HIToolbox
import CoreGraphics

/// Read-only checks of the two macOS Input Sources keyboard shortcuts.
enum NativeInputSourceShortcut {
    private static func entry(_ id: String) -> [String: Any]? {
        let shortcuts = UserDefaults.standard.persistentDomain(forName: "com.apple.symbolichotkeys")?["AppleSymbolicHotKeys"] as? [String: Any]
        return shortcuts?[id] as? [String: Any]
    }

    static var isConfigured: Bool {
        isConfigured(entry("61"))
    }

    static var hasManagedControlSpace: Bool {
        hasManagedControlSpace(entry("60"))
    }

    private static func enabledShortcut(_ entry: [String: Any]?) -> (key: Int, modifiers: Int)? {
        guard entry?["enabled"] as? Bool == true,
              let value = entry?["value"] as? [String: Any],
              let parameters = value["parameters"] as? [Int],
              parameters.count == 3 else { return nil }
        return (parameters[1], parameters[2])
    }

    static func isConfigured(_ entry: [String: Any]?) -> Bool {
        guard let shortcut = enabledShortcut(entry), shortcut.key == kVK_F17 else { return false }
        // macOS may store the function-key flag for a bare F17 shortcut.
        return shortcut.modifiers == 0 || shortcut.modifiers == Int(CGEventFlags.maskSecondaryFn.rawValue)
    }

    static func hasManagedControlSpace(_ entry: [String: Any]?) -> Bool {
        guard let shortcut = enabledShortcut(entry) else { return false }
        return shortcut.key == kVK_Space && shortcut.modifiers == Int(CGEventFlags.maskControl.rawValue)
    }

    static let routingDescription = "오른쪽 Command만 누르면 macOS가 F17로 다음 입력 소스를 선택합니다. Chrome·Apple Music·App Store의 일반 입력에서는 ‘이전 입력 소스 선택’에 Control+Space가 등록된 경우 WinMac Key가 전환을 처리합니다. 보안 입력 중이거나 Control+Space 등록을 확인할 수 없으면 macOS가 처리합니다. Shift 등 다른 키를 함께 누르면 해당 조합을 macOS에 전달합니다."

    static let setup = "엔진을 켠 뒤 시스템 설정 → 키보드 → 키보드 단축키 → 입력 소스에서 ‘입력 메뉴에서 다음 소스 선택’의 기존 설정을 기록한 뒤 항목을 켜세요. 단축키를 더블 클릭하고 실제 오른쪽 Command만 눌러 F17을 등록하세요. ‘이전 입력 소스 선택’의 Control+Space는 그대로 두세요."
}

/// Read-only diagnostic policy; no permission requests, key contents, or input mutations.
enum InputDiagnostics {
    enum Severity { case ok, information, warning, error }

    struct Finding {
        let severity: Severity
        let detail: String
    }

    struct TapSnapshot {
        let isRunning: Bool
        let exists: Bool
        let isValid: Bool
        let isEnabled: Bool
        let observation: Observation
    }

    struct Observation {
        private(set) var lastEventUptime: UInt64?
        private(set) var lastTriggerUptime: UInt64?

        mutating func record(isKeyboardEvent: Bool, isOwnSyntheticEvent: Bool,
                             isTriggerPress: Bool, isRepeat: Bool, uptime: UInt64) {
            guard isKeyboardEvent, !isOwnSyntheticEvent else { return }
            lastEventUptime = uptime
            if isTriggerPress && !isRepeat { lastTriggerUptime = uptime }
        }
    }

    static func accessibility(granted: Bool, previouslyGranted: Bool) -> Finding {
        if granted { return Finding(severity: .ok, detail: "현재 실행 중인 앱에 손쉬운 사용 권한이 허용되어 있습니다.") }
        let history = previouslyGranted
            ? "이전에 허용되었지만 현재 실행 중인 앱의 권한 확인은 거부 상태입니다. 권한 해제·앱 교체 등 원인은 이 확인만으로 구분할 수 없습니다. "
            : "현재 실행 중인 앱에 손쉬운 사용 권한이 없습니다. "
        return Finding(severity: .error, detail: history + "시스템 설정에서 앱 경로와 허용 상태를 확인하세요. 권한 초기화는 자동으로 실행하지 않습니다.")
    }

    static func inputMonitoring(granted: Bool) -> Finding {
        Finding(severity: granted ? .ok : .warning, detail: granted
            ? "입력 모니터링 사전 확인이 허용 상태입니다."
            : "입력 모니터링 사전 확인이 거부 상태입니다. 장치 식별이나 이벤트 수신이 안 되면 입력 모니터링 설정을 확인하세요. 이 결과만으로 전체 입력 실패를 단정하지 않습니다.")
    }

    static func eventTap(_ snapshot: TapSnapshot) -> Finding {
        guard snapshot.isRunning else {
            return Finding(severity: .information, detail: "인터셉터가 정지되어 있어 이벤트 수신을 확인하지 않습니다.")
        }
        guard snapshot.exists, snapshot.isValid else {
            return Finding(severity: .error, detail: "인터셉터 실행 상태와 달리 유효한 이벤트 탭이 없습니다. 권한을 확인한 뒤 엔진을 다시 시작하세요.")
        }
        guard snapshot.isEnabled else {
            return Finding(severity: .warning, detail: "이벤트 탭은 유효하지만 현재 비활성 상태입니다. 자동 복구 후 다시 진단하고, 계속되면 엔진을 다시 시작하세요.")
        }
        return Finding(severity: .ok, detail: "이벤트 탭이 유효하고 활성 상태입니다. 전환 경로별 관찰 결과는 아래 항목에서 확인하세요.")
    }

    static func secureInput(enabled: Bool, localSwitchActive: Bool) -> Finding {
        guard enabled else { return Finding(severity: .ok, detail: "현재 보안 입력이 꺼져 있습니다.") }
        guard localSwitchActive else {
            return Finding(severity: .information, detail: "현재 Mac에서 보안 입력이 켜져 있습니다.")
        }
        return Finding(severity: .warning, detail: "보안 입력 중에는 WinMac Key가 Mac 한영 키를 처리하지 않습니다. 지금 전환하려면 macOS 메뉴 막대의 입력 메뉴에서 언어를 선택하세요. 암호 입력을 끝낸 앱이 뒤에서도 보안 입력을 유지할 수 있습니다. 계속되면 그 앱의 작업을 저장하고 정상 종료한 뒤 다시 진단하세요.")
    }

    /// TIS selection is an observation, not an acknowledgement from the focused text client.
    static func selectedInputSource(name: String?, id: String?) -> Finding {
        let sourceName = name.flatMap { $0.isEmpty ? nil : $0 } ?? "이름 확인 불가"
        let sourceID = id.flatMap { $0.isEmpty ? nil : $0 } ?? "ID 확인 불가"
        return Finding(severity: .information,
                       detail: "진단 시 선택된 Mac 입력 소스: \(sourceName) (\(sourceID)). 이 정보는 선택 상태만 나타냅니다. 앱 입력창의 한글 조합·실제 출력과 VDI 내부 입력 언어는 확인하지 않았습니다. '한' 표시만으로 한글 입력 성공을 판정하지 않습니다.")
    }

    static func observedInput(_ snapshot: TapSnapshot, now: UInt64) -> Finding {
        guard snapshot.isRunning else {
            return Finding(severity: .information, detail: "엔진을 켠 뒤 일반 키와 한/영 전환 키를 눌러 수신을 확인하세요.")
        }
        guard let event = snapshot.observation.lastEventUptime else {
            return Finding(severity: .information, detail: "이번 엔진 시작 이후 입력을 아직 관찰하지 못했습니다. 입력하지 않은 상태는 고장이 아닙니다. 일반 키와 한/영 전환 키를 누른 뒤 진단을 다시 실행하세요.")
        }
        let eventAge = seconds(since: event, now: now)
        let trigger = snapshot.observation.lastTriggerUptime.map {
            "F16 누름: \(seconds(since: $0, now: now))초 전."
        } ?? "F16 누름: 아직 관찰되지 않음. 전환 키를 눌러 확인하세요."
        return Finding(severity: snapshot.observation.lastTriggerUptime == nil ? .information : .ok,
                       detail: "최근 입력: \(eventAge)초 전. \(trigger) 앱 자체 합성 이벤트는 제외합니다. 이 기록은 로컬/VDI 언어 전환 성공을 보장하지 않습니다.")
    }

    private static func seconds(since uptime: UInt64, now: UInt64) -> UInt64 {
        now >= uptime ? (now - uptime) / 1_000_000_000 : 0
    }
}
