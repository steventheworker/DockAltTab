# Integrated fatal-termination regression tests

Run `zsh scripts/tests/fatal-termination/run.zsh [fresh-output-directory]` from a logged-in macOS GUI session with Xcode command-line build tools and the checked-in Pods available. This intentionally crashes a **disposable diagnostic app**, never the installed DockAltTab. Do not attach a debugger: AppCenter disables crash capture under a debugger.

The script copies the checkout outside the repository, gives the app a unique bundle ID and `DockAltTabCrashReview` name, builds the entire Debug application, and ad-hoc signs that copy. Only this disposable source copy receives fault injection and observation calls. Production `main.swift`, application termination delegates, `AppCenterCrash`, and `AppCenterApplication` execute normally; none are replaced with stubs. Diagnostic code is outside the auto-synchronized XCTest source directory and is never included in the production target.

Isolation measures:

- A dummy AppCenter secret and `crashPolicy=never`; production networking remains disabled. No test reports are uploaded.
- A separate CLI port to avoid communicating with the installed app.
- Original symbolic-hotkey settings are saved/restored around the run. Orderly test exits still execute and verify the real hotkey restoration.
- No screen-recording/accessibility permission is granted or bypassed. With a fresh identity the app normally remains at its permissions gate; AppCenter and termination delegates are initialized before that gate.
- Builds, logs and copied macOS `.ips` reports remain in the output directory. The diagnostic identity can also leave isolated preferences/AppCenter files in the user's Library.

`verify.rb` checks `waitpid` signal/exit results, matches macOS crash reports to each diagnostic PID, restarts after each crash, and checks AppCenter's `hasCrashedInLastSession`, report details and actual user-confirmation callback. SIGTERM and normal Quit use a simulated pending capture on the real `ActiveWindowCaptures` counter to check drain behavior. Logging assertions verify cleanup runs on main and all three native symbolic hotkeys are enabled afterward.

## Verified results (2026-12-10)

Apple silicon `house`, macOS 26.7.3 (25G342), with the checked-in AppCenter 4.3.0, no debugger:

| Trigger | Termination | macOS report | AppCenter next launch |
| --- | --- | --- | --- |
| `raise(SIGTRAP)` on a detached thread | Signal 5 (shell 133) | Yes, SIGTRAP | Not captured by the existing Mach-handler configuration |
| Swift `fatalError` on a detached thread | Signal 5 (shell 133) | Yes, EXC_BREAKPOINT / SIGTRAP | SIGTRAP report recovered; confirmation callback received one report |
| NSRangeException in NSBlockOperation | Signal 6 (shell 134) | Yes, SIGABRT | NSRangeException / SIGABRT recovered; confirmation callback received one report |
| NSRangeException through AppKit's run loop | Signal 6 (shell 134) | Yes, SIGABRT | NSRangeException / SIGABRT recovered; confirmation callback received one report |
| SIGTERM | Normal exit 0 | Not a crash | No crash reported on next launch |
| Normal `App.shared.terminate(nil)` | Normal exit 0 | Not a crash | No crash reported on next launch |

All recovery launches exited normally. SIGTERM and Quit waited for the pending counter to drain, invoked the existing termination delegates on main, and restored native hotkeys. The script then restored the operator's original hotkey settings. Full uninstrumented Debug application builds succeeded with each production fix applied.

### AppCenter handler verification

- Before app launch: SIGTRAP disposition was default and the uncaught-exception handler was nil.
- After AppCenter startup and immediately before each trigger: SIGTRAP remained default (Mach capture is enabled), and the exception handler was PLCrashReporter's `uncaught_exception_handler`.
- SDK logs confirmed successful handler installation; no later-handler warning was observed.
- `Info.plist` disables AppCenter application-method swizzling. The existing explicit forwarding remains unchanged. The AppKit crash report proves the route: `-[AppCenterApplication reportException:]` → `+[MSACCrashes applicationDidReportException:]` → `uncaught_exception_handler` → `abort`.
- The operation-thread exception traversed the Objective-C/C++ termination handlers and AppCenter's exception handler before aborting.
- SDK processing recovered the three real fault/exception reports and invoked the existing confirmation callback with `policy=never`, `network=false`. This verifies local capture, persistence, parsing, and confirmation—not cloud ingestion.

The pinned SDK source was also checked at tag `4.3.0` (commit `25f64229373de97ff3920941cd52203193e5d8be`): `MSACCrashes.mm` lines 267–284 forward AppKit exceptions to PLCrashReporter; lines 701–763 install its Mach/exception handlers; lines 807–825 detect later handler replacement. No custom application fatal handler remains to exit ahead of that machinery.

### Limitations and expected behavior

- The first diagnostic attempt incorrectly expected AppCenter to capture a software-raised SIGTRAP. macOS reported it, but AppCenter did not; the final test explicitly checks/documents this existing SDK limitation rather than changing SDK configuration. Hardware Swift traps and both exception routes were recovered successfully.
- Test app identity, signing, and fault instrumentation differ from a distributed Release build. Permission-dependent live screenshot/UI stress and macOS 26.6 comparison were not performed here.
- No cloud upload or telemetry-server acceptance was tested. No release, tag, installation, or push was performed.
- Fatal paths intentionally no longer run screenshot waits or hotkey cleanup: arbitrary-crash cleanup cannot safely guarantee either. Orderly termination retains them.
- SIGTERM is delivered through a main-queue dispatch source. A permanently blocked main thread cannot perform orderly cleanup; SIGKILL still cannot be intercepted. This is preferable to executing unsafe Swift/AppKit cleanup on an interrupted signal-handler stack.

## Production change

Only `src/main.swift` changes: remove custom SIGTRAP/NSException interception and `emergencyExit`, retain normal cleanup helpers, and route SIGTERM to `App.shared.terminate(nil)` through a retained `DispatchSourceSignal`. AppCenter setup, explicit AppKit forwarding, and the existing termination delegates are unchanged. This fix is independent of the screenshot-cache fix and can be cherry-picked/reverted separately.
