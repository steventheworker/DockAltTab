# Issue #45: final investigation and merge review

Review updated 2026-12-22. The two production fixes were merged independently into local `main`, preserving their original hashes:

- `93e0965ec298941f50f0aa2548e4e9da155e429f` — synchronize the screenshot cache and use snapshots.
- `7e8c4708c05faa10518fbe79ca69b966934d85ed` — preserve fatal crash reporting and defer SIGTERM cleanup.

**Both passed their scoped merge review.** Existing cache-freshness/error-recovery limitations and remaining release validation are documented below; they are not regressions introduced by either commit. No push, release, version bump, installation, or notarization was performed.

## Additional production evidence: macOS 27.3

The complete report supplied as `~/Downloads/DockAltTab-2026-12-19-050028.copy.txt` was inspected and its application frames re-symbolicated against the matching archive dSYM.

| Field | Verified value |
| --- | --- |
| Application | DockAltTab 4.00.5, build 40005 |
| OS | macOS 27.3 (26C62) |
| Hardware | Apple silicon, ARM-64, Mac16,10, not translated |
| Capture time | 2026-12-19 05:00:22 UTC |
| Binary UUID | `F529E09A-A55F-30B6-8460-67B56548FF88` |
| Exception | `EXC_CRASH / SIGABRT`, uncaught `NSRangeException` |
| Reason | `-[__NSFrozenArrayM objectAtIndex:]: index 100 beyond bounds for empty array` |
| Faulting queue | `screenshots` |

UUID-matched arm64 symbolication:

| Application offset | Result |
| --- | --- |
| +486492 | specialized `_ArrayBuffer._copyContents(subRange:initializing:)` +116 |
| +484788 | specialized `_ArrayBuffer._consumeAndCreateNew(bufferIsUnique:minimumCapacity:growForAppend:)` +264 |
| +207368 | closure in `WindowCaptureScreenshots.invalidate(_:)`, `WindowCaptureEvents.swift:24` |
| +473148 | `<deduplicated_symbol>` +28 |

The original release's line 24 is `cachedSCWindows.removeAll { $0.windowID == wid }`. These are the same four offsets as the original issue #45 reports. The stack includes `_ArrayBuffer._typeCheckSlowPath`, `NSBlockOperation`, and the concurrent screenshots queue.

This independently corroborates the application-cache-race diagnosis and demonstrates the same crash family on macOS **27.3**, in addition to the original reports on 26.6 and the existing 26.7.3 production report. The exact original interleaving is not reconstructable from a crash report, but the shared-variable race was separately established by TSan and an optimized reproduction.

**This is the unpatched 4.00.5 binary. It is not a test of either fix, nor evidence that the patch failed.** No exact-26.6 comparison is needed to establish this application-side defect. The original report, including unrelated personal/system identifiers, is not checked into the repository.

## 1. Complete cache-access audit

All direct accesses to the private backing dictionary are in `src/logic/events/WindowCaptureEvents.swift`:

| Line | Access | Protection |
| --- | --- | --- |
| 8 | Empty static initialization | Swift's thread-safe static initialization |
| 13 | Return a retained snapshot | `cacheLock` at lines 11–12 |
| 24 | Replace the dictionary | `cacheLock` at lines 22–23 |
| 45 | Remove a window ID | `cacheLock` at lines 43–44 |

Repository-wide search found no other direct production accesses. Refresh lookups use the local snapshot returned at line 62; classification takes one snapshot at line 76. Swift copy-on-write preserves the separately retained values while the backing dictionary changes.

Window-ID extraction happens before locking. No explicit ScreenCaptureKit request, SCWindow property lookup, screenshot processing, logging, or UI dispatch occurs inside a cache critical section. `BackgroundWork.swift:31` still permits **8** concurrent screenshot operations.

The committed stress test was rerun on `house` (macOS 26.7.3, Apple silicon):

- Five TSan runs, each with 10,200 operations at concurrency 8: **passed, no sanitizer findings**.
- Five optimized runs of the same workload: **passed, no crashes**.
- One additional 10,200-operation serial TSan control: **passed**.
- Snapshot isolation, empty/duplicate replacement, invalidation, and lookup assertions: **passed**.

The ten concurrent runs total 102,000 stress operations. The helper used real SCWindow objects from current-process enumeration; screenshot processing itself was disabled to isolate the cache. This is not a full-application race audit.

## 2. Out-of-order completion and capture-error recovery

Controlled SDK-boundary tests were rerun using the production capture class, queue, permission policy, and `Window.refreshThumbnail` method extracted unchanged. Completion timing and OS permission responses were supplied by test doubles; no OS permission database was modified.

A newer request completed with window IDs 1 and 2, then an older request completed with only ID 1. The older result replaced the newer cache and dropped ID 2. A subsequent request for ID 2 missed the cache, refreshed, and repaired the missing entry.

A pending refresh also repopulated an ID after its invalidation had completed. The live `Windows.list` check in `oneTimeCapture` rejected capture when that window was no longer tracked.

