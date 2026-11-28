---
name: winmackey-release
description: Build, test, install or release WinMacKey on macOS while keeping the official update channel and existing Accessibility and Input Monitoring grants compatible.
---

# WinMacKey 개발과 배포

- 개발·실기 시험에는 별도 빌드 디렉터리를 사용한다. 사용 중인 `/Applications/WinMacKey.app`의 버전, 빌드, 실제 실행 경로와 서명을 먼저 확인한다. 같은 버전 번호라도 ad-hoc Debug와 정식 앱은 서로 다른 신원이다. Debug 빌드를 공식 경로에 복사하거나 로그인 항목으로 등록하지 않는다. 키보드 실기는 한 번에 엔진 하나만 실행한다.
- 릴리스 작업은 이전 정식 태그, 진행 중인 후보 브랜치, PR의 정확한 커밋을 확인한 깨끗한 체크아웃에서 한다. 저장소의 `scripts/run-tests.sh`와 Release 빌드를 실행한다. 설치 도우미 테스트는 임시 앱으로 부모 종료, 번들 교체, 새 프로세스 준비 응답, 실패 시 복원을 확인한다.
- 공식 배포에는 이전 정식 앱과 호환되는 Developer ID, Apple 공증 프로필, 기존 Ed25519 업데이트 키를 사용한다. v1.8.6의 번들 ID는 `com.winmackey.app`, 팀은 `H825VTJ47P`다. 정상 서명된 이전 앱에서 `codesign -d -r-`로 지정 요구사항을 읽고 새 앱이 이를 충족하는지 검사한다. 앱과 DMG의 공증 티켓, ZIP·DMG 내부 앱, 각 자산의 업데이트 서명과 SHA-256을 확인한다. 서명 환경이 없으면 후보의 검사 결과와 필요한 환경을 이슈에 남긴다.
- 게시 요청이 있으면 검증한 커밋으로 GitHub의 정식 Latest 릴리스를 발행한다. 이전 버전을 실행 중인 앱이 읽는 `releases/latest`에서 태그와 ZIP 및 같은 이름 뒤에 `.sig`를 붙인 자산을 확인한다. 게시한 파일을 다시 받아 해시와 서명을 대조한다.
- 설치 요청이 있으면 기존 정식판의 **업데이트 확인 → 다운로드 및 설치**를 우선 사용한다. v1.8.5·v1.8.6에 알려진 #8 오류가 발생하면 정상 종료 후 검증한 공식 앱으로 한 번 수동 교체한다. 앱 실행 경로와 버전·빌드, Doctor의 두 권한과 엔진 상태를 확인한다. 권한이 철회된 경우 사용자에게 macOS의 실제 상태를 안내한다. TCC 초기화나 권한 설정 변경은 일반 업그레이드 절차에 포함하지 않는다.
- 저장소의 설정·재설치 가이드를 함께 갱신하고 GitHub Issues에 테스트한 환경과 남은 검증을 기록한다. 임시 번들 테스트와 실제 버튼을 누른 정식판 간 업데이트, 권한 유지 실측을 각각 구분한다.
