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
# Building and --clean both stop while WhiskyQA, a Wine process in one of
# its bottles, or anything using OUT_DIR is still running. --clean removes
# the WhiskyQA app data for the whole account, as there is only one copy.

set -euo pipefail

default_out=${TMPDIR:-/tmp}/whisky-qa

# Absolute, so the paths still hold after the build changes directory.
absolute() {
    mkdir -p "$1"
    (cd "$1" && pwd)
}

# Stops when a WhiskyQA copy, a Wine process in its container, or a build in
# OUT_DIR ($1) is running, so cleaning or rebuilding never pulls files out
# from under a session that is still using them.
check_idle() {
    if lsappinfo find bundleid=com.franke.WhiskyQA | grep -q .; then
        echo "WhiskyQA is running; quit it first."
        exit 1
    fi
    local pid files
    for pid in $(pgrep -f '\.exe|bin/wineserver' || true); do
        files=$(lsof -p "$pid" 2>/dev/null || true)
        if grep -qF "/Containers/com.franke.WhiskyQA/" <<< "$files"; then
            echo "A Wine process is still running in a WhiskyQA bottle (pid $pid); stop it first."
            exit 1
        fi
    done
    # A fixed-string match on every other process's command line (pgrep
    # would read the path as a regular expression). This script's own
    # command line, and its subshells' copies of it, don't count.
    local own commands
    own=$(ps -o command= -p $$)
    commands=$(ps -axo command= | OWN=$own awk '$0 != ENVIRON["OWN"]')
    if grep -qF -- "$1/" <<< "$commands"; then
        echo "Something is still using $1 (a build or test run); wait for it to finish."
        exit 1
    fi
}

# Refuses an OUT_DIR this script didn't create, unless it's empty.
check_out() {
    if [ ! -f "$1/.whisky-qa" ] && [ -n "$(ls -A "$1")" ]; then
        echo "$1 isn't empty and wasn't made by this script; choose another OUT_DIR."
        exit 1
    fi
}

if [ "${1:-}" = "--clean" ]; then
    out=${2:-$default_out}
    # Resolved like the build's OUT_DIR, so it matches a running build's
    # paths; a missing folder is left uncreated.
    if [ -d "$out" ]; then
        out=$(cd "$out" && pwd)
    fi
    check_idle "$out"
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
check_idle "$out"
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
