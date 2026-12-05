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

# Wine names a prefix's server folder server-<device>-<inode>, both in hex.
device=$(printf "%x" "$(stat -f %d "$bottle")")
inode=$(printf "%x" "$(stat -f %i "$bottle")")
server_folder="/server-$device-$inode"

# The PIDs whose command line matches $1. A failed lookup stops the script
# rather than reading as "nothing running". Assign the result to a variable
# (not `for pid in $(pids ...)`), so `set -e` sees the failure.
pids() {
    local status=0
    pgrep -f "$1" || status=$?
    if [ "$status" -gt 1 ]; then
        echo "pgrep failed (status $status); stopping." >&2
        exit 1
    fi
}

# Whether process $1 has files open in $2 (a fixed string). A process that
# exited in the meantime uses nothing; lsof failing on a live one stops the
# script.
uses() {
    # Not `lsof | grep -q`: with pipefail, grep closing early fails the pipe.
    local files
    if ! files=$(lsof -p "$1" 2>/dev/null); then
        if kill -0 "$1" 2>/dev/null; then
            echo "lsof couldn't read process $1; stopping." >&2
            exit 1
        fi
        return 1
    fi
    grep -qF "$2" <<< "$files"
}

# Only an idle bottle: then every process this script finds, kills or stops
# in it is one this run started, never someone's game or another run.
running=$(pids '\.exe|bin/wineserver')
for pid in $running; do
    if uses "$pid" "$bottle/" || uses "$pid" "$server_folder/"; then
        echo "Something is already running in this bottle (pid $pid)."
        echo "Stop it first, or use a fresh throwaway bottle."
        exit 1
    fi
done

# Stops what this run started; the bottle was idle before it.
stop_bottle() {
    WINEPREFIX=$bottle "$libraries/Wine/bin/wineserver" -k 2>/dev/null || true
}

# From launch until the wineserver is killed, any exit (a failed lookup
# included) stops what this run started. After the kill, the leftovers are
# the result, so they stay for Whisky to stop.
trap stop_bottle EXIT

log=$(mktemp -t waitmulti)
WINEPREFIX=$bottle WINEMSYNC=1 WINEDEBUG=-all \
    "$libraries/Wine/bin/wine64" 'C:\waitmulti.exe' > "$log" 2>&1 &
sleep 10

# Only processes of this bottle: another bottle's waitmulti or wineserver
# must never be picked, let alone killed.
client=""
waiters=$(pids 'waitmulti\.exe')
for pid in $waiters; do
    if uses "$pid" "$bottle/"; then
        client=$pid
    fi
done
server=""
servers=$(pids "bin/wineserver")
for pid in $servers; do
    if uses "$pid" "$server_folder/"; then
        server=$pid
    fi
done
echo "waitmulti=$client wineserver=$server (server folder ${server_folder#/})"
if [ -z "$client" ] || [ -z "$server" ]; then
    echo "Couldn't find both processes; stopping the bottle. Log: $log"
    exit 1
fi

kill -9 "$server"
trap - EXIT
sleep 15
if kill -0 "$client" 2>/dev/null; then
    ps -o pid,%cpu,time,stat -p "$client" | tail -1
    echo "FAIL: waitmulti is still running after its wineserver died"
else
    echo "PASS: waitmulti exited on its own"
fi

echo "Wine processes still using the bottle:"
left=$(pids '\.exe')
for pid in $left; do
    if uses "$pid" "$bottle/"; then
        ps -o pid,%cpu,stat,command -p "$pid" | tail -1 | cut -c1-100
    fi
done
