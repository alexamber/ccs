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
| Run the release test suite | `bash scripts/dev.sh desktop` or [prepare the release](releasing.md#automated-release) once |

Regular app tests may open windows. The default selection leaves full-screen transitions and benchmarks to explicit commands. Keep the desktop unlocked and undisturbed for `screen`, `benchmark` and `desktop`. Release preparation includes `desktop`, which includes `screen`. Timing trials are separate.

The Ask tests use local fixtures and simulated provider events. They cover
request options, session IDs, approval handling and history without using
provider quotas. `WorkspaceAskTests` and `ReportDeskRegistryTests` check
promotion, live controls and session ownership. `ReportSessionPickerTests`
covers Claude background jobs with and without a usable job ID.

To test a pending approval in the workspace and cancellation
via Stop and Quit, run the following command. It starts the installed Codex
server with an isolated home, a local model fixture and a test tool.

```sh
CCS_TEST_REPORT_CODEX=$(command -v codex) swift test --filter LiveCodexAskTests
```

Follow the [manual checklist](releasing.md#manual-sign-off-checklist)
to verify account access, macOS permissions and live tool connections.

## Writing a regression test

1. Name what breaks for the user. When possible, show the same test failing before the fix and passing after it.
2. Use the smallest local, disposable fixture that can expose the failure. Use data for logic, a terminal for input, a window for focus and a real Space for desktop transitions.
3. Assert the result a user depends on. For example, after closing Sessions, type and verify that the same terminal receives the text. Remove duplicates and checks that only describe private implementation details. Repeat a flow across renderers or providers only where their behavior can differ.
4. Wait for the expected state with a deadline. Record skips and interruptions separately. Compare timings on the same workload and keep build time separate.
5. For a visual defect, [inspect the affected display](workspace-performance.md#visual-checks). A callback, visibility flag or final layout cannot establish what appeared during a drag or after idle.
