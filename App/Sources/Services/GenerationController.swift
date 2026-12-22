import BackgroundTasks
import Observation
import ReaderAudio
import ReaderEPUB
import ReaderModels
import ReaderStore
import UIKit

/// Renders audiobooks part by part. Every finished part is saved, so pausing, suspension, or a crash loses at most
/// the part in progress.
@Observable
@MainActor
final class GenerationController {
    private static let taskIdentifier = "pink.reader.app.generate.audiobook"
    private static let key = "generation.active"

    /// Audiobooks to work on, in order. Survives relaunch.
    private(set) var queue: [EntityID] { didSet { defaults.set(queue, forKey: Self.key) } }
    /// 0...1 per audiobook, for those worked on since launch.
    private(set) var progress: [EntityID: Double] = [:]
    private(set) var errors: [EntityID: String] = [:]

    var onChange: (() -> Void)?

    private let library: LibraryRepository
    private let audio: AudioRepository
    private let files: AppFiles
    private let settings: ReaderSettings
    private let renderer: any PartRendering
    private let defaults: UserDefaults
    private var worker: Task<Void, Never>?
    private var workingOn: EntityID?
    private var finishBackgroundTask: ((Bool) -> Void)?
    private var reportBackgroundProgress: ((Double) -> Void)?
    private var graceTask: UIBackgroundTaskIdentifier = .invalid

    init(
        library: LibraryRepository, audio: AudioRepository, files: AppFiles, settings: ReaderSettings,
        renderer: any PartRendering, defaults: UserDefaults = .standard
    ) {
        self.library = library
        self.audio = audio
        self.files = files
        self.settings = settings
        self.renderer = renderer
        self.defaults = defaults
        queue = defaults.stringArray(forKey: Self.key) ?? []
    }

    var isWorking: Bool { workingOn != nil }
    func isActive(_ id: EntityID) -> Bool { queue.contains(id) }

    // MARK: Control

