import AVFoundation
import CoreGraphics
import Foundation

let screen = CGPreflightScreenCaptureAccess()
let microphone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
try "screen=\(screen)\nmicrophone=\(microphone)\n".write(
    toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8
)
