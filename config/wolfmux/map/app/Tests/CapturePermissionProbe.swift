import AppKit
import AVFoundation
import SwiftUI

@main
struct CapturePermissionProbe {
    @MainActor
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard args.count == 3, let phase = ProbePhase(rawValue: args[2]) else { return }
        let app = NSApplication.shared
        let appDelegate = ProbeAppDelegate()
        app.delegate = appDelegate
        let model = ProbeModel(tmux: URL(fileURLWithPath: args[0]),
                               root: URL(fileURLWithPath: args[1], isDirectory: true),
                               phase: phase)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 165),
            styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = "Wolfmux Capture Check"
        window.contentView = NSHostingView(rootView: ProbeView(model: model))
        window.center()
        app.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        app.activate()
        Task { await model.start() }
        withExtendedLifetime(appDelegate) { app.run() }
    }
}

private final class ProbeAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

private enum ProbePhase: String {
    case picker, freshServer, terminalServer
}

@MainActor
private final class ProbeModel: ObservableObject {
    enum Step {
        case checking, picture, microphone, failed
    }

    @Published var step = Step.checking
    private let tmux: URL
    private let root: URL
    private let phase: ProbePhase
    private let picker = CapturePicturePicker()
    private var screenOff: Bool { !CGPreflightScreenCaptureAccess() }
    private var microphoneOn: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }

    init(tmux: URL, root: URL, phase: ProbePhase) {
        self.tmux = tmux
        self.root = root
        self.phase = phase
    }

    func start() async {
        let expectedMicrophone = phase != .picker
        guard screenOff, microphoneOn == expectedMicrophone,
              await paneUsesNeitherPermission(startServer: phase != .terminalServer) else {
            finish(passed: false)
            return
        }
        if phase == .picker {
            step = .picture
        } else {
            finish(passed: true)
        }
    }

    func tryPicker() {
        guard step == .picture else { return }
        step = .checking
        Task {
            do {
                let picture = try await picker.choose()
                guard picture != nil, screenOff, await paneUsesNeitherPermission(startServer: false) else {
                    finish(passed: false)
                    return
                }
                step = .microphone
            } catch {
                finish(passed: false)
            }
        }
    }

    func requestMicrophone() {
        guard step == .microphone else { return }
        step = .checking
        Task {
            let allowed = await AVCaptureDevice.requestAccess(for: .audio)
            finish(passed: allowed && microphoneOn && screenOff)
        }
    }

    private func paneUsesNeitherPermission(startServer: Bool) async -> Bool {
        let output = root.appendingPathComponent("\(phase.rawValue)-pane.txt")
        try? FileManager.default.removeItem(at: output)
        if startServer && !runTmux(["new-session", "-d", "-s", "p8", "/bin/sleep", "3600"]) { return false }
        guard runTmux(["new-window", "-d", "-t", "p8", root.appendingPathComponent("sample").path, output.path])
        else { return false }
        for _ in 0..<50 {
            if let result = try? String(contentsOf: output, encoding: .utf8) {
                return result == "screen=false\nmicrophone=false\n"
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    private func runTmux(_ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = tmux
        process.currentDirectoryURL = root
        process.arguments = ["-S", root.appendingPathComponent("sock").path, "-f", "/dev/null"] + arguments
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    private func finish(passed: Bool) {
        let result = passed ? "OK" : "NOT OK"
        try? result.write(to: root.appendingPathComponent(phase.rawValue), atomically: true, encoding: .utf8)
        if passed {
            NSApp.terminate(nil)
        } else {
            step = .failed
        }
    }
}

private struct ProbeView: View {
    @ObservedObject var model: ProbeModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch model.step {
            case .checking:
                Text("Checking capture permissions…")
            case .picture:
                Text("Click Choose Test Area, select a display, and drag over an empty area.")
                Button("Choose Test Area…", action: model.tryPicker)
            case .microphone:
                Text("Click Check Microphone and allow the probe to use the microphone.")
                Button("Check Microphone…", action: model.requestMicrophone)
            case .failed:
                Text("The permission check did not pass.")
                Button("Close") { NSApp.terminate(nil) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
    }
}
