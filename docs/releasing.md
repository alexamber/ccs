# Native CCS releases

Builds target macOS 14+, Apple Silicon and Intel. `CCS.app` contains both the
`CCSApp` GUI executable and the `ccs` terminal executable. The two executables
have different names because macOS commonly uses a case-insensitive filesystem.

## Local development

```sh
swift test
bash scripts/build-app.sh --development
python3 scripts/check-native.py build/CCS.app/Contents/MacOS/ccs
bash scripts/install-native.sh
```

The installer defaults to `~/Applications`; pass `/Applications` to install there
instead. Existing app and CLI installations are backed up. CLI installation from
the app is idempotent and backs up an older command before creating its symlink.

Development outputs carry `-development` in their filenames and default to ad-hoc
signatures. Setting `CCS_SIGN_IDENTITY` signs them with that identity but does not
notarize them. Do not present them as notarized public releases.

After an ad-hoc development build, run
`CCS_SIGN_IDENTITY=- python3 scripts/check-update.py` to check a local update,
the already-current result and rejection of an altered archive. The test
uses disposable copies. Repeat with the release identity and signed bundle
for the hardened runtime check before publication.

For a reissue, set `CCS_TEST_UPGRADE_FROM` to an extracted, signed copy of the previous CCS.app before running verification. The local update rehearsal then uses the two bundles’ actual build numbers. It copies both apps to a temporary directory and signs the copies for the test. The standard publish command verifies an existing latest release and will not replace its assets.

## Automated release

