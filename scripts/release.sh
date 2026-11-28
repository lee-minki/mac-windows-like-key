#!/bin/bash
# WinMac Key Release Script
# Usage: ./scripts/release.sh <version> [--no-release]
# Example: ./scripts/release.sh 1.3.0
#
# 산출물:
#   - WinMacKey-v<version>.zip  앱 내 자동 업데이트 채널용
#   - WinMacKey-v<version>.dmg  팀/외부 배포용
#
# GitHub publication requires the established Developer ID, Apple notarization
# and update signatures. --no-release permits local development packaging.
# SIGN_IDENTITY can select an available identity explicitly.
#
# Prerequisites:
#   - gh CLI (brew install gh) + gh auth login 완료 (GitHub Release 업로드 시)
#   - --no-release 플래그를 주면 로컬 산출물만 만들고 종료

set -euo pipefail

VERSION=${1:?"Usage: ./scripts/release.sh <version> [--no-release]"}
SKIP_RELEASE=0
if [ "${2:-}" = "--no-release" ]; then
    SKIP_RELEASE=1
fi

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="/tmp/WinMacKey-release"
SCHEME="WinMacKey"
PRODUCT_NAME="WinMacKey"

# Developer ID Application 인증서가 있으면 우선 사용 (notarization 가능), 없으면 self-signed fallback.
if [ -z "${SIGN_IDENTITY:-}" ]; then
    DEV_ID_LINE="$(security find-identity -v -p codesigning | awk '/Developer ID Application:.*\(H825VTJ47P\)/ && !found {print; found=1}')"
    if [ -n "$DEV_ID_LINE" ]; then
        SIGN_IDENTITY="$(printf '%s\n' "$DEV_ID_LINE" | sed -E 's/^[^"]*"([^"]*)".*$/\1/')"
    else
        SIGN_IDENTITY="WinMacKey Self-Signed"
    fi
fi
: "${NOTARY_PROFILE:=winmackey-notary}"
: "${UPDATE_SIGN_KEY:=$HOME/.config/winmackey/update-signing.key}"

# ── 버전 일관성 가드 ───────────────────────────────────────────────────────────
# 인자로 받은 VERSION 과 Info.plist 의 CFBundleShortVersionString 이 일치해야 한다.
# 불일치 시: 산출물은 옛 버전 표시, tag/asset 명은 새 버전 → 사용자가 받는 자산이 자기 정체성을 잘못 말하게 됨.
INFO_PLIST="${PROJECT_DIR}/WinMacKey/Info.plist"
INFO_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO_PLIST")"

if [ "$VERSION" != "$INFO_VERSION" ]; then
    echo "❌ Version mismatch"
    echo "   Argument: $VERSION"
    echo "   Info.plist CFBundleShortVersionString: $INFO_VERSION"
    echo ""
    echo "Info.plist 를 먼저 bump 후 재실행하세요. 예:"
    echo "   /usr/libexec/PlistBuddy -c 'Set :CFBundleShortVersionString $VERSION' \"$INFO_PLIST\""
    exit 1
fi

# 추가로 전체 정합성 검사 (pbxproj/CHANGELOG 까지)
bash "${PROJECT_DIR}/scripts/check-version-consistency.sh"

