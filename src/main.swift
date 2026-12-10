import AppKit
import Darwin

if let command = CliClient.detectCommand() {
    CliClient.sendCommandAndProcessResponse(command)
}

// Fatal signals and uncaught exceptions belong to the runtime/AppCenter crash handlers.
// SIGTERM uses the normal termination delegates, never cleanup in a signal handler.
signal(SIGTERM, SIG_IGN)
let terminationSignal = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
terminationSignal.setEventHandler {
    App.shared.terminate(nil)
}
terminationSignal.resume()

App.shared.run()

func printStackTrace() {
    let stackSymbols = Thread.callStackSymbols
    for symbol in stackSymbols {
        print(symbol)
    }
}

func makeSureAllCapturesAreFinished() {
    App.isTerminating = true
    let timeout = 5.0
    let startTime = DispatchTime.now()
    var elapsedTime = 0.0
    while ActiveWindowCaptures.value() > 0 && elapsedTime <= timeout {
        Logger.warning { "There are \(ActiveWindowCaptures.value()) screenshots in progress. We need to wait for them to avoid a bug where macOS shows permission dialogs to the user for no reason." }
        Thread.sleep(forTimeInterval: 0.1)
        elapsedTime = Double(DispatchTime.now().uptimeNanoseconds - startTime.uptimeNanoseconds) / 1_000_000_000
    }
}