**Finding:** locking ensures memory safety, not freshness. There is no generation check or invalidation epoch in `handleNotCachedWindows` (lines 56–72); the operation queue itself can reorder publication even if SDK callbacks arrive in order. Consequences include stale metadata, lost invalidations, and extra expensive enumeration. Wrong-app image publication was not demonstrated and must not be inferred from this test alone.

A capture-error test also confirmed that completion balances `ActiveWindowCaptures` but retains the cached SCWindow. Further requests retry that same object without enumeration. Persistent stale-handle errors can consequently continue until another miss or invalidation refreshes the cache. Transient errors may recover without refreshing.

Both behaviors predate `93e0965`: the old code also unconditionally replaced the cache and returned on capture errors without invalidation. They do not justify retaining the proven memory race.

Separate follow-ups:

- Generation-aware publication and invalidation tracking, optionally with request coalescing.
- Targeted stale-window/filter-error invalidation and retry/backoff. Avoid refreshing on every transient or permission error.

Neither should hold the cache lock across SDK calls.

## 3. Permission-dependent screenshot behavior

Current validation:

- All **nine** existing permission-policy XCTest cases passed in **Release** configuration on `house`. These use module-local CoreGraphics doubles.
- A real-SDK helper observed `preflight=false`, `status=notGranted`, and `canCapture=false` with the production permission class.
- A direct full-content SDK request received actual error **-3801**, “The user declined TCCs for application, window, display capture.” Production policy avoids this request when denial is already known.
- Current-process enumeration and capture of the helper's own window succeeded while global permission remained denied. This is permitted own-content access, not a global permission grant or a TCC bypass. The helper did not call the explicit permission-request API.

Controlled application-path checks passed for:

- Denied permission with cached and uncached IDs: no SDK request and no prompt request.
- Permission revoked after work was queued: fresh preflight blocks work before the cached status poll catches up.
- Permission regranted: work remains blocked until `update()` confirms the grant, then resumes.
- Enumeration failure: a subsequent request retries.
- Screenshot failure: balanced active counter, no thumbnail publication.
- A successful frame queued to main before confirmed revocation: the real `Window.refreshThumbnail` guard rejects the late frame.
- Capture resumes and publishes after regrant.
- Enumeration completing after revocation or termination: no new screenshot starts, although metadata can still enter the cache.

**Remaining release check:** a real, consented OS grant → revoke → regrant cycle during active capture has not been completed. Earlier UI automation was blocked on macOS consent and stopped. Controlled tests are not a claim that live TCC transitions passed. No consent barrier was bypassed. The patch does not change the permission policy.

## 4. Actual Release and startup/recovery validation

Built using the actual **Release scheme/configuration**, archive action, and Developer ID export path, without running release automation that bumps versions or publishes artifacts:

- `-O`, whole-module optimization, no `DEBUG` compilation condition.
- Universal arm64 + x86_64 output; execution tests were arm64 only.
- Developer ID Application signing, team `L33QBJT48B`, hardened runtime enabled.
- Deep/strict code-signature verification passed.

The isolated diagnostic Release copy uses a distinct app identity and fault/observation hooks, but the real app lifecycle, AppKit subclass, and AppCenter setup. It retained the source's AppCenter-secret value. It did not replace those components with stubs or bypass their permission gate. Tests ran without a debugger on macOS 26.7.3. The normal LetsMove prompt was suppressed through its existing preference.

| Release trigger | Result | macOS report | AppCenter next launch |
| --- | --- | --- | --- |
| Software `raise(SIGTRAP)` | Signal 5; shell 133 | Yes | Existing Mach configuration does not capture it |
| Swift `fatalError` after SDK startup | Signal 5; shell 133 | Yes | SIGTRAP recovered; one confirmation callback |
| NSRangeException in NSBlockOperation | Signal 6; shell 134 | Yes | Exception recovered; one confirmation callback |
| NSRangeException through AppKit run loop | Signal 6; shell 134 | Yes | Exception recovered; one confirmation callback |
| Swift fatal error before SDK startup | Signal 5; shell 133 | Yes | Not available before SDK initializes |
| NSException before SDK startup | Signal 6; shell 134 | Yes | Not available before SDK initializes |
| NSException in startup delegate after SDK initialization | Signal 6; shell 134 | Yes | Exception recovered; one confirmation callback |
| SIGTERM after launch | Exit 0 | Not a fatal termination | Clean next launch |
| Normal Quit | Exit 0 | Not a fatal termination | Clean next launch |
| SIGTERM pending at startup | Exit 0 | Not a fatal termination | Clean next launch |

**All 20 launches passed**, comprising ten trigger launches and ten recovery launches. Seven fatal runs produced fresh, PID-matched `.ips` files. Post-launch SIGTERM and Quit drained a simulated pending capture on the real counter; hooks checked main-thread cleanup and all three native hotkeys enabled. The operator's original hotkey settings were restored afterward.

Local build tools: Xcode 27.3 / Apple Swift 6.4.4. The remote cache/permission tests used Apple Swift 6.3.3. Swift sources used Swift 5 language mode. Intel runtime, notarization, and permission-granted live UI stress are not covered.