# Signing identity 검증 — self-signed cert는 find-identity -p codesigning 에 안 잡히므로
# 실제 codesign 동작 테스트로 판정 (가장 신뢰 가능).
# 실패 시 진단 정보를 stderr 에 출력 — ad-hoc fallback 으로 silent 하게 빠지지 않도록.
verify_sign_identity() {
    local test_file
    test_file="$(mktemp)"
    cp /bin/ls "$test_file"

    local sign_log sign_exit
    sign_log="$(codesign --force -s "$SIGN_IDENTITY" "$test_file" 2>&1)"
    sign_exit=$?

    if [ "$sign_exit" -ne 0 ]; then
        echo "   ⚠️  verify_sign_identity: codesign sign 실패 (exit=$sign_exit)" >&2
        echo "       stderr: $sign_log" >&2
        rm -f "$test_file"
        return 1
    fi

    local verify_output verify_exit
    verify_output="$(codesign -dvvv "$test_file" 2>&1)"
    verify_exit=$?
    rm -f "$test_file"

    if [ "$verify_exit" -ne 0 ]; then
        echo "   ⚠️  verify_sign_identity: codesign -dvvv 실패 (exit=$verify_exit)" >&2
        echo "       output: $verify_output" >&2
        return 1
    fi

    # Authority 라인 추출해 비교 — awk 안에서 exit 으로 SIGPIPE 회피
    local actual_authority
    actual_authority="$(printf '%s\n' "$verify_output" | awk -F= '/^Authority=/{print $2; exit}')"

    if [ "$actual_authority" = "$SIGN_IDENTITY" ]; then
        return 0
    else
        echo "   ⚠️  verify_sign_identity: Authority 불일치" >&2
        echo "       expected: '$SIGN_IDENTITY'" >&2
        echo "       actual:   '$actual_authority'" >&2
        return 1
    fi
}

SIGN_FLAGS=()
IS_DEVELOPER_ID=0
case "$SIGN_IDENTITY" in
    "Developer ID Application:"*) IS_DEVELOPER_ID=1 ;;
esac

if verify_sign_identity; then
    if [ "$IS_DEVELOPER_ID" -eq 1 ]; then
        # Developer ID: notarization 필수 조건 — Hardened Runtime + secure timestamp.
        # CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO 로 get-task-allow 자동 주입 차단
        # (커맨드라인 `build` 는 Release 여도 디버그용 get-task-allow 를 넣어 공증이 거부됨).
        SIGN_FLAGS=(
            CODE_SIGN_IDENTITY="$SIGN_IDENTITY"
            CODE_SIGN_STYLE=Manual
            ENABLE_HARDENED_RUNTIME=YES
            CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO
            OTHER_CODE_SIGN_FLAGS="--timestamp --options runtime"
        )
        SIGN_MODE="Developer ID + Hardened Runtime ($SIGN_IDENTITY)"
    else
        SIGN_FLAGS=(
            CODE_SIGN_IDENTITY="$SIGN_IDENTITY"
            CODE_SIGN_STYLE=Manual
            OTHER_CODE_SIGN_FLAGS="--timestamp=none"
        )
        SIGN_MODE="stable (identity: $SIGN_IDENTITY)"
    fi
else
    SIGN_FLAGS=(
        CODE_SIGN_IDENTITY="-"
        CODE_SIGN_STYLE=Manual
    )
    IS_DEVELOPER_ID=0
    SIGN_MODE="ad-hoc (권한 매 빌드마다 재요청됨 — 영구 셋업: ./scripts/setup-signing.sh)"
fi

echo "🚀 WinMac Key v${VERSION} 릴리스 시작"
echo "   🔐 서명: $SIGN_MODE"
echo ""

if [ "$SKIP_RELEASE" -eq 0 ]; then
    if [ "$IS_DEVELOPER_ID" -ne 1 ]; then
        echo "정식 배포에는 기존 WinMac Key Developer ID 서명이 필요합니다." >&2
        exit 1
    fi
    if [ -n "$(git -C "$PROJECT_DIR" status --porcelain)" ]; then
        echo "정식 배포에는 검증할 커밋과 일치하는 깨끗한 체크아웃이 필요합니다." >&2
        exit 1
    fi
    if [ ! -r "$UPDATE_SIGN_KEY" ]; then
        echo "정식 배포용 업데이트 서명 키를 찾을 수 없습니다." >&2
        exit 1
    fi
fi

# Clean build directory
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"

# ── WinMacKey 앱 빌드 ─────────────────────────────────────────────────────────
echo "🔨 WinMacKey 빌드 중 (Release)..."
xcodebuild \
    -project "${PROJECT_DIR}/WinMacKey.xcodeproj" \
    -scheme "$SCHEME" \
    -configuration Release \
    -derivedDataPath "${BUILD_DIR}/DerivedData" \
    clean build \
    CONFIGURATION_BUILD_DIR="${BUILD_DIR}/Build" \
    "${SIGN_FLAGS[@]}" \
    2>&1 | tail -5

