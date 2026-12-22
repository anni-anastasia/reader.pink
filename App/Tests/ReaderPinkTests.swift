import AVFoundation
import ReaderAudio
import ReaderEPUB
import ReaderModels
import ReaderStore
import ReaderText
import Synchronization
import Testing
import UIKit

@testable import ReaderPink

private final class BundleMarker {}

/// Polls until a condition holds; WebKit and generation finish asynchronously.
@MainActor private func wait(
    _ what: String, seconds: Double = 15, _ condition: @MainActor () async -> Bool
) async throws {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(20))
    }
    throw TimeoutError(what: what)
}
private struct TimeoutError: Error { let what: String }

/// An app environment on a temporary directory with the sample book imported.
@MainActor private struct World {
    let env: AppEnvironment
    let book: Book
    let defaults: UserDefaults
    let base: URL

    init(renderer: any PartRendering = SilentRenderer()) async throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defaults = UserDefaults(suiteName: UUID().uuidString)!
        env = AppEnvironment(
            database: try .inMemory(), files: AppFiles(base: base), settings: ReaderSettings(defaults: defaults),
            renderer: renderer, defaults: defaults)
        let sample = try #require(Bundle(for: BundleMarker.self).url(forResource: "sample", withExtension: "epub"))
        await env.importFiles([sample])
        #expect(env.alert == nil)
        book = try #require(try await env.library.books().first)
    }

    func reader(_ style: ReaderStyle) async throws -> (ReaderModel, UIWindow) {
        let model = ReaderModel(book: book, epub: try env.openBook(book), library: env.library)
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.isHidden = false
        window.addSubview(model.web.webView)
        model.web.webView.frame = CGRect(x: 0, y: 60, width: 390, height: 700)
        model.web.resize(CGSize(width: 390, height: 700))
        model.web.apply(style: style, palette: ReaderTheme.sepia.palette(.light), accent: 0xFF388F)
        await model.start()
        model.go(to: Locator(spineIndex: 1))
        try await wait("chapter 1") { model.web.isReady && model.web.spineIndex == 1 }
        return (model, window)
    }
}

/// Writes one second of silence with one mark per segment.
private final class SilentRenderer: PartRendering {
    func render(_ part: SpeechPart, voiceId: String?, rate: Double, to url: URL) async throws -> RenderedPart {
        try await Task.sleep(for: .milliseconds(15))
        let format = AVAudioFormat(standardFormatWithSampleRate: 22050, channels: 1)!
        let file = try AVAudioFile(
            forWriting: url,
            settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 22050, AVNumberOfChannelsKey: 1])
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22050)!
        buffer.frameLength = 22050
        try file.write(from: buffer)
        let step = 1 / Double(max(1, part.segments.count))
        return RenderedPart(
            duration: 1,
            marks: part.segments.enumerated().map {
                SpokenMark(time: Double($0.offset) * step, blockIndex: $0.element.blockIndex, range: $0.element.range)
            })
    }
}

@MainActor @Suite(.serialized) struct ReaderWebTests {
    @Test func domTextMatchesParsedText() async throws {
        let (model, _) = try await World().reader(ReaderStyle())
        let blocks = try #require(await model.chapter(1)).text.blocks
        #expect(blocks.count > 15)
        for block in blocks {
            #expect(await model.web.call("return Reader.blockText(n)", ["n": block.index]) as? String == block.text)
        }
    }

    /// The sample sets paragraphs to 12px, like many real books.
    @Test func textSizeSettingBeatsPublisherSizes() async throws {
        let (model, _) = try await World().reader(ReaderStyle(fontSize: 200))
        let size = await model.web.call("return getComputedStyle(document.querySelector('p')).fontSize") as? String
        #expect(size == "34px")
    }

    @Test func pagesCoverTheChapterInOrder() async throws {
        let (model, _) = try await World().reader(ReaderStyle())
        #expect(model.web.pages > 3)
        #expect(model.locator == Locator(spineIndex: 1))
        var seen = [model.locator]
        while await model.web.advance(1, animated: false) {
            seen.append(model.locator)
            try #require(seen.count <= model.web.pages)
        }
        #expect(seen.count == model.web.pages)
        #expect(seen == seen.sorted() && Set(seen).count == seen.count)
        // Each recorded position must lead back to the page it was recorded on.
        for (page, locator) in seen.enumerated() {
            model.go(to: locator)
            try await wait("page \(page)") { model.locator == locator && model.web.pageIndex == page }
        }
    }

