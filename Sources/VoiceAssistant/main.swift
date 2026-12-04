import AppKit

let arguments = CommandLine.arguments
if let index = arguments.firstIndex(of: "--simulate"), index + 1 < arguments.count {
    let path = arguments[index + 1]
    let semaphore = DispatchSemaphore(value: 0)
    var status: Int32 = 0
    Task { @MainActor in
        status = await CLITest.simulate(path: path)
        semaphore.signal()
    }
    // Keep the main run loop going so main-actor work can run.
    while semaphore.wait(timeout: .now()) == .timedOut {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    }
    exit(status)
}
if let index = arguments.firstIndex(of: "--transcribe") {
    let files = Array(arguments[(index + 1)...])
    let semaphore = DispatchSemaphore(value: 0)
    var status: Int32 = 0
    Task.detached {
        status = await CLITest.run(files: files)
        semaphore.signal()
    }
    semaphore.wait()
    exit(status)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory) // menu bar only, no Dock icon
    withExtendedLifetime(delegate) {
        app.run()
    }
}
