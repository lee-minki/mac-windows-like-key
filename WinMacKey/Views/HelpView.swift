import SwiftUI

private struct HelpArticle: Identifiable {
    let title: String
    let text: String
    var id: String { title }

    init(_ title: String, _ text: String) {
        self.title = title
        self.text = text
    }
}

private enum HelpTopic: String, CaseIterable, Identifiable {
    case start = "시작하기"
    case keyboard = "키보드와 프로필"
    case remote = "원격 데스크톱"
    case migration = "기존 도구에서 전환"
    case troubleshooting = "문제 해결"
    var id: Self { self }

    var symbol: String {
        switch self {
        case .start: "power"
        case .keyboard: "keyboard"
        case .remote: "display.2"
        case .migration: "arrow.triangle.2.circlepath"
        case .troubleshooting: "stethoscope"
        }
    }

    var articles: [HelpArticle] {
        switch self {
        case .start: [
            .init("응용 프로그램에 설치", "공식 DMG에서 WinMacKey.app을 응용 프로그램 폴더로 옮겨 실행하세요. 메뉴 막대의 WinMac Key 아이콘에서 엔진 상태와 설정을 확인할 수 있습니다."),
            .init("두 가지 권한 허용", "설정 점검을 열고 macOS 시스템 설정의 개인정보 보호 및 보안에서 손쉬운 사용과 입력 모니터링을 허용하세요. 권한을 바꾼 뒤 반영이 늦으면 설정 점검의 ‘앱 다시 시작’을 사용하세요."),
            .init("Mac 입력 소스 준비", "시스템 설정 → 키보드 → 텍스트 입력에 ABC와 한국어 두벌식을 추가하세요. 키보드 단축키 → 입력 소스에서 ‘이전 입력 소스 선택’을 Control + Space로 켜세요. Caps Lock으로 대소문자를 바꾸려면 ‘Caps Lock 키로 ABC 입력 소스 전환’을 끄세요."),
            .init("한영 전환 시작", "첫 설정에서 ‘한/영 전환만 시작’을 선택하면 기본 프로필이 만들어지고 엔진이 켜집니다. 텍스트 편집기에서 오른쪽 Command를 한 번 누르고 글자를 입력해 보세요."),
            .init("로그인 후 자동 실행", "설정에서 ‘로그인 시 자동 실행’을 켜면 Mac에 로그인할 때 앱이 열립니다. ‘앱 실행 후 엔진 자동 시작’도 켜면 준비된 프로필과 권한으로 엔진이 시작됩니다.")
        ]
        case .keyboard: [
            .init("한영 키와 키 배치", "기본 전환 키는 오른쪽 Command입니다. ‘한/영 전환만’ 프로필은 나머지 키 배치를 유지합니다. 왼쪽 Fn·Control·Option·Command의 동작은 선택한 프로필의 매핑 표에서 확인하세요."),
            .init("Mac과 VDI용 프로필 만들기", "설정에서 새 프로필을 만들고 ‘키 배치도 바꾸기’를 선택하세요. 실제 키캡 순서를 고른 뒤 Mac과 VDI의 목표 키를 확인하고 저장하세요. Keys-To-Go 2의 Ctrl · Fn · Opt · Cmd 배열에는 ‘포터블 Mac 4키’를 사용합니다."),
            .init("키보드별로 연결", "프로필에서 연결할 키보드를 선택하거나 해당 키보드의 키를 한 번 눌러 식별하세요. 내장 키보드와 연결한 외장 키보드의 매핑은 동시에 적용됩니다. 처음 보는 키보드를 연결하면 프로필 연결을 나중으로 미룰 수 있습니다."),
            .init("마우스와 트랙패드", "설정에서 마우스 휠과 트랙패드의 스크롤 반전을 따로 지정할 수 있습니다. macOS의 자연스러운 스크롤을 켠 상태에서 마우스 휠만 반전하면 트랙패드는 손가락 방향을 따릅니다.")
        ]
        case .remote: [
            .init("Horizon에서 Windows로", "Omnissa Horizon Client의 설정 → 키보드 및 마우스 → 키 매핑에서 F16을 Right Alt (AltGr)에 연결하고 체크박스를 켜세요. Windows 안에서 오른쪽 Alt가 한영 전환으로 설정돼 있어야 합니다."),
            .init("Windows 안에서 확인", "Horizon 창에 포커스를 둔 뒤 오른쪽 Command를 누르고 원격 창에 입력해 보세요. Mac의 Doctor에서 F16 수신을, 원격 Windows에서 가/A 표시와 실제 글자를 각각 확인할 수 있습니다."),
            .init("원격 Mac과 Windows App", "로컬 Mac은 일반적으로 Control + Space로 전환하고 Horizon은 F16을 전달합니다. Apple 화면 공유로 접속한 Mac이나 Windows App의 키 처리 방식은 클라이언트와 원격 시스템 설정을 함께 확인하세요.")
        ]
        case .migration: [
            .init("Karabiner-Elements", "기존 프로필을 보관하고 오른쪽 Command·F16을 바꾸는 규칙을 끄세요. 어떤 규칙이 겹치는지 모르면 Karabiner에서 빈 프로필을 선택한 뒤 WinMac Key의 한영 전환을 확인하세요."),
            .init("Hammerspoon", "Hammerspoon에서 같은 한영 키에 연결한 단축키를 해제하거나 앱을 잠시 종료한 뒤 입력을 비교하세요. 다른 자동화는 그대로 사용할 수 있습니다."),
            .init("기존 설정으로 돌아가기", "메뉴 막대에서 WinMac Key 엔진을 정지한 다음 이전 도구의 프로필이나 단축키를 다시 켜세요. 매핑이 남아 있으면 Doctor에서 최근 HID 적용·복원 결과를 확인하세요.")
        ]
        case .troubleshooting: [
            .init("‘한’인데 첫 글자가 영어예요", "실패한 앱, 주소창인지 본문인지, 직전에 옮긴 창을 기록하세요. 빈 입력칸에서 두벌식을 선택하고 X · P · 마침표를 누르면 ‘테.’가 됩니다. ‘ㅌㅔ.’ 또는 ‘xp.’가 남는지 확인하면 전환과 조합 문제를 구분하는 데 도움이 됩니다."),
            .init("전환 직후 글자가 늦어요", "같은 칸에서 오른쪽 Command, Control + Space, 입력 메뉴로 각각 전환해 보세요. 메뉴의 평균 지연은 엔진 내부 처리 시간입니다. Doctor에서 입력 소스·이벤트 탭·보안 입력을 확인할 수 있습니다."),
            .init("Mac 시스템 전환키(F17)는 어떻게 동작하나요?", "설정 → 일반에서 ‘Mac에서 시스템 한영 전환키(F17) 사용’을 켠 뒤 ‘입력 메뉴에서 다음 소스 선택’에 F17을 등록하세요. " + NativeInputSourceShortcut.routingDescription + " Windows VDI에서는 F16을 사용합니다."),
            .init("엔진을 켰는데 키가 반응하지 않아요", "메뉴에 ‘보안 입력 중’이 뜨면 Mac 입력 메뉴에서 언어를 선택할 수 있습니다. 비밀번호 입력을 마친 앱이 뒤에서도 보안 입력을 유지할 수 있습니다. Doctor에서 보안 입력 상태와 전환 키(F16) 수신 기록을 확인하세요. 설정 점검에서는 손쉬운 사용과 입력 모니터링 권한을 확인할 수 있습니다."),
            .init("Ghostty에서 [57379u]가 보여요", "터미널이 F16을 키 시퀀스로 받은 경우입니다. 엔진을 정지했다가 다시 켜고, 다른 유틸리티에서 오른쪽 Command나 F16에 연결한 규칙을 확인하세요."),
            .init("원격 Windows에서 시작 메뉴나 화면 녹화가 열려요", "Horizon의 F16 → Right Alt 규칙과 해당 키보드 프로필의 VDI 목표 키를 확인하세요. 원격 Windows 입력 언어와 실제 입력 결과를 함께 비교하세요."),
            .init("메뉴가 열리지 않거나 업데이트가 멈췄어요", "Command + Shift + Option + D로 Doctor를 열 수 있습니다. 업데이트 문제는 응용 프로그램 폴더의 설치 위치와 실행 중인 앱 버전을 확인한 뒤 재설치 가이드를 따르세요.")
        ]
        }
    }
}

