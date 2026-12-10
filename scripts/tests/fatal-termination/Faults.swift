import AppCenter
import AppCenterCrashes

// Appended only to a disposable source copy by prepare.rb, never compiled into production.
enum TerminationReview {
    static let mode = ProcessInfo.processInfo.environment["DAT_REVIEW_MODE"]!
    static let operations = OperationQueue()

    static func install() {
        setbuf(stdout, nil)
        AppCenter.logLevel = .verbose
        print("REVIEW pid=\(getpid()) mode=\(mode) bundle=\(App.bundleIdentifier)")
        logHandlers("before-run")
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { exercise() }
    }

    static func didInitializeCrashes() {
        logHandlers("after-appcenter")
        let confirmation = Crashes.userConfirmationHandler!
        Crashes.userConfirmationHandler = { reports in
            print("REVIEW confirmation count=\(reports.count) policy=\(Preferences.crashPolicy) network=\(AppCenter.networkRequestsAllowed)")
            precondition(!AppCenter.networkRequestsAllowed)
            return confirmation(reports)
        }
    }

    private static func logHandlers(_ stage: String) {
        var action = sigaction()
        precondition(sigaction(SIGTRAP, nil, &action) == 0)
        let signalAddress = unsafeBitCast(action.__sigaction_u.__sa_handler, to: UInt.self)
        let exceptionAddress = NSGetUncaughtExceptionHandler().map { unsafeBitCast($0, to: UInt.self) } ?? 0
        print("REVIEW handlers \(stage) trap=\(describe(signalAddress)) exception=\(describe(exceptionAddress))")
    }

    private static func describe(_ address: UInt) -> String {
        guard address > 1, let pointer = UnsafeRawPointer(bitPattern: address) else { return String(address) }
        var info = Dl_info()
        guard dladdr(pointer, &info) != 0 else { return String(address) }
        return "\(info.dli_fname.map { String(cString: $0) } ?? "?"):\(info.dli_sname.map { String(cString: $0) } ?? "?")"
    }

    private static func exercise() {
        precondition(Crashes.enabled)
        precondition(!AppCenter.networkRequestsAllowed)
        logHandlers("before-trigger")
        let report = Crashes.lastSessionCrashReport
        print("REVIEW lastCrash=\(Crashes.hasCrashedInLastSession) signal=\(report?.signal ?? "nil") exception=\(report?.exceptionName ?? "nil") id=\(report?.incidentIdentifier ?? "nil")")
        switch mode {
        case "trap":
            Thread.detachNewThread { raise(SIGTRAP) }
        case "fatal":
            Thread.detachNewThread { fatalError("DockAltTab fatal-termination review") }
        case "exception-operation":
            operations.name = "screenshots-review"
            operations.addOperation { ReviewException.throwException() }
        case "exception-appkit":
            ReviewException.shared.perform(#selector(ReviewException.raiseException), with: nil, afterDelay: 0.1)
        case "term", "quit":
            ActiveWindowCaptures.increment()
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) {
                ActiveWindowCaptures.decrement()
                print("REVIEW pending-capture-finished")
            }
            if mode == "term" { precondition(kill(getpid(), SIGTERM) == 0) }
            else { App.shared.terminate(nil) }
        case "verify-crash":
            precondition(Crashes.hasCrashedInLastSession && report != nil)
            App.shared.terminate(nil)
        case "verify-clean":
            precondition(!Crashes.hasCrashedInLastSession && report == nil)
            App.shared.terminate(nil)
        default:
            fatalError("Unknown review mode")
        }
    }

    static func didDrainCaptures() {
        precondition(Thread.isMainThread && App.isTerminating && ActiveWindowCaptures.value() == 0)
        print("REVIEW captures-drained main=true count=0")
    }

    static func didRestoreHotkeys() {
        precondition(Thread.isMainThread)
        let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)!
        defer { dlclose(library) }
        let query = unsafeBitCast(dlsym(library, "CGSIsSymbolicHotKeyEnabled")!, to: (@convention(c) (Int32) -> Bool).self)
        precondition([1, 2, 6].allSatisfy { query(Int32($0)) })
        print("REVIEW hotkey-restoration-completed main=true enabled=true")
    }
}

final class ReviewException: NSObject {
    static let shared = ReviewException()
    @objc func raiseException() { Self.throwException() }
    static func throwException() {
        NSException(name: .rangeException, reason: "DockAltTab fatal-termination review", userInfo: nil).raise()
    }
}
