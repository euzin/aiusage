#!/bin/bash
# release 빌드 후 dist/AIUsage.app 번들을 만든다.
#
# 환경 변수(모두 선택):
#   AIUSAGE_VERSION    번들 버전. 없으면 가장 가까운 git tag(v 접두사 제거), tag도 없으면 0.0.0
#   AIUSAGE_BUNDLE_ID  bundle identifier. 기본값 dev.aiusage.AIUsage
#   AIUSAGE_REPO       GitHub 저장소(owner/name). 주면 설정 화면에 새 버전 확인 항목이 생긴다
#   AIUSAGE_UNIVERSAL  1이면 arm64 + x86_64 universal binary로 빌드한다(Xcode 전체 설치 필요)
#   AIUSAGE_SIGN_ID    codesign identity. 없으면 ad-hoc 서명(-)
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${AIUSAGE_VERSION:-$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || true)}"
VERSION="${VERSION:-0.0.0}"
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
BUNDLE_ID="${AIUSAGE_BUNDLE_ID:-dev.aiusage.AIUsage}"
REPO="${AIUSAGE_REPO:-}"
SIGN_ID="${AIUSAGE_SIGN_ID:--}"

ARCH_FLAGS=()
if [ "${AIUSAGE_UNIVERSAL:-0}" = "1" ]; then
    ARCH_FLAGS=(--arch arm64 --arch x86_64)
fi

swift build -c release ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}
BIN="$(swift build -c release ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --show-bin-path)/AIUsage"

APP="dist/AIUsage.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp -f "$BIN" "$APP/Contents/MacOS/AIUsage"

# 번역 파일과 아이콘. 코드는 Bundle.main에서 문자열을 찾으므로 Contents/Resources 바로 아래에 둔다.
for lproj in Resources/*.lproj; do
    mkdir -p "$APP/Contents/Resources/$(basename "$lproj")"
    cp -f "$lproj"/*.strings "$APP/Contents/Resources/$(basename "$lproj")/"
done
if [ -f Resources/AppIcon.icns ]; then
    cp -f Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>AIUsage</string>
    <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
    <key>CFBundleExecutable</key><string>AIUsage</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleLocalizations</key><array><string>en</string><string>ko</string></array>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>AIUsageRepository</key><string>${REPO}</string>
</dict>
</plist>
EOF

if [ "$SIGN_ID" = "-" ]; then
    codesign --force --sign - "$APP"
else
    # Developer ID 서명. 공증(notarization)에는 hardened runtime이 필요하다.
    codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$APP"
fi
echo "built: $PWD/$APP (version $VERSION, $BUNDLE_ID)"
