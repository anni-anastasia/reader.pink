import Observation
import ReaderEPUB
import ReaderModels
import ReaderText
import SwiftUI

@Observable
@MainActor
final class RSVPModel {
    private(set) var frames: [RSVPFrame] = []
    private(set) var index = 0
    private(set) var isPlaying = false
    private(set) var blocks: [TextBlock] = []
    private(set) var isLoading = true
    private(set) var isFinished = false
    private let reader: ReaderModel
    private var engine: RSVPEngine
    private var spine: Int
    private var task: Task<Void, Never>?

    init(reader: ReaderModel, settings: RSVPSettings) {
        self.reader = reader
        engine = RSVPEngine(settings: settings, language: reader.epub.language)
        spine = reader.locator.spineIndex
    }

    var frame: RSVPFrame? { frames.indices.contains(index) ? frames[index] : nil }
    var locator: Locator { frame?.locator ?? Locator(spineIndex: spine) }
    var remaining: Double { frames.dropFirst(index).reduce(0) { $0 + $1.duration } }

    func start() async { if frames.isEmpty { await load(spine, at: reader.locator) } }

    func apply(_ settings: RSVPSettings) async {
        let position = locator
        let wasPlaying = isPlaying
        pause()
        engine = RSVPEngine(settings: settings, language: reader.epub.language)
        await load(spine, at: position)
        if wasPlaying { play() }
    }

    /// Loads a chapter, moving on past chapters without text (covers, images).
    private func load(_ first: Int, at position: Locator) async {
        isLoading = true
        defer { isLoading = false }
        var next: Int? = first
        while let candidate = next {
            let engine = engine
            if let text = await reader.chapter(candidate)?.text {
                let made = await Task.detached(priority: .userInitiated) { engine.frames(for: text) }.value
                if !made.isEmpty {
                    (frames, blocks, spine) = (made, text.blocks, candidate)
                    index = candidate == position.spineIndex ? RSVPEngine.frameIndex(at: position, in: made) : 0
                    return
                }
            }
            next = reader.nextSpine(from: candidate, direction: 1)
        }
        isFinished = true
    }

    func toggle() { isPlaying ? pause() : play() }

    func pause() {
        task?.cancel()
        task = nil
        isPlaying = false
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func play() {
        guard !isPlaying, frame != nil else { return }
        if isFinished { isFinished = false; index = 0 }
        isPlaying = true
        UIApplication.shared.isIdleTimerDisabled = true
        task = Task {
            let clock = ContinuousClock()
            // Deadlines are absolute so that rendering time does not slow down the reading speed.
            var deadline = clock.now
            var shown = 0
            while !Task.isCancelled, let current = frame {
                deadline += .seconds(current.duration * engine.rampFactor(framesSinceStart: shown))
                try? await clock.sleep(until: deadline, tolerance: .milliseconds(1))
                guard !Task.isCancelled else { return }
                shown += 1
                if index + 1 < frames.count {
                    index += 1
                } else if let next = reader.nextSpine(from: spine, direction: 1) {
                    await load(next, at: Locator(spineIndex: next))
                    if isFinished { break }
                    try? await Task.sleep(for: .seconds(1))
                    deadline = clock.now
                    shown = 0
                } else {
                    isFinished = true
                    break
                }
                if clock.now > deadline + .milliseconds(500) { deadline = clock.now }
            }
            guard !Task.isCancelled else { return }
            pause()
        }
    }

    func rewindSentence() { restart { index = RSVPEngine.sentenceStartIndex(before: index, in: frames) } }
    func skipSentence() {
        restart {
            guard let start = frame?.sentenceStart else { return }
            index = frames[index...].firstIndex { $0.sentenceStart != start } ?? max(0, frames.count - 1)
        }
    }
    func jump(to block: Int) {
        index = RSVPEngine.frameIndex(at: Locator(spineIndex: spine, blockIndex: block), in: frames)
    }

    private func restart(_ change: () -> Void) {
        let wasPlaying = isPlaying
        pause()
        change()
        if wasPlaying { play() }
    }
}

/// Rapid serial visual presentation: words appear in one place with a fixed focus letter.
struct RSVPView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var model: RSVPModel?
    @State private var showsSettings = false
    @Environment(\.verticalSizeClass) private var verticalSize
    private var contextHeight: CGFloat { verticalSize == .compact ? 70 : 280 }
    let reader: ReaderModel
    let onClose: (Locator) -> Void