struct HelpView: View {
    @Environment(\.openWindow) private var openWindow
    @FocusState private var searchFocused: Bool
    @State private var current = HelpTopic.start
    @State private var query = ""

    private var search: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    WorkspaceIcon(symbol: "command", tint: .teal, size: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("WinMac Key").font(.headline)
                        Text("사용 설명서").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 16)

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("도움말 검색", text: $query)
                        .textFieldStyle(.plain)
                        .focused($searchFocused)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain)
                            .accessibilityLabel("검색어 지우기")
                    }
                }
                .padding(8)
                .background(.background, in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary) }
                .padding(.horizontal, 12)

                ScrollView {
                    WorkspaceSidebarItems(items: HelpTopic.allCases, selection: search.isEmpty ? current : nil,
                                          title: \.rawValue, symbol: \.symbol) { topic in
                        current = topic
                        query = ""
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    if let repository = URL(string: "https://github.com/lee-minki/mac-windows-like-key") {
                        Link("GitHub 저장소", destination: repository)
                    }
                    if !version.isEmpty {
                        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
                        Text("버전 \(version)" + (build.map { " (\($0))" } ?? ""))
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                .padding(.horizontal, 16)
            }
            .padding(.vertical, 18)
            .frame(width: 178)
            .background(.bar)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if search.isEmpty {
                        Text(current.rawValue)
                            .font(.title.bold())
                            .accessibilityAddTraits(.isHeader)
                        if current == .start || current == .remote { keyRoute }
                        HStack(spacing: 14) { actions }
                        articles(current.articles)
                    } else {
                        searchResults
                    }
                }
                .padding(24)
                .frame(maxWidth: 800, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(nsColor: .windowBackgroundColor))
            .id(search.isEmpty ? current.rawValue : "search")
            .frame(maxWidth: .infinity)
        }
        .frame(minWidth: 630, minHeight: 430)
        .toolbar {
            Button {
                searchFocused = true
            } label: {
                Label("도움말 검색", systemImage: "magnifyingglass")
            }
            .keyboardShortcut("f", modifiers: .command)
            .help("도움말 검색 (⌘F)")
        }
    }

    private var keyRoute: some View {
        HStack(spacing: 10) {
            Image(systemName: current.symbol)
                .foregroundStyle(.teal)
                .accessibilityHidden(true)
            keycap(current == .remote ? "F16" : "오른쪽 ⌘")
            Image(systemName: "arrow.right")
                .foregroundStyle(.secondary).accessibilityHidden(true)
            keycap(current == .remote ? "Right Alt" : "한 / A")
            Spacer()
        }
        .padding(12)
        .background(.teal.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(current == .remote ? "Horizon에서 F16을 오른쪽 Alt로 전달" : "오른쪽 Command 키로 한영 전환")
    }

    private func keycap(_ text: String) -> some View {
        Text(text)
            .font(.system(.body, design: .rounded).weight(.semibold))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(.background, in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary) }
    }

    private func articles(_ items: [HelpArticle]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items) { item in
                if item.id != items.first?.id { Divider() }
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.title).font(.headline).accessibilityAddTraits(.isHeader)
                    Text(item.text).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 12)
                .textSelection(.enabled)
            }
        }
    }

    @ViewBuilder private var actions: some View {
        switch current {
        case .start:
            Button { openWindow(id: "setup-window") } label: { Label("설정 점검 열기", systemImage: "checklist") }
            documentation("설정 가이드", file: "SETUP_GUIDE.md")
        case .keyboard:
            SettingsLink { Label("프로필 설정 열기", systemImage: "keyboard") }
        case .remote:
            documentation("Horizon 설정 가이드", file: "VDI_SETUP.md")
        case .migration:
            documentation("설정 가이드", file: "SETUP_GUIDE.md")
        case .troubleshooting:
            Button { openWindow(id: "doctor-window") } label: { Label("Doctor 열기", systemImage: "stethoscope") }
            documentation("재설치 가이드", file: "REINSTALL_GUIDE.md")
        }
    }

    @ViewBuilder private func documentation(_ title: String, file: String) -> some View {
        let revision = version.isEmpty ? "main" : "v\(version)"
        if let url = URL(string: "https://github.com/lee-minki/mac-windows-like-key/blob/\(revision)/docs/\(file)") {
            Link(destination: url) { Label(title, systemImage: "arrow.up.right.square") }
        }
    }

    private var searchResults: some View {
        let matches = HelpTopic.allCases.map { section in
            (section, section.articles.filter { article in
                [section.rawValue, article.title, article.text].contains { $0.localizedCaseInsensitiveContains(search) }
            })
        }.filter { !$0.1.isEmpty }
        return VStack(alignment: .leading, spacing: 14) {
            Text("검색 결과").font(.title.bold()).accessibilityAddTraits(.isHeader)
            if matches.isEmpty {
                ContentUnavailableView.search(text: search)
            } else {
                ForEach(matches, id: \.0) { section, items in
                    Label(section.rawValue, systemImage: section.symbol)
                        .font(.subheadline.bold()).foregroundStyle(.teal)
                        .accessibilityAddTraits(.isHeader)
                    articles(items)
                }
            }
        }
    }
}
