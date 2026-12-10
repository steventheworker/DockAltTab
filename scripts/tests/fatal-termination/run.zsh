#!/bin/zsh
set -euo pipefail
root=${0:A:h:h:h:h}
out=${1:-$(mktemp -d /tmp/dockalttab-fatal-tests.XXXXXX)}
mkdir -p "$out"
out=${out:A}
case "$out/" in "$root/"*) print -u2 'Output must be outside the checkout'; exit 1;; esac
[[ ! -e "$out/source" ]] || { print -u2 'Use a fresh output directory'; exit 1; }
rsync -a --exclude=.git --exclude=DerivedData "$root/" "$out/source/"
ruby "$root/scripts/tests/fatal-termination/prepare.rb" "$root" "$out/source" "com.steventheworker.DockAltTab.fatal-review-$(date +%Y%m%d%H%M%S)"
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
(cd "$out/source" && xcodebuild -workspace alt-tab-macos.xcworkspace -scheme Debug -configuration Debug -derivedDataPath "$out/DerivedData" CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES > "$out/build.log" 2>&1)
app="$out/DerivedData/Build/Products/Debug/DockAltTabCrashReview.app"
codesign --force --deep --sign - "$app" > "$out/codesign.log" 2>&1
swiftc "$root/scripts/tests/fatal-termination/Hotkeys.swift" -o "$out/hotkeys"
"$out/hotkeys" save "$out/hotkeys.json"
trap '"$out/hotkeys" restore "$out/hotkeys.json"' EXIT
ruby "$root/scripts/tests/fatal-termination/verify.rb" "$app" "$out/results" | tee "$out/results.log"
