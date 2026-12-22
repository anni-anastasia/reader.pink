import AVFoundation
import MediaPlayer
import Observation
import ReaderAudio
import ReaderModels
import ReaderStore
import UIKit

/// Plays imported and generated audiobooks, including lock screen controls and read-along marks.
@Observable
@MainActor
final class PlayerController {
    struct Spoken: Equatable {
        var bookId: EntityID
        var spineIndex: Int
        var mark: SpokenMark
    }
    enum SleepTimer: Equatable { case off, endOfChapter, at(Date) }

    private(set) var audiobook: Audiobook?
    private(set) var tracks: [AudioTrack] = []
    private(set) var index = 0
    /// Seconds into the current track.
    private(set) var time: Double = 0
    private(set) var isPlaying = false
    /// The next chapter is still being generated; playback continues by itself once it is ready.
    private(set) var isWaiting = false
    private(set) var failed = false
    private(set) var spoken: Spoken?
    var sleepTimer: SleepTimer = .off
    var rate: Double {
        didSet {
            defaults.set(rate, forKey: "player.rate")
            player.defaultRate = Float(rate)
            if isPlaying { player.rate = Float(rate) }
            updateNowPlaying()
        }
    }

    var track: AudioTrack? { tracks.indices.contains(index) ? tracks[index] : nil }

    private let audio: AudioRepository
    private let files: AppFiles
    private let defaults: UserDefaults
    private let player = AVPlayer()
    private var marks: [SpokenMark] = []
    private var loadedFile: String?
    private var loadGeneration = 0
    private var isSeeking = false
    private var lastSave = Date.distantPast
    private var artwork: MPMediaItemArtwork?
    private var isConfigured = false

    init(audio: AudioRepository, files: AppFiles, defaults: UserDefaults = .standard) {
        self.audio = audio
        self.files = files
        self.defaults = defaults
        rate = defaults.object(forKey: "player.rate") as? Double ?? 1
        player.defaultRate = Float(rate)
    }

    // MARK: Opening

    /// Opens an audiobook at its saved position, or at a text position for generated ones.
    @discardableResult
    func open(_ item: Audiobook, at locator: Locator? = nil) async -> Bool {
        configureOnce()
        if audiobook?.id != item.id { close() }
        // The list may hold an outdated position.
        let current = (try? await audio.audiobook(id: item.id)) ?? item
        audiobook = current
        tracks = (try? await audio.tracks(audiobookId: item.id)) ?? []
        artwork = files.cover(current).flatMap { UIImage(contentsOfFile: $0.path) }.map(Self.artwork)
        guard !tracks.isEmpty else { return false }
        if let locator {
            let target = tracks.lastIndex { ($0.spineIndex ?? .max) <= locator.spineIndex } ?? 0
            let exact = tracks[target].spineIndex == locator.spineIndex
            guard await load(target, at: 0) else { return false }
            if exact { await seek(to: time(of: locator)) }
            return true
        }
        return await load(min(current.trackIndex, tracks.count - 1), at: current.position)
    }

