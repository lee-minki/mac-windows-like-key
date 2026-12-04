import SwiftUI

private enum SettingsSection: String, CaseIterable, Identifiable {
    case general = "일반"
    case layout = "키보드 레이아웃"
    case profiles = "프로필"
    case debug = "디버그"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .general: "slider.horizontal.3"
        case .layout: "keyboard"
        case .profiles: "rectangle.stack"
        case .debug: "waveform.path.ecg"
        }
    }
}

struct DashboardView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.openWindow) var openWindow
    @AppStorage(ScrollDirection.mouseKey) private var reverseMouse = true
    @AppStorage(ScrollDirection.trackpadKey) private var reverseTrackpad = false
    @State private var selectedSection: SettingsSection = .general
    @State private var nativeShortcutConfigured = false

    /// 키보드 바인딩 capture sheet 가 띄워질 대상 프로필.
    /// nil 이면 sheet 닫힘. 키보드 바인딩 UX 의 핵심 state.
    @State private var bindingTargetProfile: SavedKeyboardProfile?

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    WorkspaceIcon(symbol: "command", tint: .accentColor, size: 31)
                    Text("WinMac Key").font(.headline)
                }
                .padding(.leading, 14)
                .padding(.top, 18)

                WorkspaceSidebarItems(items: SettingsSection.allCases, selection: selectedSection,
                                      title: \.rawValue, symbol: \.symbol) { selectedSection = $0 }
                Spacer()

                Button {
                    openWindow(id: "help-window")
                } label: {
                    Label("도움말", systemImage: "book")
                }
                .buttonStyle(.borderless)
                .padding(15)
            }
            .frame(width: 164)
            .background(.regularMaterial)

            Divider()

            // Keep the mapping wizard and profile list mounted when navigating away.
            ZStack {
                page(.general) { generalTab }
                page(.layout) {
                    ScrollView {
                        ModifierLayoutView()
                            .padding(4)
                            .workspacePanel()
                            .padding(20)
                    }
                }
                page(.profiles) { profilesTab }
                page(.debug) { ScrollView { debugTab } }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 780, minHeight: 510)
        .sheet(item: $appState.firstSeenKeyboardCandidate) { device in
            FirstSeenKeyboardPromptView(device: device)
                .environmentObject(appState)
        }
    }
    
    private func page<Content: View>(_ section: SettingsSection, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            WorkspaceHeading(title: section.rawValue)
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
            Divider()
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .opacity(selectedSection == section ? 1 : 0)
        .disabled(selectedSection != section)
        .allowsHitTesting(selectedSection == section)
        .accessibilityHidden(selectedSection != section)
    }

    private var generalTab: some View {
        ScrollView {
            VStack(spacing: 12) {
                InputStatusCard()

                cardView(title: "입력 엔진", icon: "power") {
                    HStack {
                        Label(appState.isEngineRunning ? "실행 중" : "중지됨",
                              systemImage: appState.isEngineRunning ? "checkmark.circle.fill" : "pause.circle")
                            .foregroundStyle(appState.isEngineRunning ? Color.accentColor : .secondary)
                        Spacer()
                        Toggle("입력 엔진", isOn: Binding(
                            get: { appState.isEngineRunning }, set: { _ in appState.toggleEngine() }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }
                    Divider()
                    debugRow("기본 전환 키", value: "Right Command")
                    Toggle("Mac에서 시스템 한영 전환키(F17) 사용", isOn: $appState.nativeLocalInputSourceKey)
                    if appState.nativeLocalInputSourceKey {
                        nativeShortcutSetup
                    }
                    debugRow("VDI 기본 전달 키", value: "F16")
                    debugRow(appState.nativeLocalInputSourceKey ? "앱이 처리한 전환 횟수" : "전환 횟수", value: "\(appState.stateManager.switchCount)회")
                    debugRow("평균 엔진 처리 시간", value: String(format: "%.2f ms", appState.keyInterceptor.averageLatencyMs))
                }

                cardView(title: "키보드와 스크롤", icon: "keyboard") {
                    debugRow("현재 앱", value: appState.contextManager.currentAppName.isEmpty ? "—" : appState.contextManager.currentAppName)
                    Button("키보드 레이아웃 편집") { selectedSection = .layout }
                    Divider()
                    Toggle("마우스 휠 방향 반전", isOn: $reverseMouse)
                    Toggle("트랙패드 스크롤 방향 반전", isOn: $reverseTrackpad)
                    Text("엔진이 켜져 있을 때 선택한 입력의 스크롤 방향을 macOS 설정과 반대로 바꿉니다.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                // Startup Card
                cardView(title: "시작 및 업데이트", icon: "arrow.clockwise.circle") {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("로그인 시 자동 실행")
                                    .font(.subheadline)
                                Text(appState.launchAtLoginService.statusDetail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Toggle("로그인 시 자동 실행", isOn: Binding(
                                get: { appState.launchAtLoginService.isEnabled },
                                set: { appState.launchAtLoginService.setEnabled($0) }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                        }

                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("앱 실행 후 엔진 자동 시작")
                                    .font(.subheadline)
                                Text("재부팅 후 바로 Right Command 전환을 쓰려면 함께 켜두세요. 손쉬운 사용 권한이 없으면 시작만 보류됩니다.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Toggle("앱 실행 후 엔진 자동 시작", isOn: $appState.startEngineOnAppLaunch)
                                .labelsHidden()
                            .toggleStyle(.switch)
                        }

                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("새 버전 자동 확인")
                                    .font(.subheadline)
                                Text("실행할 때 GitHub의 최신 정식 릴리스를 확인합니다. 설치 전에는 다시 확인합니다.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Toggle("새 버전 자동 확인", isOn: Binding(
                                get: { appState.updateService.autoCheckEnabled },
                                set: { appState.updateService.autoCheckEnabled = $0 }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                        }

                        if appState.launchAtLoginService.requiresApproval || appState.launchAtLoginService.shouldShowSettingsButton {
                            Button("로그인 항목 설정 열기") {
                                appState.launchAtLoginService.openLoginItemsSettings()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                        }
                    }
                }
                
                // Permission Status
                if !appState.hasAccessibilityPermission {
                    cardView(title: "손쉬운 사용 권한", icon: "exclamationmark.triangle.fill") {
                        VStack(spacing: 12) {
                            Text("손쉬운 사용 권한이 필요합니다")
                                .foregroundStyle(.orange)
                             
                            Button("손쉬운 사용 설정 열기") {
                                appState.permissionService.openAccessibilitySettings()
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }
                
                // Reset Card
                cardView(title: "초기화", icon: "arrow.counterclockwise") {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("모든 설정을 기본값으로 되돌립니다.\n엔진이 정지되고, 저장된 프로필이 삭제됩니다.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        
                        HStack(spacing: 8) {
                            Image(systemName: "info.circle")
                                .foregroundStyle(.blue)
                            Text("Accessibility 권한은 시스템 설정에서 직접 해제해야 합니다.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        
                        Button(role: .destructive) {
                            appState.showResetConfirmation = true
                        } label: {
                            Label("설정 초기화", systemImage: "trash")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            .padding(20)
        }
        .confirmationDialog(
            "정말 초기화하시겠습니까?",
            isPresented: $appState.showResetConfirmation,
            titleVisibility: .visible
        ) {
            Button("초기화", role: .destructive) {
                appState.resetAll()
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text("엔진이 정지되고 모든 프로필이 기본값으로 복원됩니다. 이 작업은 되돌릴 수 없습니다.")
        }
    }
    
    // MARK: - Profiles Tab

    private var nativeShortcutSetup: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(nativeShortcutConfigured ? "다음 입력 소스 단축키에 F17 등록됨" : "다음 입력 소스 단축키에 F17 등록 필요",
                  systemImage: nativeShortcutConfigured ? "checkmark.circle" : "exclamationmark.triangle")
                .foregroundStyle(nativeShortcutConfigured ? Color.green : Color.orange)
            if !nativeShortcutConfigured {
                Text(NativeInputSourceShortcut.setup)
                Button("키보드 설정 열기") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            if appState.inputRouteWarning == nil {
                Text("F17을 등록하면 오른쪽 Command로 활성화된 Mac 입력 소스를 차례로 선택합니다. 등록 전에는 평소처럼 WinMac Key가 전환합니다.")
            }
            Text("되돌리려면 이 옵션을 끄고 시스템 설정의 ‘다음 소스 선택’을 원래 단축키와 체크 상태로 복원하세요.")
                .foregroundStyle(.secondary)
            Button("등록 상태 다시 확인") {
                nativeShortcutConfigured = NativeInputSourceShortcut.isConfigured
                appState.refreshActiveProfileForCurrentContext()
            }
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { nativeShortcutConfigured = NativeInputSourceShortcut.isConfigured }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            nativeShortcutConfigured = NativeInputSourceShortcut.isConfigured
        }
    }

    private var profilesTab: some View {
        VStack(spacing: 0) {
            // Current foreground app context
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("현재 앱")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(appState.contextManager.currentAppName.isEmpty
                         ? "-" : appState.contextManager.currentAppName)
                        .font(.subheadline)
                }
                Spacer()
                Text(appState.contextManager.currentBundleId)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor))

            // Current keyboard device context
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("마지막 입력 키보드")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(appState.lastActiveKeyboard?.displayName ?? "-")
                        .font(.subheadline)
                }
                Spacer()
                if let device = appState.lastActiveKeyboard {
                    Text(device.matchingKey)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            if appState.profileStore.profiles.isEmpty {
                ContentUnavailableView {
                    Label("저장된 프로필이 없습니다", systemImage: "keyboard")
                } actions: {
                    Button("키보드 레이아웃 열기") { selectedSection = .layout }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(appState.profileStore.profiles) { profile in
                        savedProfileRow(profile)
                    }
                }
                .listStyle(.inset)
            }
        }
        .sheet(item: $bindingTargetProfile) { target in
            // 같은 디바이스에 이미 바인딩된 다른 프로필이 있는지 검사 (충돌 경고용).
            // BindingCaptureView 가 캡처된 디바이스와 비교해 충돌 시 안내.
            // 여기서는 일단 default 로 nil 전달, view 가 캡처 시 실시간으로 다시 검사하지만
            // 정적으로 미리 알려주려면 candidate 가 정해진 후가 자연스러움. 그래서 view 내부 처리.
            KeyboardBindingCaptureView(
                appState: appState,
                profileName: target.name,
                existingBindingOnSameDevice: nil, // 동적으로 view 가 검사
                onConfirm: { identifier in
                    // Store transfers any existing VID:PID binding atomically.
                    var updated = target
                    updated.deviceIdentifier = identifier
                    appState.profileStore.update(updated)
                    bindingTargetProfile = nil
                },
                onCancel: {
                    bindingTargetProfile = nil
                }
            )
        }
    }

    private func savedProfileRow(_ profile: SavedKeyboardProfile) -> some View {
        let isDeviceScoped = profile.deviceIdentifier != nil
        let isGlobalActive = !isDeviceScoped && appState.activeMappingProfileId == profile.id.uuidString
        let isLastUsedDevice = profile.deviceIdentifier.map {
            $0.vendorId == appState.lastActiveKeyboard?.vendorId
                && $0.productId == appState.lastActiveKeyboard?.productId
        } ?? false

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(profile.name)
                    .font(.headline)

                Text(profile.legendStyle.title)
                    .font(.caption2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.gray.opacity(0.15))
                    .clipShape(RoundedRectangle(cornerRadius: 4))

                if isDeviceScoped {
                    Text(isLastUsedDevice ? "마지막 입력" : "장치별 적용")
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background((isLastUsedDevice ? Color.green : Color.purple).opacity(0.2))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                } else if isGlobalActive {
                    Text("전체 적용 중")
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.green.opacity(0.2))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }

                Spacer()

                Button(isDeviceScoped ? "자동 적용" : (isGlobalActive ? "적용 중" : "전체 적용")) {
                    appState.applyProfile(profile)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isDeviceScoped || isGlobalActive)

                Button {
                    appState.deleteProfileSafely(profile)
                } label: {
                    Image(systemName: "trash")
                        .foregroundColor(.red)
                }
                .accessibilityLabel("\(profile.name) 삭제")
                .buttonStyle(.borderless)
                .controlSize(.small)
            }

            Text(profile.summary)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(3)

            // Bundle ID assignment for per-app auto-switching
            HStack(spacing: 8) {
                Image(systemName: "app.badge")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if let bundleId = profile.bundleId {
                    Text(bundleId)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.blue)

                    Button {
                        var updated = profile
                        updated.bundleId = nil
                        appState.profileStore.update(updated)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("앱 연결 해제")
                    .controlSize(.mini)
                } else {
                    Button {
                        var updated = profile
                        updated.bundleId = appState.contextManager.currentBundleId
                        appState.profileStore.update(updated)
                    } label: {
                        Label("현재 앱 연결", systemImage: "plus.circle")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(appState.contextManager.currentBundleId.isEmpty)
                }
            }

            // Keyboard device assignment for per-device auto-switching
            HStack(spacing: 8) {
                Image(systemName: "keyboard")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if let device = profile.deviceIdentifier {
                    Text(device.displayName)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.purple)

                    Button {
                        var updated = profile
                        updated.deviceIdentifier = nil
                        appState.profileStore.update(updated)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("키보드 연결 해제")
                    .controlSize(.mini)
                } else {
                    Button {
                        // v1.3.6: Press-to-bind UX — sheet 열어 명시적으로 키 캡처.
                        // 기존 "직전 active device 자동 사용" 의 모호함 해소.
                        bindingTargetProfile = profile
                    } label: {
                        Label("키보드 연결…", systemImage: "keyboard.badge.ellipsis")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
        }
        .padding(.vertical, 4)
    }
    
    // MARK: - Debug Tab
    
    private var debugTab: some View {
        VStack(spacing: 16) {
            cardView(title: "시스템 상태", icon: "cpu") {
                VStack(alignment: .leading, spacing: 8) {
                    debugRow("손쉬운 사용", value: appState.hasAccessibilityPermission ? "허용됨" : "권한 필요")
                    debugRow("입력 엔진", value: appState.isEngineRunning ? "실행 중" : "중지됨")
                    debugRow("총 이벤트 수", value: "\(appState.keyInterceptor.totalEventCount)")
                    debugRow("평균 엔진 처리 시간", value: String(format: "%.3f ms", appState.keyInterceptor.averageLatencyMs))
                    debugRow("현재 앱", value: appState.contextManager.currentBundleId)
                    debugRow("활성 키보드", value: appState.lastActiveKeyboard?.displayName ?? "-")
                    debugRow("연결된 키보드", value: "\(appState.keyboardDeviceManager.connectedKeyboards.count)개")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            cardView(title: "연결된 키보드", icon: "keyboard") {
                if appState.keyboardDeviceManager.connectedKeyboards.isEmpty {
                    Text("감지된 키보드 없음")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(appState.keyboardDeviceManager.connectedKeyboards, id: \.matchingKey) { device in
                            HStack {
                                Image(systemName: device.isInternal ? "laptopcomputer" : "keyboard")
                                    .foregroundStyle(.secondary)
                                Text(device.displayName)
                                    .font(.system(.caption, design: .monospaced))
                                Spacer()
                                Text(device.matchingKey)
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                if appState.lastActiveKeyboard == device {
                                    Text("마지막 입력")
                                        .font(.caption2)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(.green.opacity(0.2))
                                        .clipShape(RoundedRectangle(cornerRadius: 3))
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            
            Spacer()
            
            Button("Event Viewer 열기") {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "event-viewer")
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(20)
    }
    
    private func debugRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.system(.body, design: .monospaced))
        }
    }
    
    // MARK: - Card View Helper
    
    private func cardView<Content: View>(
        title: String,
        icon: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                WorkspaceIcon(symbol: icon, tint: .accentColor, size: 26)
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
            }
            content()
        }
        .padding(15)
        .workspacePanel()
    }
}

#Preview {
    DashboardView()
        .environmentObject(AppState())
}
