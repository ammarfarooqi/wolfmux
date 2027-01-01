import AppKit
import CryptoKit

/// In place of the administrator window. It never asks and is never root: it runs the same command in a
/// throwaway folder, without the lines that give the file to root.
private struct FakeWindow: AdministratorWindow {
    let place: String
    let step: String
    let count: Counter

    @MainActor func run(_ command: String, prompt: String) throws -> Bool {
        print("window \(prompt)")
        print("root \(command)")
        var problem: NSDictionary?
        let script = NSAppleScript(source: MacAdministratorWindow.script(command, prompt: prompt))
        guard script?.compileAndReturnError(&problem) == true else { fail("not a script: \(problem ?? [:])") }
        count.value += 1
        if step == "cancel" { return false }
        if step == "broken" { throw TouchProblem("macOS did not run the command.") }
        if step == "nothing" || step == "stays" { return true }  // It says yes and did nothing.
        let mine = command.components(separatedBy: " && ").filter { !$0.hasPrefix("/usr/sbin/chown root:wheel ") }
            .joined(separator: " && ").replacingOccurrences(of: TouchRootCommand.folder, with: place)
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", mine]
        shell.environment = [:]
        try shell.run()
        shell.waitUntilExit()
        guard shell.terminationStatus == 0 else { throw TouchProblem("the command failed") }
        return true
    }
}

private final class Counter: @unchecked Sendable { var value = 0 }

private func isRefused(_ key: Data) -> Bool { (try? TouchRootCommand.store(key, for: 501)) == nil }

/// The bounds of the root command, and that this signed app may run a script at all (as this user, no window).
private func checkRootCommand(_ key: Data) {
    guard isRefused(Data()), isRefused(key.dropLast()), isRefused(key + Data([0])), !isRefused(key) else { fail("a key of another length") }
    for odd in ["", "a b", "a'b", "a\"b", "a\\b", "a;b", "a$b", "a\nb", "a-b", "é", "`"] where TouchRootCommand.isKeyText(odd) {
        fail("odd characters: \(odd.debugDescription)")
    }
    var problem: NSDictionary?
    let user = NSAppleScript(source: "do shell script \"/usr/bin/id -u\"")?.executeAndReturnError(&problem).stringValue
    guard user == "\(getuid())" else { fail("no script runs: \(problem ?? [:])") }
}

/// Shell settings in the environment of the app run nothing in the shell of the window.
private func checkShellSettings(_ place: String) {
    let mark = "\(place)/ran"
    setenv("SHELLOPTS", "xtrace", 1)
    setenv("PS4", "$(/usr/bin/touch '\(mark)')", 1)
    MacAdministratorWindow.forgetShellSettings()
    var problem: NSDictionary?
    NSAppleScript(source: "do shell script \"/usr/bin/true\"")?.executeAndReturnError(&problem)
    guard problem == nil, !FileManager.default.fileExists(atPath: mark) else { fail("the environment ran a command") }
}

/// macOS answers a cancelled window with -128. Every other number is a failure and not a cancel.
private func checkWindowAnswers() throws {
    var cancelled: NSDictionary?, failed: NSDictionary?
    NSAppleScript(source: "error number -128")?.executeAndReturnError(&cancelled)
    NSAppleScript(source: "do shell script \"exit 3\"")?.executeAndReturnError(&failed)
    guard cancelled != nil, failed != nil, try MacAdministratorWindow.didRun(nil),
          try !MacAdministratorWindow.didRun(cancelled) else { fail("a cancel is not understood") }
    if (try? MacAdministratorWindow.didRun(failed)) != nil { fail("a failed command is no failure") }
}

func checkTouchSetup(home: String, keyFile: String, place: String, step: String) -> Never {
    guard home != ServerCommand.accountHome, !place.hasPrefix("/Library") else { fail("give a throwaway home and place") }
    guard let commands = TouchCommands(server: .installed(home: home)) else { fail("no teamctl") }
    Task { @MainActor in
        do {
            let key = try P256.Signing.PrivateKey(pemRepresentation: String(contentsOfFile: keyFile, encoding: .utf8))
            let foreign = P256.Signing.PrivateKey(), count = Counter()
            checkRootCommand(key.publicKey.derRepresentation)
            checkShellSettings(NSTemporaryDirectory())
            try checkWindowAnswers()
            var parts = TouchSetupParts(commands: commands)
            parts.window = FakeWindow(place: place, step: step, count: count)
            parts.make = { TouchKey.Made(name: TouchKey.name(of: key.publicKey), publicKey: key.publicKey.derRepresentation) }
            parts.discard = { print("discard \($0)") }
            parts.holds = { _ in step != "notheld" }
            parts.ask = { title, text, _ in
                print("ask \(title) \(text.debugDescription)")
                return step != "no" && step != "keep"
            }
            parts.sign = { try (step == "badtouch" ? foreign : key).signature(for: $0.message).derRepresentation }
            if step == "notouch" { parts.sign = { _ in throw TouchProblem("No touch.") } }
            if step == "wrongtest" {
                let ask = parts.askTest
                parts.askTest = {
                    let test = try ask()
                    return TouchTest(data: test.data, number: test.number, ends: test.ends, key: "FOREIGN")
                }
                parts.sign = { _ in fail("a touch was asked for a foreign test") }
            }
            if step == "unreadable" {
                let read = parts.stored
                parts.stored = { if count.value > 0 { throw TouchProblem("No answer.") }; return try read() }
            }
            if step == "otherkey" {
                let stored = StoredTouchKey(key: foreign.publicKey.derRepresentation.base64EncodedString(),
                                            name: TouchKey.name(of: foreign.publicKey), since: 1)
                parts.stored = { stored }
                parts.askTest = { fail("a touch was asked for a foreign key") }
            }
            let setup = TouchSetup(parts: parts)
            await setup.refresh()
            print("before \(setup.stored?.name ?? "none")")
            print("reading \(setup.reading.debugDescription)")
            switch step {
            case "remove", "stays", "keep": await setup.remove()
            case "twice":
                async let first: Void = setup.setUp()
                async let second: Void = setup.setUp()
                _ = await (first, second)
            default: await setup.setUp()
            }
            print("windows \(count.value)")
            print("after \(setup.stored?.name ?? "none") since \(setup.stored?.since ?? 0)")
            print("says \(setup.status.debugDescription)")
            // Leaving the section and coming back hides nothing that was said.
            let said = setup.status
            await setup.refresh()
            guard setup.status == said else { fail("a look at the key took the message away") }
            exit(0)
        } catch { fail("\(error)") }
    }
    NSApplication.shared.run()
    exit(1)
}
