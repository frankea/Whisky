# Release Workflow

This document describes how to cut a release of the Whisky app and how to publish a new Wine Libraries archive.

The fork uses two parallel artifact streams:

- **App releases** (`app-vX.Y.Z`) — `Whisky-X.Y.Z.dmg`, signed and notarized for direct distribution.
- **Wine Libraries releases** (`vX.Y.Z`) — `Libraries.tar.gz` containing the Wine/DXVK runtime that the app downloads on first launch.

Both live on GitHub Releases. Static metadata (version plist, Sparkle appcast) is served from GitHub Pages, which is **workflow-deployed** through `.github/workflows/Documentation.yml`. The `gh-pages` branch is unused; static files go in `dist/pages/`.

## One-time setup

These only need to be done once per maintainer machine.

### Apple Developer ID Application certificate

A Developer ID Application certificate is required to ship a Gatekeeper-friendly DMG. Apple Development and Apple Distribution certs are not sufficient.

1. **Xcode → Settings → Accounts** → select your Apple ID → **Manage Certificates…**
2. Click **+** → **Developer ID Application**
3. The cert is installed in your login keychain automatically.

### notarytool credentials

Apple's notary service needs an app-specific password.

1. Generate one at <https://appleid.apple.com> → **Sign-In and Security → App-Specific Passwords**.
2. Store it as a notarytool keychain profile:
   ```sh
   xcrun notarytool store-credentials AC_PASSWORD \
     --apple-id <your-apple-id-email> \
     --team-id Z7JS58F8U3 \
     --password <app-specific-password>
   ```
3. The release script reads this profile by name (`AC_PASSWORD`).

### Sparkle EdDSA keys

A keypair is needed to sign appcast entries. Sparkle's `generate_keys` tool ships with the Sparkle SPM package; after building Whisky once, find it at:

```
~/Library/Developer/Xcode/DerivedData/Whisky-*/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys
```

Run it once. The private key is stored automatically in your login keychain. The public key is printed to stdout — it is already committed in `Whisky/Info.plist` under `SUPublicEDKey`. If you regenerate keys you will invalidate the existing public key in the bundled app and need to re-release.

## Credential continuity (backup & recovery)

