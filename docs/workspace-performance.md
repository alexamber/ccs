# Workspace performance review

## Full-screen refresh in 2.0.0 build 31

On the affected 16-inch M4 Pro, a separate animated surface repeatedly stopped the stutter while a refresh request alone did not. Build 31 uses a 2-point, nearly transparent, nonactivating panel in the corner of the workspace display. Its display link changes only a layer color. The terminal still draws on demand.

The panel runs continuously while the workspace is key, visible and in native full screen on an adaptive display above 60 Hz. Keeping it active across pauses protects the first keystroke after idle and can increase power use. Losing focus, switching away, leaving full screen or closing the window stops it. The panel ignores clicks and stays out of window cycling and the Window menu.

## Full-screen input in 2.0.0 build 30

The 16-inch M4 Pro still showed delayed typing on both renderers. In the supplied profile the main thread was free while Metal waited for a drawable. Animating a separate window masked the symptom. That experiment could change both refresh cadence and composition, so it leaves the cause open.

Build 30 requested up to 120 Hz on the terminal frame driver on adaptive full-screen displays. That driver paused on idle and occlusion. ⌘K requested the faster cadence while navigating the list. The reported stutter persisted.

* Resetting an already visible cursor skips a redundant repaint. The first complete output batch after input can request a frame immediately. A synchronized redraw spanning multiple reads keeps that request until the update ends.
* The Metal worker waits for a drawable before taking the terminal snapshot. Typing and scrolling can continue during the wait and affect the first frame after it. The blocked-drawable test checks that snapshot with a real PTY.

### Measuring delivery

Run this opt-in check in an unlocked desktop session. Leave the test window in front throughout. Turn off any refresh helper or other continuous animation before measuring.

```sh
CCS_TEST_REPORT_SPACES=1 CCS_BENCHMARK=1 swift test -c release --filter WorkspacePerformanceTests.testWorkspaceInFullScreen
```

The test uses 32 local echo keystrokes in each mode, including the first after three seconds of idle. It reports dispatch, parsed echo, GPU completion and the first reported Metal presentation for a draw that began after the echo. Presentation is a proxy for seeing the glyph. The test does not inspect screen pixels. Check the sample count alongside p95. Missing timestamps are excluded, and a missing first-key sample is printed as `-1`. Discard runs where the Space or foreground app changed unexpectedly. Session-list times measure AppKit event processing only.

One paired release-mode run on the 14-inch M1 Pro running macOS 27.0.1 used the same built-in adaptive display, a local echo process and 5,000 synthetic sessions. Both versions recorded all 32 presentation timestamps in each mode. The test was in front at each one-second focus check.

| Full-screen measurement | Before | Build 30 changes |
| --- | ---: | ---: |
| First key after idle to presentation | 42.1 ms | 26.5 ms |
| Median key to presentation | 28.2 ms | 26.5 ms |
| Key to presentation p95 | 36.5 ms | 28.2 ms |
| Session-list wheel handling p95 | 4.4 ms | 4.3 ms |

Windowed presentation p95 was 37.0 ms before and 27.3 ms in the preview. The changes help both modes in this sample. The wheel timings are similar. This comparison cannot establish whether the intermittent stalls on the 16-inch M4 Pro have stopped.

## Terminal input with four-pane workspaces

The terminal requests up to 120 Hz during full-screen interaction on adaptive displays. Its display link pauses when idle or obscured. The Metal worker waits for a drawable before it reads the grid, so keystrokes and scroll events during that wait can appear in the next frame. The first complete output batch after input can request an immediate frame, including when a synchronized update spans multiple PTY reads.

Run on an unlocked desktop, with the temporary workspace in front throughout.

```sh
CCS_TEST_REPORT_SPACES=1 CCS_BENCHMARK=1 CCS_DISABLE_METAL=0 swift test -c release --arch arm64 --filter WorkspacePerformanceTests.testWorkspaceInFullScreen
```

The test dispatches 32 keystrokes to a local echo process in each window mode. It measures the first reported Metal presentation of a draw started after the echo. This approximates when a glyph appears. A separate local terminal receives 120 pixel wheel events through the workspace window. With Sessions open, four activity snapshots update a list of 5,000 saved sessions during that scroll.

### Full screen on a 14-inch M1 Pro