    @Test func positionSurvivesModeFontAndSizeChanges() async throws {
        let (model, _) = try await World().reader(ReaderStyle())
        let target = Locator(spineIndex: 1, blockIndex: 9, offset: 120)
        model.go(to: target)
        try await wait("target") { model.locator == target }
        let palette = ReaderTheme.black.palette(.dark)
        for style in [
            ReaderStyle(mode: .scroll), ReaderStyle(mode: .paged, fontSize: 180), ReaderStyle(mode: .paged),
        ] {
            model.web.apply(style: style, palette: palette, accent: 0xFF388F)
            try await Task.sleep(for: .milliseconds(700))
            #expect(model.locator == target)
        }
        model.web.apply(style: ReaderStyle(mode: .focus), palette: palette, accent: 0xFF388F)
        try await Task.sleep(for: .milliseconds(700))
        #expect(model.locator.blockIndex == 9)
        #expect(await model.web.advance(1, animated: false))
        #expect(model.locator.blockIndex == 10)
    }

    @Test func scrollPositionIsMeasured() async throws {
        let (model, _) = try await World().reader(ReaderStyle(mode: .scroll))
        for _ in 0..<3 { #expect(await model.web.advance(1, animated: false)) }
        let here = model.locator
        #expect(here.blockIndex > 2)
        model.go(to: here)
        try await Task.sleep(for: .milliseconds(400))
        await model.web.call("0")
        let found =
            await model.web.call(
                "return Reader.locate(y)", ["y": model.web.webView.scrollView.contentOffset.y]) as? [String: Any]
        #expect(abs((found?["block"] as? Int ?? -9) - here.blockIndex) <= 1)
    }

    @Test func linksHighlightsAndSelection() async throws {
        let (model, _) = try await World().reader(ReaderStyle())
        let highlight = Highlight(
            bookId: model.book.id, spineIndex: 1, startBlock: 1, startOffset: 3, endBlock: 2, endOffset: 10, text: "x")
        await model.save(highlight)
        #expect(await model.web.call("return CSS.highlights.get('reader-yellow').size") as? Int == 1)
        await model.web.call(
            """
            const p = document.querySelector('[data-b="1"] strong').firstChild; const r = document.createRange();
            r.setStart(p, 1); r.setEnd(p, 4); getSelection().removeAllRanges(); getSelection().addRange(r);
            """)
        let selected = try #require(await model.web.selection())
        let text = try #require(await model.chapter(1)).text.blocks[1].text as NSString
        #expect(selected.text == "ote")
        #expect(
            text.substring(
                with: NSRange(location: selected.startOffset, length: selected.endOffset - selected.startOffset))
                == "ote")
    }

    @Test func searchAndTableOfContentsJump() async throws {
        let (model, _) = try await World().reader(ReaderStyle())
        let entry = try #require(model.epub.package.toc.last)
        await model.go(to: entry)
        try await wait("toc") { model.web.isReady && model.web.spineIndex == 3 }
        let block = try #require(await model.chapter(3)).text.blocks[model.locator.blockIndex]
        #expect(block.text == "Später am Tag")
        var hits: [SearchHit] = []
        await model.search("strassenbahn") { hits += $0 }
        #expect(hits.count > 5)
    }

    @Test func bookScriptsAndNetworkAreBlocked() async throws {
        let (model, _) = try await World().reader(ReaderStyle())
        #expect(!model.web.webView.configuration.defaultWebpagePreferences.allowsContentJavaScript)
        let loaded =
            await model.web.call(
                """
                return await new Promise(r => { const i = new Image(); i.onload = () => r('loaded');
                i.onerror = () => r('blocked'); i.src = 'https://example.invalid/a.png'; })
                """) as? String
        #expect(loaded == "blocked")
    }
}

/// Like a speech server that is switched on later.
private final class UnreachableRenderer: PartRendering {
    let isReachable = Mutex(false)
    func render(_ part: SpeechPart, voiceId: String?, rate: Double, to url: URL) async throws -> RenderedPart {
        guard isReachable.withLock({ $0 }) else { throw SpeechServerError.unreachable }
        RenderProgress.report?(0.5)
        return try await SilentRenderer().render(part, voiceId: voiceId, rate: rate, to: url)
    }
}

