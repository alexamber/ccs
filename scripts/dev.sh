#!/bin/bash
# Keep local checks incremental. Use the normal release script for shipping.
set -euo pipefail
cd "$(dirname "$0")/.."
action="${1:-changed}"
case "$action" in
    changed|plan|bg|status|check|desktop|screen|benchmark) exec python3 scripts/checks.py "$action" ;;
    timeline|rerun)
        filter='TimelineHistoryTests|TimelineRowTests|TerminalTranscriptStyleTests|ReportDeskTests.testScrollFocus|WorkspaceSessionPaneTests.testSessionShortcut'
        if [ -n "${CCS_TEST_REPORT_CODEX:-}" ]; then filter="$filter|ReportCodexIntegrationTests"; fi
        # A rerun may reuse the last test binary. Edits, additions, and file
        # removals (directory mtimes) all fall back to SwiftPM's normal build.
        tests=.build/debug/CCSAppTests.xctest/Contents/MacOS/CCSAppTests
        if [ "${1:-}" = rerun ] && [ -x "$tests" ]; then
            changed=$(find Package.swift Package.resolved Vendor Sources Tests -newer "$tests" -print -quit)
            if [ -z "$changed" ]; then exec swift test --skip-build --filter "$filter"; fi
        fi
        exec swift test --filter "$filter"
        ;;
    workspace)
        exec swift test --filter 'ReportDesk|ReportEmbeddedTerminal|ReportSessionPicker|Workspace|TopicCreationTests|TimelineHistory|TimelineRowTests|TerminalTranscriptStyle|ReportCodexIntegration|SessionEmptyState|SessionFilters|TextArtifactPreview|PreferencesTests'
        ;;
    test) shift; exec swift test "$@" ;;
    app)
        export CCS_DEVELOPMENT_APP_PATH="${CCS_DEVELOPMENT_APP_PATH:-$PWD/build/dev/CCS.app}"
        export CCS_DEV_QUICK=1
        exec bash scripts/build-app.sh --development --app-only
        ;;
    *) echo "Usage: bash scripts/dev.sh [changed|plan|bg|status|check|desktop|screen|benchmark|timeline|rerun|workspace|test [swift test flags]|app]" >&2; exit 2 ;;
esac
