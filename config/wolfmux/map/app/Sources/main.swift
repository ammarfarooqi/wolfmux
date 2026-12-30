import AppKit

let delegate = MainActor.assumeIsolated { AppDelegate(command: .realData()) }
NSApplication.shared.setActivationPolicy(.regular)
NSApplication.shared.delegate = delegate
NSApplication.shared.run()
