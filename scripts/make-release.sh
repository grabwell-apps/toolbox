#!/bin/zsh
# Builds and packages the app for installing without the source:
#   build/release/<APP_NAME with dashes>-<VERSION>.dmg (the app and a link to Applications), INSTALL.txt, SHA256SUMS.txt.
# Steps: release build through the load gate (scripts/build-app.sh), version and signature checks, the disk image, then a
# scan of every file inside the image for local paths, user names, keys and gateway addresses. Publishing is a separate,
# manual step. Run it as  scripts/gated.sh scripts/make-release.sh  (or plainly: the build step asks the gate itself).
#   --no-build   package the app already in build/ (it must still match app.env's version)
# Private values to look for can be listed in RELEASE_SECRETS_FILE (KEY=value lines, default ../.env); they are compared
# without being printed.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
source "${APP_SETTINGS_FILE:-./app.env}"
BUILD=1
for a in "$@"; do
  case "$a" in
    --no-build) BUILD=0 ;;
    *) echo "usage: $0 [--no-build]" >&2; exit 2 ;;
  esac
done

# 1. Build (the gate runs it in place when this script is already under the gate).
[ "$BUILD" = 1 ] && scripts/gated.sh scripts/build-app.sh

APP="build/app.noindex/$APP_NAME.app"   # where build-app.sh puts it (Spotlight and LaunchServices skip it)
[ -d "$APP" ] || { echo "No $APP: run scripts/build-app.sh first" >&2; exit 1; }
BUILT=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
[ "$BUILT" = "$VERSION" ] || { echo "$APP is version $BUILT, app.env says $VERSION: rebuild first" >&2; exit 1; }
for x in "$APP/Contents/PlugIns/"*.appex(N); do
  v=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$x/Contents/Info.plist")
  [ "$v" = "$VERSION" ] || { echo "$(basename "$x") is version $v, not $VERSION: rebuild" >&2; exit 1; }
done
codesign --verify --deep --strict "$APP"

OUT=build/release
# Dashes, not spaces: GitHub turns spaces in uploaded file names into dots, which would break SHA256SUMS.txt.
NAME="${APP_NAME// /-}-$VERSION"
rm -rf "$OUT"; mkdir -p "$OUT"

# 2. Install notes, shipped in the disk image and next to it.
cat > "$OUT/INSTALL.txt" <<NOTES
$APP_NAME $VERSION: installing

1. Open $NAME.dmg and drag $APP_NAME to Applications.
2. The app is not signed by an Apple Developer ID, so the first time macOS refuses to open it. Either:
   - open it once, then System Settings › Privacy & Security › "Open Anyway"; or
   - in Terminal: xattr -dr com.apple.quarantine "/Applications/$APP_NAME.app"
   On a standard (non-admin) account, copying to Applications and "Open Anyway" ask for an administrator's name and
   password. Without one, put the app in Applications inside your home folder (~/Applications) and use the xattr line
   above with that path.
3. $APP_NAME lives in the menu bar. Turn on the tools you want in its settings window. Each tool asks for a macOS
   permission only when you switch it on, and the welcome page explains why:
   - Accessibility: Window Zones and Workspaces move and resize windows; Pointer Tools.
   - Input Monitoring: Pointer Tools and Presenter Tools react to keys and clicks in other apps.
   - Screen Recording: pinned copies of windows (Window Zones) and Presenter Tools' zoom and capture.
   - Full Disk Access: File Search, Disk Space and System Diagnostics read names and sizes in protected folders.
   - Local Network: the Network Tools scanner. Location: the Wi-Fi name in the network meter (never where you are).
   - Notifications: finished jobs and alerts you set up.
4. Finder right-click menu and Quick Look previews: open System Settings › General › Login Items & Extensions and
   switch on the $APP_NAME extensions you want (Settings › General in the app shows their state).
5. Command line (optional): Settings › General › Install Command Line Tool puts ${COMMAND_NAME} in /usr/local/bin.
6. Updating from an older copy? macOS may keep the old copy's permissions: if a tool stops working, switch its entry
   off and on again under System Settings › Privacy & Security.

Uninstalling: quit the app and move it to the Bin. Settings › General › Remove All My Data first also deletes its
settings and moves ~/Library/Application Support/$BUNDLE_ID to the Bin.

Everything stays on this Mac: no analytics, no error reports sent. The app goes online only for features you turn on
or ask for: VirusTotal look-ups, the public-address lookup, downloading the network maker list, hosts lists from an
address you type, and update checks.
Requires macOS 14 or later, built for $(uname -m).
NOTES
[ -z "${TRADEMARK_NOTICE:-}" ] || printf '\n%s\n' "$TRADEMARK_NOTICE" >> "$OUT/INSTALL.txt"

# 3. Disk image: the app (copied with ditto so signatures and attributes stay intact), Applications, the notes.
STAGE=$(mktemp -d "/tmp/${APP_NAME// /-}-dmg.XXXXXX")
MNT=""
cleanup() {
  [ -n "$MNT" ] && hdiutil detach -quiet "$MNT" 2>/dev/null || true
  [ -n "$MNT" ] && rmdir "$MNT" 2>/dev/null || true
  rm -rf "$STAGE"
}
trap cleanup EXIT
ditto "$APP" "$STAGE/$APP_NAME.app"
ln -s /Applications "$STAGE/Applications"
cp "$OUT/INSTALL.txt" "$STAGE/INSTALL.txt"
hdiutil create -quiet -volname "$APP_NAME $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -imagekey zlib-level=9 \
  "$OUT/$NAME.dmg"