APP_PATH="${BUILD_DIR}/Build/${PRODUCT_NAME}.app"
if [ ! -d "$APP_PATH" ]; then
    echo "❌ 빌드 실패: ${PRODUCT_NAME}.app 없음"
    exit 1
fi

# 산출 .app 의 서명 정보 자동 진단 출력 — release 운영자가 즉시 확인 가능.
# codesign 출력을 한 번만 캡처하고 변수에서 추출 — pipe 닫힘으로 인한 SIGPIPE 회피.
echo "✅ 앱 빌드 완료"
echo ""
echo "   📜 빌드 산출물 서명 진단:"
CODESIGN_INFO="$(codesign -dvvv "$APP_PATH" 2>&1 || true)"
CODESIGN_DR="$(codesign -d -r- "$APP_PATH" 2>&1 || true)"
APP_AUTHORITY="$(printf '%s\n' "$CODESIGN_INFO" | awk -F= '/^Authority=/{print $2; exit}')"
APP_IDENT="$(printf '%s\n' "$CODESIGN_INFO" | awk -F= '/^Identifier=/{print $2; exit}')"
APP_DR="$(printf '%s\n' "$CODESIGN_DR" | awk -F'=> ' '/designated/{print $2; exit}')"
echo "      Identifier:             ${APP_IDENT:-<unknown>}"
echo "      Authority:              ${APP_AUTHORITY:-<none — ad-hoc>}"
echo "      Designated Requirement: ${APP_DR:-<unknown>}"
echo ""

# Match the Developer ID branch of the official v1.8.6 designated requirement.
if [ "$SKIP_RELEASE" -eq 0 ]; then
    RELEASE_REQUIREMENT='anchor apple generic and identifier "com.winmackey.app" and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "H825VTJ47P"'
    codesign --verify --deep --strict -R="$RELEASE_REQUIREMENT" "$APP_PATH"
fi

# ── 공증 — 앱 (Developer ID 빌드만) ──────────────────────────────────────────
# notarytool 은 .app 직접 제출 불가 → 임시 zip 제출 후 ticket 을 .app 에 staple.
# 이후 ZIP/DMG 는 staple 된 .app 으로 만들어진다.
if [ "$IS_DEVELOPER_ID" -eq 1 ]; then
    if xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
        echo "🍎 공증 제출 중 — 앱 (profile: $NOTARY_PROFILE, 수 분 소요)..."
        NOTARY_ZIP="${BUILD_DIR}/notary-app.zip"
        ditto -c -k --keepParent "$APP_PATH" "$NOTARY_ZIP"
        xcrun notarytool submit "$NOTARY_ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
        xcrun stapler staple "$APP_PATH"
        rm -f "$NOTARY_ZIP"
        echo "   ✅ 앱 공증 + staple 완료"
        echo ""
    else
        if [ "$SKIP_RELEASE" -eq 0 ]; then
            echo "정식 배포용 Apple 공증 프로필을 사용할 수 없습니다." >&2
            exit 1
        fi
        echo "⚠️  공증 프로필 '$NOTARY_PROFILE' 없음 — 서명만 하고 공증 건너뜀"
        echo ""
        IS_DEVELOPER_ID=0
    fi
fi

# ── ZIP 생성 (자동 업데이트 채널용) ─────────────────────────────────────────────
ZIP_NAME="${PRODUCT_NAME}-v${VERSION}.zip"
ZIP_PATH="${BUILD_DIR}/${ZIP_NAME}"
echo "🗜️  ZIP 생성 중..."
ditto -c -k --keepParent "$APP_PATH" "$ZIP_PATH"
echo "   ✅ ${ZIP_NAME} ($(du -h "${ZIP_PATH}" | cut -f1))"
cd "$PROJECT_DIR"
echo ""

