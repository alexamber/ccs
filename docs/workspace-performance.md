# Workspace performance review

## Full-screen input in 2.0.0 build 28

On the affected 16-inch M4 Pro, the build 26 profile showed the Metal render thread waiting in `CAMetalLayer.nextDrawable()` in 834 of 835 and 897 of 897 full-screen samples, compared with 9 of 104 and 8 of 66 windowed samples. Key handling waited for the same lock in all sampled input stacks. These are sample counts. They do not measure individual key latency or prove what caused the display to withhold drawables.

Build 27 kept cursor blink updates independent of the renderer lock and acquired the drawable outside that lock. Its fallback needed three waits of at least 32 ms in four seconds. A full-screen display can miss several 120 Hz refreshes on shorter stalls without meeting this threshold. Users still reported lag in both the terminal and ⌘K.

Build 28 switches to Core Graphics before entering full screen and when attaching another terminal there. Leaving full screen or cancelling the transition restores Metal when available. Both renderers use the same transcript colors. The blocked-drawable test still exercises the windowed input path. The full-screen test now changes sessions via ⌘K, repeats the transition, checks the process identity and sends 32 keystrokes to a local echo process in each mode.

| Mode | Key dispatch p95 | PTY echo p95 | Frame callback p95 |
| --- | ---: | ---: | ---: |
| Windowed, Metal | 1.37 ms | 7.40 ms | 12.99 ms |
| Full screen, Core Graphics | 1.20 ms | 2.96 ms | 11.40 ms |

These timings are from one optimized run on the signing Mac. The 5,000-session list took 3.43 ms windowed and 3.59 ms full screen to process a wheel event at p95, with zero intervals over 16.7 ms in either mode. This covers AppKit event handling. The affected 16-inch Mac needs its own measurement of frames presented on screen.

The session list detaches the terminal and stops its render loop. It draws four labels in a single cell, keeps accessible labels and native action buttons, and reuses section headers. On adaptive high-refresh displays, both views request up to 120 Hz during full-screen scrolling, dragging and typing. The request pauses after 250 ms of inactivity. macOS controls the actual cadence.

## Session work outside the drawing loop

- Each activity poll indexes the process list once and reuses parent relationships and command arguments. Focusing a tab performs a fresh check. Matching activity records against history runs on the activity queue.
- Warm history reads skip encoding and rewriting an unchanged transcript cache. Startup reserves session keys, then checks one conversation at a time so new requests can run between restores.
- Hiding the floating launcher leaves a smaller check for workspace clients. It skips terminal inventory, topics and history. Failed checks clear stale readiness. Closing reserves the key until the old PTY has exited, with a separate bounded quit deadline.
- Claude reports quota changes through a launch-scoped command. Only the percentages and reset times pass through local notifications. Updating the footer requires no account request or extra transcript scan.

## What the sample showed

A ten-second macOS sample of the running development build with four embedded Codex clients found work on the main thread in both SwiftTerm drawing and CCS transcript styling. The sample included 30 observations in terminal drawing and 27 in the styling callback. They are sampling counts, so they do not measure frame latency. Provider checks and Apple Terminal inventory were on background queues.

The app’s physical footprint was about 340 MiB, with a reported peak of 516 MiB. A separate process snapshot showed about 440 MiB resident and 5.4% CPU for CCS. These memory measures have different definitions. The four Codex clients each accounted for roughly 92–100 MiB resident in separate processes. A single sample cannot establish a leak or predict the effect of closing a session.

## Changes and measurements

The release benchmark runs three batches per operation. The table shows median batch time divided by the number of refreshes. The before and after runs used the same fixture on the same Mac.

| Operation | Before | After | Reduction |
| --- | ---: | ---: | ---: |
| Refresh an unchanged 2,000-session chooser | 60.32 ms | 9.78 ms | 84% |
| Refresh styling on a 1,500 × 900 point terminal | 0.453 ms | 0.322 ms | 29% |

Run the benchmark from the repository root with a graphical macOS session.

```sh
CCS_BENCHMARK=1 swift test -c release --filter WorkspacePerformanceTests
```

