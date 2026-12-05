import SwiftUI
import AppKit

// MARK: - Setup Check (v1.4.1)
//
// 신규 맥 / 첫 실행에서 막히기 쉬운 환경 설정을 한곳에서 점검·안내한다.
// - 손쉬운 사용 / 입력 모니터링 권한 (없으면 핵심 기능 동작 안 함)
// - Caps Lock → ABC 입력 소스 전환 (SymbolicHotKey 162) 켜짐 → 대소문자 토글 막힘
// - "이전 입력 소스 선택" ⌃Space (SymbolicHotKey 60) 꺼짐 → 한/영 합성 실패 가능
//
// 직접 끄지 못하는 시스템 설정(Caps Lock·단축키)은 감지 후 안내 + 설정 열기 버튼만 제공한다.

struct SetupIssue: Identifiable {
    enum Kind { case accessibility, inputMonitoring, capsLockSwitch, inputSourceShortcut, nativeInputSourceShortcut }
    enum Severity { case critical, warning }

    var id: Kind { kind }
    let kind: Kind
    let title: String
    let detail: String
    let actionTitle: String
    let severity: Severity
}

enum SetupCheckService {
    /// 현재 환경의 미해결 설정 이슈. 비어 있으면 모두 정상.
    @MainActor
    static func detectIssues(using permissions: PermissionService) -> [SetupIssue] {
        var issues: [SetupIssue] = []

        if !permissions.checkAccessibilityPermission() {
            issues.append(SetupIssue(
                kind: .accessibility,
                title: "손쉬운 사용 권한 필요",
                detail: "키 입력을 가로채 한/영 전환·매핑을 적용하려면 손쉬운 사용 권한이 필요합니다. 이 권한이 없으면 프로필 위자드에서 Ctrl/Opt/Cmd 도 인식되지 않습니다.",
                actionTitle: "권한 요청 / 설정 열기",
                severity: .critical
            ))
        }

        if !permissions.checkInputMonitoringPermission() {
            issues.append(SetupIssue(
                kind: .inputMonitoring,
                title: "입력 모니터링 권한 필요",
                detail: "연결된 키보드와 Fn(🌐) 키를 감지하려면 입력 모니터링 권한이 필요합니다.",
                actionTitle: "설정 열기",
                severity: .critical
            ))
        }

        if isSymbolicHotKeyEnabled(162) {
            issues.append(SetupIssue(
                kind: .capsLockSwitch,
                title: "Caps Lock이 한/영 전환으로 설정됨",
                detail: "macOS 설정상 Caps Lock이 입력 소스 전환으로 동작해 대소문자 토글이 안 됩니다. 시스템 설정 → 키보드 → 입력 소스 → ‘모든 입력 소스’에서 ‘Caps Lock 키로 ABC 입력 소스 전환’을 끄세요. (한/영 전환은 Right Command가 담당합니다.)",
                actionTitle: "키보드 설정 열기",
                severity: .warning
            ))
        }

        if UserDefaults.standard.bool(forKey: "nativeLocalInputSourceKey") && !NativeInputSourceShortcut.isConfigured {
            issues.append(SetupIssue(
                kind: .nativeInputSourceShortcut,
                title: "Mac 시스템 전환키(F17) 등록 필요",
                detail: NativeInputSourceShortcut.setup,
                actionTitle: "키보드 설정 열기",
                severity: .warning
            ))
        }

        if isSymbolicHotKeyExplicitlyDisabled(60) {
            issues.append(SetupIssue(
                kind: .inputSourceShortcut,
                title: "‘이전 입력 소스 선택’ 단축키 꺼짐",
                detail: "‘이전 입력 소스 선택’을 Control+Space로 지정하면 WinMac Key가 Chrome·Apple Music·App Store의 일반 입력에서 전환을 확인합니다. 이 단축키가 꺼져 있으면 등록된 F17은 macOS가 처리합니다. 기본 전환 방식과 Mac 화면 공유에도 Control+Space가 쓰입니다.",
                actionTitle: "키보드 설정 열기",
                severity: .warning
            ))
        }

        return issues
    }

    private static func symbolicHotKeys() -> [String: Any]? {
        UserDefaults.standard
            .persistentDomain(forName: "com.apple.symbolichotkeys")?["AppleSymbolicHotKeys"] as? [String: Any]
    }