hdiutil verify -quiet "$OUT/$NAME.dmg"

# 4. Scan what ships: mount the image read-only and read the strings of every file in it.
MNT=$(mktemp -d "/tmp/${APP_NAME// /-}-scan.XXXXXX")
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$MNT" "$OUT/$NAME.dmg"
FIXED=$(mktemp "$STAGE/fixed.XXXXXX")   # fixed strings to look for, one per line (never printed)
LABEL=$(mktemp "$STAGE/label.XXXXXX")   # what each line is, for the report
add() { [ ${#2} -ge 4 ] || return 0; print -r -- "$2" >> "$FIXED"; print -r -- "$1" >> "$LABEL"; }
ME=$(id -un)
add "your home folder" "$HOME"
add "your user folder" "/Users/$ME/"
add "the source folder" "$ROOT"
add "the workspace folder" "${ROOT:h}"
# Names of the folders between the home folder and the source, as path parts.
rel="${ROOT:h}"; rel="${rel#$HOME/}"
for part in ${(s:/:)rel}; do add "a workspace folder name" "/$part/"; add "a workspace folder name" "$part/"; done
add "your git name" "$(git config user.name 2>/dev/null || true)"
add "your git email" "$(git config user.email 2>/dev/null || true)"
SECRETS="${RELEASE_SECRETS_FILE:-$ROOT/../.env}"
if [ -f "$SECRETS" ]; then
  while IFS= read -r line; do
    line="${line#export }"; [[ "$line" == *=* && "$line" != \#* ]] || continue
    v="${line#*=}"; v="${v%\"}"; v="${v#\"}"; v="${v%\'}"; v="${v#\'}"
    [ ${#v} -ge 8 ] && add "a value from the secrets file (${line%%=*})" "$v"
  done < "$SECRETS"
fi
# Key and gateway shapes, and any user folder other than the placeholders the app shows in examples.
# (Written in pieces so this script itself passes the same kind of scan.)
PATTERNS='sk''-ant-[A-Za-z0-9_-]{8,}|gh[pousr]_[A-Za-z0-9]{20,}|github''_pat_[A-Za-z0-9_]{20,}|xox[abprs]-[A-Za-z0-9-]{10,}|AKIA[0-9A-Z]{16}|-----BEGIN [A-Z ]*PRIVATE KEY|ANTHROPIC_[A-Z_]*=|api[_-]?key=[A-Za-z0-9]{12,}|https?://[^ ]*(gateway|proxy)[^ ]*\.(workers\.dev|ngrok|run\.app)|/Users/[A-Za-z0-9._-]+/'
ALLOWED_USERS='/Users/(me|you|name|user|username|Shared|someone|example)/'

found=0; files=0; machos=0; unstripped=0
TXT=$(mktemp "$STAGE/strings.XXXXXX")
while IFS= read -r -d '' f; do
  files=$((files + 1))
  if file -b "$f" | grep -q 'Mach-O'; then
    machos=$((machos + 1))
    # strip -S -x leaves no debug map (OSO/SO entries) and no local symbols.
    if nm -ap "$f" 2>/dev/null | grep -qE ' (OSO|SO|FUN|SOL) '; then
      echo "scan: not stripped: ${f#$MNT/}" >&2; unstripped=$((unstripped + 1))
    fi
  fi
  strings -a -n 4 "$f" > "$TXT" 2>/dev/null || true
  hits=$(grep -nFf "$FIXED" "$TXT" 2>/dev/null | head -1 || true)
  if [ -n "$hits" ]; then
    # Say which kind of value matched, never the value itself.
    i=0
    while IFS= read -r needle; do
      i=$((i + 1))
      if grep -qF -- "$needle" "$TXT"; then echo "scan: ${f#$MNT/} contains $(sed -n "${i}p" "$LABEL")" >&2; found=$((found + 1)); fi
    done < "$FIXED"
  fi
  if grep -E "$PATTERNS" "$TXT" | grep -vE "$ALLOWED_USERS" | grep -qE "$PATTERNS"; then
    echo "scan: ${f#$MNT/} contains something shaped like a key, gateway or user folder:" >&2
    # Only the start of each match, so a real key is never printed whole.
    grep -oE "$PATTERNS" "$TXT" | grep -vE "$ALLOWED_USERS" | sort -u | head -3 | sed -E 's/^(.{14}).+/\1…/; s/^/        /' >&2
    found=$((found + 1))
  fi
done < <(find "$MNT" -type f -print0)
hdiutil detach -quiet "$MNT"; rmdir "$MNT"; MNT=""

if [ "$found" -gt 0 ] || [ "$unstripped" -gt 0 ]; then
  echo "Scan failed: $found finding(s), $unstripped unstripped binary(ies). Nothing was published; fix and run again." >&2
  rm -f "$OUT/$NAME.dmg"
  exit 1
fi

(cd "$OUT" && shasum -a 256 "$NAME.dmg" INSTALL.txt > SHA256SUMS.txt)
echo "Scan: clean ($files files, $machos binaries, all stripped)"
echo "$OUT/$NAME.dmg  $(du -h "$OUT/$NAME.dmg" | cut -f1 | tr -d ' ')"
