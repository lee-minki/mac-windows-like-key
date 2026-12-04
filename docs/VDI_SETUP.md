# VMware / VDI 하이브리드 한영 전환 가이드

WinMac Key는 VDI (가상 데스크톱) 환경에서도 Windows와 동일한 감각으로 우측 Command 등을 이용해 한/영 전환을 할 수 있도록 설계되었습니다.

기존 버전과 달리 **별도의 가상 키보드 드라이버(Karabiner 등) 설치가 전혀 필요 없는 네이티브(Native) 방식**을 사용합니다.

---

## 💡 v1.8.5 실사용 확인 환경

- **Omnissa Horizon Client** (VMware Horizon), 원격 **Windows 11**
- 2026-10-28 사용자가 내장 오른쪽 Command와 K380의 한/영 전환 키를 번갈아 각각 3회 사용하고 기존 왼쪽 Ctrl/Command 단축키가 유지됨을 확인했습니다. Mac 입력창에서도 같은 확인을 마쳤습니다.

이는 해당 구성의 확인입니다. Windows 10, 다른 키보드 모델·클라이언트, 장시간 안정성을 이번 시험으로 검증한 것은 아닙니다. 원격 Mac / Apple Screen Sharing과 Windows App의 별도 개선 후보도 포함되지 않습니다. 자세한 범위는 [설정 가이드](SETUP_GUIDE.md#v185-실사용-확인-범위)를 참고하세요.

---

로컬 Mac에서 시스템 한영 전환키(F17)를 사용하는 경우에도 Horizon은 F16을 Right Alt로 전달합니다. [로컬 F17 설정 및 복원](SETUP_GUIDE.md#native-local-ime)

## ⚙️ 동작 원리 (하이브리드 전환)

WinMac Key는 VDI 앱이 켜져 있는지 자동으로 감지하여 가장 안전한 방식으로 단축키를 중계합니다.

1. `hidutil`이 **Right Command**를 **F16**으로 HID 레벨에서 변환 (modifier flag 없음)
2. F16 이벤트가 **Omnissa Horizon Client**에 그대로 전달 (패스스루)
3. VDI 내장 매핑을 통해 윈도우의 **Right Alt** (한/영 전환)로 변환되어 전달됨
4. 윈도우 OS에서 자연스럽게 한영 전환이 동작함
5. Caps Lock은 WinMac Key가 직접 처리하지 않으며, 시스템/클라이언트 기본 동작에 맡깁니다.

---

## 🛠️ 설정 방법 (Omnissa Horizon 기준)

별도의 앱이나 드라이버 설치 없이, VDI 클라이언트 자체 설정만 맞춰주면 끝납니다.

### 1. Mac 로컬 설정

- [로컬 Chrome·App Store·Apple Music의 ABC·두벌식 전환](SETUP_GUIDE.md#chrome-app-store-apple-music에서-한영-전환)과 TextEdit 등에서 Control+Space를 쓰려면
  `시스템 설정` > `키보드` > `키보드 단축키...` > `입력 소스`에서
  **이전 입력 소스 선택**이 `^ Space` (Control+Space)로 설정되어 있는지 확인합니다.
- 원격 Mac / 화면 공유 세션은 아직 별도 검증 전이므로 로컬 macOS와 동일하게 동작한다고 가정하지 않습니다.

### 2. Omnissa Horizon Client 설정

1. Omnissa Horizon Client 실행
2. 상단 메뉴 막대  > **설정(Preferences)** (단축키: `Cmd + ,`)
3. **키보드 및 마우스 (Keyboard & Mouse)** 탭으로 이동
4. **키 매핑 (Key Mapping)** 탭 선택
5. **[ + ] 버튼을 눌러 새 매핑 추가:**
   - **Mac 단축키 (From):** `F16`
   - **Windows 단축키 (To):** `Right Alt` (우측 Alt)
6. 체크박스를 켜서 활성화(Enable) 상태로 만듭니다.

> ✅ **한/영 전환에 필수인 매핑은 `F16 → Right Alt (AltGr)` 단 하나입니다.** 이 항목의 체크박스가 켜져 있어야 WinMac Key 의 VDI 한영이 동작합니다.

다른 키 매핑 행이 보이더라도 체크를 끈 상태로 둡니다. 현재 검증 구성은 `F16 → Right Alt (AltGr)` 하나만 활성화한 상태입니다.

> ⚠️ **`기본값 복원`(Restore Defaults) 버튼을 누르면 `F16 → Right Alt` 매핑도 함께 사라집니다.** 복원 후에는 F16 매핑을 다시 추가하세요.

### 3. WinMac Key 실행

- WinMac Key를 실행한 뒤 메뉴바에서 엔진을 켭니다. (`WM` 상태)
- VDI 창에 포커스가 맞춰지면, 우측 Command를 누를 때마다 F16 릴레이를 타고 윈도우 한영이 부드럽게 전환됩니다.
- Caps Lock은 앱이 직접 중계하지 않습니다. 필요 시 시스템/클라이언트 기본 동작을 별도로 확인하세요.
- 외장 키보드 프로필을 쓸 경우 **3화면 표 위자드**에서 매핑을 잡습니다:
  - **시작 화면**: 프로필 이름 입력 + `"키 배치도 바꾸기"` 선택
  - **키보드 형태**: 실제 키캡 순서를 선택합니다. Keys-To-Go 2처럼 `Ctrl · Fn · Opt · Cmd`면 **포터블 Mac 4키**를 선택합니다.
  - **매핑 표**: 포터블 4키의 Mac 추천값은 `Cmd · Fn · Opt · Ctrl`, VDI 자동값은 `Ctrl · Win · Win · Alt`입니다.
  - **확인·저장**: 매핑 요약 확인 후 저장하고 적용.
- v1.8.4부터 내장 키보드와 바인딩된 외장 키보드 프로필은 동시에 적용됩니다. 키 입력 때 단일 프로필을 바꾸지 않으며, Horizon 포커스에서는 각 프로필의 VDI 자동값을 함께 적용합니다.
- 매핑 표 작성에는 키 입력이 필요 없습니다. **이 키보드에만** 저장할 때 연결 장치가 하나면 자동 선택되고, 여러 대면 대상 외장 키보드의 키를 한 번 눌러 식별합니다.

---

## 🛡️ VDI 고스트 키 방지

한영전환 직후 빠르게 타이핑할 때 Windows 화면녹화(Win+Shift+R), "다른 화면에 표시"(Win+P) 등이 발생하는 문제를 방지합니다.

### 이전 원인

이전 버전에서는 Right Command(modifier 키)를 CGEventTap으로 가로채서 한영전환을 처리했습니다. modifier 키의 플래그가 후속 키스트로크에 잔존하면서 Win+Key 조합으로 오발되는 문제가 있었습니다.

### 현재 해결 방식 (v1.3.0+)

WinMac Key는 `hidutil` HID 레벨 remap을 사용하여 트리거 키(Right Command)를 **F16**(일반 function key)로 변환합니다.

- F16은 **modifier 키가 아니므로** 후속 키스트로크에 modifier flag가 발생하지 않음
- Win+P, Win+Shift+R 등의 조합 오발이 **원천적으로 차단**됨
- VDI 모드에서는 F16을 그대로 패스스루해 Horizon이 Right Alt로 변환

---

## ❓ 문제 해결 (Troubleshooting)

### Q. 외장 Ctrl을 누르면 Windows 시작 메뉴가 열리고 Ctrl 단축키가 동작하지 않습니다

먼저 해당 **키보드 프로필의 VDI 목표**와 **그 장치에 실제 적용된 HID 값**을 비교합니다. 저장된 `Ctrl → Ctrl`과 실제 `Ctrl → Command`가 다르면, 기존 매핑이 남는 문제일 수 있습니다. 전체 매핑을 지우거나 Horizon 기본값을 복원하지 마세요.

1.8.6에서 확인한 사례는 `Mac: Ctrl → Command / VDI: Ctrl → Ctrl` 프로필이 동일 키 목표를 생략해 이전 값이 남는 경우입니다. **v1.8.7에서는** 두 컨텍스트 중 한쪽에서 재배치하는 키의 동일 키 목표도 적용합니다. 양쪽 모두 그대로 두는 키와 `한/영 전환만` 프로필은 기존처럼 건드리지 않습니다. 기존 프로필과 `F16 → Right Alt` 설정을 다시 만들 필요는 없습니다. 임시 복구와 수정 앱의 설치·실사용 검증 범위는 [이슈 #7](https://github.com/lee-minki/mac-windows-like-key/issues/7), [검증 기록](VDI_CONTROL_RELIABILITY.md)을 참고하세요.

내장 4키 프로필의 `Fn · Ctrl · Opt · Cmd → Ctrl · Win · Win · Alt`에서는 물리 Control이 Windows 키인 것이 저장된 배열입니다. 외장 키보드의 적용 불일치와 구분해야 합니다. 이모지 창이 함께 보이는 증상도 원인을 별도로 확인합니다.

### Q. 전환할 때마다 윈도우 시작 메뉴가 같이 열립니다

A. 매핑이 `Win` 키나 꼬인 `Alt` 로 넘어간 경우입니다. Horizon 키 매핑 설정에서 `F16 → Right Alt`가 정확히 잡혀 있는지 확인하세요.

### Q. VDI에서 Caps Lock이 기대대로 동작하지 않거나 로컬 Mac만 반응합니다

A.

1. WinMac Key는 Caps Lock을 직접 중계하지 않습니다.
2. VDI 클라이언트와 원격 Windows의 기본 Caps Lock 처리 경로를 먼저 확인하세요.
3. 로컬 macOS에서만 Caps Lock 반응을 원치 않는 경우, 시스템 `Caps Lock 키로 ABC 입력 소스 전환` 설정을 확인하세요.

### Q. 한영전환 후 Shift+영문을 치면 화면녹화나 앱이 실행됩니다

A. v1.3.0 이상으로 업데이트하세요. F16 HID remap 아키텍처로 modifier flag 오염이 원천 차단됩니다.

### Q. 눌러도 아무 반응이 없습니다

A.

1. Horizon Client에 `F16 → Right Alt` 매핑이 정확히 들어가 있는지 확인하세요.
2. WinMac Key는 Right Command 단일 트리거 모델입니다. 메뉴바가 `WM` 상태인지, 손쉬운 사용 권한이 허용되어 있는지 확인하세요.
3. Karabiner-Elements에서 Complex Rules (특히 Right Command -> F16/F18, 한/영 등)가 켜져 있다면, **WinMac Key와 충돌하므로 반드시 꺼야 합니다.** F18은 과거 relay 실험/외부 규칙 잔재로만 취급하세요.

v1.8.5에서는 Doctor가 손쉬운 사용·입력 모니터링, 실제 이벤트 탭 상태, 최근 입력/F16 관측, 보안 입력, 마지막 HID 읽기 검증 결과를 따로 보여줍니다. 상세 해석과 복원 절차는 [설정 가이드](SETUP_GUIDE.md#문제-해결)를 따르세요. F16 관측은 Mac에서 릴레이 키를 받았다는 증거이며 Windows에서 한/영 전환이 완료됐다는 증거는 아닙니다.

이번 변경에서도 Horizon의 `F16 → Right Alt (AltGr)`와 내장·외장 키보드의 `Ctrl · Win · Win · Alt` 목표 배열은 유지합니다. 기존 Horizon 매핑을 다시 만들 필요는 없습니다.

### Q. 글자가 밀리거나 씹히는 현상은 없나요?

A. 입력 지연이나 한글 조합 누락이 발생하지 않는다고 보장할 수는 없습니다. 로컬 일반 앱은 주로 `Control+Space` 합성을 사용하지만, Ghostty·Codex 등 터미널 계열은 `TISSelectInputSource`로 직접 전환하고 직후 일반 키를 짧게 보류·재생합니다. 입력 소스 선택 성공은 실제 입력창의 조합 성공을 증명하지 않습니다.

Horizon은 별도의 `F16 → Right Alt` 경로입니다. Mac의 ‘한’ 표시, Windows의 `가/A`, 실제 입력 결과를 구분해 확인하세요. 로컬 조합 오류와 VDI 일반 키 지연을 같은 원인으로 단정하지 않습니다. 11/26 로컬 재현과 v1.8.6에서 도입한 지연 재시도 취소는 [이슈 #6](https://github.com/lee-minki/mac-windows-like-key/issues/6), [진단·검증 기록](IME_COMPOSITION_RELIABILITY.md), [설정 가이드](SETUP_GUIDE.md#문제-해결)에서 추적합니다. v1.8.7의 Ctrl 매핑 수정이 이 한글 조합 증상도 해결했다고 판단하지 않습니다. 실기 해결 여부는 아직 미확인입니다.
