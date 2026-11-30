import SwiftUI

/// 업데이트 확인 뷰
/// GitHub Releases에서 자동 다운로드 + 설치 + 재시작
struct UpdateView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) var dismiss
    @State private var showInstallConfirm = false

    private var updateService: UpdateService { appState.updateService }
    
    var body: some View {
        VStack(spacing: 15) {
            // 헤더
            header
            
            Divider()
            
            // 현재 버전 정보
            currentVersionInfo
            
            // 다운로드/설치 진행 중
            if updateService.isDownloading {
                downloadProgressView
            }
            // 업데이트 상태
            else if updateService.isCheckingForUpdates {
                checkingView
            } else if updateService.updateAvailable {
                updateAvailableView
            } else if updateService.latestVersion != nil {
                upToDateView
            }
            
            // 에러 표시
            if let error = updateService.error {
                errorView(error)
            }
            
            Spacer()
            
            // 액션 버튼
            actionButtons
            
            // 마지막 체크 시간
            if let timeSince = updateService.timeSinceLastCheck {
                Text("마지막 확인: \(timeSince)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(24)
        .frame(width: 450, height: 470)
        .task {
            await updateService.checkForUpdates()
        }
        .confirmationDialog(
            "업데이트를 설치하시겠습니까?",
            isPresented: $showInstallConfirm,
            titleVisibility: .visible
        ) {
            Button("설치 및 재시작") {
                Task {
                    await updateService.downloadAndInstall()
                }
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text("""
            v\(updateService.latestVersion ?? "?")을 다운로드하고 설치합니다.
            앱이 자동으로 재시작됩니다.
            시작 확인까지 이전 앱을 백업합니다.
            정식판 업데이트는 기존 권한을 유지합니다. 개발 빌드에서 전환하거나 권한을 철회한 경우 다시 허용해야 할 수 있습니다.
            """)
        }
    }
    
    // MARK: - Subviews
    
    private var header: some View {
        HStack {
            WorkspaceIcon(symbol: "arrow.triangle.2.circlepath", tint: .accentColor, size: 43)
            WorkspaceHeading(title: "소프트웨어 업데이트", subtitle: "WinMac Key")
            
            Spacer()
        }
    }
    
    private var currentVersionInfo: some View {
        HStack {
            Text("현재 버전")
                .foregroundStyle(.secondary)
            Spacer()
            Text("v\(updateService.currentVersion)")
                .font(.system(.body, design: .monospaced))
        }
        .padding(.horizontal)
    }
    
    private var checkingView: some View {
        VStack(spacing: 12) {
            ProgressView()
                .scaleEffect(1.2)
            
            Text("업데이트 확인 중...")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }
    
    private var downloadProgressView: some View {
        VStack(spacing: 12) {
            ProgressView(value: updateService.downloadProgress)
                .progressViewStyle(.linear)
            
            Text(updateService.updateStatus)
                .font(.caption)
                .foregroundStyle(.secondary)
            
            Text("\(Int(updateService.downloadProgress * 100))%")
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.blue)
        }
        .padding()
        .workspacePanel()
    }
    
    private var updateAvailableView: some View {
        VStack(spacing: 16) {
            HStack {
                Image(systemName: "gift.fill")
                    .foregroundStyle(.green)
                    .font(.title2)
                
                VStack(alignment: .leading, spacing: 2) {
                    Text(updateService.latestVersion == updateService.currentVersion ? "정식 버전으로 교체 가능" : "새 버전을 설치할 수 있습니다")
                        .font(.headline)
                        .foregroundStyle(.green)
                    
                    Text("v\(updateService.latestVersion ?? "?")")
                        .font(.system(.body, design: .monospaced))
                }
                
                Spacer()
            }
            .padding()
            .background(.green.opacity(0.1))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            
            // 릴리스 노트 (마크다운 렌더링)
            if let notes = updateService.releaseNotes, !notes.isEmpty {
                GroupBox("릴리스 노트") {
                    ScrollView {
                        Text(makeAttributedReleaseNotes(notes))
                            .font(.caption)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(height: 100)
                }
            }
        }
    }
    
    private var upToDateView: some View {
        HStack {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.title2)
            
            VStack(alignment: .leading, spacing: 2) {
                Text("최신 버전입니다")
                    .font(.headline)
                
                Text("설치된 버전 v\(updateService.currentVersion)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            
            Spacer()
        }
        .padding()
        .workspacePanel()
    }
    
    private func errorView(_ error: UpdateError) -> some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            
            Text(error.localizedDescription)
                .font(.caption)
                .foregroundStyle(.secondary)
            
            Spacer()
        }
        .padding()
        .background(.orange.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
    
    /// GitHub 릴리스 노트 마크다운을 AttributedString으로 변환
    private func makeAttributedReleaseNotes(_ markdown: String) -> AttributedString {
        if let attributed = try? AttributedString(markdown: markdown,
                                                   options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            return attributed
        }
        return AttributedString(markdown)
    }

    private var actionButtons: some View {
        HStack {
            Button("GitHub Releases") {
                updateService.openReleasesPage()
            }
            .buttonStyle(.bordered)
            
            Spacer()
            
            if updateService.isDownloading {
                // 다운로드 중에는 버튼 비활성화
                Button("설치 중...") {}
                    .buttonStyle(.borderedProminent)
                    .disabled(true)
            } else if updateService.updateAvailable {
                Button("다운로드 및 설치") {
                    showInstallConfirm = true
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button("업데이트 확인") {
                    Task {
                        await updateService.checkForUpdates()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(updateService.isCheckingForUpdates)
            }
        }
    }
}

// MARK: - Settings에서 사용할 간단한 업데이트 Row

struct UpdateSettingsRow: View {
    @EnvironmentObject var appState: AppState
    @State private var showUpdateSheet = false

    private var updateService: UpdateService { appState.updateService }
    
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("버전")
                    
                    if updateService.updateAvailable {
                        Image(systemName: "circle.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(.red)
                    }
                }
                
                Text("v\(updateService.currentVersion)")
                    .font(.caption)
                    .foregroundStyle(.secondary)

            }
            
            Spacer()
            
            Button("업데이트 확인") {
                showUpdateSheet = true
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .sheet(isPresented: $showUpdateSheet) {
            UpdateView()
                .environmentObject(appState)
        }
        .task {
            if updateService.autoCheckEnabled {
                await updateService.checkForUpdates()
            }
        }
    }
}

#Preview {
    UpdateView()
        .environmentObject(AppState())
}