Three secrets gate the release pipeline. Losing the Sparkle key is **unrecoverable** for existing installs: `SUPublicEDKey` is baked into every shipped `Info.plist`, so a regenerated key permanently strands all installed copies off auto-update. Keep current, restore-tested backups of all three. (A fourth credential, the `BREW_TOKEN` repository secret used by the release step that publishes to [frankea/homebrew-whisky](https://github.com/frankea/homebrew-whisky), is regenerable and so needs no backup — the three-secrets focus here is on the non-regenerable ones.)

| Secret | Where it lives | If lost |
| --- | --- | --- |
| Sparkle EdDSA private key | login keychain ("Private key for signing Sparkle updates") | Existing installs never see another auto-update |
| Developer ID Application identity | login keychain | Re-issue from the Apple Developer portal; releases blocked until done |
| notarytool app-specific password | appleid.apple.com; cached as keychain profile `AC_PASSWORD` | Regenerate at appleid.apple.com, re-run `store-credentials` |

### Backup procedure

1. Export the Sparkle private key (Keychain will prompt for access):

   ```sh
   SPARKLE_BIN=$(ls -dt ~/Library/Developer/Xcode/DerivedData/Whisky-*/SourcePackages/artifacts/sparkle/Sparkle/bin 2>/dev/null | head -1)
   "$SPARKLE_BIN/generate_keys" -x sparkle_ed25519_private.key
   ```

   If several `Whisky-*` DerivedData directories exist this picks the most recently modified one.

2. Export the Developer ID identity: **Keychain Access → My Certificates** → right-click *Developer ID Application: …* → **Export** as `.p12` with a strong password.
3. Encrypt both files before they leave the machine:

   ```sh
   age -p sparkle_ed25519_private.key > sparkle_ed25519_private.key.age   # or: gpg -c <file>
   age -p developer_id.p12 > developer_id.p12.age
   ```

   Neither `age` nor `gpg` ships with macOS; install `age` with `brew install age`.

4. Store the encrypted files — plus the app-specific password itself — in **two** off-machine locations (e.g. a password-manager secure note and one offline medium). Delete the plaintext exports afterwards.
5. Record the certificate expiry date and set reminders at T-60 and T-14 days:

   ```sh
   security find-certificate -c "Developer ID Application" -p | openssl x509 -noout -enddate
   ```

   This prints the first matching certificate only. During a renewal window, when the
   old and new certificates coexist in the keychain, check every match with
   `security find-certificate -a -c "Developer ID Application" -p` (each `-----BEGIN`
   block is one certificate) — and re-run this step after the renewal so the reminder
   tracks the new expiry, not the old one.

### Restore test (do this the day the backup is made)

A backup that has never been restored from is a hope, not a backup. `sign_update` can sign directly from a key file, so the test never touches the keychain:

```sh
"$SPARKLE_BIN/sign_update" --ed-key-file sparkle_ed25519_private.key build/release/Whisky-X.Y.Z.dmg
```

The printed `sparkle:edSignature` **and** the printed `length` must both exactly match that release's entry in `dist/pages/appcast.xml` — Ed25519 signatures are deterministic, so a mismatch in either means a wrong key or a non-canonical DMG: the exported key is wrong **or** the DMG you signed is not the exact published artifact (rebuilt locally, partially downloaded, wrong file). If in doubt, download the release asset from the appcast enclosure URL and sign that.

### Recovery on a new machine

0. Build Whisky once first so the Sparkle tools exist in DerivedData (see [Sparkle EdDSA keys](#sparkle-eddsa-keys) under One-time setup) — `generate_keys` ships inside the Sparkle SPM artifact, not on `PATH`. Re-declare `SPARKLE_BIN` in this fresh shell (it is only set earlier in the Backup section):

   ```sh
   SPARKLE_BIN=$(ls -dt ~/Library/Developer/Xcode/DerivedData/Whisky-*/SourcePackages/artifacts/sparkle/Sparkle/bin 2>/dev/null | head -1)
   ```

   If several `Whisky-*` DerivedData directories exist this picks the most recently modified one.
1. Decrypt the backup (`age -d sparkle_ed25519_private.key.age > sparkle_ed25519_private.key`, entering the backup passphrase), then import the Sparkle key: `"$SPARKLE_BIN/generate_keys" -f sparkle_ed25519_private.key`. If an existing item named *Private key for signing Sparkle updates* is already in the login keychain, the import may fail until that item is removed via Keychain Access. Delete the decrypted plaintext key once the import succeeds.
2. Open the `.p12` to install the Developer ID identity into the login keychain.
3. Re-create the notary profile with `xcrun notarytool store-credentials AC_PASSWORD …` (see One-time setup).

## Pre-release checks

Run these on `main` before bumping the version. They use a separate copy of the app, so your real bottles, engine and settings stay untouched, and they leave nothing behind once you run the clean step.

1. Build the copy with `scripts/qa/build-qa-app.sh`. It exports `origin/main` with `git archive` (your checkout and branch are left alone) and builds it as `com.franke.WhiskyQA`, which has its own bottles, engine, settings and logs, sends no telemetry, and doesn't claim `whisky://` links. The script prints how to launch it and how to run the UI tests against it.
2. Launch it with `--env TZ=Asia/Shanghai` the first time. Setup downloads the engine; Macs in mainland China try the feed's mirrors first, so the download should come from a mirror and still pass the hash check.
3. Settings > Beta Engine installs the newest beta into the copy. Check "Did this beta fix your problem?" and its Report a Problem button there.
4. Create a throwaway bottle in the copy and run `scripts/qa/stranded-processes.sh <bottle folder> ~/Library/Application\ Support/com.franke.WhiskyQA/Libraries`. On engines with the msync fix the test program exits by itself after its wineserver is killed. Stop the bottle, quit the app, or relaunch it, and check that `pgrep -fl '\.exe'` no longer lists the bottle's leftover `services.exe` and `winedevice.exe`.
5. For Locale Override, build `scripts/qa/locale-probe.c` (instructions at the top of the file), give it a Custom locale such as `en_IN.UTF-8`, run it from Whisky and read `C:\locale-probe.txt`.
6. For Report a Problem, `scripts/qa/report-link-limit.sh` prints how long a prefilled issue link GitHub still serves to a signed-out visitor. Keep `IssueURLBuilder.maxURLLength` under it.
7. Remove everything the copy created with `scripts/qa/build-qa-app.sh --clean`, and delete any `Whisky-Report-*.zip` or `Whisky-Diagnostics-*.zip` that Open on GitHub saved to Downloads.

The UI tests pass `-hasShownMoveToApplicationsAlert YES -SUEnableAutomaticChecks NO -SUHasLaunchedBefore YES`, so a build outside /Applications doesn't stop on the first-launch prompts.

## App release

### 1. Bump versions

Update both fields in `Whisky.xcodeproj/project.pbxproj` (every occurrence):

- `MARKETING_VERSION = X.Y.Z;` — user-visible version.
- `CURRENT_PROJECT_VERSION = N;` — Sparkle build number, must increment monotonically.

### 2. Update the changelog

Move items from `[Unreleased]` to a new `[X.Y.Z] - YYYY-MM-DD (App)` section in `CHANGELOG.md`, then run `scripts/changelog-links.py` to add the new version's release link, point the `[Unreleased]` compare link at `app-vX.Y.Z`, and link any new issue and user references. `scripts/changelog-links.py --check` exits non-zero if anything is left unlinked.

### 3. Build, sign, notarize, package

Before running the build, commit the version bump and changelog and push them so CI checks them while the release builds:

```sh
git add Whisky.xcodeproj/project.pbxproj CHANGELOG.md
git commit -m "release: X.Y.Z"
git push
```

Then run the release script:

```sh
caffeinate -d -i scripts/release.sh X.Y.Z
```

(`caffeinate -d -i` keeps the Mac and its display awake through the notarization wait, which can take several minutes. If the screen locks partway through, notarytool can lose access to its keychain profile.)

The script:

1. Archives the app (Apple Development signing during archive — automatic provisioning handles cert resolution).
2. Re-signs on export with **Developer ID Application** per `scripts/exportOptions.plist`.
3. Verifies the signature with `codesign --verify --deep --strict`.
4. Builds a UDZO disk image with `hdiutil`.
5. Signs the DMG with the Developer ID Application certificate.
6. Submits the DMG to Apple's notary service and waits for the verdict (typically 5–15 minutes).
7. Staples the notarization ticket.
8. Validates the stapled ticket with `stapler validate`, then prints the `spctl --assess` verdict and the DMG's SHA-256. The spctl check is informational: the script does not stop when it fails, so read its output (it should say `accepted` and `source=Notarized Developer ID`).

The artifact lands at `build/release/Whisky-X.Y.Z.dmg`.

### 4. Sign the DMG for Sparkle

```sh
SPARKLE_BIN=$(ls -dt ~/Library/Developer/Xcode/DerivedData/Whisky-*/SourcePackages/artifacts/sparkle/Sparkle/bin 2>/dev/null | head -1)
"$SPARKLE_BIN/sign_update" build/release/Whisky-X.Y.Z.dmg
```

Capture the printed `sparkle:edSignature` and `length`, then check the signature before it goes into the appcast:

```sh
"$SPARKLE_BIN/sign_update" --verify build/release/Whisky-X.Y.Z.dmg "<edSignature>"
```

### 5. Add an appcast entry

Edit `dist/pages/appcast.xml` and add a new `<item>` near the top of `<channel>`. Use the signature and length from the previous step:

```xml
<item>
    <title>Whisky X.Y.Z</title>
    <pubDate>RFC822 date here</pubDate>
    <sparkle:version>BUILD_NUMBER</sparkle:version>
    <sparkle:shortVersionString>X.Y.Z</sparkle:shortVersionString>
    <sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>
    <description><![CDATA[<p>Release notes...</p>]]></description>
    <enclosure
        url="https://github.com/frankea/Whisky/releases/download/app-vX.Y.Z/Whisky-X.Y.Z.dmg"
        sparkle:edSignature="..."
        length="..."
        type="application/octet-stream" />
</item>
```

### 6. Commit, tag, and release

The `release: X.Y.Z` commit was pushed in step 3. Once the appcast entry is written, commit it on its own, tag that commit and push only the tag. Publish the GitHub release before pushing `main`: pushing `dist/pages/appcast.xml` deploys Pages, and an appcast that points at a DMG that is not uploaded yet sends Sparkle clients to a missing file.

```sh
git add dist/pages/appcast.xml
git commit -m "appcast: Whisky X.Y.Z"
git tag -a app-vX.Y.Z -m "Whisky X.Y.Z"
git push origin app-vX.Y.Z

gh release create app-vX.Y.Z --verify-tag \
  --repo frankea/Whisky \
  --title "Whisky X.Y.Z" \
  --notes "..." \
  build/release/Whisky-X.Y.Z.dmg

git push
```

The push to `main` triggers `.github/workflows/Documentation.yml`, which redeploys Pages with the updated appcast in about three minutes. Installed copies see the update at their next scheduled Sparkle check (about once a day by default), or right away from **Whisky > Check for Updates...**.

### 7. Homebrew tap (automatic)

Publishing the `app-vX.Y.Z` release fires `.github/workflows/UpdateHomebrewTap.yml`,
which downloads the DMG, computes its sha256, and bumps the
[frankea/homebrew-whisky](https://github.com/frankea/homebrew-whisky) cask so
`brew install --cask frankea/whisky/whisky` tracks the new version. After publishing, confirm the run succeeded (`gh run list -R frankea/Whisky --workflow UpdateHomebrewTap.yml -L 1`). If it failed, re-run it with `gh workflow run "Update Homebrew Tap" -R frankea/Whisky -f tag=app-vX.Y.Z`, or bump `version` and `sha256` in `Casks/whisky.rb` in the tap by hand.

This requires a one-time repository secret **`BREW_TOKEN`** — a personal access token
(classic `repo`, or fine-grained with **Contents: write**) for `frankea/homebrew-whisky`;
the default `GITHUB_TOKEN` cannot push to another repository. If the secret is missing the
workflow fails loudly so the drift is visible. You can also re-sync any tag manually via the
workflow's `workflow_dispatch` input.

## Wine Libraries release

There are two engine lineages, each with its own update feed:

| Feed | Read by | Engine |
|------|---------|--------|
| `dist/pages/WhiskyWineVersion-v4.plist` | app 3.10.0 and later | GPTK-capable 4.x engine, built by CI |
| `dist/pages/WhiskyWineVersion.plist` | apps before 3.10.0 | stock 3.1.1, frozen |

The old feed stays on 3.1.1: the 4.x engine was tested with 3.10.0 and the D3DMetal, DLL override
and environment fixes it carries, not with older apps. Don't bump it to a 4.x engine.

### GPTK-capable 4.x engine (current)

Built from source by CI on the [frankea/winecx-gptk](https://github.com/frankea/winecx-gptk) mirror
(upstream: dappermint/winecx-gptk) at Whisky's macOS 15 floor. The CI tarball is the complete
artifact (DXVK, DXMT, payload interposers and the correct `WhiskyWineVersion.plist` inside), so there
is no assembly step:

1. Sync the mirror with upstream and rebase the commits Whisky carries on top (don't reset them away):
   the macOS 15 floor and winebus SDL change in `.github/workflows/build.yml`, and
   `patches/0001-ntdll-kernelbase-keep-the-fiber-pointer-at-gs-0x20-on-macOS.patch` from
   dappermint/winecx-gptk#25 (drop it once that lands upstream). Then dispatch the hosted release
   build: `gh workflow run build.yml -R frankea/winecx-gptk -f opt=release -f runner=hosted
   -f runtime_version=X.Y.Z`. `opt=release` (-O3) is not the default, and the workflow refuses a
   pinned `runtime_version` without it: v4.8.5 went out at -O2, so every DLL differed from the
   -O3 v4.8.3 it was meant to patch, and it broke games that ran on v4.8.3 (#420).
2. Audit the artifact: every binary's `minos` at or below 15.0, no `_pipe2` import, no AppleDouble
   entries, `winebus.so` without "SDL support not compiled in", `libSDL2-2.0.0.dylib` present, and the
   build log's patch step applied the fiber patch. Then run
   `scripts/check-engine-tarball.sh Libraries.tar.gz <current stable tarball> '<patched files regex>'`:
   it fails unless the tarball's plist records `buildOptimization` -O3, and lists every file whose
   size changed against the current stable engine. A build that is the stable engine plus a few
   patches should only change the files those patches touch; hundreds of changed DLLs mean the
   build differs in some other way, and it must not ship.
3. Publish it as a prerelease `vX.Y.Z-beta.N` first and test it (Steam's UI without a GPTK payload,
   and a DX12 title through D3DMetal). The plist self-stamps the version, so the stable tag must
   match it exactly.
4. Promote: `gh release create vX.Y.Z --latest=false --title "Wine Libraries vX.Y.Z (GPTK, Wine N)"
   Libraries.tar.gz` with the same verified tarball (no rebuild).
5. Update `dist/pages/WhiskyWineVersion-v4.plist` (version, `gptkCapable`, DXVK and DXMT versions, and
   the SHA-256 of the exact published asset), the 4.x table in [`DEPENDENCIES.md`](DEPENDENCIES.md),
   and `WINE_PINNED` in `.github/workflows/RuntimeTrack.yml`, set to the upstream dappermint/winecx-gptk
   `runtime-v*` tag whose tree the engine was built from (not Whisky's engine version).
   Leave the `mirrors` list in place (see below).
6. Commit and push. The Documentation workflow republishes Pages, and apps on 3.10.0 or later prompt to
   update on their next engine check. Confirm the run succeeded and that
   `curl -fsS https://frankea.github.io/Whisky/WhiskyWineVersion-v4.plist` serves the new version and
   digest before relying on it (an app release that needs it, or a smoke test of the update path).
   Also update the engine facts on the website (`dist/pages/index.html`) and in `README.md`.

**Download mirrors.** The feed's `mirrors` array names fallback sources for the archive, as URL
templates: `{url}` is the full GitHub download URL (for GitHub download proxies such as
`https://gh-proxy.com/{url}`), `{tag}` the release tag and `{version}` the tag without its `v` (for a
self-hosted copy). Apps in mainland China (region CN or a China time zone) try the mirrors first,
since GitHub Releases downloads there are slow enough that many installs failed; everyone else tries
GitHub first and the mirrors only if it fails. Opt-in betas use the same list. A mirror is only used
when the feed carries a valid `sha256`, and the archive must match it whichever source served it, so a
mirror can't substitute its own build: a mismatch is discarded and the next source is tried. Only
`https` templates are accepted. To drop a dead proxy or add one, edit the list and push; no app
release is needed. Check a new proxy first:
`curl -fsS -r 0-99 -o /dev/null -w '%{http_code}\n' 'https://<proxy>/https://github.com/frankea/Whisky/releases/download/vX.Y.Z/Libraries.tar.gz'`
must print `206` (byte ranges are how interrupted downloads resume).

**Rolling back.** The feed can't take an engine back: apps only update when the feed's version is
higher than the installed one, so lowering `WhiskyWineVersion-v4.plist` changes only fresh installs.
To pull a bad engine, publish a fixed or repacked one with a higher version (for example 4.8.4) and
point the feed at it.

### Stock 3.x engine (apps before 3.10.0, frozen)

The 3.x runtime is **assembled from upstream binaries, not built from source**; see
[`DEPENDENCIES.md`](DEPENDENCIES.md) for the authoritative list of components,
their pinned versions, and where each comes from. Only a security fix should change it:

1. **Assemble `Libraries.tar.gz`** with `scripts/assemble-runtime.sh X.Y.Z`. The archive unpacks to a
   `Libraries/` tree the app expects (`Libraries/Wine/bin/…` is the Wine binary dir per
   `WhiskyWineInstaller.binFolder`).
   - The script needs the archived DXMT 0.80 payload on disk (`DXMT_ARCHIVE_DIR`, by default
     `~/Projects/Whisky-runtime-archive/dxmt-v0.80`) and checks it against its `SHA256SUMS`. It then
     downloads and digest-checks the base release pinned in the script (`BASE_TAG`), stages DXMT's
     d3d11/dxgi/d3d10core trio as native DLLs in `Libraries/DXMT/{x64,x32}`, installs `winemetal` as a
     builtin, rewrites the inner `WhiskyWineVersion.plist`, and repacks without AppleDouble entries or
     extended attributes.
   - It prints the archive's path and SHA-256 and a smoke-test checklist; run that checklist (a DXMT
     bottle launching a D3D11 title) before publishing.
   - The output is named `Libraries-vX.Y.Z.tar.gz`; publish it under the exact name `Libraries.tar.gz`,
     because the app downloads that filename.
   - The script only layers DXMT onto the base release (`BASE_TAG`/`BASE_SHA256`). Wine, DXVK and
     MoltenVK come unchanged from that base, and `DXVK_VERSION` is only the label written into the
     plist. Changing any of them means producing and publishing a new base archive first, then pointing
     `BASE_TAG`/`BASE_SHA256` at it. Record the versions in [`DEPENDENCIES.md`](DEPENDENCIES.md).
   - D3DMetal is not bundled in the published runtime, and this engine cannot run it: the app deploys a
     user-imported Game Porting Toolkit payload only into a GPTK-capable (4.x) engine.
   - Do not change `RuntimeTrack.yml` for a 3.x release: its Wine pin tracks the 4.x engine, and the
     frozen 3.x engine is not tracked (the script's printed follow-up still mentions `DXMT_PINNED`;
     leave it at `v0.80`).
2. Tag with the bare version `vX.Y.Z` (no `app-` prefix).
3. `gh release create vX.Y.Z --title "Wine Libraries vX.Y.Z" Libraries.tar.gz`.
4. Compute the SHA-256 of the **exact published asset** — the app verifies the download against this
   and fails closed on a mismatch, so an incorrect value blocks every fresh install:
   ```sh
   shasum -a 256 Libraries.tar.gz
   ```
5. Update `dist/pages/WhiskyWineVersion.plist` with the version, the bundled DXVK and DXMT versions
   (`dxvkVersion` and `dxmtVersion`), and the digest from the previous step. Record the same digest in
   [`DEPENDENCIES.md`](DEPENDENCIES.md):
   ```xml
   <dict>
       <key>version</key>
       <dict>
           <key>major</key><integer>X</integer>
           <key>minor</key><integer>Y</integer>
           <key>patch</key><integer>Z</integer>
       </dict>
       <key>dxmtVersion</key>
       <string>0.80</string>
       <key>dxvkVersion</key>
       <string>1.10.3</string>
       <key>sha256</key>
       <string>…64-hex-digest…</string>
   </dict>
   ```
6. Commit and push. The Documentation workflow republishes Pages, and apps before 3.10.0 prompt to
   update on their next Wine version check.

## URLs the app depends on

- `https://frankea.github.io/Whisky/WhiskyWineVersion-v4.plist`: engine version metadata (app 3.10.0 and later)
- `https://frankea.github.io/Whisky/WhiskyWineVersion.plist`: engine version metadata (apps before 3.10.0, frozen on 3.1.1)
- `https://frankea.github.io/Whisky/appcast.xml` — Sparkle update feed
- `https://github.com/frankea/Whisky/releases/download/vX.Y.Z/Libraries.tar.gz` — Wine binary archive
- `https://github.com/frankea/Whisky/releases/download/app-vX.Y.Z/Whisky-X.Y.Z.dmg` — app DMG

## Pitfalls

- **Don't override `CODE_SIGN_IDENTITY` at archive time.** The project is configured for Apple Development with automatic signing; overriding it conflicts with provisioning. The release script lets `xcodebuild archive` use the project default and re-signs on export.
- **Don't bundle the WhiskyKit folder as Resources.** Doing so packages the package's `.build` directory (DocC plugin executables) into the app, and Apple's notary rejects the archive because those plugin executables don't have hardened runtime. The PBXResourcesBuildPhase entry for `WhiskyKit` was removed from the project for this reason; do not add it back. The PBXFileReference and PBXGroup entries must remain or Xcode's SPM workspace integration crashes on CI.
- **Pipe deadlocks in `Tar`.** `process.waitUntilExit()` must come *after* draining the pipe, not before. The verbose tar listing for a multi-hundred-megabyte archive will overflow the OS pipe buffer. See the fix in 3.0.1.
