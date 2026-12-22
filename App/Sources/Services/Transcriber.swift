import Foundation
import Speech

/// Turns audio files into text with the recognizer built into iOS, strictly on the device.
@MainActor
enum Transcriber {
    /// Asks for permission the first time. Nil if it was denied or the language is not installed on the device.
    static func make(language: String) async -> (@MainActor (URL) async -> String?)? {
        let status = await withCheckedContinuation { continuation in
            // Called on a background queue, so it must not inherit the main actor.
            let done: @Sendable (SFSpeechRecognizerAuthorizationStatus) -> Void = { continuation.resume(returning: $0) }
            SFSpeechRecognizer.requestAuthorization(done)
        }
        let locale = Locale(identifier: language.hasPrefix("de") ? "de-DE" : "en-US")
        guard status == .authorized, let recognizer = SFSpeechRecognizer(locale: locale),
            recognizer.supportsOnDeviceRecognition
        else { return nil }
        return { await transcribe($0, with: recognizer) }
    }

    private static func transcribe(_ url: URL, with recognizer: SFSpeechRecognizer) async -> String? {
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true  // Nothing may leave the device.
        request.shouldReportPartialResults = true
        let run = Run()
        let handler: @Sendable (SFSpeechRecognitionResult?, (any Error)?) -> Void = { result, error in
            let text = result?.bestTranscription.formattedString
            let endsUtterance = result?.speechRecognitionMetadata != nil
            let isFinal = result?.isFinal ?? false
            let failed = error != nil
            Task { @MainActor in
                run.receive(text, endsUtterance: endsUtterance, isFinal: isFinal, failed: failed)
            }
        }
        let task = recognizer.recognitionTask(with: request, resultHandler: handler)
        let timeout = Task {
            try await Task.sleep(for: .seconds(45))
            run.finish(nil)
        }
        defer {
            timeout.cancel()
            task.cancel()
        }
        return await withTaskCancellationHandler {
            await run.text()
        } onCancel: {
            Task { @MainActor in run.finish(nil) }
        }
    }

    /// Collects the results of one file. After a pause the recognizer may start over with an empty text, so
    /// finished utterances are kept.
    @MainActor
    final class Run {
        private var finished: [String] = []
        private var result: String??
        private var waiter: CheckedContinuation<String?, Never>?

        func receive(_ text: String?, endsUtterance: Bool, isFinal: Bool, failed: Bool) {
            if let text, !text.isEmpty, endsUtterance || isFinal {
                // The recognizer either goes on with the whole text or with a new one.
                if let last = finished.last, text.hasPrefix(last) { finished.removeLast() }
                finished.append(text)
            }
            if isFinal || failed { finish(finished.isEmpty ? nil : finished.joined(separator: " ")) }
        }
        func finish(_ text: String?) {
            guard result == nil else { return }
            result = .some(text)
            waiter?.resume(returning: text)
            waiter = nil
        }
        func text() async -> String? {
            if let result { return result }
            return await withCheckedContinuation { waiter = $0 }
        }
    }
}
