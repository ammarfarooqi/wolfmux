import Darwin
import Foundation

enum CaptureLibraryError: Error {
    case unsafeFolder, oversized
}

struct CaptureLibrary {
    let folder: URL
    private let files = FileManager.default

    static var local: Self {
        let support = URL.applicationSupportDirectory
        return Self(folder: support.appendingPathComponent("Wolfmux Capture", isDirectory: true))
    }

    func savePNG(_ data: Data) throws -> URL {
        guard data.count <= 10_000_000 else { throw CaptureLibraryError.oversized }
        try prepareFolder()
        let picture = folder.appendingPathComponent("\(UUID().uuidString).png")
        let descriptor = open(picture.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw posixError() }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            guard fchmod(descriptor, 0o600) == 0 else { throw posixError() }
            try handle.write(contentsOf: data)
            try handle.close()
            return picture
        } catch {
            try? discard(picture)
            throw error
        }
    }

    func purgeExpired(keeping days: Int, now: Date = .now) throws {
        guard try secureFolderExists() else { return }
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        for picture in try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            guard isCapture(picture) else { continue }
            var info = stat()
            guard lstat(picture.path, &info) == 0,
                  (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid() else { continue }
            let modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
            if modified <= cutoff {
                try discard(picture)
            }
        }
    }

    func discard(_ picture: URL) throws {
        guard isCapture(picture), try secureFolderExists() else { return }
        if unlink(picture.path) != 0 && errno != ENOENT { throw posixError() }
    }

    private func isCapture(_ file: URL) -> Bool {
        file.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path
            && file.pathExtension == "png"
            && UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil
    }

    private func prepareFolder() throws {
        if try secureFolderExists() { return }
        try files.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        if mkdir(folder.path, 0o700) != 0 && errno != EEXIST { throw posixError() }
        guard try secureFolderExists() else { throw CaptureLibraryError.unsafeFolder }
    }

    private func secureFolderExists() throws -> Bool {
        var info = stat()
        if lstat(folder.path, &info) != 0 {
            if errno == ENOENT { return false }
            throw posixError()
        }
        guard (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid(),
              (info.st_mode & 0o777) == 0o700 else {
            throw CaptureLibraryError.unsafeFolder
        }
        return true
    }

    private func posixError() -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
}
