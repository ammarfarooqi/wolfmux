import Foundation
import Security

/// Starts the map server as a child and holds the only line to it. The server ends by itself
/// when that line closes, even if the app crashes. One that hangs does not notice, so the app also
/// ends it: when it never answers, and when the app quits.
final class MapServerProcess {
    /// How long the server may take to clean up before it is killed.
    private static let endWithin: TimeInterval = 5

    let channel: Channel
    private let process = Process()
    private let ending: Ending

    /// `onExit` runs once on the main thread if the server ends or never answers.
    init(command: ServerCommand, onExit: @escaping (ServerEnd) -> Void) throws {
        try command.check()
        let (channel, serverEnd) = try Channel.open()
        self.channel = channel
        let handle = FileHandle(fileDescriptor: serverEnd, closeOnDealloc: true)
        process.executableURL = command.python
        process.arguments = command.arguments
        process.environment = command.environment
        process.standardInput = handle
        process.standardOutput = FileHandle.nullDevice
        let errors = command.errorFolder.map(ServerErrors.init(folder:))
        process.standardError = errors?.pipe ?? FileHandle.nullDevice
        let ending = Ending(onExit)
        self.ending = ending
        process.terminationHandler = { ended in
            // The app quits: nothing to say, and the errors kept from a real failure stay.
            guard !ending.isWanted else { return }
            let crashed = ended.terminationReason != .exit
            let end: ServerEnd
            if !crashed && ended.terminationStatus == 3 {
                end = command.takesOver ? .oldMapStays : .oldMapRuns
            } else {
                let how = crashed ? "signal \(ended.terminationStatus)" : "exit code \(ended.terminationStatus)"
                let why = MapServerProcess.end(
                    status: ended.terminationStatus, crashed: crashed, isInstalled: command.isInstalled,
                    hasTools: ServerCommand.hasTools, setup: command.setup)
                let saved = errors?.save(ended: how).map { " What the server said last is in \($0)." } ?? ""
                end = ServerEnd(text: why.text + saved, command: why.command)
            }
            DispatchQueue.main.async { ending.tell(end) }
        }
        try process.run()
        try handle.close()
        DispatchQueue.main.asyncAfter(deadline: .now() + command.answerWithin) { [weak self] in
            guard let self, self.process.isRunning, !self.channel.hasAnswered else { return }
            ending.tell(ServerEnd(text: command.noAnswer))
            self.end()
        }
    }

    /// Ends the one process started here, never another server: first with the signal it cleans up on.
    private func end() {
        guard process.isRunning else { return }
        process.terminate()
        DispatchQueue.main.asyncAfter(deadline: .now() + MapServerProcess.endWithin) { [process] in
            MapServerProcess.kill(process)
        }
    }

    /// For quitting: comes back when the server is gone. Only one that hangs makes it wait long.
    func endAndWait() {
        guard process.isRunning else { return }
        ending.isWanted = true
        process.terminate()
        let deadline = Date().addingTimeInterval(MapServerProcess.endWithin)
        while process.isRunning && Date() < deadline { usleep(10_000) }
        MapServerProcess.kill(process)
    }

    private static func kill(_ process: Process) {
        if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
    }

    static let stopped = "The map has stopped. Quit Wolfmux Map and open it again."

    static let damaged = "The installed Wolfmux is damaged. Install Wolfmux again, then open Wolfmux Map again."

    /// What the exit codes of server.py mean for the person.
    static func end(status: Int32, crashed: Bool, isInstalled: Bool, hasTools: Bool, setup: @autoclosure () -> WolfmuxSetup) -> ServerEnd {
        switch (crashed, status) {
        case (false, 0), (false, 1):
            // An installed server that ran ends with 5 when it is asked with --app-interface. With 0 or
            // 1 Python never got through its files, or Apple's python3 found no Python to start.
            guard isInstalled else { return ServerEnd(text: stopped) }
            return ServerEnd(text: hasTools ? damaged : ServerCommand.needsTools)
        case (false, 2):  // It does not know --inherited-socket, --app-interface or this app's number.
            return ServerCommand.Refusal.needsWolfmux(setup()).end
        case (false, 4):  // It is newer, and no longer speaks this app's number.
            return ServerCommand.Refusal.appTooOld.end
        default:
            return ServerEnd(text: stopped)
        }
    }
}

