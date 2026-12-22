import ReaderModels
import SwiftUI

struct MiniPlayerView: View {
    @Environment(AppEnvironment.self) private var env
    let open: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: open) {
                HStack(spacing: 12) {
                    CoverView(url: env.player.audiobook.flatMap(env.files.cover), title: "", symbol: "headphones")
                        .frame(width: 40, height: 40).clipShape(.rect(cornerRadius: 6))
                    VStack(alignment: .leading) {
                        Text(verbatim: env.player.track?.title ?? "").font(.subheadline.weight(.semibold))
                        Text(verbatim: env.player.audiobook?.title ?? "").font(.caption).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            Button(
                env.player.isPlaying ? "player.pause" : "player.play",
                systemImage: env.player.isPlaying ? "pause.fill" : "play.fill"
            ) {
                env.player.toggle()
            }
            .labelStyle(.iconOnly).font(.title2).frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(.regularMaterial, in: .rect(cornerRadius: 14))
        .padding(.horizontal, Spacing.s).padding(.bottom, Spacing.xs)
    }
}

struct PlayerView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var scrub: Double?
    @State private var showsChapters = false

    private static let rates: [Double] = [0.75, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3]

    var body: some View {
        let player = env.player
        NavigationStack {
            VStack(spacing: Spacing.l) {
                CoverView(
                    url: player.audiobook.flatMap(env.files.cover), title: player.audiobook?.title ?? "",
                    symbol: "headphones", contentMode: .fit
                )
                .aspectRatio(1, contentMode: .fit).clipShape(.rect(cornerRadius: 16)).shadow(radius: 12, y: 6)
                .frame(maxWidth: 340)
                VStack(spacing: Spacing.xs) {
                    Text(verbatim: player.track?.title ?? "").font(.title3.bold()).multilineTextAlignment(.center)
                        .lineLimit(2)
                    Text(verbatim: player.audiobook?.title ?? "").foregroundStyle(.secondary).lineLimit(1)
                }
                if player.isWaiting {
                    Label("player.waiting", systemImage: "waveform").font(.callout).foregroundStyle(.secondary)
                } else if player.failed {
                    Label("player.failed", systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.red)
                }
                scrubber(player)
                transport(player)
                options(player)
            }
            .padding(Spacing.l)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("common.close", systemImage: "chevron.down") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("player.chapters", systemImage: "list.bullet") { showsChapters = true }
                }
            }
            .sheet(isPresented: $showsChapters) { chapters(player) }
        }
    }

    private func scrubber(_ player: PlayerController) -> some View {
        let duration = max(1, player.track?.duration ?? 1)
        let time = scrub ?? min(player.time, duration)
        return VStack(spacing: 2) {
            Slider(value: Binding(get: { time }, set: { scrub = $0 }), in: 0...duration) {
                Text("player.position")
            } onEditingChanged: { editing in
                guard !editing, let value = scrub else { return }
                Task {
                    await player.seek(to: value)
                    scrub = nil
                }
            }
            .accessibilityValue(Text(verbatim: formatDuration(time)))
            HStack {
                Text(verbatim: formatDuration(time))
                Spacer()
                Text(verbatim: "−" + formatDuration(duration - time))
            }
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    private func transport(_ player: PlayerController) -> some View {
        HStack {
            Button("player.previous", systemImage: "backward.end.fill") { Task { await player.previousTrack() } }
            Spacer()
            Button("player.back15", systemImage: "gobackward.15") { Task { await player.skip(-15) } }
            Spacer()
            Button(
                player.isPlaying ? "player.pause" : "player.play",
                systemImage: player.isPlaying ? "pause.circle.fill" : "play.circle.fill"
            ) {
                player.toggle()
            }
            .font(.system(size: 64))
            Spacer()
            Button("player.forward30", systemImage: "goforward.30") { Task { await player.skip(30) } }
            Spacer()
            Button("player.next", systemImage: "forward.end.fill") { Task { await player.nextTrack() } }
                .disabled(player.index + 1 >= player.tracks.count)
        }
        .labelStyle(.iconOnly).font(.title)
    }

    private func options(_ player: PlayerController) -> some View {
        HStack {
            Menu {
                Picker("player.speed", selection: Binding(get: { player.rate }, set: { player.rate = $0 })) {
                    ForEach(Self.rates, id: \.self) { Text(verbatim: "\($0.formatted())×").tag($0) }
                }
            } label: {
                Label {
                    Text(verbatim: "\(player.rate.formatted())×")
                } icon: {
                    Image(systemName: "speedometer")
                }
            }
            .accessibilityLabel(Text("player.speed"))
            Spacer()
            Menu {
                Button("sleep.off") { player.sleepTimer = .off }
                ForEach([5, 15, 30, 45, 60], id: \.self) { minutes in
                    Button {
                        player.sleepTimer = .at(Date().addingTimeInterval(Double(minutes) * 60))
                    } label: {
                        Text(verbatim: localized("sleep.minutes", minutes))
                    }
                }
                Button("sleep.endOfChapter") { player.sleepTimer = .endOfChapter }
            } label: {
                switch player.sleepTimer {
                case .off: Label("sleep.title", systemImage: "moon")
                case .endOfChapter: Label("sleep.endOfChapter", systemImage: "moon.fill")
                case .at(let date):
                    Label {
                        Text(date, style: .timer).monospacedDigit()
                    } icon: {
                        Image(systemName: "moon.fill")
                    }
                }
            }
        }
    }

    private func chapters(_ player: PlayerController) -> some View {
        NavigationStack {
            List(player.tracks) { track in
                Button {
                    Task { await player.select(track.index) }
                    showsChapters = false
                } label: {
                    HStack {
                        Text(verbatim: track.title).fontWeight(track.index == player.index ? .bold : .regular)
                        Spacer()
                        if track.isReady {
                            Text(verbatim: formatDuration(track.duration)).font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        } else {
                            Image(systemName: "hourglass").foregroundStyle(.secondary).accessibilityLabel(
                                Text("audio.notReady"))
                        }
                    }
                }
                .disabled(!track.isReady)
            }
            .buttonStyle(.plain)
            .navigationTitle("player.chapters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("common.done") { showsChapters = false } }
        }
    }
}
