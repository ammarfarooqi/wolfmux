import SwiftUI

struct CaptureFloatButton: View {
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            Label("Capture", systemImage: "plus.viewfinder")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(red: 0.65, green: 0.94, blue: 0.82))
                .frame(width: 106, height: 36)
                .background(Color(red: 0.05, green: 0.15, blue: 0.23), in: Capsule())
                .overlay { Capsule().strokeBorder(.white.opacity(0.28)) }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the capture window")
    }
}

struct CaptureSettingsView: View {
    @ObservedObject var model: CaptureController

    var body: some View {
        Form {
            Section {
                Toggle("Show the floating Capture button", isOn: $model.enabled)
                    .disabled(model.isSending)
                Stepper("Keep pictures for \(model.retention) \(model.retention == 1 ? "day" : "days")",
                        value: $model.retention, in: 1...90)
                Text("Wolfmux removes expired pictures while it runs and when it opens.")
                    .foregroundStyle(.secondary)
                if model.libraryProblem {
                    Label("Wolfmux could not clean the local picture folder.", systemImage: "exclamationmark.circle")
                }
            }

            Section("Shortcut") {
                Picker("Modifiers", selection: $model.modifiers) {
                    ForEach(CaptureShortcut.Modifiers.allCases, id: \.self) { option in
                        Text(verbatim: option.label).tag(option)
                    }
                }
                Picker("Key", selection: $model.key) {
                    ForEach(CaptureShortcut.keys, id: \.code) { key in
                        Text(verbatim: key.label).tag(key.code)
                    }
                }
                if model.shortcutUnavailable {
                    Label("This shortcut is unavailable. Pick another.", systemImage: "exclamationmark.circle")
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct CaptureComposerView: View {
    @ObservedObject var model: CaptureController

    var body: some View {
        if let review = model.review {
            ScrollView {
                CaptureReviewFields(review: review, picture: model.picture)
            }
            Divider()
            CaptureReviewActions(edit: model.editReview, send: model.sendReview,
                                 sendingAvailable: model.sendingAvailable, canSend: model.canSend,
                                 isSending: model.isSending, notice: model.notice)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Picker("To", selection: Binding(
                        get: { model.draft.recipient?.id }, set: model.selectRecipient
                    )) {
                        Text("Choose a team lead").tag(nil as [String]?)
                        ForEach(model.roster) { person in
                            Text(verbatim: person.label).tag(Optional(person.id))
                        }
                    }
                    .disabled(model.roster.isEmpty)

                    if !model.rosterStatus.isEmpty {
                        Text(verbatim: model.rosterStatus).foregroundStyle(.secondary)
                    }

                    if model.draft.recipient != nil {
                        Button("Use this lead by default", action: model.saveDefaultRecipient)
                    }

                    TextField("Add a line", text: $model.draft.line, prompt: Text("Add a line"))
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Note")
                        TextEditor(text: $model.draft.note)
                            .accessibilityLabel("Note")
                            .frame(minHeight: 94, idealHeight: 108)
                            .font(.body)
                            .scrollContentBackground(.hidden)
                            .padding(4)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                    }

                    if model.dictationAvailable {
                        CaptureDictationControl(dictation: model.dictation) { words in
                            if !model.draft.note.isEmpty { model.draft.note += " " }
                            model.draft.note += words
                        }
                    }

                    Button("Choose an Area…", systemImage: "plus.viewfinder", action: model.choosePicture)
                        .disabled(!model.picturesAvailable)
                    if model.picturesAvailable {
                        Text("Choose a display in the Mac picker, then drag over the area to save.")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Pictures are off pending a permission check.")
                            .foregroundStyle(.secondary)
                    }

                    if let picture = model.picture {
                        CapturePreviewPicture(picture: picture)
                        Button("Remove Picture", action: model.removePicture)
                    }

                    if !model.notice.isEmpty {
                        Text(verbatim: model.notice).foregroundStyle(.secondary)
                    }
                }
                .padding(20)
            }
            Divider()
            HStack {
                Button("Cancel", action: model.cancelComposer)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Review", action: model.reviewDraft)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.draft.review() == nil)
            }
            .padding(14)
        }
    }
}

private struct CaptureDictationControl: View {
    @ObservedObject var dictation: CaptureDictation
    let insert: (String) -> Void

    var body: some View {
        if dictation.supported {
            Button(dictation.listening ? "Stop Dictation" : "Dictate Note", systemImage: "mic") {
                if dictation.listening { dictation.stop() } else { dictation.start(insert: insert) }
            }
            .disabled(dictation.requesting)
            if dictation.listening {
                Text("Listening on this Mac…")
                Text(verbatim: dictation.words)
            }
            if !dictation.notice.isEmpty {
                Text(verbatim: dictation.notice).foregroundStyle(.secondary)
            }
        } else {
            Text("On-device dictation is unavailable.")
                .foregroundStyle(.secondary)
        }
    }
}

struct CaptureReviewFields: View {
    let review: CaptureSubmission
    let picture: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Review Capture").font(.title2.weight(.semibold))
            LabeledContent("To") { Text(verbatim: review.recipient.label) }
            Divider()
            if !review.line.isEmpty {
                Text(verbatim: review.line).font(.headline).textSelection(.enabled)
            }
            if !review.note.isEmpty {
                Text(verbatim: review.note).textSelection(.enabled)
            }
            if let picture {
                CapturePreviewPicture(picture: picture)
                Text("The agent that opens this picture sends it to its model provider.")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
    }
}

struct CaptureReviewActions: View {
    let edit: () -> Void
    var send: () -> Void = {}
    var sendingAvailable = false
    var canSend = false
    var isSending = false
    var notice = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !notice.isEmpty {
                Text(verbatim: notice).foregroundStyle(.secondary)
            }
            HStack {
                Button("Back", action: edit).keyboardShortcut(.cancelAction).disabled(isSending)
                Spacer()
                if sendingAvailable {
                    Button("Send…", action: send).disabled(!canSend)
                } else {
                    Text("Sending is off").foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
    }
}

private struct CapturePreviewPicture: View {
    let picture: NSImage

    var body: some View {
        Image(nsImage: picture)
            .resizable()
            .scaledToFit()
            .accessibilityLabel("Selected area")
    }
}
