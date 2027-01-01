import AVFoundation
import Speech
import SwiftUI

@MainActor
final class CaptureDictation: ObservableObject {
    // Dictation requires the Audio Input entitlement, which the 1.34.0 app does not ship.
    static let enabledForRelease = false

    @Published private(set) var listening = false
    @Published private(set) var requesting = false
    @Published private(set) var words = ""
    @Published private(set) var notice = ""
    private var generation = UUID()
    private var microphone: AVAudioEngine?
    private var recognition: SFSpeechRecognitionTask?
    private var timeout: Task<Void, Never>?
    private var insert: ((String) -> Void)?

    var supported: Bool {
        SFSpeechRecognizer()?.supportsOnDeviceRecognition == true
    }

    func start(insert: @escaping (String) -> Void) {
        guard Self.enabledForRelease, !requesting, !listening else { return }
        guard let recognizer = SFSpeechRecognizer(),
              recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
            notice = "On-device dictation is unavailable."
            return
        }

        let id = UUID()
        generation = id
        self.insert = insert
        requesting = true
        notice = ""
        Task {
            let speechAllowed = await Self.allowSpeech()
            guard generation == id else { return }
            guard speechAllowed else {
                cancel()
                notice = "Allow Speech Recognition in System Settings to dictate."
                return
            }
            let micAllowed = await Self.allowMicrophone()
            guard generation == id else { return }
            guard micAllowed else {
                cancel()
                notice = "Allow Microphone access in System Settings to dictate."
                return
            }
            guard recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
                cancel()
                notice = "On-device dictation is unavailable."
                return
            }
            begin(recognizer, id: id)
        }
    }

    private func begin(_ recognizer: SFSpeechRecognizer, id: UUID) {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            cancel()
            notice = "No microphone input is available."
            return
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
        microphone = engine
        recognition = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let update = result?.bestTranscription.formattedString
            let finished = result?.isFinal == true
            Task { @MainActor in
                guard let self, self.generation == id else { return }
                if let update { self.words = update }
                if finished { self.stop() }
                if error != nil {
                    self.stop()
                    self.notice = "Dictation stopped early. Check the words in your note."
                }
            }
        }
        do {
            try engine.start()
            requesting = false
            listening = true
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled, let self, self.generation == id else { return }
                self.stop()
            }
        } catch {
            cancel()
            notice = "The microphone could not start. You can still type."
        }
    }

    func stop() {
        let transcript = words.trimmingCharacters(in: .whitespacesAndNewlines)
        let callback = insert
        cancel()
        if !transcript.isEmpty { callback?(transcript) }
    }

    func cancel() {
        generation = UUID()
        timeout?.cancel()
        timeout = nil
        microphone?.stop()
        microphone?.inputNode.removeTap(onBus: 0)
        microphone = nil
        recognition?.cancel()
        recognition = nil
        insert = nil
        words = ""
        notice = ""
        requesting = false
        listening = false
    }

    private static func allowSpeech() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return true
        case .notDetermined:
            return await withCheckedContinuation { done in
                SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0 == .authorized) }
            }
        default: return false
        }
    }

    private static func allowMicrophone() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }
}
