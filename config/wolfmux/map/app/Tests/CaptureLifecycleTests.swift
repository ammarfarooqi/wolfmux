import Foundation

@main
struct CaptureLifecycleTests {
    @MainActor
    static func main() throws {
        let scratch = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let library = CaptureLibrary(folder: scratch.appendingPathComponent("Lifecycle"))
        let capture = CaptureController(library: library) { Data() }

        let cancelled = try library.savePNG(Data([1]))
        capture.draft.picture = cancelled
        capture.cancelComposer()
        precondition(!FileManager.default.fileExists(atPath: cancelled.path))
        precondition(capture.draft.picture == nil)

        let quitting = try library.savePNG(Data([2]))
        capture.draft.picture = quitting
        capture.shutdown()
        precondition(!FileManager.default.fileExists(atPath: quitting.path))
        precondition(capture.draft.picture == nil)

        let dictation = CaptureDictation()
        dictation.start { _ in fatalError("Dictation is off in this release") }
        precondition(!dictation.requesting && !dictation.listening)
        print("Capture lifecycle tests passed")
    }
}