## 5. Fatal handling, AppKit, and AppCenter review

- `main.swift:8–15` leaves fatal signals and exceptions to runtime/SDK handlers. No application fatal path remains that deliberately calls `exit(0)`.
- SIGTERM uses a retained main-queue dispatch source and the existing normal termination delegates (`App.swift:426–435`), rather than unsafe cleanup on a signal-handler stack.
- Pre-SDK faults still produce OS crash reports and abnormal termination, as the early-startup tests demonstrate.
- AppCenter initializes in `App.swift:405`. Its handler installation succeeded and no later replacement warning appeared.
- `Info.plist` disables AppCenter application-method swizzling. The existing `AppCenterApplication.m:7–17` forwarding remains unchanged; AppKit and startup exception cases passed.
- Recovery decoded persisted reports and reached the real confirmation callback with `policy=never`, `network=false`. Cloud ingestion was deliberately not tested.
- Fatal cleanup no longer waits for screenshots or restores hotkeys in-process; reliable arbitrary-crash cleanup cannot be guaranteed safely. Orderly shutdown retains both.
- A permanently blocked main thread can prevent orderly SIGTERM processing; SIGKILL remains uncatchable. The capture counter does not count content-enumeration requests. These fixes do not claim to solve all shutdown or shared-state issues.

### Existing telemetry configuration issue

The pristine exported application's Info.plist still contains literal `#APPCENTER_SECRET#`. Local SDK capture/recovery works with that value, but this is not validation of a configured production telemetry destination. Configure and test the intended destination, or explicitly document local-only crash reporting, before promising cloud reports. This pre-existing issue is independent of both commits. No test reports were uploaded.

## Merge decision and resulting main

- **`93e0965`: ready and merged.** All cache accesses participate in the same synchronization; retained snapshots keep reads outside the lock. Freshness/error-recovery follow-ups are pre-existing and separately scoped.
- **`7e8c470`: ready and merged independently.** Signed Release tests validate fatal status/reporting, AppKit/SDK recovery, and orderly termination. It has no dependency on the cache change.

`main` was fast-forwarded first to `93e0965`, then to `7e8c470`; neither commit was rewritten. The resulting uninstrumented checkout successfully built in **Debug** and successfully **archived/exported Release**, with strict signature verification. The exported binary contains no diagnostic trigger strings. Version/build remain 4.00.5/40005 because no release was prepared.

The review document is recorded separately from the two production commits. Remaining manual permission-transition validation, cloud configuration, cache generation handling, and targeted error recovery are follow-ups, not unresolved defects introduced by these patches. Merge approval is not a release announcement.

## Complete diffs, commands, and retained evidence

Complete diffs, including test/documentation changes, are reproducible without temporary artifacts:

```sh
git show 93e0965
git show 7e8c470
```

Regression commands:

```sh
zsh scripts/tests/screenshot-cache/run.zsh /path/to/cache-results
xcodebuild test -workspace alt-tab-macos.xcworkspace -scheme Test \
  -configuration Release -derivedDataPath /path/to/test-derived-data \
  CODE_SIGNING_ALLOWED=NO -only-testing:unit-tests/ScreenRecordingPermissionTests
```

Post-merge build commands followed the project's command-line build workflow (the current checkout has no `ai/build.sh`; its Debug command was read from the sibling rebuild-source copy), with isolated output directories:

```sh
xcodebuild -workspace alt-tab-macos.xcworkspace -scheme Debug \
  -configuration Debug -derivedDataPath /path/to/debug-derived-data
xcodebuild -workspace alt-tab-macos.xcworkspace -scheme Release \
  -configuration Release -derivedDataPath /path/to/release-derived-data \
  -archivePath /path/to/Main.xcarchive archive
xcodebuild -exportArchive -archivePath /path/to/Main.xcarchive \
  -exportPath /path/to/main-export -exportOptionsPlist /path/to/ExportOptions.plist
```

Export options: `method=developer-id`, `signingStyle=automatic`, `teamID=L33QBJT48B`, `destination=export`. No notarization or publication command was run.

Evidence is retained outside `/tmp` at `~/Library/Logs/DockAltTab-review-20261222/` on the local machine; remote test results are under the same home-relative path on `house`:

- `new-report-summary.json`, `new-report-symbolication.txt`, `release-uuid.txt`.
- `diffs/01-screenshot-cache.patch`, `diffs/02-fatal-termination.patch` (complete format-patch outputs).
- `cache-results/`, `permissions-xctest.log`.
- `prepare-behavior.rb`, `behavior-support.swift`, generated production excerpts, `behavior-results.log`.
- `real-sdk.swift`, `real-sdk-results.log`.
- `build-release-review.zsh`, `run-release-review.zsh`, `verify-release.rb`, `release-test-run.log`, `release-results/` with copied `.ips` reports.
- Release diagnostic archive/export/signature logs and artifacts.
- `main-debug-build.log`, `main-release-archive.log`, `main-release-export.log`, `main-signature.log`, `Main.xcarchive`, `main-export/`.

Earlier `/tmp` diagnostics aged out; the current results above were refreshed rather than relying on expired log files.