    init(model: ReaderModel, onClose: @escaping (Locator) -> Void) {
        reader = model
        self.onClose = onClose
    }

    var body: some View {
        let palette = env.settings.style.theme.palette(scheme)
        ZStack {
            palette.backgroundColor.ignoresSafeArea()
            if let model {
                VStack(spacing: Spacing.m) {
                    header(model)
                    Spacer(minLength: 0)
                    word(model, palette)
                    // Same height in both states, so the word stays put when pausing.
                    Group { if model.isPlaying { Color.clear } else { context(model, palette) } }.frame(
                        height: contextHeight)
                    controls(model)
                }
                .contentShape(.rect)
                .onTapGesture { model.toggle() }
            }
        }
        .foregroundStyle(palette.textColor)
        .statusBarHidden(model?.isPlaying == true)
        .task {
            guard model == nil else { return }
            let created = RSVPModel(reader: reader, settings: env.settings.rsvp)
            model = created
            await created.start()
        }
        .onChange(of: phase) { if phase != .active { model?.pause() } }
        .onDisappear { model?.pause() }
        .sheet(isPresented: $showsSettings) {
            RSVPSettingsView().presentationDetents([.medium])
        }
        .onChange(of: env.settings.rsvp) { _, new in Task { await model?.apply(new) } }
    }

    private func header(_ model: RSVPModel) -> some View {
        HStack {
            Button("common.close", systemImage: "xmark") {
                model.pause()
                onClose(model.locator)
                dismiss()
            }
            Spacer()
            Text(
                verbatim:
                    "\(env.settings.rsvp.wordsPerMinute) \(localized("rsvp.wpm")) · \(formatDuration(model.remaining))"
            )
            .font(.subheadline.monospacedDigit()).opacity(0.6)
            Spacer()
            Button("rsvp.settings", systemImage: "slider.horizontal.3") {
                model.pause()
                showsSettings = true
            }
        }
        .labelStyle(.iconOnly).font(.title3).padding(.horizontal, Spacing.l).padding(.top, Spacing.s)
        .opacity(model.isPlaying ? 0.35 : 1)
    }

    @ViewBuilder private func word(_ model: RSVPModel, _ palette: ReaderTheme.Palette) -> some View {
        ZStack {
            if model.isFinished {
                Text("rsvp.finished").font(.title2)
            } else if let frame = model.frame {
                FocusWord(frame: frame, focusColor: .accentColor)
            } else if model.isLoading {
                ProgressView()
            }
        }
        .frame(height: 120).frame(maxWidth: .infinity)
        .overlay(alignment: .top) { guide(palette) }
        .overlay(alignment: .bottom) { guide(palette) }
    }

    private func guide(_ palette: ReaderTheme.Palette) -> some View {
        GeometryReader { box in
            Path { path in
                path.move(to: CGPoint(x: Spacing.l, y: 6))
                path.addLine(to: CGPoint(x: box.size.width - Spacing.l, y: 6))
                path.move(to: CGPoint(x: box.size.width * FocusWord.anchor, y: 0))
                path.addLine(to: CGPoint(x: box.size.width * FocusWord.anchor, y: 12))
            }
            .stroke(palette.textColor.opacity(0.25), lineWidth: 1.5)
        }
        .frame(height: 12)
    }

