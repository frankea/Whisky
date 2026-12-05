#!/usr/bin/env python3
#
# download-badges.py
#
# This file is part of Whisky.
#
# Whisky is free software: you can redistribute it and/or modify it under the terms
# of the GNU General Public License as published by the Free Software Foundation,
# either version 3 of the License, or (at your option) any later version.
#
# Whisky is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY;
# without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
# See the GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License along with Whisky.
# If not, see https://www.gnu.org/licenses/.
#
"""Write the README's download badges as Shields.io endpoint JSON.

Shields' own GitHub downloads badge adds up every file on every release. In
this repository that mixes the app's DMG with the Wine engine archives
(`vX.Y.Z` tags) that the app fetches by itself on installs and updates, so
the count says little about how often the app was downloaded. This counts
only the app:

- `downloads.json`: every `.dmg` on every `app-v*` release.
- `latest.json`: the `.dmg` of the newest published, non-prerelease `app-v*`
  release, whatever release GitHub itself marks as latest (an engine release
  marked latest by mistake would otherwise take over the badge).

The Documentation workflow runs this and publishes the files on GitHub Pages
(https://frankea.github.io/Whisky/badges/), where the README's endpoint badges
read them.

Usage: download-badges.py OUTPUT_DIR [--repo OWNER/NAME]

Set GITHUB_TOKEN (or GH_TOKEN) to avoid the unauthenticated API rate limit.
"""

import argparse
import json
import os
import re
import sys
import time
import urllib.request
from pathlib import Path

API = "https://api.github.com"
APP_TAG_PREFIX = "app-v"
# Give up on the whole fetch after this long, so the workflow can fall back
# to the live badges instead of waiting on a slow API.
DEADLINE_SECONDS = 90

# The same formatting and colours as Shields' own downloads badge
# (services/text-formatters.js metric(), color-formatters.js downloadCount()),
# so the badges look as before.
METRIC_PREFIXES = ["k", "M", "G", "T"]


def metric(count):
    """Format a count the way Shields does: 47, 1.2k, 178k, 3.4M."""
    for index in range(len(METRIC_PREFIXES) - 1, -1, -1):
        limit = 1000 ** (index + 1)
        if count >= limit:
            scaled = count / limit
            if scaled < 10:
                one_decimal = f"{scaled:.1f}"
                if not one_decimal.endswith("0"):
                    return f"{one_decimal}{METRIC_PREFIXES[index]}"
            rounded = int(scaled + 0.5)
            if rounded < 1000 or index + 1 >= len(METRIC_PREFIXES):
                return f"{rounded}{METRIC_PREFIXES[index]}"
            return f"1{METRIC_PREFIXES[index + 1]}"
    return str(count)


def colour(count):
    """Shields' downloadCount colour scale."""
    if count <= 0:
        return "red"
    if count < 10:
        return "yellow"
    if count < 100:
        return "yellowgreen"
    if count < 1000:
        return "green"
    return "brightgreen"


def fetch_releases(repo):
    """Every release of the repository, following the API's pagination."""
    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN")
    url = f"{API}/repos/{repo}/releases?per_page=100"
    releases = []
    deadline = time.monotonic() + DEADLINE_SECONDS
    while url:
        if time.monotonic() > deadline:
            raise TimeoutError(f"fetching releases took over {DEADLINE_SECONDS} s")
        request = urllib.request.Request(url)
        request.add_header("Accept", "application/vnd.github+json")
        request.add_header("X-GitHub-Api-Version", "2022-11-28")
        if token:
            request.add_header("Authorization", f"Bearer {token}")
        with urllib.request.urlopen(request, timeout=30) as response:
            page = json.load(response)
            link = response.headers.get("Link", "")
        if not isinstance(page, list):
            raise TypeError(f"unexpected response from {url}")
        releases.extend(page)
        match = re.search(r'<([^>]+)>;\s*rel="next"', link)
        url = match.group(1) if match else None
    return releases


def dmg_downloads(release):
    return sum(
        asset.get("download_count", 0)
        for asset in release.get("assets", [])
        if asset.get("name", "").lower().endswith(".dmg")
    )


def badge(label, count):
    return {
        "schemaVersion": 1,
        "label": label,
        "message": metric(count),
        "color": colour(count),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    parser.add_argument("output_dir", type=Path)
    parser.add_argument("--repo", default="frankea/Whisky")
    args = parser.parse_args()

    app_releases = [
        release
        for release in fetch_releases(args.repo)
        if release.get("tag_name", "").startswith(APP_TAG_PREFIX) and not release.get("draft")
    ]
    if not app_releases:
        # Writing a zero would publish a wrong badge; fail the run instead so
        # the previous deployment, and its badges, stay up.
        sys.exit(f"no {APP_TAG_PREFIX}* releases found in {args.repo}")

    total = sum(dmg_downloads(release) for release in app_releases)
    stable = [release for release in app_releases if not release.get("prerelease")]
    newest = max(stable or app_releases, key=lambda release: release.get("published_at") or "")
    latest = dmg_downloads(newest)

    args.output_dir.mkdir(parents=True, exist_ok=True)
    for name, data in (
        ("downloads.json", badge("Downloads", total)),
        ("latest.json", badge("Latest", latest)),
    ):
        (args.output_dir / name).write_text(json.dumps(data) + "\n", encoding="utf-8")

    print(f"{len(app_releases)} app releases: {total} DMG downloads; {newest['tag_name']}: {latest}")


if __name__ == "__main__":
    main()
