import Darwin
import Foundation

@main
struct CaptureLibraryTests {
    static func main() throws {
        let scratch = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let folder = scratch.appendingPathComponent("Capture")
        let library = CaptureLibrary(folder: folder)
        let picture = try library.savePNG(Data([1, 2, 3]))
        let fresh = try library.savePNG(Data([4, 5, 6]))
        let old = Date(timeIntervalSince1970: 10)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: picture.path)
        expect(try Data(contentsOf: picture) == Data([1, 2, 3]), "Verify saved bytes")
        expect(permissionBits(folder) == 0o700, "Keep capture folder private")
        expect(permissionBits(picture) == 0o600, "Keep capture file private")

        let linkedFolder = scratch.appendingPathComponent("Link")
        try FileManager.default.createSymbolicLink(at: linkedFolder, withDestinationURL: folder)
        do {
            _ = try CaptureLibrary(folder: linkedFolder).savePNG(Data([1]))
            fatalError("Reject a symlink at the capture folder")
        } catch {
            expect(error as? CaptureLibraryError == .unsafeFolder, "Report an unsafe folder")
        }

        let unrelated = folder.appendingPathComponent("other.png")
        try Data([1]).write(to: unrelated)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: unrelated.path)
        let linkedFile = folder.appendingPathComponent("\(UUID().uuidString).png")
        try FileManager.default.createSymbolicLink(at: linkedFile, withDestinationURL: unrelated)

        try library.purgeExpired(keeping: 7, now: Date())
        expect(!FileManager.default.fileExists(atPath: picture.path), "Delete expired captures")
        expect(FileManager.default.fileExists(atPath: fresh.path), "Keep recent captures")
        expect(FileManager.default.fileExists(atPath: unrelated.path), "Keep unrelated files")
        expect(FileManager.default.fileExists(atPath: linkedFile.path), "Skip symlinks")

        try library.discard(fresh)
        expect(!FileManager.default.fileExists(atPath: fresh.path), "Discard a capture on request")
        try library.discard(fresh)
        print("Capture library tests passed")
    }

    private static func expect(_ condition: Bool, _ message: String) {
        guard condition else { fatalError(message) }
    }

    private static func permissionBits(_ file: URL) -> mode_t {
        var info = stat()
        expect(lstat(file.path, &info) == 0, "Read file mode")
        return info.st_mode & 0o777
    }
}
