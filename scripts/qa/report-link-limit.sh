#!/usr/bin/env bash
# Finds the longest prefilled new-issue link GitHub serves to a signed-out
# visitor, for IssueURLBuilder.maxURLLength.
#
#   scripts/qa/report-link-limit.sh [REPO]
#
# REPO defaults to frankea/Whisky. Signed out, GitHub redirects the link to
# its sign-in page and answers 500 once the link is too long to carry along;
# longer still it answers 414. Prints the last length that redirected.

set -euo pipefail

repo=${1:-frankea/Whisky}
base="https://github.com/$repo/issues/new?template=bug.yml&title=x&description="

status_for() {
    local pad
    pad=$(printf "%*s" "$(($1 - ${#base}))" "" | tr ' ' 'A')
    curl -s -o /dev/null -w '%{http_code}' "$base$pad"
}

low=2000
high=9000
if [ "$(status_for $low)" != 302 ]; then
    echo "A $low-byte link already fails; check the repo name."
    exit 1
fi
while [ $((high - low)) -gt 8 ]; do
    mid=$(((low + high) / 2))
    if [ "$(status_for $mid)" = 302 ]; then low=$mid; else high=$mid; fi
done
echo "Signed-out links work up to about $low bytes (fail from $high: $(status_for $high))."