| Measurement | Previous debug preview | Previous optimized build | Revised optimized build |
| --- | ---: | ---: | ---: |
| Key to presentation, p95 | 33.6 ms | 36.1 ms | 28.3 ms |
| Longest frame interval with Sessions closed | 16.7 ms | 16.7 ms | 16.7 ms |
| Longest frame interval with Sessions open | 41.7 ms | 25.0 ms | 16.7 ms |
| Intervals over 16.7 ms with Sessions open | 4 | 4 | 0 |

These measurements preceded the build 31 refresh workaround. Each column represents one run on the built-in display. All three recorded 32 full-screen key presentation timestamps. The wheel test measures local scrollback. Physical trackpad behavior, alternate-screen scrolling inside Codex or Claude, and provider response time require separate testing.

## Full-screen input in 2.0.0 build 29

The follow-up profile from the 16-inch M4 Pro attributed much of build 28’s main-thread work during Claude output to Core Graphics. The reported comparison with the build 27 lock fix showed only 3–10 frame-buffer wait samples per nine seconds during steady full-screen Metal use. That changes the tradeoff behind build 28. A transition stall alone is a poor reason to move the rest of the session onto the main thread.

Build 29 selects Metal once, when a terminal first appears. It keeps the same surface through full-screen transitions and keeps the build 27 input lock fix. Core Graphics is available when Metal setup fails or when launching with `CCS_DISABLE_METAL=1`. The two renderers still share transcript colors.

Opening ⌘K used to detach the terminal. Detaching waits for the render worker to release its frame lock, which it can hold while acquiring a drawable. The chooser keeps the terminal mounted, preserving the process and its render loop. The terminal resizes beside the chooser in wide workspaces and above it in narrower ones. Both views stay mounted when the split changes direction. The document and sidebar remain available in either layout. Switching to a different session still releases the old pane. Session lookups use an index built per history snapshot. The chooser reuses formatted saved rows when a running session changes and no saved row is affected.

Run `python3 scripts/checks.py desktop` in a graphical macOS session. The checks exercise both renderers in separate processes, use a local echo terminal, scroll 5,000 synthetic saved sessions during activity updates, and open the chooser while a worker holds the same lock as an in-flight Metal frame. The test verifies focus, content, process and render-loop identity after returning. No account or real conversation is needed for the benchmark.

### Measurements on the affected Mac

The supplied comparison used a 16-inch M4 Pro, the built-in 120 Hz display, macOS 27.0.1 and a Claude-like table workload. The comparison changed the renderer policy in build 28. It predates the other changes in build 29. The scroll trial dispatched 240 wheel events at 60 Hz.

| Full-screen measurement | Core Graphics | Metal |
| --- | ---: | ---: |
| Main thread busy during scrolling | 94% | 33% |
| Elapsed time for wheel events | 6.94 s | 4.89 s |
| Reported scrolling rate | 38 fps | 53 fps |
| Main thread busy during typing | 21% | 6% |
| Key to frame p95 | ~27 ms | ~27 ms |

Windowed Metal measured 61–63 fps and 11–12 ms key to frame at p95. The remaining full-screen presentation delay is unresolved. A separate Metal probe reportedly showed a similar difference in one run. That observation alone cannot identify its cause. Build 29 keeps the adaptive refresh request of up to 120 Hz during interaction. A refresh request does not guarantee a frame rate.

### Local measurements during development

The local echo test measured 32 key events in each mode. The last column times the first frame callback after parsed output. Metal reports GPU command completion and Core Graphics reports drawing. Neither callback measures physical presentation. These numbers cannot be compared directly with the M4 Pro workload above.

| Renderer and mode | Key dispatch p95 | Parsed echo p95 | Callback p95 |
| --- | ---: | ---: | ---: |
| Metal, full screen | 1.62 ms | 4.71 ms | 12.86 ms |
| Metal, windowed | 1.37 ms | 7.06 ms | 12.98 ms |
| Core Graphics, full screen | 1.48 ms | 1.99 ms | 12.37 ms |
| Core Graphics, windowed | 1.11 ms | 5.35 ms | 12.07 ms |

Before adding the side-by-side layout, the native session table handled full-screen wheel events in 4.33 ms at p95 in the default run. With a simulated in-flight frame holding the render lock, opening ⌘K took 54 ms in that run. Before saved-row reuse and removing a redundant filter pass, the same test took 122 ms. These are individual timings. The scroll test measured 0.44 seconds of process CPU time with Metal and 0.63 with Core Graphics for roughly one second of scrolling.

