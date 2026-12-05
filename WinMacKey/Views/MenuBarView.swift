import SwiftUI
import Carbon.HIToolbox

struct MenuBarView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        ViewThatFits(in: .vertical) {
            menuContent.fixedSize(horizontal: false, vertical: true)
            ScrollView { menuContent }
        }
        .frame(width: 334)
        .frame(maxHeight: max(240, (NSScreen.main?.visibleFrame.height ?? 760) - 52))
        .onAppear { appState.checkForDuplicateInstallations() }
        .sheet(item: $appState.firstSeenKeyboardCandidate) { device in
            FirstSeenKeyboardPromptView(device: device)
                .environmentObject(appState)
        }
        .confirmationDialog("설정을 초기화할까요?", isPresented: $appState.showResetConfirmation) {
            Button("초기화", role: .destructive) { appState.resetAll() }
            Button("취소", role: .cancel) {}
        } message: {
            Text("엔진이 정지되고 모든 프로필이 기본값으로 복원됩니다.")
        }
    }

    private var menuContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                WorkspaceIcon(symbol: "command", tint: .accentColor, size: 28)
                Text("WinMac Key").font(.system(size: 15, weight: .bold))
                Spacer()
                Text("v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—")")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 12)

            InputStatusCard().padding(.horizontal, 11)

            if appState.isEngineRunning && !appState.isVdiMode && appState.inputRouteWarning == nil {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    if appState.keyInterceptor.inputSourceHIDKeyCode == Int64(kVK_F16) && IsSecureEventInputEnabled() {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("보안 입력 중 · 한영 키 일시 중지", systemImage: "lock.fill")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.orange)
                            Text("지금 전환하려면 macOS 메뉴 막대의 입력 메뉴에서 언어를 선택하세요.")
                                .font(.caption)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 15)
                        .padding(.top, 10)
                    }
                }
            }

            if !appState.duplicateInstallations.isEmpty {
                duplicateInstallSection
            }
            if appState.hasAccessibilityPermission {
                engineControls
            } else {
                permissionWarningSection
            }

            Divider()
            VStack(spacing: 1) {
                MenuAction(title: "설정", icon: "slider.horizontal.3", shortcut: "⌘,") {
                    NSApp.activate(ignoringOtherApps: true)
                    openSettings()
                }
                .keyboardShortcut(",", modifiers: .command)
                if appState.hasAccessibilityPermission {
                    MenuAction(title: "Event Viewer", icon: "waveform.path.ecg") { open("event-viewer") }
                    MenuAction(title: "로그 뷰어", icon: "list.bullet.rectangle") { open("log-window") }
                }
                MenuAction(title: "도움말", icon: "book") { open("help-window") }
                MenuAction(title: "설정 점검", icon: "checklist") { open("setup-window") }
                MenuAction(title: "Doctor · 진단 및 복구", icon: "stethoscope") { open("doctor-window") }
                MenuAction(title: "업데이트 확인", icon: "arrow.triangle.2.circlepath",
                           detail: appState.updateService.updateAvailable ? "새 버전" : nil) { open("update-window") }
            }
            .padding(7)

            Divider()
            HStack {
                Menu {
                    Toggle("로그인 시 자동 실행", isOn: Binding(
                        get: { appState.launchAtLoginService.isEnabled },
                        set: { appState.launchAtLoginService.setEnabled($0) }
                    ))
                    Divider()
                    Button("설정 초기화…", role: .destructive) { appState.showResetConfirmation = true }
                } label: {
                    Label("추가 옵션", systemImage: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Spacer()
                Button("종료") { NSApp.terminate(nil) }
                    .keyboardShortcut("q", modifiers: .command)
                    .controlSize(.small)
                    .accessibilityLabel("WinMac Key 종료")
            }
            .font(.callout)
            .padding(.horizontal, 15)
            .padding(.vertical, 8)
        }
    }

    private func open(_ id: String) {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: id)
    }

    private var engineControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            Toggle(isOn: Binding(get: { appState.isEngineRunning }, set: { _ in appState.toggleEngine() })) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(appState.isEngineRunning ? Color.accentColor : .secondary)
                        .frame(width: 7, height: 7)
                    Text(appState.isEngineRunning ? "입력 엔진 실행 중" : "입력 엔진 중지됨")
                        .font(.callout.weight(.medium))
                    Spacer()
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(appState.profileStore.profiles.isEmpty)

            if appState.profileStore.profiles.isEmpty {
                Text("설정에서 키보드 프로필을 먼저 만드세요.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if appState.isEngineRunning {
                HStack {
                    if appState.inputRouteWarning == nil && appState.keyInterceptor.inputSourceHIDKeyCode == Int64(kVK_F17) {
                        Text("F17 · 앱 처리 요청 \(appState.stateManager.switchCount)회")
                            .help(NativeInputSourceShortcut.routingDescription)
                    } else {
                        Text("앱 처리 요청 \(appState.stateManager.switchCount)회")
                    }
                    Spacer()
                    Text(String(format: "엔진 처리 %.2f ms", appState.keyInterceptor.averageLatencyMs))
                        .help("최근 키 이벤트 최대 100개의 평균 엔진 처리 시간")
                }
                .monospacedDigit()
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }

    private var permissionWarningSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            let isStale = appState.permissionService.isStaleGrantDetected

            Label(isStale ? "현재 앱의 권한을 확인해주세요" : "권한이 필요합니다",
                  systemImage: isStale ? "exclamationmark.shield.fill" : "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(.orange)

            if !appState.hasAccessibilityPermission {
                Text(isStale
                     ? "이전에 허용되었지만 현재 권한 확인은 거부 상태입니다. 먼저 시스템 설정에서 앱 경로와 허용 상태를 확인하세요. 원인은 이 확인만으로 알 수 없으며, 권한 초기화는 필요할 때만 선택하세요."
                     : "손쉬운 사용 권한을 허용해주세요")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if isStale {
                    HStack(spacing: 6) {
                        // Primary: 클립보드 복사 (안전, side effect 없음)
                        Button("명령 복사") {
                            appState.permissionService.copyTccutilCommandToClipboard()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        // Secondary: 자동 실행 — confirmation dialog 후에만 동작
                        Button("터미널에서 실행…") {
                            appState.permissionService.confirmAndRunTccutilReset()
                        }
                        .controlSize(.small)
                    }

                    Text(appState.permissionService.tccutilResetCommand)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .textSelection(.enabled)
                }

                Group {
                    if isStale {
                        Button("손쉬운 사용 설정 열기") {
                            appState.permissionService.openAccessibilitySettings()
                        }
                        .buttonStyle(.bordered)
                    } else {
                        Button("손쉬운 사용 설정 열기") {
                            appState.permissionService.openAccessibilitySettings()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .controlSize(.small)
            }
        }
        .padding(12)
    }

    private var duplicateInstallSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("WinMac Key가 \(appState.duplicateInstallations.count + 1)곳에 설치됨",
                  systemImage: "square.on.square.dashed")
                .font(.subheadline)
                .foregroundStyle(.orange)

            Text("권한·업데이트가 꼬일 수 있어 한 곳에서만 사용을 권장합니다. 다른 위치의 앱을 휴지통으로 옮기세요.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button("Finder에서 다른 위치 보기") {
                // activateFileViewerSelecting 은 파일 선택 + Finder 활성화(전면)를
                // 한 번에 보장한다. 이전 selectFile(_:inFileViewerRootedAtPath:) 는
                // LSUIElement 앱에서 Finder 를 전면으로 가져오지 못해 "반응 없음" 으로
                // 보였다 (다른 메뉴 버튼은 NSApp.activate 로 우회).
                // 탐지 후 삭제됐을 수 있어 클릭 시점에 존재 경로만 다시 거른다.
                let existing = appState.duplicateInstallations.filter {
                    FileManager.default.fileExists(atPath: $0.path)
                }
                guard !existing.isEmpty else {
                    // 전부 stale → 경고 자체가 false positive. 재탐지로 정리.
                    appState.checkForDuplicateInstallations()
                    return
                }
                NSWorkspace.shared.activateFileViewerSelecting(existing)
            }
            .controlSize(.small)
        }
        .padding(12)
    }
}

private struct MenuAction: View {
    let title: String
    let icon: String
    var shortcut: String? = nil
    var detail: String? = nil
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 20)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(title)
                Spacer()
                if let detail {
                    Text(detail).font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
                }
                if let shortcut {
                    Text(shortcut).font(.caption.monospaced()).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .frame(minHeight: 27)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(hovered ? Color.primary.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .onHover { hovered = $0 }
    }
}
