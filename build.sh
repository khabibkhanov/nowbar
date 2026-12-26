#!/bin/zsh
# NowBar.app ni universal (Apple Silicon + Intel) qilib yig'adi.
# Odatiy: yig'ib ~/Applications ga o'rnatadi va ishga tushiradi.
# NO_INSTALL=1 ./build.sh - faqat build/NowBar.app (release.sh shunday chaqiradi).
set -e
cd "$(dirname "$0")"

[ -d vendor/sparkle/Sparkle.framework ] && [ -d vendor/MediaRemoteAdapter.framework ] || ./scripts/setup.sh

VERSION=$(tr -d '[:space:]' < VERSION)
FEED_URL="https://nowbar.renth.uz/appcast.xml"
# Sparkle EdDSA ochiq kaliti. Maxfiy kalit Keychain'da (generate_keys --account nowbar).
PUBLIC_ED_KEY="DntvaJllA9663iqrtGWaYs6Lcm61GGI4zBAlfWGi/pw=" # gitleaks:allow (ochiq kalit)

APP="build/NowBar.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$APP/Contents/Resources"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>uz.khabibkhanov.nowbar</string>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleLocalizations</key><array><string>uz</string><string>ru</string><string>en</string></array>
    <key>CFBundleName</key><string>NowBar</string>
    <key>CFBundleExecutable</key><string>NowBar</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSCalendarsFullAccessUsageDescription</key><string>NowBar shows your upcoming events at the notch. They stay on this Mac.</string>
    <key>SUFeedURL</key><string>$FEED_URL</string>
    <key>SUPublicEDKey</key><string>$PUBLIC_ED_KEY</string>
    <key>SUEnableAutomaticChecks</key><true/>
    <key>SUAllowsAutomaticUpdates</key><true/>
    <key>SUAutomaticallyUpdate</key><true/>
    <key>SUScheduledCheckInterval</key><integer>21600</integer>
</dict>
</plist>
PLIST

# macOS ruxsat oynasidagi izoh tizim tilida chiqadi (inglizchasi Info.plist'da).
calendar_reason() {
    mkdir -p "$APP/Contents/Resources/$1.lproj"
    echo "NSCalendarsFullAccessUsageDescription = \"$2\";" > "$APP/Contents/Resources/$1.lproj/InfoPlist.strings"
}
calendar_reason uz "NowBar yaqin tadbirlarni notch'da ko'rsatadi. Ular shu Mac'dan chiqmaydi."
calendar_reason ru "NowBar показывает ближайшие события у выреза. Они остаются на этом Mac."

# Tashqi bog'liqliklar ilova ichiga (ditto symlink'larni saqlaydi).
ditto vendor/sparkle/Sparkle.framework "$APP/Contents/Frameworks/Sparkle.framework"
ditto vendor/MediaRemoteAdapter.framework "$APP/Contents/Frameworks/MediaRemoteAdapter.framework"
cp vendor/mediaremote-adapter.pl "$APP/Contents/Resources/"
# Litsenziyalar binar bilan birga tarqatilishi shart (MIT, BSD-3).
cp LICENSE THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/"
# Ikonka scripts/render-assets.sh bilan yaratiladi (birinchi marta bo'lmasligi mumkin).
cp assets/taps-icon.png "$APP/Contents/Resources/"
[ -f assets/AppIcon.icns ] && cp assets/AppIcon.icns "$APP/Contents/Resources/"

for ARCH in arm64 x86_64; do
    swiftc -O -swift-version 5 -parse-as-library -target "$ARCH-apple-macos14.0" \
        -F vendor/sparkle -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
        *.swift -o "build/NowBar-$ARCH"
done
lipo -create build/NowBar-arm64 build/NowBar-x86_64 -output "$APP/Contents/MacOS/NowBar"
rm build/NowBar-arm64 build/NowBar-x86_64

# Ad-hoc imzo: ichkaridan tashqariga.
codesign --force --sign - "$APP/Contents/Frameworks/MediaRemoteAdapter.framework"
codesign --force --deep --sign - "$APP/Contents/Frameworks/Sparkle.framework"
codesign --force --sign - "$APP"
echo "Yig'ildi: $APP ($VERSION)"

[ -n "$NO_INSTALL" ] && exit 0

pkill -x NowBar 2>/dev/null && sleep 1 || true
pkill -f "NowBar.app/Contents/Resources/mediaremote-adapter.pl" 2>/dev/null || true
rm -rf "$HOME/Applications/NowBar.app"
ditto "$APP" "$HOME/Applications/NowBar.app"
open "$HOME/Applications/NowBar.app"
echo "OK: $HOME/Applications/NowBar.app"
