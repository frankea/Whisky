#!/usr/bin/env bash
# Finds the longest prefilled new-issue link GitHub serves to a signed-out
# visitor, for IssueURLBuilder.maxURLLength.
#
#   scripts/qa/report-link-limit.sh [REPO]
#
# REPO defaults to frankea/Whisky. Signed out, GitHub redirects the link to
# its sign-in page, which loads (200) when the link fits. Past about 6.5 KB
# GitHub answers 500 instead of redirecting, and past about 8 KB 414. Any
# other answer (a rate limit, no network) stops the search rather than being
# counted as a length failure. Prints the last length that worked.

set -euo pipefail

repo=${1:-frankea/Whisky}
base="https://github.com/$repo/issues/new?template=bug.yml&title=x&description="

link_of_length() {
    local pad
    pad=$(printf "%*s" "$(($1 - ${#base}))" "" | tr ' ' 'A')
    printf "%s%s" "$base" "$pad"
}

# The status of the first answer, without following the redirect.
first_status() {
    curl -s -o /dev/null -w '%{http_code}' "$(link_of_length "$1")" || true
}

# The status at the end of the redirect chain.
final_status() {
    curl -sL -o /dev/null -w '%{http_code}' "$(link_of_length "$1")" || true
}

# 0 when a link of this length works, 1 when it fails for its length; exits
# on anything else, after one retry.
works() {
    local status
    for _ in 1 2; do
        status=$(final_status "$1")
        case $status in
            200) return 0 ;;
            414 | 500) return 1 ;;
        esac
        sleep 2
    done
    echo "A $1-byte link got HTTP $status, which says nothing about length; stopping."
    exit 1
}

low=2000
high=9000
control=$(first_status $low)
if [ "$control" != 302 ]; then
    echo "A $low-byte link got HTTP $control instead of a redirect to sign-in;"
    echo "check the repo name, and that this runs signed out (curl has no cookies)."
    exit 1
fi
works $low || { echo "A $low-byte link already fails."; exit 1; }
if works $high; then
    echo "Even a $high-byte link works."
    exit 0
fi
while [ $((high - low)) -gt 8 ]; do
    mid=$(((low + high) / 2))
    if works $mid; then low=$mid; else high=$mid; fi
done
echo "Signed-out links work up to about $low bytes (fail from $high: HTTP $(final_status $high))."