    /// While paused: the surrounding text, scrolled to and marking the current word. Tap a paragraph to go there.
    private func context(_ model: RSVPModel, _ palette: ReaderTheme.Palette) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(model.blocks) { block in
                        Text(marked(block, model.frame)).frame(maxWidth: .infinity, alignment: .leading)
                            .opacity(block.index == model.locator.blockIndex ? 1 : 0.5)
                            .onTapGesture { model.jump(to: block.index) }
                            .id(block.index)
                    }
                }
                .padding(.horizontal, Spacing.l)
            }
            .onAppear { proxy.scrollTo(model.locator.blockIndex, anchor: .center) }
            .onChange(of: model.locator.blockIndex) { proxy.scrollTo(model.locator.blockIndex, anchor: .center) }
        }
    }

    private func marked(_ block: TextBlock, _ frame: RSVPFrame?) -> AttributedString {
        var text = AttributedString(block.text)
        guard let frame, frame.locator.blockIndex == block.index,
            let range = Range(NSRange(location: frame.range.start, length: frame.range.length), in: block.text),
            let target = Range(range, in: text)
        else { return text }
        text[target].foregroundColor = .accentColor
        text[target].font = .body.bold()
        return text
    }

    private func controls(_ model: RSVPModel) -> some View {
        HStack(spacing: Spacing.l) {
            speed(-25, "minus")
            Button("rsvp.rewind", systemImage: "backward.fill") { model.rewindSentence() }
            Button(
                model.isPlaying ? "player.pause" : "player.play",
                systemImage: model.isPlaying ? "pause.circle.fill" : "play.circle.fill"
            ) {
                model.toggle()
            }
            .font(.system(size: 60))
            Button("rsvp.skip", systemImage: "forward.fill") { model.skipSentence() }
            speed(25, "plus")
        }
        .labelStyle(.iconOnly).font(.title2).padding(.bottom, Spacing.m)
        .opacity(model.isPlaying ? 0.4 : 1)
    }

    private func speed(_ delta: Int, _ symbol: String) -> some View {
        Button(delta > 0 ? "rsvp.faster" : "rsvp.slower", systemImage: symbol) {
            env.settings.rsvp.wordsPerMinute = min(1000, max(100, env.settings.rsvp.wordsPerMinute + delta))
        }
        .frame(width: 44, height: 44)
    }
}

/// Draws a word so that its focus letter is always at the same horizontal position.
struct FocusWord: View {
    static let anchor: CGFloat = 0.38
    let frame: RSVPFrame
    let focusColor: Color
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 40

    var body: some View {
        Canvas { context, canvas in
            let characters = Array(frame.text)
            guard !characters.isEmpty else { return }
            let focus = min(max(0, frame.focusIndex), characters.count - 1)
            var fontSize = min(size, 64)
            var parts = pieces(characters, focus, fontSize, context)
            // Shrink long words until both sides fit.
            let left = canvas.width * Self.anchor - 12
            let right = canvas.width * (1 - Self.anchor) - 12
            let scale = min(1, left / max(1, parts.0.1 + parts.1.1 / 2), right / max(1, parts.2.1 + parts.1.1 / 2))
            if scale < 1 {
                fontSize *= scale
                parts = pieces(characters, focus, fontSize, context)
            }
            let x = canvas.width * Self.anchor
            let y = canvas.height / 2
            context.draw(parts.0.0, at: CGPoint(x: x - parts.1.1 / 2, y: y), anchor: .trailing)
            context.draw(parts.1.0, at: CGPoint(x: x, y: y), anchor: .center)
            context.draw(parts.2.0, at: CGPoint(x: x + parts.1.1 / 2, y: y), anchor: .leading)
        }
        .accessibilityLabel(Text(verbatim: frame.text))
    }

    private typealias Piece = (GraphicsContext.ResolvedText, CGFloat)
    private func pieces(_ c: [Character], _ focus: Int, _ size: CGFloat, _ context: GraphicsContext) -> (
        Piece, Piece, Piece
    ) {
        func piece(_ s: ArraySlice<Character>, _ color: Color?) -> Piece {
            var text = Text(verbatim: String(s)).font(.system(size: size, weight: .medium, design: .serif))
            if let color { text = text.foregroundStyle(color) }
            let resolved = context.resolve(text)
            return (resolved, resolved.measure(in: CGSize(width: 4000, height: 400)).width)
        }
        return (piece(c[..<focus], nil), piece(c[focus...focus], focusColor), piece(c[(focus + 1)...], nil))
    }
}

struct RSVPSettingsView: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        @Bindable var settings = env.settings
        Form {
            Stepper(value: $settings.rsvp.wordsPerMinute, in: 100...1000, step: 25) {
                LabeledContent("rsvp.speed", value: "\(settings.rsvp.wordsPerMinute) \(localized("rsvp.wpm"))")
            }
            Picker("rsvp.chunk", selection: $settings.rsvp.chunkSize) {
                ForEach(1...3, id: \.self) { Text(verbatim: "\($0)").tag($0) }
            }
            .pickerStyle(.navigationLink)
            Toggle("rsvp.pauses", isOn: $settings.rsvp.punctuationPauses)
            Toggle("rsvp.ramp", isOn: $settings.rsvp.rampUp)
            Stepper(value: $settings.rsvp.maxWordLength, in: 10...30) {
                LabeledContent("rsvp.maxWord", value: "\(settings.rsvp.maxWordLength)")
            }
        }
    }
}