    /// Creates the audiobook with one track per chapter and starts rendering.
    func create(book: Book, voice: Voice, rate: Double) async throws {
        let epub = try EPUBBook(directory: files.bookDirectory(book.id), language: book.effectiveLanguage)
        let id = ULID.generate()
        var tracks: [AudioTrack] = []
        for (spine, item) in epub.package.spine.enumerated() where item.isLinear && item.length > 0 {
            // Spine files without their own heading are usually continuations or front matter.
            let title =
                item.title ?? epub.chapterTitle(spineIndex: spine) ?? localized("audio.section", tracks.count + 1)
            tracks.append(AudioTrack(audiobookId: id, index: tracks.count, title: title, spineIndex: spine))
        }
        let directory = files.audioDirectory(id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var coverFile: String?
        if let cover = files.cover(book) {
            try? FileManager.default.copyItem(at: cover, to: directory.appendingPathComponent("cover"))
            coverFile = "cover"
        }
        try await audio.add(
            Audiobook(
                id: id, bookId: book.id, kind: .generated, title: book.title, author: book.author,
                coverFile: coverFile, voiceId: voice.id, speechRate: rate), tracks: tracks)
        resume(id)
    }

    func resume(_ id: EntityID) {
        errors[id] = nil
        if !queue.contains(id) { queue.append(id) }
        run()
        submitBackgroundTask()
        onChange?()
    }

    func pause(_ id: EntityID) {
        guard queue.contains(id) else { return }
        queue.removeAll { $0 == id }
        if workingOn == id {
            worker?.cancel()
            worker = nil
            workingOn = nil
            run()
        }
        onChange?()
    }

    /// Continues interrupted work; called at launch and whenever the app becomes active.
    func resumeAll() { run() }

    /// Throws away one chapter's audio and renders it again, e.g. after a pronunciation change.
    func regenerate(_ track: AudioTrack) async throws {
        let parts = try await audio.parts(trackId: track.id)
        try await audio.resetTrack(id: track.id)
        remove(parts, of: track)
        resume(track.audiobookId)
    }

    // MARK: Work

    private func run() {
        guard worker == nil, !queue.isEmpty else {
            if queue.isEmpty { endBackgroundTask(success: true) }
            return
        }
        if graceTask == .invalid {
            graceTask = UIApplication.shared.beginBackgroundTask { [weak self] in
                MainActor.assumeIsolated { self?.graceExpired() }
            }
        }
        worker = Task {
            while let id = queue.first, !Task.isCancelled {
                workingOn = id
                do {
                    try await generate(id)
                    guard !Task.isCancelled else { return }
                    queue.removeAll { $0 == id }
                } catch {
                    guard !Task.isCancelled else { return }
                    // Speech stalls when iOS suspends the app. Keep the job; it continues on return.
                    if UIApplication.shared.applicationState == .background {
                        worker = nil
                        workingOn = nil
                        endBackgroundTask(success: false)
                        return
                    }
                    errors[id] = Self.describe(error)
                    queue.removeAll { $0 == id }
                }
                workingOn = nil
                onChange?()
            }
            guard !Task.isCancelled else { return }
            worker = nil
            endBackgroundTask(success: true)
        }
    }

    private func generate(_ id: EntityID) async throws {
        guard let audiobook = try await audio.audiobook(id: id) else { return }
        guard let bookId = audiobook.bookId, let book = try await library.book(id: bookId) else {
            throw GenerationError.bookMissing
        }
        let epub = try EPUBBook(directory: files.bookDirectory(bookId), language: book.effectiveLanguage)
        let planner = SpeechPlanner(
            bookLanguage: book.effectiveLanguage, rules: try await library.pronunciationRules(bookId: bookId))
        let directory = files.audioDirectory(id)
        removeLeftovers(in: directory)

        let tracks = try await audio.tracks(audiobookId: id)
        // Weigh by text length: chapters differ far too much for a per-chapter progress bar.
        func weight(_ track: AudioTrack) -> Double {
            track.spineIndex.map { epub.package.spine.indices.contains($0) ? Double(epub.package.spine[$0].length) : 0 }
                ?? 0
        }
        let total = max(1, tracks.reduce(0) { $0 + weight($1) })
        var done = tracks.filter(\.isReady).reduce(0) { $0 + weight($1) }
        report(done / total, id)

        for track in tracks where !track.isReady {
            try Task.checkCancellation()
            guard let spine = track.spineIndex else { continue }
            let plan = try await Task.detached(priority: .utility) {
                planner.parts(for: try epub.chapter(spine).text)
            }.value
            if plan.isEmpty {
                try await audio.removeTrack(id: track.id)
                onChange?()
                continue
            }
            var existing = try await audio.parts(trackId: track.id)
            if !Self.matches(existing, plan: plan, count: track.partCount) {
                // Pronunciation or language changed since the last run and moved the part boundaries.
                try await audio.resetTrack(id: track.id)
                remove(existing, of: track)
                existing = []
            }
            try await audio.setPartCount(trackId: track.id, count: plan.count)
            let finished = Set(existing.map(\.index))
            for part in plan where !finished.contains(part.index) {
                try Task.checkCancellation()
                let name = "\(track.id)-\(part.index).m4a"
                let rendered = try await renderer.render(
                    part, voiceId: audiobook.voiceId, rate: audiobook.speechRate,
                    to: directory.appendingPathComponent(name))
                try Task.checkCancellation()
                try await audio.complete(
                    AudioPart(
                        trackId: track.id, index: part.index, fileName: name, duration: rendered.duration,
                        marks: rendered.marks))
                report((done + weight(track) * Double(part.index + 1) / Double(plan.count)) / total, id)
            }
            done += weight(track)
            onChange?()
        }
    }

    /// Whether finished parts still belong to this plan.
    static func matches(_ parts: [AudioPart], plan: [SpeechPart], count: Int) -> Bool {
        if parts.isEmpty { return true }
        guard count == plan.count else { return false }
        return parts.allSatisfy { part in
            guard plan.indices.contains(part.index), let first = plan[part.index].segments.first,
                let last = plan[part.index].segments.last, let from = part.marks.first, let to = part.marks.last
            else { return false }
            return from.blockIndex == first.blockIndex && first.range.start <= from.range.start
                && from.range.start < max(first.range.end, first.range.start + 1)
                && to.blockIndex == last.blockIndex && to.range.end <= last.range.end
                && to.range.start >= last.range.start
        }
    }

    private func report(_ value: Double, _ id: EntityID) {
        progress[id] = min(1, value)
        reportBackgroundProgress?(value)
    }

    private func remove(_ parts: [AudioPart], of track: AudioTrack) {
        for part in parts {
            try? FileManager.default.removeItem(
                at: files.audioDirectory(track.audiobookId).appendingPathComponent(part.fileName))
        }
    }

    private func removeLeftovers(in directory: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasSuffix(".partial.m4a") {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    private static func describe(_ error: any Error) -> String {
        switch error {
        case SpeechError.noVoice(let language): localized("audio.error.noVoice", languageName(language))
        case GenerationError.bookMissing: localized("audio.error.bookMissing")
        case SpeechError.timedOut, SpeechError.synthesisFailed: localized("audio.error.synthesis")
        case SpeechError.writeFailed: localized("audio.error.write")
        default: error.localizedDescription
        }
    }

    private enum GenerationError: Error { case bookMissing }

    // MARK: Background

    /// Must run before launch finishes. On iOS 26+ the system then shows a progress activity while we work in the
    /// background; before that, work continues for a few seconds and resumes when the app is opened.
    func registerBackgroundTask() {
        guard #available(iOS 26.0, *) else { return }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.taskIdentifier, using: .main) { [weak self] task in
            guard let task = task as? BGContinuedProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            nonisolated(unsafe) let unsafeTask = task  // delivered on, and only used from, the main queue
            MainActor.assumeIsolated { self?.adopt(unsafeTask) ?? unsafeTask.setTaskCompleted(success: false) }
        }
    }

    @available(iOS 26.0, *)
    private func adopt(_ task: BGContinuedProcessingTask) {
        task.progress.totalUnitCount = 1000
        reportBackgroundProgress = { task.progress.completedUnitCount = Int64($0 * 1000) }
        finishBackgroundTask = { task.setTaskCompleted(success: $0) }
        task.expirationHandler = { [weak self] in Task { @MainActor in self?.stopForBackground() } }
        if queue.isEmpty { endBackgroundTask(success: true) } else { run() }
    }

    private func submitBackgroundTask() {
        guard #available(iOS 26.0, *), finishBackgroundTask == nil else { return }
        let request = BGContinuedProcessingTaskRequest(
            identifier: Self.taskIdentifier, title: localized("audio.generating"), subtitle: "reader.pink")
        request.strategy = .fail
        // Refusal is fine: generation still runs in the foreground.
        try? BGTaskScheduler.shared.submit(request)
    }

    private func graceExpired() {
        if finishBackgroundTask == nil { stopForBackground() } else { endGrace() }
    }

    private func stopForBackground() {
        worker?.cancel()
        worker = nil
        workingOn = nil
        endBackgroundTask(success: false)
    }

    private func endBackgroundTask(success: Bool) {
        finishBackgroundTask?(success)
        finishBackgroundTask = nil
        reportBackgroundProgress = nil
        endGrace()
    }

    private func endGrace() {
        guard graceTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(graceTask)
        graceTask = .invalid
    }
}
