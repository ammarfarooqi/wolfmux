import AppKit
import SwiftUI

@main
struct CapturePreview {
    @MainActor
    static func main() throws {
        let lead = CaptureRecipient(root: "/example", project: "Wolfmux", team: "cto")
        let draft = CaptureDraft(
            recipient: lead, line: "Review the capture button",
            note: "I used the floating button to write this note."
        )
        guard let review = draft.review() else { fatalError("Build preview note") }
        let view = VStack(alignment: .trailing, spacing: 20) {
            VStack(spacing: 0) {
                CaptureReviewFields(review: review, picture: nil)
                Spacer(minLength: 0)
                Divider()
                CaptureReviewActions(edit: {})
            }
            .frame(width: 480, height: 250)
            .background(.background, in: RoundedRectangle(cornerRadius: 12))
            CaptureFloatButton(open: {})
        }
        .padding(16)
        .background(Color(red: 0.05, green: 0.12, blue: 0.18))
        .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { fatalError("Render capture review") }
        try data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
    }
}