Use the signing Mac with the [signing prerequisites](#signing-prerequisites), GitHub CLI access to `alexamber/ccs`, Python 3, the Codex CLI and Gitleaks. Set `GITLEAKS` or `CCS_TEST_REPORT_CODEX` to an executable path if needed. Keep `CCS_SIGN_IDENTITY` and `CCS_NOTARY_PROFILE` in the environment. The release script reads no private configuration files.

1. Work on `main`. Review and stage the intended changes, including `docs/release-notes-X.Y.Z.md` headed `# CCS X.Y.Z`. Leave unrelated drafts untracked. Use the new stable version in place of `X.Y.Z`.
2. Preview the staged scope with `python3 scripts/release.py plan X.Y.Z`. Leave the Mac unlocked and undisturbed for any selected desktop groups. Run `python3 scripts/release.py prepare X.Y.Z`. It increments the build number when advancing the version, runs [checks selected since the last published release](testing.md#release-checks), signs and notarizes the app and DMG, generates the ZIP, feed and checksums, and stages the generated version, README and cask changes.
3. Review `git diff --cached` and the checks in `build/checks/`. Inspect the app and do the manual checks below. Commit the reviewed files. No command stages the entire checkout.
4. Only when ready to publish, run `python3 scripts/release.py publish X.Y.Z`. It checks the verified Git tree and asset hashes, scans Git history, tags the commit and pushes main and the tag atomically. It checks all four draft asset digests before marking the release latest, then downloads and compares the public assets and checks the cask.

For a signed build already produced from the current sources, `python3 scripts/release.py verify X.Y.Z` repeats the package checks without another notarization. Both prepare and verify scan a staged export, compare the mounted DMG and unzipped app to the signed bundle, verify the signatures and feed, test the packaged CLI and rehearse a local Sparkle update. The verification record stays in `build/release/`. Rebuild after app source changes. Review and reverify documentation-only changes.

If an upload stops, rerun publish with the same commit and artifacts. It can supply missing files to the existing draft. It stops on conflicting files or notes. After publication use `python3 scripts/release.py verify-public X.Y.Z` to retry public checks without publishing again.

## Workspace checks

- Preview checks for uncommitted work with `bash scripts/dev.sh plan`. Run them with `bash scripts/dev.sh`. See [testing rules](testing.md) for narrower checks and background runs.
- For an explicit full run, use `bash scripts/dev.sh desktop` on an unlocked Mac. Automated preparation selects affected tests and desktop groups. Signing, notarization and package verification run for every release.
- Use `bash scripts/dev.sh screen` alone to investigate desktop behavior. It checks the session list once, exercises a live terminal with the default and fallback renderers, then runs the Spaces and dock checks in separate processes. Leave the test windows in front. Discard a run interrupted by an unexpected focus or Space change. Review failures and skips in `build/checks/`.
- Use `bash scripts/dev.sh benchmark` separately for [typing and scrolling measurements](workspace-performance.md). Check [live resizing and the first key after idle](workspace-performance.md#visual-checks) on the affected display. Collect any screenshots separately from timing runs.
- Test an upgrade from 1.7.1 with Automatic and with Apple Terminal selected. Check that picker launches use the expected destination and that existing tabs remain discoverable. Close one session with ⌘W and a different window with ⇧⌘W. Quit and reopen. Only the latter should restore. Verify ⇧⌘T recovers the first.
- Resize a short and a long conversation. Check the last status line, typing after scroll, timeline jumps and return to live output. Repeat with `CCS_DISABLE_METAL=1` for the fallback renderer. Select a source passage, add a comment, jump back from the list and check the next prompt in a disposable session.
- A full package starts in a fresh bundle. Check both architecture slices, the bundled CLI version, SwiftTerm and Sparkle licenses, DMG integrity and archive hashes. Exercise an Intel Mac before declaring Intel runtime compatibility verified. Keep the public cask and download link on the last published version until the signed artifacts are available.

## Signing prerequisites

1. Sign into the paid Apple Developer team in Xcode Settings → Accounts.
2. In Manage Certificates, create or import a **Developer ID Application**
   certificate with its private key. A generic Apple Development certificate is
   insufficient for this release route. Keep the private key on the signing Mac.
3. Configure a `notarytool` keychain profile locally. Use Apple's supported
   credential setup; do not put passwords, private keys, or API keys in this
   repository or in chat.
4. Confirm that `security find-identity -v -p codesigning` lists the Developer ID
   identity. Merely having a paid membership does not install the certificate.
5. Use the CCS Sparkle signing key in the login Keychain under account
   `io.github.alexamber.ccs`. Restore the existing key on a replacement signing
   Mac. The release build checks its public half against `SUPublicEDKey`.

See [Apple's Developer ID guidance](https://developer.apple.com/developer-id/)
and [notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow).

## Build the public artifacts

Set `CCS_SIGN_IDENTITY` to the exact local `Developer ID Application: …` identity
and `CCS_NOTARY_PROFILE` to the configured keychain profile name, then run:

```sh
bash scripts/build-app.sh --release
bash scripts/make-cask.sh
```

The script builds both architectures, generates the icon, signs the nested CLI
and app with hardened runtime and the Apple-events entitlement. Only the app
receives the audio input entitlement for voice in embedded terminals. The script
checks the microphone usage description and entitlement, notarizes and staples
the app, then builds, signs, notarizes and staples the DMG. The ZIP contains the already-stapled app. SHA-256 checksums are
written alongside the artifacts in `dist/`. Sparkle also signs the final ZIP and
generates the signed `dist/appcast.xml` for the same build. Increment both the
marketing version and the integer `CFBundleVersion` before each public release.

With the signing identity still set, run `python3 scripts/check-update.py` to
exercise the Sparkle installer on disposable copies. It uses a loopback feed,
a temporary signing key and a separate bundle identifier.

The release command fails if signing credentials or the notary profile are
missing. Cask generation fails without a real release DMG and a valid stapled
ticket. No payment destination is embedded by default. To add an existing hosted
Stripe tip page or another owner-supplied tip page, set `CCS_DONATION_URL` to its
public HTTPS URL when building. This opens the browser; no payment secrets or
Stripe SDK are included in the app.

## Review and publish

1. Install the app and test the popup, shortcut, search, date/view switching,
   large-session confirmation, both providers, Terminal activation, and CLI installation.
2. Run the packaged-CLI smoke checks, including a real process holding a dated
   working directory and archived/subagent Codex history. Verify Claude-only,
   Codex-only, and both-provider setup, and physically test rapid Option-Space
   presses. Confirm launch-at-login behavior on an installed build.
3. Inspect the signed artifacts and generated `Casks/ccs.rb`.
4. Publish only after owner approval: create the matching versioned GitHub release,
   attach the release DMG, ZIP, checksum manifest and `appcast.xml` to the draft.
   Match all four asset digests against the local files, then publish the draft
   as the latest stable release. Verify that
   `https://github.com/alexamber/ccs/releases/latest/download/appcast.xml` serves
   the signed feed byte for byte and that its enclosure downloads the verified
   ZIP. Keep prereleases out of the latest stable slot. Publish the generated cask in
   the tap. Set the version in `macOS/Info.plist`; both app and bundled CLI read
   it there. Match the Git tag and release notes to that version.

The source formula and cask conflict on the `ccs` command. Users switching from
the old formula should uninstall it before installing the cask. A standalone
`~/.local/bin/ccs` can also shadow Homebrew; retain its backup until the new command
is verified. Removing the cask should leave user transcripts and settings intact.

No release has been published merely by running the local build scripts.

## Manual sign-off checklist

Use the installed build intended for release. Record the macOS version, machine,
Claude/Codex versions and build number. Avoid testing with unsaved work at risk.

1. **Basic session identity.** Open two different Claude conversations and two
   different Codex conversations, including two in the same folder. Open the full
   picker and Option-Tab. Pass: distinct live conversations appear separately;
   choosing each returns to the correct conversation. Multiple viewers of one
   conversation may intentionally share one row.
2. **Terminal context and hover.** Enable Show unicorn, then switch tabs with
   Terminal's own shortcuts and by clicking. Pass: the icon stays compact until
   hovered. Hover reveals the selected conversation without taking keyboard focus;
   leaving collapses it. Right-click and choose **Session Files…** to open the
   active session’s files. On a plain shell tab or outside Terminal, hover
   shows no name. Click the unicorn or menu bar icon to toggle Search. Double-click
   to focus the first active session in the Option-Tab list. With no active
   sessions, check that a double-click opens Search.
3. **Identity edge cases.** Rename a Codex tab, then separately change conversations
   inside a running Codex client. Pass: CCS either identifies the current
   conversation correctly or shows “Codex tab · Conversation unconfirmed” in
   Option-Tab, without a session popup. The generic row must still focus that tab.
   Enter on a working or ambiguously matched conversation in the full picker must
   explain the failure without opening another viewer. A closed, idle conversation
   can reopen only after a successful tab scan finds no matching or unidentified
   client. A wrong topic, wrong focus, or duplicate viewer is a failure.
4. **Fast switching and cancellation.** Hold Option and tap Tab repeatedly; reverse
   with Shift; release Option. Then press Escape and immediately reopen/cancel.
   Pass: selection stays stable during a gesture, release focuses the highlighted
   conversation, and cancelled/older requests never cause a delayed switch.
   Close a test session while the chooser is open: it must not restart that session.
   From Finder, use both the picker and a notification to switch to windows on
   another desktop and to minimized windows. Confirm Terminal becomes active
   and the requested window and tab are visible. If either build reports an
   error, observe for two more seconds to distinguish a late transition from
   a failed switch.
5. **Spaces, displays, and dragging.** With Show on every desktop enabled, swipe to
   a desktop without Terminal and back. Repeat with a full-screen app and an
   external display if available. Pass: the compact icon follows, but does not
   replay a name. Disable that preference: it stays on one Space. Drag the icon
   across displays, relaunch, and disconnect a display. Its position is remembered
   and stays onscreen. A drag must not open files or a session.
6. **Denied Automation.** In a separate macOS test account, refuse CCS's request
   to control Terminal (or disable it under Privacy & Security → Automation).
   Pass: session browsing still works; activation reports failure clearly; automatic
   popup checks stay quiet; no repeated alerts, hangs, or duplicate sessions.
   Re-enable permission and verify focus and popups recover.
7. **Folder privacy and artifacts.** Browse sessions whose folders are Home,
   Desktop, Documents, Downloads, and an ordinary project. Pass: restricted roots
   show an explanation without discovery-triggered permission prompts; a project
   report appears, filters, opens, and reflects edits within the refresh interval.
   Selecting sessions quickly must never show another folder's late results.
   Filter to two sessions with different folders and traverse them. Each sidebar
   should show that folder’s files even when their names differ from the query.
   Select **Search files across sessions** to search filenames with the same query.
   Also search for a file whose conversation title does not match, including an
   older session outside the selected date range. Pass: global files respect the
   provider filter, show their folders, and open with Return/Right/Down as appropriate.
   ⌘F returns to search; clearing it restores the selected folder. Filter the
   active-session menu by topic/status and verify Escape closes the list.
   Late results must not move a file row under the pointer.
8. **First-run account.** In a fresh macOS user account with one supported provider
   installed, install and start CCS. Pass: provider detection, default shortcuts,
   optional popup/login settings, first permission request, and CLI installation
   work without development caches or prior permissions. Quit/relaunch and verify
   saved settings and that quitting releases the shortcuts.
9. **Energy comparison.** On battery, keep Terminal frontmost with an idle session
   for five minutes with the unicorn off, then on, then off again. Keep
   screen brightness and workload similar. In Activity Monitor compare CCS's
   CPU/Energy Impact and its short-lived `osascript` children, not CCS alone.
   Also bring another app forward: selected-tab polling stops, while enabled
   background status updates continue. Sustained additional
   CPU, noticeable heat/fans, or a repeatable large energy increase requires
   profiling before release. This short test detects obvious regressions; it does
   not establish a precise battery-life percentage.
10. **Updates and acknowledgement.** With attention and completion alerts enabled,
    run work in two identified sessions while another app is focused. Trigger an
    approval/input request and a completed turn. In the lists, working is yellow,
    ready is green, and attention and unattended completions are purple.
    Visiting a finished session for one second returns its dot to green.
    Each event shows its own message and session name in
    a readable thought bubble. A second event waits its turn; hover pauses the
    five-second timeout. Opening files, the active-session menu, or dragging pauses
    delivery. Visit the session through Terminal's own controls for one second:
    its unread dot/queued notices clear, while an unresolved attention status stays.
    Clicking a notice focuses that session. Mute both alert types: statuses still
    update, notices clear, and unmuting does not replay old events. Test both
    providers; existing Claude clients may need to reload their hook configuration.

11. **Embedded report workspace.** Open a local HTML report. Verify a single
    movable, resizable CCS window contains the report and its session chooser.
    Start or select a conversation, type into the embedded terminal, drag the
    divider, change artifacts, and take the window full screen. Verify the input
    draft and terminal process survive switching away and reopening the report
    while CCS is running. Check a saved session, a live shared-server Codex
    thread, and a background Claude session. An interactive Claude session in
    another terminal should offer the handoff instruction. Check that opening and
    closing the workspace does not reposition external terminal windows.
    On a Mac with two ordinary desktops, run
    `CCS_TEST_REPORT_SPACES=1 swift test --filter ReportSpacesTests`.
    The desktop shortcut test needs permission for the runner to post keyboard events.
    To exercise a real Codex client, set `CCS_TEST_REPORT_CODEX` to the absolute
    path of the Codex executable and run `swift test --filter ReportCodexIntegrationTests`.
    This starts a temporary local server with an offline test provider.
    Exercise both **Codex transcript** choices. In **Fold commands**, check
    milestone previews and in-place scrolling. In **Scrollback**, check direct
    jumps to retained rows and prompt alignment after a resize. Resize Sessions,
    start a new session, then switch back. The preferred pane size should hold.
12. **Ask Uni.** Use disposable text and a test account. Compare Option-Space
    with Option-Shift-Space from another app and an embedded terminal. Review
    the attachment before submitting. Check paste with Accessibility denied,
    the region shortcut with Screen Recording denied, and recovery after granting
    access. Permission prompts must stay visible. A search must never send a
    question or issue Copy. Leave automatic Google Docs copying disabled.
    Test a quick edit, a typed follow-up and a temporary question. Verify
    the saved conversation appears once under All and Asks, and that Temporary
    writes no Uni archive entry. Move a selection with Web off to an existing
    conversation and confirm public search stays off. For each configured
    provider, check a read-only tool, interrupt a request, and resume a saved
    session. With only an Ask running, choose Quit and then Keep CCS Open.
    Confirm the request continues.

Cases 3, 5 and 6 are particularly important: unit tests do not prove live provider
identity, macOS Space behavior, or real privacy-permission recovery.

## Distribution scope

This build targets Developer ID distribution. It is not sandboxed and is not
prepared for Mac App Store submission. Store distribution needs a separate design
for external CLI execution, process inspection, history/socket access, Terminal
automation, and CLI installation.
