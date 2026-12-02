#!/usr/bin/env bash
# Builds a copy of Whisky for hands-on pre-release testing that can't touch
# your real Whisky.
#
#   scripts/qa/build-qa-app.sh [REF [OUT_DIR]]
#
# REF defaults to origin/main and OUT_DIR to $TMPDIR/whisky-qa. The copy is
# exported with `git archive`, so the checkout and its branch are left alone.
# The build:
# - uses the bundle ID com.franke.WhiskyQA, so its bottles, engine, settings
#   and logs live under that ID (~/Library/Containers/com.franke.WhiskyQA,
#   ~/Library/Application Support/com.franke.WhiskyQA, ...) and it can run
#   next to the installed app;
# - has no PostHog token, so it sends no telemetry;
# - doesn't claim whisky:// links.
#
# It prints the app's path and how to launch it. Everything it creates can be
# removed with `scripts/qa/build-qa-app.sh --clean [OUT_DIR]`.
#
# OUT_DIR holds only what this script writes (src, dd, build.log and a
# .whisky-qa marker). A folder that has other contents and no marker is
# refused, so pointing OUT_DIR at the wrong place can't delete anything.

set -euo pipefail

default_out=${TMPDIR:-/tmp}/whisky-qa

# Absolute, so the paths still hold after the build changes directory.
absolute() {
    mkdir -p "$1"
    (cd "$1" && pwd)
}

# Refuses an OUT_DIR this script didn't create, unless it's empty.
check_out() {
    if [ ! -f "$1/.whisky-qa" ] && [ -n "$(ls -A "$1")" ]; then
        echo "$1 isn't empty and wasn't made by this script; choose another OUT_DIR."
        exit 1
    fi
}

if [ "${1:-}" = "--clean" ]; then
    # macOS keeps the container folder itself (its metadata file can't be
    # removed), so empty it instead.
    container=~/Library/Containers/com.franke.WhiskyQA
    if [ -d "$container" ]; then
        find "$container" -mindepth 1 -maxdepth 1 \
            ! -name .com.apple.containermanagerd.metadata.plist -exec rm -rf {} +
    fi
    rm -rf ~/Library/Application\ Support/com.franke.WhiskyQA \
        ~/Library/Logs/com.franke.WhiskyQA \
        ~/Library/Caches/com.franke.WhiskyQA
    defaults delete com.franke.WhiskyQA 2>/dev/null || true
    echo "Removed the WhiskyQA bottles, engine, logs and settings."
    out=${2:-$default_out}
    if [ -f "$out/.whisky-qa" ]; then
        rm -rf "$out/src" "$out/dd" "$out/build.log" "$out/.whisky-qa"
        rmdir "$out" 2>/dev/null || true
        echo "Removed the build in $out."
    fi
    exit 0
fi

ref=${1:-origin/main}
out=$(absolute "${2:-$default_out}")
repo=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)

check_out "$out"
touch "$out/.whisky-qa"
rm -rf "$out/src"
mkdir -p "$out/src"
git -C "$repo" archive "$ref" | tar -x -C "$out/src"
echo "Exported $ref ($(git -C "$repo" rev-parse --short "$ref")) to $out/src"

cd "$out/src"
sed -i '' 's/com\.franke\.Whisky/com.franke.WhiskyQA/g' Whisky.xcodeproj/project.pbxproj
plutil -replace PostHogProjectToken -string "" Whisky/Info.plist
plutil -remove CFBundleURLTypes Whisky/Info.plist

xcodebuild -project Whisky.xcodeproj -scheme Whisky -configuration Debug \
    -destination 'platform=macOS' -derivedDataPath "$out/dd" \
    build-for-testing > "$out/build.log" 2>&1 || {
    grep -E "error:" "$out/build.log" | head -20
    echo "Build failed; full log in $out/build.log"
    exit 1
}

app="$out/dd/Build/Products/Debug/Whisky.app"
cat <<MSG
Built $app

Launch it without the first-run prompts (add --env TZ=Asia/Shanghai before -a
to check that the engine download tries the mirrors first):

  open -a "$app" --args -hasShownMoveToApplicationsAlert YES \\
      -SUEnableAutomaticChecks NO -SUHasLaunchedBefore YES

Run the UI tests against it:

  xcodebuild -project "$out/src/Whisky.xcodeproj" -scheme Whisky \\
      -configuration Debug -destination 'platform=macOS' \\
      -derivedDataPath "$out/dd" test-without-building -only-testing:WhiskyUITests
MSG