/// Three parts at a time, and later ones are faster.
private final class ParallelRenderer: PartRendering {
    struct State { var running = 0, mostRunning = 0, started = 0, finished = 0, releases = 0 }
    let state = Mutex(State())
    func partsAtOnce(voiceId: String?) -> Int { 3 }
    func finish(voiceId: String?) async { state.withLock { $0.releases += 1 } }
    func render(_ part: SpeechPart, voiceId: String?, rate: Double, to url: URL) async throws -> RenderedPart {
        let number = state.withLock {
            $0.running += 1
            $0.started += 1
            $0.mostRunning = max($0.mostRunning, $0.running)
            return $0.started
        }
        defer { state.withLock { $0.running -= 1 } }
        try await Task.sleep(for: .milliseconds(150 - 40 * (number % 3)))
        let result = try await SilentRenderer().render(part, voiceId: voiceId, rate: rate, to: url)
        state.withLock { $0.finished += 1 }
        return result
    }
}

@MainActor @Suite(.serialized) struct AudioFlowTests {
    private let voice = Voice(id: "test", name: "Test", language: "de-DE", quality: .basic)

    @Test func generatesPausesResumesAndPlays() async throws {
        let world = try await World()
        let env = world.env
        try await env.generation.create(book: world.book, voice: voice, rate: 1)
        let item = try #require(try await env.audio.audiobooks().first)
        try await wait("first chapter") {
            (try? await env.audio.tracks(audiobookId: item.id).contains(where: \.isReady)) == true
        }
        env.generation.pause(item.id)
        let partial = try await env.audio.tracks(audiobookId: item.id)
        #expect(partial.count == 3)
        env.generation.resume(item.id)
        try await wait("all chapters") {
            (try? await env.audio.tracks(audiobookId: item.id).allSatisfy(\.isReady)) == true
        }
        #expect(env.generation.errors.isEmpty)

        let target = Locator(spineIndex: 2, blockIndex: 6)
        #expect(await env.player.open(item, at: target))
        #expect(env.player.index == 1)
        #expect(env.player.spoken?.mark.blockIndex == 6)
        env.player.play()
        try await wait("next chapter starts by itself", seconds: 25) {
            env.player.index == 2 && env.player.isPlaying
        }
        env.player.close()
    }

    @Test func waitsForTheSpeechServer() async throws {
        let renderer = UnreachableRenderer()
        let world = try await World(renderer: renderer)
        let generation = world.env.generation
        generation.retryDelay = 0.3
        try await generation.create(book: world.book, voice: voice, rate: 1)
        let item = try #require(try await world.env.audio.audiobooks().first)
        try await wait("the error") { generation.errors[item.id] != nil }
        #expect(generation.isActive(item.id))
        renderer.isReachable.withLock { $0 = true }
        try await wait("all chapters") { !generation.isActive(item.id) }
        #expect(generation.errors.isEmpty && generation.progress[item.id] == 1)
        #expect(try await world.env.audio.tracks(audiobookId: item.id).allSatisfy(\.isReady))
    }

    @Test func rendersSeveralPartsAtOnce() async throws {
        let renderer = ParallelRenderer()
        let world = try await World(renderer: renderer)
        let generation = world.env.generation
        try await generation.create(book: world.book, voice: voice, rate: 1)
        let item = try #require(try await world.env.audio.audiobooks().first)
        // Interrupted in the middle: finished parts stay, in whatever order they came.
        try await wait("some parts") { renderer.state.withLock { $0.finished } >= 2 }
        generation.pause(item.id)
        generation.resume(item.id)
        try await wait("all chapters") { !generation.isActive(item.id) }
        #expect(generation.errors.isEmpty && generation.progress[item.id] == 1)
        var files: Set<String> = []
        for track in try await world.env.audio.tracks(audiobookId: item.id) {
            let parts = try await world.env.audio.parts(trackId: track.id)
            #expect(track.isReady && parts.map(\.index) == Array(0..<track.partCount))
            files.formUnion(parts.map(\.fileName))
        }
        let state = renderer.state.withLock { $0 }
        #expect(state.mostRunning > 1 && state.mostRunning <= 3 && state.releases == 1)
        let names = try FileManager.default.contentsOfDirectory(
            atPath: world.env.files.audioDirectory(item.id).path)
        #expect(Set(names.filter { $0.hasSuffix(".m4a") }) == files)
    }