## Full-screen input in 2.0.0 build 28

On the affected 16-inch M4 Pro, the build 26 profile showed the Metal render thread waiting in `CAMetalLayer.nextDrawable()` in 834 of 835 and 897 of 897 full-screen samples, compared with 9 of 104 and 8 of 66 windowed samples. Key handling waited for the same lock in all sampled input stacks. These are sample counts. They do not measure individual key latency or prove what caused the display to withhold drawables.

Build 27 kept cursor blink updates independent of the renderer lock and acquired the drawable outside that lock. Its fallback needed three waits of at least 32 ms in four seconds. A full-screen display can miss several 120 Hz refreshes on shorter stalls without meeting this threshold. Users still reported lag in both the terminal and ⌘K.

Build 28 switches to Core Graphics before entering full screen and when attaching another terminal there. Leaving full screen or cancelling the transition restores Metal when available. Both renderers use the same transcript colors. The blocked-drawable test still exercises the windowed input path. The full-screen test now changes sessions via ⌘K, repeats the transition, checks the process identity and sends 32 keystrokes to a local echo process in each mode.

| Mode | Key dispatch p95 | PTY echo p95 | Frame callback p95 |
| --- | ---: | ---: | ---: |
| Windowed, Metal | 1.37 ms | 7.40 ms | 12.99 ms |
| Full screen, Core Graphics | 1.20 ms | 2.96 ms | 11.40 ms |

These timings are from one optimized run on the signing Mac. The 5,000-session list took 3.43 ms windowed and 3.59 ms full screen to process a wheel event at p95, with zero intervals over 16.7 ms in either mode. This covers AppKit event handling. The affected 16-inch Mac needs its own measurement of frames presented on screen.

In build 28, opening the session list detached the terminal and stopped its render loop. The current workspace keeps the terminal mounted alongside the list. On adaptive high-refresh displays, both views request up to 120 Hz during full-screen scrolling, dragging and typing. The request pauses after 250 ms of inactivity. macOS controls the actual cadence.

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

These refresh timings are historical. The live scroll check below exercises both renderers in a graphical macOS session.

```sh
CCS_BENCHMARK=1 swift test -c release --filter WorkspacePerformanceTests.testScrollResponsiveness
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

The chooser now compares the complete ordered row data before rebuilding unchanged results. The latest optimized medians across three batches were 1.98 ms per unchanged 2,000-session update and 0.337 ms per styling refresh. The release suite now checks that unchanged cells are reused and that scrolling defers refresh until idle.

## Full-screen session picker

Run the following on an unlocked desktop. The test opens a temporary window and enters and exits full screen.

```sh
CCS_TEST_REPORT_SPACES=1 swift test -c release --filter WorkspacePerformanceTests.testWorkspaceInFullScreen
```

The default pass opens a real workspace with 5,000 synthetic saved Claude sessions and one interactive session. It sends 180 pixel wheel events through the window, first down and then up, in each window mode. A history snapshot changes the live status every 20 events. The test checks that the viewport moves both ways, selection survives, and a pending refresh runs after the final wheel event even when there is no gesture-end event.

The second pass with `CCS_DISABLE_METAL=1` starts with a live terminal. The native table has no renderer dependency, so the first pass covers it once per window mode. Both passes check typing, resizing, opening Sessions and restoring focus. The dedicated Spaces test verifies the floating launcher and dock.

The 2.1 test called `scrollRowToVisible` on a standalone table. Its 9.4 ms full-screen result covered row jumps and synchronous display requests. It missed the wheel event path, Space transitions in the workspace, and work between requests. The current test reports synchronous event time, intervals including the event loop, and process CPU time. These measurements exclude provider calls, physical trackpad input and display scanout. They cannot establish the frame rate on another Mac.

CCS leaves wheel handling to AppKit. The session table uses native responsive scrolling and fixed-height rows with a single drawing layer for their labels and controls. A wheel event over the session list or terminal delays background updates to the list until 120 ms after the last event. Typing in the adjacent terminal extends the same deadline. Live gestures also wait for AppKit's end notification. Filtering and explicit selections remain available during that interval.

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
