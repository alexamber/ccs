# CCS testing rules

1. **Name the failure.** State what a user would lose or what contract would break. For a bug, reproduce it before fixing it. Delete a test if you cannot name a failure it uniquely catches.
2. **Use the cheapest reliable test.** Check logic with data. Use a real terminal for input, a window for focus, and a real Space for full-screen behavior. Keep fixtures local and disposable.
3. **Cover each risk once.** Add a case to an existing test when only the data changes. Repeat a flow across renderers or providers only where their behavior can differ.
4. **Assert the outcome.** Check that typing reaches the same session after closing Sessions. Avoid assertions about private view nesting and incidental pixel positions.
5. **Wait for evidence.** Wait for the expected state with a deadline. Use elapsed time only when timing is the behavior. Fix flaky setup. Never count an interrupted or skipped check as a pass.
6. **Keep the loop short.** Run the smallest relevant scope below. Compare like-for-like timings when changing the suite. Separate compilation from execution.

| Change | Run from the repository root |
| --- | --- |
| One behavior | `bash scripts/dev.sh test --filter ClassName.testName` |
| Core or background logic | `bash scripts/dev.sh bg`, then `bash scripts/dev.sh status` |
| Several workspace features | `bash scripts/dev.sh workspace` |
| Desktop regression | `bash scripts/dev.sh desktop` on an unlocked Mac |
| Release | [Prepare the release](releasing.md#automated-release) once. It includes the desktop checks. |