    @Test func importsAndPlaysAnM4B() async throws {
        let world = try await World()
        let env = world.env
        let file = try #require(Bundle(for: BundleMarker.self).url(forResource: "kapitel", withExtension: "m4b"))
        await env.importFiles([file])
        #expect(env.alert == nil)
        let item = try #require(try await env.audio.audiobooks().first)
        #expect(item.kind == .imported)
        let tracks = try await env.audio.tracks(audiobookId: item.id)
        #expect(tracks.count > 1)
        #expect(await env.player.open(item))
        env.player.play()
        try await wait("playback") { env.player.time > 0.2 || env.player.index > 0 }
        env.player.close()
        await env.delete(item)
        #expect(!FileManager.default.fileExists(atPath: env.files.audioDirectory(item.id).path))
    }

    @Test func exportsGeneratedChapters() async throws {
        let world = try await World()
        let env = world.env
        try await env.generation.create(book: world.book, voice: voice, rate: 1)
        let item = try #require(try await env.audio.audiobooks().first)
        try await wait("generation") { !env.generation.isActive(item.id) }
        let track = try #require(try await env.audio.tracks(audiobookId: item.id).first)
        let parts = try await env.audio.parts(trackId: track.id)
        let out = world.base.appendingPathComponent("out.m4a")
        try await AudioComposer.export(
            parts: parts.map { env.files.audioDirectory(item.id).appendingPathComponent($0.fileName) },
            title: track.title, album: item.title, author: item.author, trackNumber: 1, trackCount: 3, to: out)
        let duration = try await AVURLAsset(url: out).load(.duration).seconds
        #expect(abs(duration - track.duration) < 0.5)
        #expect(env.files.audioSize(item.id) > 1000 && env.files.audioSize("missing") == 0)
    }

