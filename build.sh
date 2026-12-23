#!/bin/bash
# Builds Mac Wi-Fi Signer.app into ./dist and signs it.
set -euo pipefail
cd "$(dirname "$0")"

CONFIG="${1:-release}"
APP="dist/Mac Wi-Fi Signer.app"

echo "▸ Compilation ($CONFIG)…"
swift build -c "$CONFIG"
BIN="$(swift build -c "$CONFIG" --show-bin-path)/MacWiFiSigner"

echo "▸ Assemblage du bundle…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MacWiFiSigner"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>                  <string>Mac Wi-Fi Signer</string>
    <key>CFBundleDisplayName</key>           <string>Mac Wi-Fi Signer</string>
    <key>CFBundleExecutable</key>            <string>MacWiFiSigner</string>
    <key>CFBundleIdentifier</key>            <string>io.github.tmzvqs.macwifisigner</string>
    <key>CFBundleVersion</key>               <string>1.1.4</string>
    <key>CFBundleShortVersionString</key>    <string>1.1.4</string>
    <key>CFBundlePackageType</key>           <string>APPL</string>
    <key>CFBundleIconFile</key>              <string>AppIcon</string>
    <key>LSMinimumSystemVersion</key>        <string>14.0</string>
    <key>LSApplicationCategoryType</key>     <string>public.app-category.developer-tools</string>
    <key>CFBundleDocumentTypes</key>
    <array><dict>
        <key>CFBundleTypeName</key>          <string>Appli iPhone (.ipa)</string>
        <key>CFBundleTypeRole</key>          <string>Viewer</string>
        <key>LSHandlerRank</key>             <string>Default</string>
        <key>LSItemContentTypes</key>        <array><string>com.apple.itunes.ipa</string></array>
    </dict></array>
    <key>UTImportedTypeDeclarations</key>
    <array><dict>
        <key>UTTypeIdentifier</key>          <string>com.apple.itunes.ipa</string>
        <key>UTTypeDescription</key>         <string>Appli iPhone</string>
        <key>UTTypeConformsTo</key>          <array><string>public.data</string></array>
        <key>UTTypeTagSpecification</key>
        <dict><key>public.filename-extension</key><array><string>ipa</string></array></dict>
    </dict></array>
    <key>NSHighResolutionCapable</key>       <true/>
    <key>NSHumanReadableCopyright</key>      <string>Mac Wi-Fi Signer</string>
</dict>
</plist>
PLIST

# The debug map names every source file by its absolute path on this Mac;
# a release build has no use for it.
[ "$CONFIG" = "release" ] && strip -S "$APP/Contents/MacOS/MacWiFiSigner" 2>/dev/null

# Signed with the local certificate when there is one (./signing-cert.sh makes
# it): the in-app updater only installs a new version signed like the running
# one. Ad hoc otherwise.
IDENTITY="-"
if security find-identity -p codesigning 2>/dev/null | grep -q "TmzVQS Local Signing"; then
    IDENTITY="TmzVQS Local Signing"
fi
if [ "$IDENTITY" = "-" ]; then
    echo "▸ Signature (ad hoc : ./signing-cert.sh crée le certificat local)…"
else
    echo "▸ Signature ($IDENTITY)…"
fi
codesign --force --sign "$IDENTITY" "$APP" 2>/dev/null

echo "✓ $APP prêt"