    /// enabled == true 인지 (키 부재 시 false).
    private static func isSymbolicHotKeyEnabled(_ id: Int) -> Bool {
        guard let entry = symbolicHotKeys()?[String(id)] as? [String: Any],
              let enabled = entry["enabled"] as? Bool else { return false }
        return enabled
    }

    /// 명시적으로 enabled == false 인지 (키 부재/true 면 false — 기본값은 켜짐으로 간주).
    private static func isSymbolicHotKeyExplicitlyDisabled(_ id: Int) -> Bool {
        guard let entry = symbolicHotKeys()?[String(id)] as? [String: Any],
              let enabled = entry["enabled"] as? Bool else { return false }
        return !enabled
    }
}

// MARK: - Setup Check Panel (첫 실행 점검 패널)

struct SetupCheckView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var issues: [SetupIssue] = []
    @State private var hasChecked = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                WorkspaceIcon(symbol: "checklist", tint: .teal, size: 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text("설정 점검").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text("키보드 권한과 입력 소스 단축키를 확인합니다.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(22)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !hasChecked {
                        ProgressView("점검 중")
                    } else if issues.isEmpty {
                        allClear
                    } else {
                        Text("확인할 항목 \(issues.count)개").font(.headline)
                        ForEach(issues) { issueRow($0) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            Divider()
            footer.padding(14).background(.bar)
        }
        .frame(minWidth: 520, minHeight: 390)
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    private func issueRow(_ issue: SetupIssue) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: issue.severity == .critical ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(issue.severity == .critical ? .red : .orange)
                .font(.title3)
            VStack(alignment: .leading, spacing: 4) {
                Text(issue.title).font(.headline)
                Text(issue.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(issue.actionTitle) { perform(issue) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var allClear: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title).foregroundStyle(.green).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text("점검을 마쳤습니다").font(.headline)
                Text(appState.profileStore.profiles.isEmpty
                     ? "한영 전환부터 시작하거나 키보드에 맞는 프로필을 직접 만드세요."
                     : "등록한 프로필과 키보드 설정은 설정 창에서 확인할 수 있습니다.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    private var footer: some View {
        HStack {
            Button { refresh() } label: { Label("다시 점검", systemImage: "arrow.clockwise") }
                .buttonStyle(.bordered)
            Button { appState.relaunch() } label: { Label("앱 다시 시작", systemImage: "arrow.clockwise.circle") }
                .buttonStyle(.bordered)
                .help("권한을 바꾼 뒤 적용이 안 되면 누르세요. macOS '종료하고 다시 열기'가 메뉴바 앱을 재실행 못 하는 문제를 우회합니다.")
            Spacer()
            if hasChecked && issues.isEmpty {
                if appState.profileStore.profiles.isEmpty {
                    // 엔진은 프로필 ≥1 이어야 켜진다. 두 가지 시작 경로 제공.
                    SettingsLink {
                        Label("직접 프로필 만들기", systemImage: "slider.horizontal.3")
                    }
                    .buttonStyle(.bordered)
                    Button {
                        appState.createKoreanOnlyProfile()
                        appState.toggleEngine()
                        dismiss()
                    } label: {
                        Label("한/영 전환만 시작", systemImage: "bolt.fill")
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    SettingsLink {
                        Label("프로필 / 설정 열기", systemImage: "person.crop.rectangle.stack")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private func refresh() {
        appState.checkPermissions()
        issues = SetupCheckService.detectIssues(using: appState.permissionService)
        hasChecked = true
        // 입력 모니터링이 부여됐으면 그때 키보드 감지 시작 (init 에서 미리 안 열어 프롬프트 순서 보호)
        appState.beginKeyboardMonitoringIfPermitted()
    }

    private func perform(_ issue: SetupIssue) {
        switch issue.kind {
        case .accessibility:
            appState.permissionService.requestAccessibilityPermission(openSettings: true)
        case .inputMonitoring:
            appState.permissionService.requestInputMonitoringPermission()
        case .capsLockSwitch, .inputSourceShortcut, .nativeInputSourceShortcut:
            openKeyboardSettings()
        }
    }

    private func openKeyboardSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - First Run (첫 실행 환영 + 라이선스 1회 동의)

struct FirstRunView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 14) {
                        WorkspaceIcon(symbol: "command", tint: .teal, size: 46)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("WinMac Key 시작하기").font(.title.bold())
                                .accessibilityAddTraits(.isHeader)
                            Text("오른쪽 Command로 한글과 영어를 오가세요.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        introRow("keyboard", "내장 키보드와 외장 키보드에 각각 맞는 프로필 적용")
                        introRow("display.2", "Horizon에서는 F16을 원격 Windows에 전달")
                        introRow("checklist", "설정 점검에서 손쉬운 사용과 입력 모니터링 권한 확인")
                    }
                    .padding(14)
                    .background(.teal.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))

                    VStack(alignment: .leading, spacing: 5) {
                        Text("이용 안내").font(.headline)
                        Text("WinMac Key는 MIT 라이선스로 제공됩니다. ‘동의하고 시작’을 누르면 라이선스와 이용 안내에 동의하게 됩니다.")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let url = URL(string: "https://github.com/lee-minki/mac-windows-like-key/blob/main/LICENSE") {
                            Link("MIT 라이선스 읽기", destination: url)
                        }
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Button("나중에") { dismiss() }
                    .buttonStyle(.bordered)
                Spacer()
                Button("동의하고 시작") {
                    appState.hasCompletedFirstRun = true
                    dismiss()
                    // 이어서 권한·환경 점검 안내
                    let issues = SetupCheckService.detectIssues(using: appState.permissionService)
                    if !issues.isEmpty {
                        openWindow(id: "setup-window")
                        NSApp.activate(ignoringOtherApps: true)
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(14).background(.bar)
        }
        .frame(minWidth: 500, minHeight: 380)
    }

    private func introRow(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(.teal).frame(width: 20).accessibilityHidden(true)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Move to Applications (설치 콤보, v1.5.0)
//
// DMG/다운로드/데스크탑처럼 /Applications 밖에서 처음 실행되면 응용 프로그램 폴더로
// 옮기도록 제안한다 (LetsMove 패턴). 비파괴적: 원본은 자동 삭제하지 않고, 어떤 실패에도
// 조용히 무시하고 기존 위치에서 계속 동작한다.
enum ApplicationMover {
    @MainActor
    static func offerMoveToApplicationsIfNeeded() {
        let fm = FileManager.default
        let bundleURL = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let path = bundleURL.path

        // 이미 응용 프로그램 폴더면 종료
        let userApps = (NSHomeDirectory() as NSString).appendingPathComponent("Applications")
        if path.hasPrefix("/Applications/") || path.hasPrefix(userApps + "/") { return }

        // 정확히 'DMG/다운로드/데스크탑에서 실행' 경우에만 제안 (개발/임시 빌드 false-positive 방지)
        let downloads = (NSHomeDirectory() as NSString).appendingPathComponent("Downloads")
        let desktop = (NSHomeDirectory() as NSString).appendingPathComponent("Desktop")
        let shouldOffer = path.hasPrefix("/Volumes/")
            || path.hasPrefix(downloads + "/")
            || path.hasPrefix(desktop + "/")
        let destURL = SingleInstanceGuard.canonicalBundleURL
        guard shouldOffer, !fm.fileExists(atPath: destURL.path),
              (try? UpdateInstaller.verifySignature(of: bundleURL)) != nil else { return }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "응용 프로그램 폴더로 이동할까요?"
        alert.informativeText = "WinMac Key가 응용 프로그램 폴더 밖에서 실행되고 있습니다. /Applications로 옮기면 권한·자동 시작·업데이트가 안정적으로 동작합니다."
        alert.addButton(withTitle: "응용 프로그램으로 이동")
        alert.addButton(withTitle: "나중에")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        do {
            try fm.copyItem(at: bundleURL, to: destURL)

            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: destURL, configuration: config) { _, error in
                if let error {
                    LogService.shared.warning("Relaunch from /Applications failed: \(error.localizedDescription)", category: "App")
                    return
                }
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
            LogService.shared.info("Moved app to /Applications and relaunched", category: "App")
        } catch {
            LogService.shared.warning("Move to /Applications failed: \(error.localizedDescription)", category: "App")
        }
    }
}

#Preview("Setup Check") {
    SetupCheckView()
        .environmentObject(AppState())
}

#Preview("First Run") {
    FirstRunView()
        .environmentObject(AppState())
}
