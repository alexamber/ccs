# CCS testing rules

Run `bash scripts/dev.sh plan` to preview the checks for uncommitted changes. Run `bash scripts/dev.sh` to execute them. The selection includes staged edits, unstaged edits and new files Git does not ignore. Shared changes can select a whole suite. Documentation alone selects no Swift tests. For committed work, choose an explicit scope below.

| Goal | Command from the repository root |
| --- | --- |
| Reproduce one failure | `bash scripts/dev.sh test --filter ClassName.testName` |
| Check core and background work | `bash scripts/dev.sh check` or `bash scripts/dev.sh bg` then `bash scripts/dev.sh status` |
| Check Ask, palette, history and selection | `bash scripts/dev.sh test --filter 'CCSAskUniTests\|PaletteTests\|UniLauncherTests\|TerminalSelectionTests\|UniCostsTests\|UniDiscoveryTests'` |
| Exercise related workspace features | `bash scripts/dev.sh workspace` |
| Check full-screen behavior, focus and Spaces | `bash scripts/dev.sh screen` |
| Measure typing and scrolling | `bash scripts/dev.sh benchmark` |
| Preview the staged release | `python3 scripts/release.py plan X.Y.Z` |
| Run every suite including desktop checks | `bash scripts/dev.sh desktop` |

Regular app tests may open windows. The default selection leaves full-screen transitions and benchmarks to explicit commands. Keep the desktop unlocked and undisturbed for `screen`, `benchmark` and `desktop`. Timing trials are separate.

## Release checks

[Release preparation](releasing.md#automated-release) compares the staged tree with the latest published GitHub tag, including commits since that release. It ignores changes limited to the version and build number in Info.plist. A patch to the Uni area picker runs capture, launcher, palette and terminal selection tests. Script changes run offline Python checks. Documentation alone starts no Swift tests.

Only changes that affect rendering or window management run the associated desktop groups. For example, a timeline change exercises both renderers, and a change to docking exercises Spaces and the dock. Package, vendor and other macOS configuration changes select all suites. To request full coverage manually, use `bash scripts/dev.sh desktop`.

When a test group fails, fix the problem or retry preparation. A retry skips groups that passed for the same staged Git tree and base tag. Changing the tree invalidates that progress. Completing the checks clears it.

The Ask tests use local fixtures to check routing, history and retention.
`WorkspaceAskLaunchTests` and `ReportDeskRegistryTests` cover starting
interactive sessions, handling early exits and keeping a single terminal
per session. `ReportSessionPickerTests` covers Claude background jobs with
and without a usable job ID.

To check the first message and image in a shared and a standalone Codex
session, run the installed Codex CLI against an isolated local fixture.
This check uses no provider quota.

```sh
CCS_TEST_REPORT_CODEX=$(command -v codex) swift test --filter WorkspaceAskLaunchTests.testCodexInteractiveFirstMessage
```

Follow the [manual checklist](releasing.md#manual-sign-off-checklist)
to verify account access, macOS permissions and live tool connections.

## Writing a regression test

1. Name what breaks for the user. When possible, show the same test failing before the fix and passing after it.
2. Use the smallest local, disposable fixture that can expose the failure. Use data for logic, a terminal for input, a window for focus and a real Space for desktop transitions.
3. Assert the result a user depends on. For example, after closing Sessions, type and verify that the same terminal receives the text. Remove duplicates and checks that only describe private implementation details. Repeat a flow across renderers or providers only where their behavior can differ.
4. Wait for the expected state with a deadline. Record skips and interruptions separately. Compare timings on the same workload and keep build time separate.
5. For a visual defect, [inspect the affected display](workspace-performance.md#visual-checks). A callback, visibility flag or final layout cannot establish what appeared during a drag or after idle.
