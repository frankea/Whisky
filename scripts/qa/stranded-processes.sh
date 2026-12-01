#!/usr/bin/env bash
# Leaves a bottle with Wine processes whose wineserver is gone (#439, #440).
#
#   scripts/qa/stranded-processes.sh BOTTLE_DIR LIBRARIES_DIR
#
# Runs waitmulti.exe (a WaitForMultipleObjects loop, built from waitmulti.c
# with MinGW when missing) in the bottle, kills only that bottle's wineserver
# with SIGKILL, waits, and reports:
# - whether waitmulti exited on its own. Engines with the msync dead-server
#   fix (4.8.10 and later) exit; older ones spin a core instead.
# - the Wine processes still mapped to the bottle (services.exe, winedevice.exe
#   and friends). They are what Whisky has to stop: use Stop Bottle, Kill All
#   Bottles, Quit (with "Terminate Wine processes" on) or relaunch the app,
#   then run `pgrep -fl '\.exe'` to check they're gone.
#
# Only use a throwaway bottle. LIBRARIES_DIR is the engine to run, for example
# ~/Library/Application Support/com.franke.WhiskyQA/Libraries.

set -euo pipefail

if [ $# -ne 2 ]; then
    sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'
    exit 2
fi

bottle=$(cd "$1" && pwd)
libraries=$2
here=$(cd "$(dirname "$0")" && pwd)
exe="$bottle/drive_c/waitmulti.exe"

if [ ! -f "$exe" ]; then
    x86_64-w64-mingw32-gcc -O2 -o "$exe" "$here/waitmulti.c"
fi

inode=$(printf "%x" "$(stat -f %i "$bottle")")
log=$(mktemp -t waitmulti)
WINEPREFIX=$bottle WINEMSYNC=1 WINEDEBUG=-all \
    "$libraries/Wine/bin/wine64" 'C:\waitmulti.exe' > "$log" 2>&1 &
sleep 10

client=$(pgrep -f 'waitmulti\.exe' | head -1 || true)
server=""
for pid in $(pgrep -f "bin/wineserver" || true); do
    # Not `lsof | grep -q`: with pipefail, grep closing early fails the pipe.
    files=$(lsof -p "$pid" 2>/dev/null || true)
    if grep -q "server-[0-9a-f]*-$inode" <<< "$files"; then
        server=$pid
    fi
done
echo "waitmulti=$client wineserver=$server (bottle inode $inode)"
if [ -z "$client" ] || [ -z "$server" ]; then
    echo "Couldn't find both processes; log: $log"
    exit 1
fi

kill -9 "$server"
sleep 15
if kill -0 "$client" 2>/dev/null; then
    ps -o pid,%cpu,time,stat -p "$client" | tail -1
    echo "FAIL: waitmulti is still running after its wineserver died"
else
    echo "PASS: waitmulti exited on its own"
fi

echo "Wine processes still using the bottle:"
for pid in $(pgrep -f '\.exe' || true); do
    files=$(lsof -p "$pid" 2>/dev/null || true)
    if grep -qF "$bottle" <<< "$files"; then
        ps -o pid,%cpu,stat,command -p "$pid" | tail -1 | cut -c1-100
    fi
done