# ── DMG 생성 (팀/외부 배포용) ────────────────────────────────────────────────
DMG_NAME="${PRODUCT_NAME}-v${VERSION}.dmg"
DMG_PATH="${BUILD_DIR}/${DMG_NAME}"
STAGING="${BUILD_DIR}/dmg-staging"

echo "💿 DMG 생성 중..."
rm -rf "$STAGING"
mkdir -p "$STAGING"
ditto "$APP_PATH" "$STAGING/${PRODUCT_NAME}.app"
ln -s /Applications "$STAGING/Applications"

# 빌드 산출물에 남아 있는 quarantine 흔적 제거 (있다면)
xattr -cr "$STAGING/${PRODUCT_NAME}.app" 2>/dev/null || true

hdiutil create \
    -volname "WinMacKey" \
    -srcfolder "$STAGING" \
    -ov -format UDZO \
    "$DMG_PATH" >/dev/null

echo "   ✅ ${DMG_NAME} ($(du -h "${DMG_PATH}" | cut -f1))"
echo ""

# ── 공증 — DMG (Developer ID 빌드만) ─────────────────────────────────────────
# DMG 자체도 공증+staple → 다운로드 후 오프라인에서도 Gatekeeper 통과.
if [ "$IS_DEVELOPER_ID" -eq 1 ]; then
    echo "🍎 공증 제출 중 — DMG (수 분 소요)..."
    xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG_PATH"
    echo "   ✅ DMG 공증 + staple 완료"
    echo ""
fi

# ── Ed25519 서명 (자동 업데이트 무결성 검증용) ────────────────────────────────
# LibreSSL은 Ed25519 미지원 — OpenSSL 3.x (brew) 사용
ED_OPENSSL=""
for candidate in \
    "/opt/homebrew/opt/openssl@3/bin/openssl" \
    "/opt/homebrew/bin/openssl" \
    "/usr/local/opt/openssl@3/bin/openssl" \
    "/usr/local/bin/openssl"
do
    if [ -x "$candidate" ] && "$candidate" version 2>/dev/null | grep -qE "^OpenSSL 3\."; then
        ED_OPENSSL="$candidate"
        break
    fi
done

