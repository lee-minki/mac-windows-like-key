import SwiftUI

/// SCR-04: 실시간 이벤트 뷰어
/// 키 입력 딜레이 및 스캔코드를 실시간 모니터링합니다.
struct EventViewerView: View {
    @EnvironmentObject var appState: AppState
    var body: some View {
        EventViewerContent(interceptor: appState.keyInterceptor)
    }
}

private struct EventViewerContent: View {
    @ObservedObject var interceptor: KeyInterceptor
    @State private var isCapturing = true
    @State private var pausedEvents: [KeyEvent]? = nil  // nil = not paused
    @State private var filterText = ""
    @State private var showOnlyMapped = false
    @AppStorage("eventViewerAlwaysOnTop") private var alwaysOnTop = false
    
    var filteredEvents: [KeyEvent] {
        var events = pausedEvents ?? interceptor.events
        
        if showOnlyMapped {
            events = events.filter { $0.rawKey != $0.mappedKey }
        }
        
        if !filterText.isEmpty {
            events = events.filter { event in
                event.bundleId?.localizedCaseInsensitiveContains(filterText) == true ||
                KeyEvent.keyCodeHex(event.rawKey).localizedCaseInsensitiveContains(filterText) ||
                KeyEvent.keyCodeHex(event.mappedKey).localizedCaseInsensitiveContains(filterText)
            }
        }
        
        return events
    }
    
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 11) {
                WorkspaceIcon(symbol: "waveform.path.ecg", tint: .accentColor, size: 36)
                WorkspaceHeading(title: "Event Viewer")
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 13)
            toolbar
            
            Divider()
            
            eventTable
                .overlay {
                    if filteredEvents.isEmpty {
                        ContentUnavailableView(filterText.isEmpty && !showOnlyMapped ? "표시할 이벤트가 없습니다" : "일치하는 이벤트가 없습니다",
                                               systemImage: "waveform.path.ecg")
                        .allowsHitTesting(false)
                    }
                }
            
            Divider()
            
            // 상태 바
            statusBar
        }
        .frame(minWidth: 690, minHeight: 400)
        .onChange(of: alwaysOnTop, initial: true) { _, newValue in
            setWindowLevel(alwaysOnTop: newValue)
        }
        .onAppear {
            setWindowLevel(alwaysOnTop: alwaysOnTop)
        }
    }
    
    // MARK: - Toolbar
    
    private var toolbar: some View {
        HStack(spacing: 12) {
            Button(action: clearLog) {
                Label("지우기", systemImage: "trash")
            }
            .buttonStyle(.bordered)
            
            Button(action: toggleCapture) {
                Label(isCapturing ? "일시 정지" : "다시 보기", systemImage: isCapturing ? "pause.fill" : "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(isCapturing ? .accentColor : .gray)
            
            Button(action: copyAsJSON) {
                Label("JSON 복사", systemImage: "doc.on.clipboard")
            }
            .buttonStyle(.bordered)
            
            Spacer()
            
            Toggle("항상 위에", isOn: $alwaysOnTop)
                .toggleStyle(.checkbox)
                
            Toggle("변환만", isOn: $showOnlyMapped)
                .toggleStyle(.checkbox)
            
            TextField("앱 또는 키 코드", text: $filterText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 150)
        }
        .padding(12)
        .background(Color(nsColor: .windowBackgroundColor))
    }
    
    // MARK: - Event Table
    
    private var eventTable: some View {
        VStack(spacing: 0) {
            // 헤더
            HStack(spacing: 0) {
                tableHeader("TIME", width: 90)
                tableHeader("TYPE", width: 50)
                tableHeader("RAW", width: 60)
                tableHeader("MAPPED", width: 60)
                tableHeader("KB_TYPE", width: 70)
                tableHeader("엔진 처리", width: 70)
                tableHeader("APP", width: nil)
            }
            .background(Color(nsColor: .controlBackgroundColor))
            
            Divider()
            
            // 이벤트 목록
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filteredEvents.reversed()) { event in
                            eventRow(event)
                                .id(event.id)
                        }
                    }
                }
                .onChange(of: interceptor.events.last?.id) { _, _ in
                    if isCapturing, let newestEvent = filteredEvents.last {
                        withAnimation(.easeOut(duration: 0.1)) {
                            proxy.scrollTo(newestEvent.id, anchor: .top)
                        }
                    }
                }
            }
        }
    }
    
    private func tableHeader(_ title: String, width: CGFloat?) -> some View {
        Text(title)
            .font(.caption.bold())
            .foregroundStyle(.secondary)
            .frame(width: width, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
    }
    
    private func eventRow(_ event: KeyEvent) -> some View {
        HStack(spacing: 0) {
            Text(event.timestampFormatted)
                .font(.system(.caption, design: .monospaced))
                .frame(width: 90, alignment: .leading)
                .padding(.horizontal, 8)
            
            Text(event.type.rawValue)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(event.type == .down ? .green : .orange)
                .frame(width: 50, alignment: .leading)
                .padding(.horizontal, 8)
            
            Text(KeyEvent.keyCodeHex(event.rawKey))
                .font(.system(.caption, design: .monospaced))
                .frame(width: 60, alignment: .leading)
                .padding(.horizontal, 8)
            
            Text(KeyEvent.keyCodeHex(event.mappedKey))
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(event.rawKey != event.mappedKey ? .blue : .primary)
                .frame(width: 60, alignment: .leading)
                .padding(.horizontal, 8)
            
            Text(String(event.keyboardType))
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.purple)
                .frame(width: 70, alignment: .leading)
                .padding(.horizontal, 8)
                
            Text(event.latencyFormatted)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(latencyColor(event.latencyMs))
                .frame(width: 70, alignment: .leading)
                .padding(.horizontal, 8)
            
            Text(event.bundleId ?? "—")
                .font(.system(.caption, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
        }
        .padding(.vertical, 4)
        .background(event.rawKey != event.mappedKey ? Color.blue.opacity(0.05) : Color.clear)
    }
    
    private func latencyColor(_ ms: Double) -> Color {
        if ms < 0.5 {
            return .green
        } else if ms < 1.0 {
            return .yellow
        } else {
            return .red
        }
    }
    
    // MARK: - Status Bar
    
    private var statusBar: some View {
        HStack {
            HStack(spacing: 4) {
                Circle()
                    .fill(isCapturing ? .green : .gray)
                    .frame(width: 6, height: 6)
                Text(isCapturing ? "실시간" : "일시 정지")
                    .font(.caption)
            }
            
            Divider()
                .frame(height: 12)
            
            Text("전체 \(interceptor.totalEventCount)개")
                .font(.caption)
            
            Divider()
                .frame(height: 12)
            
            Text(String(format: "평균 엔진 처리 %.2f ms", interceptor.averageLatencyMs))
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.green)
            
            Divider()
                .frame(height: 12)
            
            Text("표시 \(filteredEvents.count)개")
                .font(.caption)
            
            Spacer()
            
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(nsColor: .windowBackgroundColor))
    }
    
    // MARK: - Actions
    
    private func clearLog() {
        interceptor.clearEvents()
    }
    
    private func toggleCapture() {
        isCapturing.toggle()
        if isCapturing {
            // Resume: 스냅샷 해제 → 라이브 이벤트로 복귀
            pausedEvents = nil
        } else {
            // Pause: 현재 이벤트 목록을 스냅샷으로 고정 → 새 이벤트가 표시에 반영되지 않음
            pausedEvents = interceptor.events
        }
    }
    
    private func copyAsJSON() {
        if let json = interceptor.exportEventsAsJSON() {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(json, forType: .string)
        }
    }
    
    private func setWindowLevel(alwaysOnTop: Bool) {
        // 창이 방금 열렸을 수 있으므로 약간의 딜레이 후 적용
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            for window in NSApplication.shared.windows {
                if window.title == "Event Viewer" {
                    window.level = alwaysOnTop ? .floating : .normal
                    break
                }
            }
        }
    }
}

#Preview {
    EventViewerView()
        .environmentObject(AppState())
}
