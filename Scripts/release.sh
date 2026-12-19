#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="iRing"
VERSION_FILE="$ROOT_DIR/VERSION"
ENTITLEMENTS_PATH="$ROOT_DIR/Scripts/iRing.entitlements"
ARCH="$(uname -m)"

PUBLISH=0
NOTARIZE="${NOTARIZE:-0}"
CUSTOM_VERSION=""

print_usage() {
    cat <<'EOF'
Usage: Scripts/release.sh [options]

Options:
  --version X.Y.Z[-beta.N]   Write version to VERSION before building
  --notarize                 Sign with Developer ID + Hardened Runtime, notarize via notarytool, and staple
  --publish                  Create/push git tag and upload artifacts to GitHub Releases
  -h, --help                 Show this help message

Environment variables:
  SIGN_IDENTITY              Explicit codesign identity (or use DEVELOPER_ID_APPLICATION)
  DEVELOPER_ID_APPLICATION   Explicit "Developer ID Application: ..." identity
  NOTARY_PROFILE             Keychain profile created via `xcrun notarytool store-credentials`
  APPLE_ID                   Apple ID email (used with APPLE_TEAM_ID + APPLE_APP_PASSWORD)
  APPLE_TEAM_ID              10-character Apple Developer Team ID
  APPLE_APP_PASSWORD         App-specific password for notarytool

See docs/RELEASE_SIGNING.md for setup steps.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --publish)
            PUBLISH=1
            shift
            ;;
        --notarize)
            NOTARIZE=1
            shift
            ;;
        --version)
            if [[ $# -lt 2 || -z "${2:-}" ]]; then
                echo "Error: --version requires an argument."
                exit 1
            fi
            CUSTOM_VERSION="$2"
            shift 2
            ;;
        -h|--help)
            print_usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1"
            print_usage
            exit 1
            ;;
    esac
done

cd "$ROOT_DIR"

if [[ -n "$CUSTOM_VERSION" ]]; then
    printf "%s\n" "$CUSTOM_VERSION" > "$VERSION_FILE"
fi

APP_VERSION="$(tr -d '[:space:]' < "$VERSION_FILE")"
if [[ -z "$APP_VERSION" ]]; then
    echo "Error: VERSION file is empty."
    exit 1
fi

TAG="v$APP_VERSION"
DIST_DIR="$ROOT_DIR/dist"
DMG_NAME="$APP_NAME-$TAG-macOS-$ARCH.dmg"
ZIP_NAME="$APP_NAME-$TAG-macOS-$ARCH.zip"
DMG_PATH="$DIST_DIR/$DMG_NAME"
ZIP_PATH="$DIST_DIR/$ZIP_NAME"
SUMS_PATH="$DIST_DIR/SHA256SUMS.txt"

CODESIGN_IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
DETECTED_DEV_ID="$(printf "%s\n" "$CODESIGN_IDENTITIES" | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -n 1)"

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    RESOLVED_SIGN_IDENTITY="$SIGN_IDENTITY"
elif [[ -n "${DEVELOPER_ID_APPLICATION:-}" ]]; then
    RESOLVED_SIGN_IDENTITY="$DEVELOPER_ID_APPLICATION"
elif [[ -n "$DETECTED_DEV_ID" ]]; then
    RESOLVED_SIGN_IDENTITY="$DETECTED_DEV_ID"
else
    RESOLVED_SIGN_IDENTITY="-"
fi

SHOULD_NOTARIZE=0
if [[ "$NOTARIZE" == "1" ]] \
    || [[ -n "${NOTARY_PROFILE:-}" ]] \
    || [[ -n "${APPLE_ID:-}" && -n "${APPLE_TEAM_ID:-}" && -n "${APPLE_APP_PASSWORD:-}" ]]; then
    SHOULD_NOTARIZE=1
fi

NOTARY_AUTH_ARGS=()
if [[ "$SHOULD_NOTARIZE" -eq 1 ]]; then
    if [[ "$RESOLVED_SIGN_IDENTITY" != Developer\ ID\ Application:* ]]; then
        echo "Error: Notarization requires a 'Developer ID Application' certificate in Keychain (or SIGN_IDENTITY)."
        echo "Found signing identity: '$RESOLVED_SIGN_IDENTITY'. See docs/RELEASE_SIGNING.md."
        exit 1
    fi
    if [[ -n "${NOTARY_PROFILE:-}" ]]; then
        NOTARY_AUTH_ARGS=(--keychain-profile "$NOTARY_PROFILE")
    elif [[ -n "${APPLE_ID:-}" && -n "${APPLE_TEAM_ID:-}" && -n "${APPLE_APP_PASSWORD:-}" ]]; then
        NOTARY_AUTH_ARGS=(--apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_PASSWORD")
    else
        echo "Error: Notarization requested, but no credentials provided."
        echo "Set NOTARY_PROFILE or APPLE_ID + APPLE_TEAM_ID + APPLE_APP_PASSWORD. See docs/RELEASE_SIGNING.md."
        exit 1
    fi
fi

echo "==> [1/4] Running iRingSelfTest..."
swift run iRingSelfTest

echo "==> [2/4] Building $APP_NAME $TAG (Release, identity: $RESOLVED_SIGN_IDENTITY)..."
SKIP_INSTALL=1 SIGN_IDENTITY="$RESOLVED_SIGN_IDENTITY" PREFER_DEVELOPER_ID=1 "$ROOT_DIR/Scripts/build_app.sh"

APP_SRC="$ROOT_DIR/build/$APP_NAME.app"
STAGE_DIR="$DIST_DIR/stage-$TAG"
rm -rf "$STAGE_DIR" "$DMG_PATH" "$ZIP_PATH" "$SUMS_PATH"
mkdir -p "$STAGE_DIR"

cp -R "$APP_SRC" "$STAGE_DIR/$APP_NAME.app"

if [[ "$RESOLVED_SIGN_IDENTITY" == Developer\ ID\ Application:* ]]; then
    echo "==> Signing staged app with Developer ID + Hardened Runtime..."
    codesign --force --deep --options runtime --timestamp \
        --entitlements "$ENTITLEMENTS_PATH" \
        --sign "$RESOLVED_SIGN_IDENTITY" \
        "$STAGE_DIR/$APP_NAME.app"
    codesign --verify --deep --strict --verbose=2 "$STAGE_DIR/$APP_NAME.app"
else
    echo "==> Signing staged app (portable ad-hoc). For commercial Developer ID + notarization, see docs/RELEASE_SIGNING.md."
    codesign --force --deep --sign - "$STAGE_DIR/$APP_NAME.app"
fi

ln -s /Applications "$STAGE_DIR/Applications"

IS_NOTARIZED=0
if [[ "$SHOULD_NOTARIZE" -eq 1 ]]; then
    echo "==> [3/4] Notarizing .app and packaging notarized $DMG_NAME and $ZIP_NAME..."
    ditto -c -k --sequesterRsrc --keepParent "$STAGE_DIR/$APP_NAME.app" "$ZIP_PATH"
    xcrun notarytool submit "$ZIP_PATH" "${NOTARY_AUTH_ARGS[@]}" --wait
    xcrun stapler staple "$STAGE_DIR/$APP_NAME.app"

    rm -f "$ZIP_PATH"
    ditto -c -k --sequesterRsrc --keepParent "$STAGE_DIR/$APP_NAME.app" "$ZIP_PATH"

    hdiutil create \
        -volname "$APP_NAME $TAG" \
        -srcfolder "$STAGE_DIR" \
        -ov \
        -format UDZO \
        "$DMG_PATH" >/dev/null

    codesign --force --timestamp --sign "$RESOLVED_SIGN_IDENTITY" "$DMG_PATH"
    xcrun notarytool submit "$DMG_PATH" "${NOTARY_AUTH_ARGS[@]}" --wait
    xcrun stapler staple "$DMG_PATH"

    echo "==> Verifying Gatekeeper assessments..."
    spctl -a -vv "$STAGE_DIR/$APP_NAME.app"
    spctl -a -t open --context context:primary-signature -vv "$DMG_PATH"
    IS_NOTARIZED=1
else
    echo "==> [3/4] Packaging $DMG_NAME and $ZIP_NAME..."
    hdiutil create \
        -volname "$APP_NAME $TAG" \
        -srcfolder "$STAGE_DIR" \
        -ov \
        -format UDZO \
        "$DMG_PATH" >/dev/null

    ditto -c -k --sequesterRsrc --keepParent "$STAGE_DIR/$APP_NAME.app" "$ZIP_PATH"
fi

rm -rf "$STAGE_DIR"

(
    cd "$DIST_DIR"
    shasum -a 256 "$DMG_NAME" "$ZIP_NAME" > "$SUMS_PATH"
)

echo "==> Release artifacts ready:"
cat "$SUMS_PATH"

if [[ "$PUBLISH" -eq 1 ]]; then
    echo "==> [4/4] Tagging and publishing GitHub Release $TAG..."
    if ! git rev-parse "$TAG" >/dev/null 2>&1; then
        git tag -a "$TAG" -m "Release $TAG"
    fi
    CURRENT_BRANCH="$(git rev-parse --abbrev-ref HEAD)"
    git push origin "$CURRENT_BRANCH"
    git push origin "$TAG"

    NOTES_FILE="$DIST_DIR/release_notes_$TAG.md"
    if [[ "$IS_NOTARIZED" -eq 1 ]]; then
        cat > "$NOTES_FILE" <<EOF
## iRing $TAG

### 快速安装
1. 下载下方 **\`$DMG_NAME\`**（或备用 \`.zip\`），将 \`iRing.app\` 拖入「应用程序」文件夹。
2. 本版本已通过 Apple Developer ID 签名与公证，可直接双击打开。
3. 首次打开后按引导开启 **辅助功能权限** 即可使用完整切窗与 8 向分屏能力。

### 校验值 (SHA256)
\`\`\`
$(cat "$SUMS_PATH")
\`\`\`
EOF
    else
        cat > "$NOTES_FILE" <<EOF
## iRing $TAG 内测版

### 快速安装
1. 下载下方 **\`$DMG_NAME\`**（或备用 \`.zip\`），将 \`iRing.app\` 拖入「应用程序」文件夹。
2. 由于内测包暂未经过 Apple 公证，首次打不开时在终端执行一次：
   \`\`\`bash
   xattr -cr /Applications/iRing.app
   \`\`\`
3. 打开 **iRing** 后按引导开启 **辅助功能权限** 即可使用完整切窗与 8 向分屏能力。

### 校验值 (SHA256)
\`\`\`
$(cat "$SUMS_PATH")
\`\`\`
EOF
    fi

    PRERELEASE_FLAG=()
    if [[ "$APP_VERSION" == *-* ]]; then
        PRERELEASE_FLAG+=(--prerelease)
    fi

    if gh release view "$TAG" >/dev/null 2>&1; then
        gh release upload "$TAG" "$DMG_PATH" "$ZIP_PATH" "$SUMS_PATH" --clobber
    else
        gh release create "$TAG" "$DMG_PATH" "$ZIP_PATH" "$SUMS_PATH" \
            --title "iRing $TAG" \
            --notes-file "$NOTES_FILE" \
            "${PRERELEASE_FLAG[@]}"
    fi
    rm -f "$NOTES_FILE"
fi
