# Screenshot-cache regression stress

Run `zsh scripts/tests/screenshot-cache/run.zsh [output-directory]` on macOS 14.4+ in a logged-in GUI session with the Swift compiler installed. It creates and closes 96 temporary windows; no screen-recording permission is needed. Successful runs leave only binaries and logs in the output directory.

The script extracts `WindowCaptureScreenshots`, `ActiveWindowCaptures`, and `LabeledOperationQueue` unchanged from production. A same-file extension exposes the private cache helpers only to the generated test executable. Other application dependencies are shims, with pixel capture disabled.

Each run reproduces the investigation's workload: 300 rounds of one cache replacement, one production screenshot-classification operation, and 32 production invalidations (10,200 operations). Five runs use Thread Sanitizer and five use optimized Swift, all with concurrency 8. One additional TSan run is a serial control. Assertions before/after stress verify snapshot isolation, invalidation, empty/duplicate-ID replacement, and cached/missing classification. Any build failure, assertion, crash, or TSan finding fails the script.

This tests cache synchronization, not real screenshot processing or the full application's other shared state. Content requests are represented by queued replacements using real `SCShareableContent.windows`, not repeated asynchronous enumeration requests. The production screenshots queue remains unchanged. These standalone fixtures live outside the auto-synchronized XCTest source directory.

## Verified results (2026-12-10)

On `house`, Apple silicon, macOS 26.7.3 (25G342), Apple Swift 6.3.3 in Swift 5 language mode:

- Five TSan runs at concurrency 8: all passed, no sanitizer findings.
- Five optimized (`-O`) runs at concurrency 8: all passed, no crashes.
- Each run completed 10,200 stress operations plus the snapshot assertions; 102,000 concurrent stress operations total.
- One further 10,200-operation serial TSan control passed.
- Real enumeration returned 114 SCWindows in these runs.
- A full, uninstrumented Debug application build also succeeded after the cache fix alone.

The private cache is keyed by window ID so invalidation only removes a dictionary entry while locked. Window-ID extraction, lookups on retained snapshots, SDK requests, and pixel processing are outside the lock. No screenshot queue concurrency setting changed.

This addresses memory safety, not out-of-order enumeration results: an older refresh can still replace a newer snapshot. Request-generation/coalescing changes remain outside this fix.