- **Chooser.** Read the home directory and enabled providers once per pass. Use a set of running conversation IDs to join embedded sessions to history. Reuse row storage.
- **Terminal.** Inspect the first nonblank cell before constructing line text. Only bullet lines need the full text for classification. Preserve dimming layers when only ordinary spans changed.
- **Opening a session.** A direct launch or reattachment skips the full chooser history read. The chooser loads on demand. A terminal-only window creates no WebKit view until it needs HTML.
- **Background activity.** Skip unchanged session snapshots and repeated formatting of the same usage data. Hidden previews skip file checks. The file tree lists expanded directories on a background queue.
- **Ownership.** The workspace prepares launch commands on the engine queue. Each running terminal owns its unsent comments, and the window owns only the current preview and controls.

## 2.0 scroll and refresh checks

A follow-up seven-second sample during active scrolling found 706 of 928 main-thread samples inside SwiftTerm’s Core Graphics drawing path. CCS attempts Metal for windowed terminals. Core Graphics remains available if initialization fails or the app starts with `CCS_DISABLE_METAL=1`. Build 26 moves transcript colors into the SwiftTerm text builder. It removes the full-window blend and individual dim-text backdrop filters. The earlier overlay timings above are historical.

A synthetic transcript on a built-in 120 Hz display showed three backdrop filters in the full-screen baseline and zero in the direct-color prototype. Metal display-link callbacks stayed near 8.3 ms in both cases. This checks callback timing and layer removal. It does not establish a frame-rate improvement on the affected 16-inch Mac.

The scroll fixture generates 1,040 lines and requests 120 scroll steps at 120 Hz in a 1,400 × 850 point window. These results come from one Apple Silicon Mac with an active desktop.

| Build and renderer | Elapsed | Process CPU time | 95th percentile between callbacks | Draws |
| --- | ---: | ---: | ---: | ---: |
| Debug, Core Graphics | 3.070 s | 3.115 s | 26.22 ms | 120 |
| Debug, Metal | 1.000 s | 1.062 s | 9.07 ms | 117 |
| Optimized, Core Graphics | 1.017 s | 0.624 s | 8.55 ms | 119 |
| Optimized, Metal | 1.001 s | 0.359 s | 8.36 ms | 118 |

Both optimized renderers sustained the requested input rate. Metal used about 43% less process CPU time in this run. Timer intervals measure how promptly AppKit handles the next input. They do not measure display frame rate, GPU cost or keyboard latency. Run the benchmark with the display awake and an unlocked desktop. A zero-draw run provides no rendering measurement.

The chooser now compares the complete ordered row data before rebuilding unchanged results. The latest optimized medians across three batches were 1.98 ms per unchanged 2,000-session update and 0.337 ms per styling refresh. Recheck with the same window size and fixture after dependency changes.

## Full-screen session picker

Run the following on an unlocked desktop. The test opens a temporary window and enters and exits full screen.

```sh
CCS_TEST_REPORT_SPACES=1 swift test -c release --filter WorkspacePerformanceTests.testLargeClaudeListDuringActivityChanges
```

The fixture opens a real workspace with its launcher, 5,000 synthetic saved Claude sessions and one interactive session. It sends 180 pixel wheel events through the window, first down and then up, in each window mode. A history snapshot changes the live status every 20 events. The test checks that the viewport moves both ways, selection survives, and a pending refresh runs after the final wheel event even when there is no gesture-end event.

The 2.1 test called `scrollRowToVisible` on a standalone table. Its 9.4 ms full-screen result covered row jumps and synchronous display requests. It missed the wheel event path, Space transitions in the workspace, and work between requests. The current test reports synchronous event time, intervals including the event loop, and process CPU time. These measurements exclude provider calls, physical trackpad input and display scanout. They cannot establish the frame rate on another Mac.

CCS leaves wheel handling to AppKit. The session table uses native responsive scrolling and fixed-height rows with a single drawing layer for their labels and controls. A wheel event over the session list delays pending history and activity refreshes until 120 ms after the last event. Live gestures also wait for AppKit's end notification. Filtering and explicit selections remain available during that interval.