/// Why there is no map, for the person.
struct ServerEnd: Equatable {
    let text: String
    /// The button that stops the map that is in the way and opens this one. Without it only a new start helps.
    var takeOver: String?
    /// What to run in the terminal, where that helps. The person can copy it.
    var command: String?

    /// All of it, for a place that shows only text.
    var whole: String { text + (command.map { "\n\n\($0)" } ?? "") }

    /// Another map holds the lock (exit code 3): an open app, or an older map that did not stop in time.
    static let oldMapRuns = ServerEnd(
        text: "Another Wolfmux map is still open on this Mac. You can stop it and open the map here. Your agents keep running.",
        takeOver: "Stop the old map and open")
    static let oldMapStays = ServerEnd(
        text: "The old map did not stop. Your agents keep running. Wait a moment and try again. If that does not help, restart your Mac.",
        takeOver: "Try again")
}

/// The first reason counts: a server that is ended because it hangs has then also ended. On the main thread.
private final class Ending {
    private var onExit: ((ServerEnd) -> Void)?
    /// Set before the signal, so whoever hears of the end reads it later.
    var isWanted = false

    init(_ onExit: @escaping (ServerEnd) -> Void) { self.onExit = onExit }

    func tell(_ end: ServerEnd) {
        onExit?(end)
        onExit = nil
    }
}

struct ServerCommand {
    let python: URL
    private(set) var arguments: [String]
    let environment: [String: String]
    /// Files that must be there before the start.
    let needs: [String]
    /// The signed app whose own files run. Its signature is checked right before the start.
    var signedApp: URL?
    /// For the commands the app runs itself, see TouchCommands. Not there for made-up agents.
    var teamctl: String?
    var dataFolder: String?
    /// Where the last lines of the server's errors go when it stops. Without it they are dropped.
    var errorFolder: String?
    /// How long the server may take to its first answer. The page waits as long for it (Channel).
    var answerWithin: TimeInterval = 20
    /// What to say when it takes longer.
    var noAnswer = "The map did not start in time. Quit Wolfmux Map and open it again. If that does not help, install Wolfmux again."

    /// Whether the server is the one Wolfmux installed.
    var isInstalled: Bool { arguments.contains("--app-interface") }

    private static let takeOver = "--take-over"
    var takesOver: Bool { arguments.contains(ServerCommand.takeOver) }

    /// The same server, which also stops another open app's map. Only when the person asks for it.
    func takingOver() -> ServerCommand {
        guard !takesOver, let end = arguments.firstIndex(of: "--") else { return self }
        var copy = self
        copy.arguments.insert(ServerCommand.takeOver, at: end)
        return copy
    }

    /// macOS offers to install them by itself when the app starts Apple's python3.
    static let needsTools = "Wolfmux Map needs Apple's Command Line Tools. When macOS offers to install them, choose Install. Then open Wolfmux Map again."

    /// /usr/bin/python3 is only a launcher. Without the tools it starts nothing and ends with 1.
    static var hasTools: Bool {
        let asked = Process()
        asked.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        asked.arguments = ["-p"]
        asked.standardOutput = FileHandle.nullDevice
        asked.standardError = FileHandle.nullDevice
        guard (try? asked.run()) != nil else { return false }
        asked.waitUntilExit()
        return asked.terminationStatus == 0
    }

    enum Refusal: Error {
        case needsWolfmux(WolfmuxSetup), appTooOld, changed

        /// A release app carries the version of the Wolfmux it was released with.
        private static var neededWolfmux: String {
            #if WOLFMUX_RELEASE
            if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                return "Wolfmux \(version) or later"
            }
            #endif
            return "a newer Wolfmux"
        }

        var end: ServerEnd {
            switch self {
            case .needsWolfmux(let setup):
                return ServerEnd(
                    text: "Wolfmux Map needs \(Refusal.neededWolfmux). To \(setup.isUpdate ? "update" : "install") Wolfmux, "
                        + "run this command in Terminal. Then open Wolfmux Map again.",
                    command: setup.command)
            case .appTooOld:
                return ServerEnd(text: "The installed Wolfmux is too new for this app. Update Wolfmux Map, then open it again.")
            case .changed:
                return ServerEnd(text: "The files of this app are not the ones it was built with. Do not use it. Build or copy Wolfmux Map again.")
            }
        }

