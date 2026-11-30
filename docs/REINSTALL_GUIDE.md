# WinMac Key 재설치 가이드

이 문서는 이미 WinMac Key 를 쓰고 있는 사용자가 **수동으로 새 버전을 깔거나 깨끗하게 다시 설치**하려는 경우의 절차입니다.
신규 최초 설치는 [SETUP_GUIDE.md](SETUP_GUIDE.md) 를 참고하세요.

---

## 언제 재설치가 필요한가요?

| 상황 | 권장 |
|------|------|
| 앱 내 업데이트가 멈춰있거나 새 버전이 안 잡힘 | 수동 재설치 |
| `WM` 메뉴바 아이콘이 안 뜨거나 엔진이 켜지지 않음 | 수동 재설치 |
| 설정/프로필이 꼬여서 깨끗하게 처음부터 시작하고 싶음 | **클린 재설치** |
| 손쉬운 사용 권한이 자꾸 빠짐 / TCC 가 망가짐 | **클린 재설치** + TCC 리셋 |
| 키매핑이 의도와 다르게 적용됨 | 우선 [SETUP_GUIDE의 문제 해결](SETUP_GUIDE.md#문제-해결) 확인 후 재설치 |

> **안전성**: WinMac Key 의 모든 키 매핑은 `hidutil` 기반이라 **재부팅하면 자동으로 초기화**됩니다. 재설치 도중 키보드가 꼬여도 재부팅 한 번이면 원상복구되니 안심하셔도 됩니다.

---

## 1.8.11로 업데이트

1.8.7~1.8.10에서는 메뉴 막대의 **업데이트 확인 → 다운로드 및 설치**를 선택합니다. 설치 뒤 메뉴에 표시되는 버전은 1.8.11이며 빌드 번호는 34입니다. 1.8.6 이하에서는 정식 DMG로 수동 설치합니다. [1.8.11 배포 파일](https://github.com/lee-minki/mac-windows-like-key/releases/tag/v1.8.11)

## 1.8.10으로 업데이트

1.8.7~1.8.9 사용자는 메뉴 막대에서 **업데이트 확인**을 열고 **다운로드 및 설치**를 선택합니다. 설치 후 표시되는 버전은 1.8.10(33)입니다. 1.8.6 이하에서는 정식 DMG로 한 번 수동 설치합니다. [1.8.10 배포 파일](https://github.com/lee-minki/mac-windows-like-key/releases/tag/v1.8.10)

## 1.8.9로 업데이트

1.8.7과 1.8.8에서는 메뉴 막대의 **업데이트 확인 → 다운로드 및 설치**를 사용합니다. 업데이트 후 버전은 1.8.9(32)입니다. 1.8.6 이하에서는 공식 1.8.9 DMG로 한 번 수동 설치합니다. [1.8.9 배포 파일](https://github.com/lee-minki/mac-windows-like-key/releases/tag/v1.8.9)

## 1.8.7에서 1.8.8로 업데이트

메뉴바의 WinMac Key에서 **업데이트 확인**을 열고 **다운로드 및 설치**를 선택합니다. 설치 후 버전은 1.8.8(31)입니다. Chrome, App Store, Apple Music의 전환 설정 및 입력 확인 순서는 [설정 가이드](SETUP_GUIDE.md#chrome-app-store-apple-music에서-한영-전환)에 있습니다. 1.8.6 이하를 사용한다면 아래 수동 설치 절차에서 최신 정식 DMG를 사용하세요.

처음 게시된 1.8.8 ZIP으로 설치를 시도해 앱 서명 오류가 표시됐다면, 오류 창을 닫고 **업데이트 확인 → 다운로드 및 설치**를 다시 선택해 수정된 ZIP을 받으세요. 두 ZIP에 담긴 앱은 동일한 1.8.8(31) 서명본입니다.

## v1.8.7 수동 업그레이드

v1.8.7부터 다운로드한 업데이트 파일을 새 서명 키로 검증합니다. v1.8.6 이하에서는 업데이트 알림이 떠도 새 서명을 확인할 수 없어 **공식 DMG로 한 번 수동 설치**해야 합니다. 키보드 프로필, 장치 바인딩, 스크롤 방향 설정은 보존됩니다.

1. 공식 릴리스에서 `WinMacKey-v1.8.7.dmg`를 받습니다. [v1.8.7 배포 파일](https://github.com/lee-minki/mac-windows-like-key/releases/tag/v1.8.7)
2. 메뉴바에서 실행 중인 WinMacKey를 종료합니다. 스크롤 시험판을 사용하는 경우에는 시험판을 종료합니다.
3. DMG를 열고 `WinMacKey.app`을 **응용 프로그램** 폴더로 드래그해 **대치**를 선택합니다.
4. `/Applications/WinMacKey.app`을 실행한 뒤 버전 1.8.7과 메뉴바의 엔진 상태를 확인합니다. 이후 버전은 메뉴바의 **업데이트 확인**에서 설치할 수 있습니다.

## 빠른 절차 (체크리스트)

스크롤 시험판을 실행 중이라면 메뉴바에서 시험판을 종료한 뒤 정식판을 실행하세요. 앱을 교체해도 대시보드의 마우스 휠·트랙패드 방향 설정은 유지됩니다.

업그레이드 (설정 유지):

1. 메뉴바 `WM` → 종료
2. 새 DMG 다운로드 → `Applications` 에 덮어쓰기
3. 첫 실행: 더블클릭 (v1.3.8+ 공증 빌드는 경고 없이 바로 열림 / 구버전·미서명 빌드만 우클릭 → 열기)
4. 손쉬운 사용 권한이 풀려있으면 **다시 체크**
5. 메뉴바 `wm` → 엔진 ON → `WM`

클린 재설치 (설정 초기화):

1. 메뉴바 `WM` → 종료
2. 시스템 설정 → 손쉬운 사용 → WinMac Key **체크 해제**
3. 시스템 설정 → 로그인 항목 → WinMac Key **제거**
4. `Applications/WinMacKey.app` 휴지통으로
5. 사용자 데이터 삭제 (아래 명령)
6. (옵션) hidutil 매핑 수동 클리어 또는 재부팅
7. 새 DMG 다운로드 → 설치 → 첫 실행 우클릭 열기
8. STEP 1 ~ STEP 4 ([SETUP_GUIDE.md](SETUP_GUIDE.md)) 재수행

---

## 상세 절차

### 1. 현재 버전 확인

```bash
# 설치된 앱 버전
defaults read /Applications/WinMacKey.app/Contents/Info.plist CFBundleShortVersionString
```

또는 메뉴바 `WM` → **도움말 / About** 에서 확인.

GitHub 의 최신 버전과 비교 — 같으면 재설치 불필요할 수 있습니다.

- 최신 릴리스: <https://github.com/lee-minki/mac-windows-like-key/releases/latest>

### 2. 기존 설정 백업 (선택)

업그레이드 재설치라면 건너뛰어도 됩니다. **클린 재설치** 인데 프로필을 보존하고 싶으면 이걸 먼저 하세요.

```bash
# 모든 사용자 설정 백업 (프로필 / 매핑 / 단축키 포함)
cp ~/Library/Preferences/com.winmackey.app.plist ~/Desktop/winmackey-prefs-backup.plist

# Application Support 데이터 백업
cp -R ~/Library/Application\ Support/WinMacKey ~/Desktop/winmackey-appsupport-backup
```

복원하려면 같은 경로에 되돌려놓고 앱을 시작하면 됩니다.

### 3. 앱 종료 및 제거

```bash
# 모든 WinMacKey 프로세스 종료 (메뉴바 종료가 안 될 때만)
pkill -x WinMacKey

# 앱 본체 휴지통
mv /Applications/WinMacKey.app ~/.Trash/
```

### 4. 시스템 권한·로그인 항목 정리

**손쉬운 사용 권한**

```
시스템 설정 → 개인정보 보호 및 보안 → 손쉬운 사용 → WinMac Key
```

`−` (마이너스) 버튼으로 항목 자체를 제거.

**로그인 항목**

```
시스템 설정 → 일반 → 로그인 항목 및 확장 프로그램 → 로그인 시 열기
```

`WinMacKey` 가 있으면 `−` 로 제거.

> 권한을 단순히 체크 해제만 하면 다음 설치 때 권한이 자동 인식되지 않을 수 있습니다. **목록에서 항목 자체를 제거**하는 게 가장 깔끔합니다.

### 5. (클린 재설치만) 사용자 데이터 삭제

업그레이드 재설치라면 이 단계는 건너뜁니다.

```bash
# 사용자 설정 (프로필, 매핑, 단축키 등 모두 초기화됨)
rm -f ~/Library/Preferences/com.winmackey.app.plist

# Application Support 데이터
rm -rf ~/Library/Application\ Support/WinMacKey

# (선택) 앱 업데이트 캐시
rm -rf ~/Library/Caches/com.winmackey.app
```

### 6. (선택) hidutil 매핑 클리어

앱을 정상 종료했다면 매핑은 자동 해제되어 있습니다. 확신이 없거나 키가 이상하게 동작하면:

```bash
# 글로벌 매핑 클리어
hidutil property --set '{"UserKeyMapping":[]}'

# 내장 키보드 매핑 클리어
hidutil property --matching '{"Product":"Apple Internal Keyboard / Trackpad"}' \
  --set '{"UserKeyMapping":[]}'
```

또는 **재부팅 한 번**이면 동일한 효과입니다.

### 7. 새 DMG 다운로드 및 설치

1. <https://github.com/lee-minki/mac-windows-like-key/releases/latest> 접속
2. `WinMacKey-vX.Y.Z.dmg` 다운로드
3. DMG 더블클릭 → `WinMacKey.app` 을 **Applications** 폴더로 드래그
4. DMG 언마운트 (Finder 사이드바에서 ⏏)

### 8. Gatekeeper (v1.3.8+ 공증 빌드는 불필요)

**v1.3.8 부터 Apple 공증(notarized)** 빌드라, DMG 를 열고 드래그한 뒤 더블클릭하면 **경고 없이 바로 실행**됩니다. 이 단계는 건너뛰어도 됩니다.

> 아래는 **v1.3.7 이하 구버전이거나 직접 빌드한 미서명 빌드**에서 "확인되지 않은 개발자" 경고가 뜰 때만 필요합니다.

**방법 A**: Applications 에서 `WinMacKey.app` **우클릭 → 열기 → "열기"** 한 번 더.

**방법 B (터미널)**:

```bash
xattr -dr com.apple.quarantine /Applications/WinMacKey.app
open /Applications/WinMacKey.app
```

### 9. 권한 재허용

```
시스템 설정 → 개인정보 보호 및 보안 → 손쉬운 사용 → WinMac Key ✓
```

체크박스가 안 보이면 앱이 자동으로 권한 요청 다이얼로그를 띄웁니다. 거기서 **시스템 설정 열기 → 항목 추가 → 체크**.

### 10. 동작 확인

1. 메뉴바에 `wm` (소문자) 아이콘이 떴는지 확인
2. 클릭 → 엔진 토글 ON → `WM` (대문자) 로 변경
3. 텍스트 편집기에서 **Right Command** 누르기
4. 메뉴바 입력소스 표시기가 `EN ↔ 한` 변경되면 성공
5. (VDI 사용자) Horizon 클라이언트 포커스 → Right Command → Windows 한영 동작 확인

### 11. 백업 복원 (클린 재설치 + 백업한 경우)

```bash
# 앱 종료
pkill -x WinMacKey

# 백업 복원
cp ~/Desktop/winmackey-prefs-backup.plist ~/Library/Preferences/com.winmackey.app.plist
cp -R ~/Desktop/winmackey-appsupport-backup/* ~/Library/Application\ Support/WinMacKey/

# 앱 재시작
open /Applications/WinMacKey.app
```

> 백업 복원 시 손쉬운 사용 권한은 자동으로 따라오지 않습니다. STEP 9 다시 한 번.

---

## 자동 업데이트 vs 수동 재설치

| 항목 | 앱 내 업데이트 | 수동 재설치 |
|------|-----------------------|------------|
| 트리거 | 메뉴바 `WM` → 업데이트 확인... | 사용자가 DMG 직접 다운로드 |
| 대상 버전 | GitHub Releases 의 **Published / Latest** 만 | 모든 릴리스 (Draft 제외) |
| 권한 재허용 | 보통 자동 유지 | 새 위치로 인식되어 재허용 필요할 수 있음 |
| 추천 상황 | 일상적 마이너 업데이트 | 자동 업데이트가 막힐 때 / 클린 재설치 |

> 새 릴리스 확인은 기본으로 켜져 있지만 설치는 자동으로 실행되지 않습니다. 사용자가 업데이트 창에서 확인해야 `/Applications/WinMacKey.app`을 제자리 교체합니다. GitHub의 **Draft와 Pre-release는 자동 업데이트가 건너뜁니다**.

공식 설치 경로는 `/Applications/WinMacKey.app`입니다. 개발 빌드는 빌드 폴더에서 실행하세요. #11 수정이 포함된 앱은 설치 전 기존 Developer ID의 서명을 검증하고, 같은 버전 번호의 개발 빌드가 공식 설치 경로에 있으면 정식판을 다시 설치할 수 있게 표시합니다. 기존 v1.8.5·v1.8.6의 도우미 오류로 자동 설치가 중단되면 수정판으로 한 번 수동 교체하세요. 손쉬운 사용과 입력 모니터링을 이미 허용한 정식판의 일반 업데이트에는 권한 초기화가 필요하지 않습니다. [#11](https://github.com/lee-minki/mac-windows-like-key/issues/11)

### v1.8.5 업데이트 복구 강화

서명과 앱 정보를 확인한 후보를 별도 준비한 뒤, 현재 앱이 완전히 종료되면 보조 프로세스가 제자리 교체합니다. 새로 실행한 프로세스가 초기화를 마쳤다는 응답을 보내기 전까지 이전 앱 백업을 유지합니다. 시작 응답은 권한 허용이나 실제 한/영 전환 성공을 뜻하지 않습니다.

새 앱 실행 실패·응답 시간 초과 시 새 프로세스의 종료를 확인한 후 이전 앱을 복원합니다. 새 프로세스 종료나 복원 자체를 확인하지 못하면 백업을 보존합니다. 이 경우 반복 설치나 백업 삭제부터 하지 말고 남은 업데이트 진단 파일과 백업 경로를 확인하세요. 기존 프로필과 Horizon의 F16 매핑은 이 절차에서 초기화하지 않습니다.

보조 프로세스가 시작 응답을 수락하기 전까지 새 앱의 입력 엔진은 대기합니다. 실패 기록 위치는 앱 로그의 `Update` 항목에서 확인할 수 있습니다. 임시 `WinMacKey-install-<식별자>` 폴더의 `request.json`에는 백업 경로, `failure.txt`에는 실패 이유가 남습니다. 복원하지 못한 백업은 `/Applications/.WinMacKey-backup-<식별자>.app`에 유지됩니다. 성공 시 이전 앱 백업은 정리하지만 시작 응답 교환에 사용한 임시 폴더는 즉시 삭제하지 않습니다.

업데이트 완료 뒤 앱의 `재실행` 기능을 쓰면 이전 업데이트의 시작 확인 정보를 제외하고 일반 실행합니다. 새 프로세스가 이전 실행의 승인을 기다리며 엔진이 꺼진 상태에 머무르지 않도록 분리합니다.

macOS 권한은 다시 허용해야 할 수 있습니다. 먼저 Doctor에서 현재 권한 상태를 확인하고, 권한 초기화는 사용자 확인 후에만 진행합니다.

### 버전이 두 개 동시에 보일 때

v1.8.3부터 Applications 설치본이 있으면 다른 위치의 복사본은 입력 엔진을 시작하지 않습니다. 기존에 등록된 개발 빌드는 완전히 종료하고, 시스템 설정의 로그인 항목에서 Applications가 아닌 경로의 WinMacKey 항목을 제거하세요. 앱 파일을 덮어쓰는 업그레이드는 프로필과 설정을 지우지 않습니다.

---

## 자주 묻는 질문

### Q. 재설치하면 키매핑 설정이 다 날아가나요?

업그레이드 재설치 (5단계 건너뜀) 는 **그대로 유지**됩니다. 클린 재설치는 의도적으로 초기화합니다. 보존이 필요하면 STEP 2 백업.

### Q. 재설치 중 키가 먹통이 되면?

**재부팅** 한 번이면 hidutil 매핑이 모두 풀려 시스템 기본 동작으로 돌아갑니다. 위험하지 않습니다.

### Q. 손쉬운 사용 권한 항목을 지워도 자동으로 다시 추가되나요?

새 앱을 실행하면 권한 요청 다이얼로그가 뜨고, 거기서 허용하면 자동으로 추가됩니다. 수동으로 시스템 설정에서 `+` 로 추가해도 됩니다.

### Q. 자동 업데이트로 받은 v1.3.6 다이얼로그가 안 떠요.

v1.3.6 이전에는 LSUIElement 앱에서 업데이트 창이 다른 앱 뒤에 숨는 버그가 있었습니다. **Mission Control (F3 또는 3-finger 위로 스와이프)** 로 모든 창 중 "소프트웨어 업데이트" 창을 찾아서 클릭하거나, 이 가이드의 수동 재설치 절차로 한 번에 최신 버전을 설치하세요.

### Q. 팀에 배포할 때 가장 빠른 길은?

1. 팀원에게 최신 DMG 링크 (Releases 페이지) 공유
2. 이 가이드의 **빠른 절차 (업그레이드)** 만 따라하게 안내
3. v1.8.6 이하 사용자는 위의 **v1.8.7 수동 업그레이드** 절차로 설정을 보존합니다.

---

## 참고

- 최초 설치: [SETUP_GUIDE.md](SETUP_GUIDE.md)
- VDI 설정: [VDI_SETUP.md](VDI_SETUP.md)
- 변경 이력: [../CHANGELOG.md](../CHANGELOG.md)
- 릴리스 페이지: <https://github.com/lee-minki/mac-windows-like-key/releases>
