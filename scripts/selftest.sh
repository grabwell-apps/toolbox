#!/bin/zsh
# Unit tests plus the app's off-screen self-test. The self-test uses a scratch settings domain, a private pasteboard
# and temporary folders: it shows no window, asks for no permission or password and changes nothing on the Mac.
set -euo pipefail
cd "$(dirname "$0")/.."
JOBS="${BUILD_JOBS:-2}"
nice -n 15 swift test -j "$JOBS" 2>&1 | grep -E "Executed .* tests|error:|failed" | tail -3
nice -n 15 swift build -j "$JOBS" 2>&1 | grep -E "error:" || true
"$(swift build --show-bin-path)/MacApp" --selftest 2>&1 | grep -v sandbox_extension
# cfprefsd writes empty files for the scratch domains a moment after they are removed: sweep them.
# (the next run sweeps any that arrive later still)
sleep 2
source ./app.env
for f in ~/Library/Preferences/"$BUNDLE_ID".{selftest,cli,snapshot,unittests,membench}.*.plist(N); do
  [ "$(plutil -p "$f" 2>/dev/null | tr -d '{} \n')" = "" ] && rm -f "$f"
done
true