    @Test func voiceTestMeasuresAndSaves() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        // Understands the first sentence with one wrong word, and nothing else.
        let test = VoiceTest(directory: directory, renderer: SilentRenderer()) { _ in
            {
                $0.lastPathComponent == "0-0.m4a"
                    ? "Es war spät am Abend als sie über die Brücke in die neue Stadt kam" : nil
            }
        }
        let voice = Voice(id: "supertonic.F1", name: "F1", language: "de", quality: .premium)
        test.start(language: "de", voices: [voice])
        #expect(test.isRunning)
        try await wait("voice test") { !test.isRunning }
        let report = try #require(test.report), result = try #require(report.voices.first)
        #expect(report.state == .complete && report.isTranscribed && result.error == nil)
        #expect(result.samples.count == VoiceTest.sentences("de").count)
        #expect((result.speed ?? 0) > 1 && result.peakMemory > 10)
        #expect(result.errorRate == 1.0 / 15)
        #expect(result.samples[0].differences.map(\.heard) == ["neue"])
        #expect(result.samples.allSatisfy { $0.issues == [.silent] && test.audioURL($0) != nil })
        // The next start shows the saved result.
        let saved = VoiceTest(directory: directory, renderer: SilentRenderer()) { _ in nil }.report
        #expect(saved?.voices == report.voices)
    }

    @Test func voiceTestCanBeCancelled() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let test = VoiceTest(directory: directory, renderer: SilentRenderer()) { _ in nil }
        test.start(language: "de", voices: VoiceTest.voices(for: "de", all: true, preferred: nil))
        test.cancel()
        try await wait("cancelled") { !test.isRunning }
        #expect(test.report?.state == .cancelled && test.report?.voices.isEmpty == true)
    }

    @Test func transcriberKeepsTextAcrossPauses() async {
        let restarted = Transcriber.Run()
        restarted.receive("Guten Morgen", endsUtterance: true, isFinal: false, failed: false)
        restarted.receive("Wie", endsUtterance: false, isFinal: false, failed: false)
        restarted.receive("Wie geht es", endsUtterance: true, isFinal: true, failed: false)
        #expect(await restarted.text() == "Guten Morgen Wie geht es")
        let continued = Transcriber.Run()
        continued.receive("Guten Morgen", endsUtterance: true, isFinal: false, failed: false)
        continued.receive("Guten Morgen Herr Müller", endsUtterance: false, isFinal: true, failed: false)
        #expect(await continued.text() == "Guten Morgen Herr Müller")
        let failed = Transcriber.Run()
        failed.receive(nil, endsUtterance: false, isFinal: false, failed: true)
        #expect(await failed.text() == nil)
    }

    /// One sentence only: without a Neural Engine, the simulator renders at about real time.
    @Test func bundledVoiceSpeaksGerman() async throws {
        let voice = try #require(AppVoices.best(for: "de", preferred: nil))
        #expect(AppVoices.isNeural(voice.id), "run scripts/fetch_voices.sh")
        #expect(AppVoices.best(for: "de", preferred: "supertonic.M2")?.id == "supertonic.M2")
        #expect(AppVoices.name("supertonic.M2")?.contains("2") == true)
        let text = "Es war spät am Abend."
        let segment = SpeechSegment(
            blockIndex: 0, range: TextSpan(start: 0, end: text.utf16.count), text: text, language: "de")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        let rendered = try await AppVoices.renderer.render(
            SpeechPart(index: 0, segments: [segment]), voiceId: voice.id, rate: 1, to: url)
        #expect((0.8...4).contains(rendered.duration) && rendered.marks.count == 5)
    }

    @Test func speechServerIsKeptAndOnlyUsedWhenChosen() throws {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let shared = AppVoices.renderer.server
        let before = shared.server
        defer { shared.server = before }
        let store = SpeechServerStore(defaults: defaults, renderer: shared)
        #expect(store.server == nil && !AppVoices.voices(for: "de").contains { AppVoices.isRemote($0.id) })

        let server = try SpeechServer(address: "https://\(UUID().uuidString.lowercased()).example.com", key: "secret")
        try store.save(server)
        #expect(shared.server == server)
        #expect(!defaults.dictionaryRepresentation().values.contains { "\($0)".contains("secret") })
        #expect(AppVoices.voices(for: "de").filter { AppVoices.isRemote($0.id) }.count == 9)
        #expect(AppVoices.best(for: "de", preferred: nil).map { AppVoices.isRemote($0.id) } == false)
        #expect(AppVoices.best(for: "de", preferred: "unsloth.eric")?.id == "unsloth.eric")
        #expect(
            !VoiceTest.voices(for: "de", all: true, preferred: "unsloth.eric").contains { AppVoices.isRemote($0.id) })

        #expect(SpeechServerStore(defaults: defaults, renderer: shared).server == server)
        store.remove()
        #expect(shared.server == nil && SpeechServerStore(defaults: defaults, renderer: shared).server == nil)
        // A chosen voice falls back to one on the device.
        #expect(AppVoices.best(for: "de", preferred: "unsloth.eric").map { AppVoices.isRemote($0.id) } == false)
    }

    @Test func realGermanVoiceRenders() async throws {
        guard let best = VoiceCatalog.best(for: "de", preferred: nil) else { return }
        let world = try await World(renderer: AppVoices.renderer)
        try await world.env.generation.create(book: world.book, voice: best, rate: 1)
        let item = try #require(try await world.env.audio.audiobooks().first)
        try await wait("a rendered part", seconds: 60) {
            guard let track = try? await world.env.audio.tracks(audiobookId: item.id).first,
                let parts = try? await world.env.audio.parts(trackId: track.id)
            else { return false }
            return parts.first.map { $0.duration > 20 && $0.marks.count > 20 } == true
        }
        world.env.generation.pause(item.id)
    }
}

@Suite struct ResourceTests {
    @Test func everyStringIsTranslated() throws {
        func table(_ language: String) throws -> [String: String] {
            let url = try #require(
                Bundle.main.url(
                    forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: language))
            return try #require(NSDictionary(contentsOf: url) as? [String: String])
        }
        let (en, de) = (try table("en"), try table("de"))
        #expect(en.count > 150)
        #expect(Set(en.keys) == Set(de.keys))
    }
    @Test func licensesShip() { #expect(Acknowledgements.load().map(\.id) == ["GRDB", "Supertonic", "ZIPFoundation"]) }
}