SIG_FILES=()
if [ -f "$UPDATE_SIGN_KEY" ]; then
    if [ -z "$ED_OPENSSL" ]; then
        echo "❌ Update signing key는 있지만 OpenSSL 3.x를 찾지 못함 (LibreSSL은 Ed25519 미지원)"
        echo "   brew install openssl@3"
        exit 1
    fi
    embedded_key="$(sed -nE 's/.*static let updateSigningPublicKeyBase64: String = "([^"]+)".*/\1/p' "$PROJECT_DIR/WinMacKey/Services/UpdateService.swift")"
    signing_public_key="$("$ED_OPENSSL" pkey -in "$UPDATE_SIGN_KEY" -pubout -outform DER | tail -c 32 | base64)"
    if [ "$signing_public_key" != "$embedded_key" ]; then
        echo "배포 키의 공개키가 앱의 업데이트 검증 키와 일치하지 않습니다." >&2
        exit 1
    fi
    echo "✍️  Ed25519 서명 생성 중 ($($ED_OPENSSL version))..."
    for asset in "$ZIP_PATH" "$DMG_PATH"; do
        sig_path="${asset}.sig"
        if "$ED_OPENSSL" pkeyutl -sign -inkey "$UPDATE_SIGN_KEY" -rawin -in "$asset" -out "$sig_path" 2>/dev/null; then
            # 서명 직후 round-trip 검증 — 키와 자산 사이 정합성 즉시 확인
            if "$ED_OPENSSL" pkeyutl -verify -inkey "$UPDATE_SIGN_KEY" -rawin -in "$asset" -sigfile "$sig_path" >/dev/null 2>&1; then
                sig_size=$(stat -f%z "$sig_path" 2>/dev/null || stat -c%s "$sig_path" 2>/dev/null)
                echo "   ✅ $(basename "$sig_path") (${sig_size} bytes, self-verify OK)"
                SIG_FILES+=("$sig_path")
            else
                echo "   ❌ 서명 후 self-verify 실패: $(basename "$asset")"
                echo "       키와 자산 사이 round-trip 깨짐 — release 중단"
                exit 1
            fi
        else
            echo "   ❌ 서명 생성 실패: $(basename "$asset")"
            exit 1
        fi
    done
    echo ""
else
    echo "⚠️  Update signing key 없음: $UPDATE_SIGN_KEY"
    echo "    .sig 파일을 동봉하지 않으므로 앱의 자동 업데이트 검증이 활성화된 경우 실패합니다."
    echo "    영구 셋업: ./scripts/setup-update-signing.sh"
    echo ""
fi

if [ "$SKIP_RELEASE" -eq 1 ]; then
    echo "ℹ️  --no-release 플래그: GitHub Release 업로드를 건너뜁니다."
    echo ""
    echo "   📦 산출물:"
    echo "      $ZIP_PATH"
    echo "      $DMG_PATH"
    for sig in "${SIG_FILES[@]:-}"; do
        [ -n "$sig" ] && echo "      $sig"
    done
    exit 0
fi

# Verify the packaged bytes that users will actually download.
verify_packaged_app() {
    local app="$1"
    codesign --verify --deep --strict -R="$RELEASE_REQUIREMENT" "$app"
    xcrun stapler validate "$app"
    spctl --assess --type execute "$app"
    cmp "$APP_PATH/Contents/Info.plist" "$app/Contents/Info.plist"
    cmp "$APP_PATH/Contents/MacOS/$PRODUCT_NAME" "$app/Contents/MacOS/$PRODUCT_NAME"
}
VERIFY_DIR="$(mktemp -d "$BUILD_DIR/verify.XXXXXX")"
ditto -x -k "$ZIP_PATH" "$VERIFY_DIR/zip"
verify_packaged_app "$VERIFY_DIR/zip/$PRODUCT_NAME.app"
xcrun stapler validate "$DMG_PATH"
mkdir "$VERIFY_DIR/dmg"
(
    hdiutil attach -readonly -nobrowse -mountpoint "$VERIFY_DIR/dmg" "$DMG_PATH"
    trap 'hdiutil detach "$VERIFY_DIR/dmg"' EXIT
    verify_packaged_app "$VERIFY_DIR/dmg/$PRODUCT_NAME.app"
)

# ── GitHub Release ────────────────────────────────────────────────────────────
echo "📦 GitHub Release v${VERSION} 생성 중..."

(cd "$BUILD_DIR" && shasum -a 256 "$ZIP_NAME" "$DMG_NAME" "$ZIP_NAME.sig" "$DMG_NAME.sig" > SHA256SUMS.txt)
RELEASE_ASSETS=("$ZIP_PATH" "$DMG_PATH" "$BUILD_DIR/SHA256SUMS.txt")
for sig in "${SIG_FILES[@]:-}"; do
    [ -n "$sig" ] && RELEASE_ASSETS+=("$sig")
done

# 현재 HEAD를 명시적으로 target으로 지정 — gh release create는 기본적으로
# default branch (main)에 tag를 생성하므로 feature 브랜치에서 release할 때 필수.
RELEASE_TARGET="$(git rev-parse HEAD)"

gh release create "v${VERSION}" \
    "${RELEASE_ASSETS[@]}" \
    --target "$RELEASE_TARGET" \
    --title "WinMac Key v${VERSION}" \
    --notes "## WinMac Key v${VERSION}

### 변경 사항
- (릴리스 노트를 여기에 작성하세요)

### 다운로드
- \`${DMG_NAME}\` : 일반 사용자 (드래그 & 드롭 설치)
- \`${ZIP_NAME}\` : 앱 내 자동 업데이트용

### 설치
기존 앱을 정상 종료하고 DMG의 WinMacKey.app을 응용 프로그램 폴더에 복사한 뒤 실행하세요."

echo ""
echo "🎉 릴리스 v${VERSION} 완료!"
echo "   https://github.com/lee-minki/mac-windows-like-key/releases/tag/v${VERSION}"