One optimized 2.0.1 run on Apple Silicon produced the following results. Each mode received 180 events with a target interval of 8.33 ms.

| Window | Event handling p95 | Interval p95 | Intervals over 16.7 ms | Process CPU time |
| --- | ---: | ---: | ---: | ---: |
| Windowed | 3.96 ms | 10.65 ms | 0 | 0.75 s |
| Full screen | 4.40 ms | 10.37 ms | 0 | 0.82 s |

## Typing latency

The workspace key monitor still handles focus recovery and comment submission. Ordinary typing uses the last scroll callback to decide whether to return to the prompt, avoiding synchronous scroll queries against the terminal parser. Embedded Codex starts with `-c disable_paste_burst=true`. The client can echo individual characters without waiting for a possible paste. Explicit bracketed paste remains available. This setting applies only to CCS-launched embedded clients.

The terminal renders output as it arrives. CCS delays its extra viewport snapshot, prompt alignment and styling until a 100 ms pause, with a 240 ms deadline during continuous input. The scheduling timer and a busy main thread can add time beyond that deadline.

Run the offline Codex fixture with a visible macOS desktop. The second command reuses the optimized build.

```sh
CCS_BENCHMARK=1 CCS_TEST_REPORT_CODEX="$(command -v codex)" swift test -c release --filter ReportCodexIntegrationTests
CCS_DISABLE_METAL=1 CCS_BENCHMARK=1 CCS_TEST_REPORT_CODEX="$(command -v codex)" swift test -c release --skip-build --filter ReportCodexIntegrationTests
```

The test dispatches 12 AppKit key events to an idle, reopened workspace. The test pairs a parsed output batch with its next terminal frame callback and checks that the expected draft is present. It ignores earlier redraws and clears the draft without submitting a turn. These timings exclude keyboard hardware, display scanout and streaming model output.

| Optimized renderer | Median key to parsed output | Median key to frame callback | Slowest frame in 12 events |
| --- | ---: | ---: | ---: |
| Metal | 4.01 ms | 9.73 ms | 12.72 ms |
| Core Graphics | 2.56 ms | 3.76 ms | 11.37 ms |

These are samples from one run with Codex 0.179.0 in **Fold commands** mode. The relative order varied between runs. The callbacks also occur at different stages of rendering. CCS keeps Metal as the windowed default based on the scrolling measurements.

## Space beneath the inline prompt

These alignment checks apply to **Scrollback**. In **Fold commands**, Codex positions the prompt and handles scrolling within its own screen.

After dismissing the slash menu and clearing the draft, a saved Codex fixture left seven rows (119 points) between the shortcut line and the bottom of the terminal. Resizing alone did not reproduce the problem. A fresh snapshot contained the correct text while the view still used the previous frame position.

CCS coalesces notifications from SwiftTerm's output parser and schedules an update even if no row change reaches the view delegate. It also recognizes explicitly positioned lines of a multiline composer. Moving the entire grid down left a corresponding gap above the conversation. CCS now shows earlier scrollback rows in that space and keeps the last status line at the bottom. A short conversation can still have unused space above its first line. The PTY keeps its original size.

Scrolling stops at the last visible row. The workspace drops further downward wheel events there, including trackpad momentum. When a large scroll crosses this boundary from history, CCS clamps the viewport during that event. Waiting until the next styling refresh allowed a blank frame to appear before the text snapped back.

The regression tests cover a dismissed command menu, a growing and shrinking draft, a full scrollback buffer, new output, manual scrolling and repeated downward wheel events at the live prompt. Set `CCS_TEST_VIEWPORT_CAPTURE` to an absolute PNG path in the offline Codex fixture to capture the test window after menu dismissal. With enough scrollback, the first visible message should start within one cell height of the top and the shortcut line should remain visible at the bottom.

## Scope of verification

The synthetic fixtures exclude provider latency, large source-file highlighting and the cost of a live conversation. A local restart restored the same five conversation IDs and the previously focused workspace. A snapshot of resident memory during startup is not comparable to a long-running process. For a memory comparison, use the same session count, workload, visible document and warm-up period.
