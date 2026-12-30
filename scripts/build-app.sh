#!/bin/zsh
# Builds the app (APP_NAME in app.env) and wraps it in a .app in ./build. Its name, identifiers and version come from app.env.
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG=${1:-release}
source "${APP_SETTINGS_FILE:-./app.env}"

# At most BUILD_JOBS compilers at once (default 2), at low priority, so the build doesn't take over the Mac.
JOBS="${BUILD_JOBS:-2}"
nice -n 15 swift build -c "$CONFIG" -j "$JOBS"
BIN_DIR="$(swift build -c "$CONFIG" -j "$JOBS" --show-bin-path)"

# The app is built in a folder whose name ends in .noindex: Spotlight skips it, so macOS doesn't register the
# build's app and extensions in the developer's own account (they would preview files there and could ask for
# permissions). Whatever got registered anyway is unregistered at the end. Testers copy the app from here.
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
unregister() {  # $1 = an app bundle: its extensions leave pluginkit, the app leaves LaunchServices
  [ -d "$1" ] || return 0
  for x in "$1"/Contents/PlugIns/*.appex(N); do pluginkit -r "$x" 2>/dev/null || true; done
  "$LSREGISTER" -u "$1" 2>/dev/null || true
}
OUT_DIR="build/app.noindex"
APP="$OUT_DIR/$APP_NAME.app"
# Builds before this change sat in build/ itself.
unregister "build/$APP_NAME.app"; rm -rf "build/$APP_NAME.app"
unregister "$APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/PlugIns"
cp "$BIN_DIR/MacApp" "$APP/Contents/MacOS/$EXECUTABLE_NAME"
# Drop debug symbols and local symbol names: they carry the build machine's folder paths, which must not ship.
strip -S -x "$APP/Contents/MacOS/$EXECUTABLE_NAME"

if [ ! -f Packaging/AppIcon.icns ]; then
  swift scripts/make-icon.swift build/AppIcon.iconset
  iconutil -c icns build/AppIcon.iconset -o Packaging/AppIcon.icns
  rm -rf build/AppIcon.iconset
fi
cp Packaging/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

xml() { print -r -- "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }

# File Tools' Finder extension (a Finder Sync app extension). SwiftPM can't build app extensions, so it is compiled
# here with swiftc from FinderExtension/ plus the menu format it shares with the app. The app works without it
# (Services stay available) and the self-test never needs it.
EXT_NAME="${EXECUTABLE_NAME}Finder"
EXT="$APP/Contents/PlugIns/$EXT_NAME.appex"
mkdir -p "$EXT/Contents/MacOS" build
nice -n 15 swiftc -O -parse-as-library -module-name "$EXT_NAME" -target "$(uname -m)-apple-macos14.0" \
  -framework FinderSync -Xlinker -e -Xlinker _NSExtensionMain \
  FinderExtension/FinderSync.swift Sources/ToolboxCore/Files/FinderMenuSpec.swift -o "$EXT/Contents/MacOS/$EXT_NAME"
strip -S -x "$EXT/Contents/MacOS/$EXT_NAME"
cat > "$EXT/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$(xml "$EXT_NAME")</string>
  <key>CFBundleDisplayName</key><string>Finder menu</string>
  <key>CFBundleIdentifier</key><string>$(xml "$BUNDLE_ID").finder</string>
  <key>CFBundleExecutable</key><string>$(xml "$EXT_NAME")</string>
  <key>CFBundlePackageType</key><string>XPC!</string>
  <key>CFBundleShortVersionString</key><string>$(xml "$VERSION")</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHumanReadableCopyright</key><string>$(xml "${COPYRIGHT:-}")</string>
  <key>ToolboxAppBundleID</key><string>$(xml "$BUNDLE_ID")</string>
  <key>ToolboxURLScheme</key><string>$(xml "$URL_SCHEME")</string>
  <key>NSExtension</key><dict>
    <key>NSExtensionPointIdentifier</key><string>com.apple.FinderSync</string>
    <key>NSExtensionPrincipalClass</key><string>FinderSyncExtension</string>
    <key>NSExtensionAttributes</key><dict/>
  </dict>
</dict>
</plist>
PLIST
plutil -lint "$EXT/Contents/Info.plist" >/dev/null
# Sandboxed, as Finder Sync requires; it may only read the menu and write hand-off lists in the app's data folder.
cat > "build/$EXT_NAME.entitlements" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.security.app-sandbox</key><true/>
  <key>com.apple.security.temporary-exception.files.home-relative-path.read-write</key>
  <array><string>/Library/Application Support/$(xml "$BUNDLE_ID")/Finder/</string></array>
</dict>
</plist>
PLIST
# Quick Look previews and thumbnails (M6): data-based preview extensions, one per family so each can be switched
# off in System Settings, plus one thumbnail extension. One binary, compiled once with swiftc from QuickLookExtension/
# and the Foundation-only preview core, is copied into each. The types each one claims come from the formats table
# in PreviewFormats.swift (between FORMATS-BEGIN and FORMATS-END).
FORMATS=Sources/ToolboxCore/Previews/PreviewFormats.swift
formats() { awk '/FORMATS-BEGIN/{on=1;next} /FORMATS-END/{on=0} on && /\|/' "$FORMATS" | sed -e 's/^ *//' -e "s/\\\$ID/$BUNDLE_ID/g"; }
# Types claimed by a family ($1) for previews, or (with $2 = thumb) the types with thumbnails.
ql_types() {
  formats | awk -F'|' -v fam="$1" -v mode="${2:-}" '
    (mode == "thumb" && $8 == "yes") || (mode != "thumb" && $2 == fam) {
      n = split($4, a, " "); for (i = 1; i <= n; i++) if (a[i] != "-") print a[i]
      if ($5 != "-") print $5 }' | awk '!seen[$0]++' | while read -r t; do print -r -- "<string>$(xml "$t")</string>"; done
}
# Compiled once into one object, then linked once per extension with its own name in a small section, so each
# binary has its own UUID: the system log names a process from its binary's UUID, and identical copies all showed
# up under one extension's name.
QL_MOD="${EXECUTABLE_NAME}QuickLook"
QL_TARGET="$(uname -m)-apple-macos14.0"
mkdir -p build/ql
nice -n 15 swiftc -O -wmo -parse-as-library -module-name "$QL_MOD" -target "$QL_TARGET" -c \
  QuickLookExtension/*.swift Sources/ToolboxCore/Previews/*.swift Sources/ToolboxCore/Plurals.swift -o "build/ql/$QL_MOD.o"
# $1 appex name, $2 bundle id suffix, $3 extension point, $4 principal class, $5 attributes (plist XML),
# $6 the name shown in System Settings › Login Items & Extensions.
ql_appex() {
  local name="$1" dir="$APP/Contents/PlugIns/$1.appex"
  mkdir -p "$dir/Contents/MacOS"
  print -rn -- "$name" > "build/ql/$name.id"
  nice -n 15 swiftc -target "$QL_TARGET" -framework Quartz -framework QuickLookThumbnailing \
    -Xlinker -e -Xlinker _NSExtensionMain -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __gw_appex -Xlinker "build/ql/$name.id" \
    "build/ql/$QL_MOD.o" -o "$dir/Contents/MacOS/$name"
  strip -S -x "$dir/Contents/MacOS/$name"
  cat > "$dir/Contents/Info.plist" <<QLPLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$(xml "$name")</string>
  <key>CFBundleDisplayName</key><string>$(xml "$6")</string>
  <key>CFBundleIdentifier</key><string>$(xml "$BUNDLE_ID").$2</string>
  <key>CFBundleExecutable</key><string>$(xml "$name")</string>
  <key>CFBundlePackageType</key><string>XPC!</string>
  <key>CFBundleShortVersionString</key><string>$(xml "$VERSION")</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHumanReadableCopyright</key><string>$(xml "${COPYRIGHT:-}")</string>
  <key>ToolboxAppBundleID</key><string>$(xml "$BUNDLE_ID")</string>
  <key>ToolboxAppName</key><string>$(xml "$APP_NAME")</string>
  <key>NSExtension</key><dict>
    <key>NSExtensionPointIdentifier</key><string>$3</string>
    <key>NSExtensionPrincipalClass</key><string>$4</string>
    <key>NSExtensionAttributes</key><dict>$5</dict>
  </dict>
</dict>
</plist>
QLPLIST
  plutil -lint "$dir/Contents/Info.plist" >/dev/null
  # Sandboxed: reads the files it previews (and, for Markdown, pictures next to them); writes only its own log and
  # debug copy in the app's Previews folder.
  cat > "build/$name.entitlements" <<QLPLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.security.app-sandbox</key><true/>
  <key>com.apple.security.temporary-exception.files.home-relative-path.read-write</key>
  <array><string>/Library/Application Support/$(xml "$BUNDLE_ID")/Previews/</string></array>
  <key>com.apple.security.temporary-exception.files.home-relative-path.read-only</key>
  <array><string>/</string></array>
  <key>com.apple.security.temporary-exception.files.absolute-path.read-only</key>
  <array><string>/Volumes/</string></array>
</dict>
</plist>
QLPLIST
}
# One name per extension in System Settings (the same family names the Previews page uses).
typeset -A QL_TITLE
QL_TITLE=(markdown "Markdown previews" code "Code and data previews" images "Picture previews (SVG, QOI)" print3d "3D model and printing previews")
for fam in markdown code images print3d; do
  ql_appex "${EXECUTABLE_NAME}Preview${(C)fam}" "preview.$fam" com.apple.quicklook.preview PreviewProvider \
    "<key>QLIsDataBasedPreview</key><true/><key>QLSupportedContentTypes</key><array>$(ql_types $fam)</array>" "${QL_TITLE[$fam]}"
done
ql_appex "${EXECUTABLE_NAME}Thumbnails" thumbnails com.apple.quicklook.thumbnail ThumbnailProvider \
  "<key>QLSupportedContentTypes</key><array>$(ql_types - thumb)</array><key>QLThumbnailMinimumDimension</key><integer>16</integer>" \
  "Thumbnails"
# Types macOS doesn't know yet (QOI, G-code, R Markdown …), declared as imported so the extensions can claim them.
IMPORTED_TYPES="$(formats | awk -F'|' '$5 != "-" { print }' | while IFS='|' read -r id fam title sys imp conf exts thumb res; do
  print -r -- "<dict><key>UTTypeIdentifier</key><string>$(xml "$imp")</string><key>UTTypeDescription</key><string>$(xml "$title")</string>"
  print -r -- "<key>UTTypeConformsTo</key><array>$(for c in ${=conf}; do print -rn -- "<string>$(xml "$c")</string>"; done)</array>"
  print -r -- "<key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array>$(for e in ${=exts}; do print -rn -- "<string>$(xml "$e")</string>"; done)</array></dict></dict>"
done)"

# Checksum files (opened in the Checksums window; the user can make us their default app in Settings).
CHECKSUM_EXTS="$(sed -n '/CHECKSUM-EXTENSIONS-BEGIN/,/CHECKSUM-EXTENSIONS-END/p' Sources/ToolboxCore/Files/Checksums.swift | grep -o '"[^"]*"' | tr -d '"' | while read -r e; do print -rn -- "<string>$(xml "$e")</string>"; done)"
[ -n "$CHECKSUM_EXTS" ] || { echo "no checksum extensions found" >&2; exit 1; }

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$(xml "$APP_NAME")</string>
  <key>CFBundleDisplayName</key><string>$(xml "$APP_NAME")</string>
  <key>CFBundleIdentifier</key><string>$(xml "$BUNDLE_ID")</string>
  <key>CFBundleExecutable</key><string>$(xml "$EXECUTABLE_NAME")</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleShortVersionString</key><string>$(xml "$VERSION")</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHumanReadableCopyright</key><string>$(xml "${COPYRIGHT:-}")</string>
  <key>NSLocationUsageDescription</key><string>$(xml "$APP_NAME") reads the Wi-Fi network's name for the network meter (macOS treats network names as location). It never reads where you are.</string>
  <key>NSLocationWhenInUseUsageDescription</key><string>$(xml "$APP_NAME") reads the Wi-Fi network's name for the network meter (macOS treats network names as location). It never reads where you are.</string>
  <key>NSLocalNetworkUsageDescription</key><string>$(xml "$APP_NAME") looks for devices on your network when you run the network scanner.</string>
  <key>NSAppleEventsUsageDescription</key><string>$(xml "$APP_NAME") asks macOS for an administrator password only for the one change you started (for example installing its command line tool).</string>
  <key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>$(xml "$BUNDLE_ID").commands</string><key>CFBundleURLSchemes</key><array><string>$(xml "$URL_SCHEME")</string></array></dict></array>
  <key>UTExportedTypeDeclarations</key><array><dict>
    <key>UTTypeIdentifier</key><string>$(xml "$BUNDLE_ID").backup</string>
    <key>UTTypeDescription</key><string>$(xml "$APP_NAME") settings</string>
    <key>UTTypeConformsTo</key><array><string>public.json</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>$(xml "$BACKUP_EXTENSION")</string></array></dict>
  </dict></array>
  <key>UTImportedTypeDeclarations</key><array>
$IMPORTED_TYPES
  </array>
  <key>CFBundleDocumentTypes</key><array><dict>
    <key>CFBundleTypeName</key><string>$(xml "$APP_NAME") settings</string>
    <key>CFBundleTypeRole</key><string>Editor</string>
    <key>LSHandlerRank</key><string>Owner</string>
    <key>LSItemContentTypes</key><array><string>$(xml "$BUNDLE_ID").backup</string></array>
  </dict><dict>
    <key>CFBundleTypeName</key><string>Picture</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>LSItemContentTypes</key><array><string>public.image</string><string>com.adobe.pdf</string></array>
  </dict><dict>
    <key>CFBundleTypeName</key><string>File list</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>CFBundleTypeExtensions</key><array><string>efu</string><string>gwsindex</string></array>
  </dict><dict>
    <key>CFBundleTypeName</key><string>Checksum file</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>CFBundleTypeExtensions</key><array>$CHECKSUM_EXTS</array>
  </dict><dict>
    <key>CFBundleTypeName</key><string>Saved disk scan</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Owner</string>
    <key>CFBundleTypeExtensions</key><array><string>gwspace</string></array>
  </dict><dict>
    <key>CFBundleTypeName</key><string>File or folder</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>None</string>
    <key>LSItemContentTypes</key><array><string>public.item</string><string>public.folder</string></array>
  </dict></array>
  <key>NSServices</key><array>
    <dict><key>NSMenuItem</key><dict><key>default</key><string>Batch Rename with $(xml "$APP_NAME")</string></dict>
      <key>NSMessage</key><string>renameFiles</string><key>NSPortName</key><string>$(xml "$APP_NAME")</string>
      <key>NSSendFileTypes</key><array><string>public.item</string></array><key>NSRequiredContext</key><dict/></dict>
    <dict><key>NSMenuItem</key><dict><key>default</key><string>Resize or Convert with $(xml "$APP_NAME")</string></dict>
      <key>NSMessage</key><string>resizeImages</string><key>NSPortName</key><string>$(xml "$APP_NAME")</string>
      <key>NSSendFileTypes</key><array><string>public.image</string><string>com.adobe.pdf</string></array><key>NSRequiredContext</key><dict/></dict>
    <dict><key>NSMenuItem</key><dict><key>default</key><string>Checksums with $(xml "$APP_NAME")</string></dict>
      <key>NSMessage</key><string>checksums</string><key>NSPortName</key><string>$(xml "$APP_NAME")</string>
      <key>NSSendFileTypes</key><array><string>public.item</string></array><key>NSRequiredContext</key><dict/></dict>
  </array>
  <key>ToolboxURLScheme</key><string>$(xml "$URL_SCHEME")</string>
  <key>ToolboxCLIName</key><string>$(xml "$COMMAND_NAME")</string>
  <key>ToolboxBackupExtension</key><string>$(xml "$BACKUP_EXTENSION")</string>
  <key>ToolboxAppName</key><string>$(xml "$APP_NAME")</string>
  <key>AppHomePage</key><string>$(xml "${HOME_URL:-}")</string>
  <key>AppRepository</key><string>$(xml "${SOURCE_URL:-}")</string>
  <key>UpdateFeedURL</key><string>$(xml "${UPDATE_FEED_URL:-}")</string>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# Signing: our self-signed "Grabwell Utilities" certificate when this Mac has it (permissions survive updates),
# otherwise ad hoc. Nested code (Finder and Quick Look extensions from later milestones, in Contents/PlugIns) is
# signed first, then the app. Setup and backup of the certificate: ~/.grabwell-signing/README.txt.
SIGN_DIR="${GRABWELL_SIGNING_DIR:-$HOME/.grabwell-signing}"
SIGN_KC="$HOME/Library/Keychains/grabwell-signing.keychain-db"
if [ -f "$SIGN_DIR/keychain-password.txt" ] && [ -f "$SIGN_KC" ]; then
  security unlock-keychain -p "$(cat "$SIGN_DIR/keychain-password.txt")" "$SIGN_KC"
  SIGN_ARGS=(--keychain "$SIGN_KC" --sign "Grabwell Utilities")
else
  SIGN_ARGS=(--sign -)
fi
for ext in "$APP"/Contents/PlugIns/*.appex(N); do
  ent="build/$(basename "$ext" .appex).entitlements"
  [ -f "$ent" ] || ent="Packaging/$(basename "$ext" .appex).entitlements"
  if [ -f "$ent" ]; then codesign --force "${SIGN_ARGS[@]}" --entitlements "$ent" "$ext" >/dev/null
  else codesign --force "${SIGN_ARGS[@]}" "$ext" >/dev/null; fi
done
rmdir "$APP/Contents/PlugIns" 2>/dev/null || true
codesign --force "${SIGN_ARGS[@]}" "$APP" >/dev/null
# Never leave the build registered in this account (see OUT_DIR above); report any row that stays.
unregister "$APP"
LEFT="$(pluginkit -mAv 2>/dev/null | grep -F "$PWD/$OUT_DIR/" || true)"
[ -z "$LEFT" ] || { echo "warning: still registered with pluginkit:" >&2; print -r -- "$LEFT" >&2; }
echo "Built $APP"