        var text: String { end.whole }
    }

    /// The number of what the app and an installed server say to each other. Raise it, here and
    /// APP_INTERFACE in server.py, when one of them can no longer work with the other's older side.
    static let interface = 1

    // Never searched for through PATH. -E and -s: ignore PYTHON* variables and the user's own
    // site-packages. -B: write no compiled files.
    private static let python = URL(fileURLWithPath: "/usr/bin/python3")
    private static let pythonOptions = ["-E", "-s", "-B"]
    private static let language = "en_US.UTF-8"

    #if !WOLFMUX_RELEASE
    /// Made-up agents: no data folder, no teamctl. For the off-screen checks only.
    static func madeUp(resources: URL) -> ServerCommand {
        let server = resources.appendingPathComponent("made_up_server.py").path
        return ServerCommand(
            python: python,
            arguments: pythonOptions + [server],
            environment: ["PATH": "/usr/bin:/bin", "LANG": language],
            needs: [server]
        )
    }
    #endif

    /// What this build shows the person's own agents with. The release build has no other way
    /// to start: `trial` is not compiled into it.
    static func realData(home: String = accountHome) -> ServerCommand {
        #if WOLFMUX_RELEASE
        return installed(home: home)
        #else
        return trial(app: Bundle.main.bundleURL, home: home)
        #endif
    }

    #if !WOLFMUX_RELEASE
    /// Real data, for the trial build: server.py, the page, teamctl and its library all come from
    /// inside the signed app, because the installed Wolfmux has no map yet. It goes away once
    /// Wolfmux installs one; then the app starts `installed()`.
    static func trial(app: URL, home: String = accountHome) -> ServerCommand {
        let root = app.path + "/Contents/Resources/wolfmux"
        let library = root + "/config/wolfmux"
        let server = library + "/map/server.py"
        let teamctl = root + "/bin/teamctl"
        return ServerCommand(
            python: python,
            arguments: pythonOptions + [server, "--inherited-socket", "--trial", "--", home + "/.wolfmux", teamctl],
            // Without WOLFMUX_HOME the bundled teamctl would load the installed library.
            environment: realEnvironment(home: home).merging(["WOLFMUX_HOME": library]) { _, new in new },
            needs: [server, teamctl],
            signedApp: app,
            teamctl: teamctl,
            dataFolder: home + "/.wolfmux",
            errorFolder: home + "/.wolfmux/map-trial",
            noAnswer: "The map did not start in time. Quit Wolfmux Map and open it again. If that does not help, build Wolfmux Map again."
        )
    }
    #endif

    /// Real data, through the server.py that Wolfmux installed. The app's own copy is never used
    /// for it, so a fix in Wolfmux reaches an app that was built earlier. The page comes from
    /// there too. The release build starts this and nothing else.
    static func installed(home: String = accountHome) -> ServerCommand {
        let server = home + "/.config/wolfmux/map/server.py"
        let teamctl = home + "/bin/teamctl"
        return ServerCommand(
            python: python,
            arguments: pythonOptions + [server, "--inherited-socket", "--app-interface", "\(interface)", "--", home + "/.wolfmux", teamctl],
            environment: realEnvironment(home: home),
            needs: [server, teamctl],
            teamctl: teamctl,
            dataFolder: home + "/.wolfmux"
        )
    }

    /// Nothing of the app's own environment goes on: no TEAM_ROLE, no BEADS_ACTOR, no
    /// WOLFMUX_IDENTITY. The PATH is the fixed one of lib/common.sh and send.py.
    private static func realEnvironment(home: String) -> [String: String] {
        ["HOME": home, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin", "LANG": language]
    }

    /// The home folder of the account, not the HOME variable, which the caller can set.
    static var accountHome: String {
        guard let entry = getpwuid(getuid()), let folder = entry.pointee.pw_dir else { return NSHomeDirectory() }
        return String(cString: folder)
    }

    var setup: WolfmuxSetup { .find(home: environment["HOME"] ?? ServerCommand.accountHome) }

    func check() throws {
        guard needs.allSatisfy(FileManager.default.isReadableFile(atPath:)) else {
            throw signedApp == nil ? Refusal.needsWolfmux(setup) : Refusal.changed
        }
        if let signedApp, !ServerCommand.isUnchanged(signedApp) { throw Refusal.changed }
    }

    /// Whether every file in the app is as it was when the app was signed. It shows that the
    /// bundle is intact, not who made it. It stops mistakes, not another program of the same account.
    static func isUnchanged(_ app: URL) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess
    }
}