    func close() {
        savePosition()
        player.replaceCurrentItem(with: nil)
        (audiobook, tracks, index, time) = (nil, [], 0, 0)
        (isPlaying, isWaiting, failed, spoken, loadedFile, marks) = (false, false, false, nil, nil, [])
        sleepTimer = .off
        loadGeneration += 1
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func time(of locator: Locator) -> Double {
        marks.last { ($0.blockIndex, $0.range.start) <= (locator.blockIndex, locator.offset) }?.time ?? 0
    }

    private func load(_ newIndex: Int, at position: Double) async -> Bool {
        guard let book = audiobook, tracks.indices.contains(newIndex) else { return false }
        loadGeneration += 1
        let generation = loadGeneration
        let target = tracks[newIndex]
        index = newIndex
        time = min(position, target.duration)
        spoken = nil
        failed = false
        isWaiting = !target.isReady
        guard target.isReady else {
            player.replaceCurrentItem(with: nil)
            loadedFile = nil
            updateNowPlaying()
            return false
        }

        let directory = files.audioDirectory(book.id)
        do {
            if let name = target.fileName {
                marks = []
                if loadedFile != name {
                    let item = AVPlayerItem(url: directory.appendingPathComponent(name))
                    item.audioTimePitchAlgorithm = .timeDomain
                    player.replaceCurrentItem(with: item)
                    loadedFile = name
                }
            } else {
                let parts = try await audio.parts(trackId: target.id)
                let asset = try await AudioComposer.asset(
                    parts: parts.map { directory.appendingPathComponent($0.fileName) })
                guard generation == loadGeneration else { return false }
                var offset = 0.0
                marks = parts.flatMap { part -> [SpokenMark] in
                    defer { offset += part.duration }
                    return part.marks.map {
                        SpokenMark(time: $0.time + offset, blockIndex: $0.blockIndex, range: $0.range)
                    }
                }
                let item = AVPlayerItem(asset: asset)
                item.audioTimePitchAlgorithm = .timeDomain
                player.replaceCurrentItem(with: item)
                loadedFile = nil
            }
        } catch {
            failed = true
            isPlaying = false
            return false
        }
        await seek(to: time)
        savePosition()
        return generation == loadGeneration
    }

    /// Picks up chapters finished by the generator.
    func refreshTracks() async {
        guard let book = audiobook, let fresh = try? await audio.tracks(audiobookId: book.id) else { return }
        guard audiobook?.id == book.id else { return }
        let currentId = track?.id
        tracks = fresh
        if let currentId, let moved = fresh.firstIndex(where: { $0.id == currentId }) { index = moved }
        index = min(index, max(0, fresh.count - 1))
        if isWaiting, track?.isReady == true, await load(index, at: 0) { play() }
    }

    // MARK: Transport

    func play() {
        guard player.currentItem != nil else { return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            failed = true
            return
        }
        player.play()
        isPlaying = true
        updateNowPlaying()
    }

    func pause() {
        guard isPlaying else { return }
        player.pause()
        isPlaying = false
        savePosition()
        updateNowPlaying()
    }

    func toggle() { isPlaying ? pause() : play() }

    func select(_ newIndex: Int, autoplay: Bool = true) async {
        player.pause()
        isPlaying = false
        if await load(newIndex, at: 0), autoplay { play() }
    }

    func nextTrack() async { if index + 1 < tracks.count { await select(index + 1, autoplay: isPlaying) } }
    func previousTrack() async {
        if time > 4 || index == 0 { await seek(to: 0) } else { await select(index - 1, autoplay: isPlaying) }
    }

    func skip(_ seconds: Double) async { await seek(to: time + seconds) }

    func seek(to seconds: Double) async {
        guard let track, player.currentItem != nil else { return }
        let clamped = min(max(0, seconds), max(0, track.duration - 0.2))
        time = clamped
        isSeeking = true
        await player.seek(
            to: CMTime(seconds: track.start + clamped, preferredTimescale: 1000), toleranceBefore: .zero,
            toleranceAfter: .zero)
        isSeeking = false
        updateSpoken()
        updateNowPlaying()
    }

    private func finishedTrack(_ finished: Int) async {
        // The clock and the end-of-file notification can both report the same ending.
        guard finished == index else { return }
        if sleepTimer == .endOfChapter {
            sleepTimer = .off
            pause()
            if index + 1 < tracks.count { _ = await load(index + 1, at: 0) }
            return
        }
        guard index + 1 < tracks.count else {
            pause()
            await seek(to: 0)
            return
        }
        // Chapters of one file continue without a seek, which would be audible.
        let next = tracks[index + 1]
        if let name = next.fileName, name == loadedFile, let current = track,
            abs(next.start - (current.start + current.duration)) < 0.5
        {
            index += 1
            time = 0
            savePosition()
            updateNowPlaying()
            return
        }
        isPlaying = false
        if await load(index + 1, at: 0) { play() }
    }

    // MARK: Observation

    private func tick(_ seconds: Double) {
        guard isPlaying, !isSeeking, let track, seconds.isFinite else { return }
        time = max(0, seconds - track.start)
        updateSpoken()
        if case .at(let date) = sleepTimer, date <= Date() {
            sleepTimer = .off
            pause()
            return
        }
        if track.fileName != nil, time >= track.duration, index + 1 < tracks.count || sleepTimer == .endOfChapter {
            let finished = index
            Task { await finishedTrack(finished) }
        } else if Date().timeIntervalSince(lastSave) > 5 {
            savePosition()
        }
    }

    private func updateSpoken() {
        guard let bookId = audiobook?.bookId, let spine = track?.spineIndex, !marks.isEmpty else {
            if spoken != nil { spoken = nil }
            return
        }
        var (low, high) = (0, marks.count)
        while low < high {
            let mid = (low + high) / 2
            if marks[mid].time <= time + 0.05 { low = mid + 1 } else { high = mid }
        }
        let next = Spoken(bookId: bookId, spineIndex: spine, mark: marks[max(0, low - 1)])
        if spoken != next { spoken = next }
    }

    private func savePosition() {
        guard let book = audiobook else { return }
        lastSave = Date()
        let (index, time) = (index, time)
        Task { try? await audio.savePosition(id: book.id, trackIndex: index, position: time) }
    }

    private func configureOnce() {
        guard !isConfigured else { return }
        isConfigured = true
        player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 8), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        let center = NotificationCenter.default
        center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) {
            [weak self] note in
            let ended = (note.object as? AVPlayerItem).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self, let item = self.player.currentItem, ObjectIdentifier(item) == ended else { return }
                let finished = self.index
                Task { await self.finishedTrack(finished) }
            }
        }
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) {
            [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init)
            let options = AVAudioSession.InterruptionOptions(
                rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            MainActor.assumeIsolated {
                if type == .began { self?.pause() } else if options.contains(.shouldResume) { self?.play() }
            }
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) {
            [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                .flatMap(AVAudioSession.RouteChangeReason.init)
            // Headphones unplugged: do not continue on the speaker.
            MainActor.assumeIsolated { if reason == .oldDeviceUnavailable { self?.pause() } }
        }
        configureRemoteCommands()
    }

    private func configureRemoteCommands() {
        let remote = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (PlayerController) async -> Void) {
            command.addTarget { [weak self] _ in
                Task { @MainActor in if let self { await action(self) } }
                return .success
            }
        }
        on(remote.playCommand) { $0.play() }
        on(remote.pauseCommand) { $0.pause() }
        on(remote.togglePlayPauseCommand) { $0.toggle() }
        remote.skipBackwardCommand.preferredIntervals = [15]
        remote.skipForwardCommand.preferredIntervals = [30]
        on(remote.skipBackwardCommand) { await $0.skip(-15) }
        on(remote.skipForwardCommand) { await $0.skip(30) }
        on(remote.nextTrackCommand) { await $0.nextTrack() }
        on(remote.previousTrackCommand) { await $0.previousTrack() }
        remote.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            Task { @MainActor in await self?.seek(to: position) }
            return .success
        }
    }

    private func updateNowPlaying() {
        guard let audiobook, let track else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title, MPMediaItemPropertyAlbumTitle: audiobook.title,
            MPMediaItemPropertyArtist: audiobook.author, MPMediaItemPropertyPlaybackDuration: track.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: time,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? rate : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: rate,
        ]
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// Nonisolated: the system asks for the image on its own queue.
    private nonisolated static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}
