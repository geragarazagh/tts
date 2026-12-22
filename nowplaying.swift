// The Mac's own playback controls: the ⏯ key, a press on headphones or AirPods, Control Center's Now Playing. They play
// and pause the text and jump 15 seconds, as the window's three buttons do. macOS sends them to the app that played last;
// TTS is one from its first Play until its text changes, so before and after that they stay with the music.
//
// Now Playing shows «TTS» and the time, never the file's name or the text: it is also seen on the lock screen.

import MediaPlayer

/// What Now Playing was told last. macOS counts the time on by itself, so it is told again only when that count would be
/// wrong: play or pause, a jump, a wait for the voice, or a better estimate of the length. The window refreshes 33 times
/// a second.
struct NowPlayingState: Equatable {
    var running: Bool               // sound is heard now (not paused, not waiting for the voice)
    var playing: Bool               // the window's button says Pause
    var elapsed: Double, total: Double
    var at: Double                  // the clock when this was so, in seconds

    static let slack = 1.0          // seconds the time shown may be off

    func needsUpdate(after old: NowPlayingState?) -> Bool {
        guard let old, old.playing == playing, old.running == running else { return true }
        let counted = old.elapsed + (old.running ? at - old.at : 0)
        return abs(counted - elapsed) > Self.slack || abs(old.total - total) > max(Self.slack, old.total * 0.02)
    }
}

@MainActor final class NowPlaying {
    var onPlay: (() -> Void)?, onPause: (() -> Void)?, onToggle: (() -> Void)?
    var onSkip: ((Double) -> Void)?
    private var last: NowPlayingState?
    private let commands = MPRemoteCommandCenter.shared()
    private let info = MPNowPlayingInfoCenter.default()

    init() {
        commands.skipBackwardCommand.preferredIntervals = [15]
        commands.skipForwardCommand.preferredIntervals = [15]
        answer(commands.playCommand) { $0.onPlay?() }
        answer(commands.pauseCommand) { $0.onPause?() }
        answer(commands.togglePlayPauseCommand) { $0.onToggle?() }
        answer(commands.skipBackwardCommand) { $0.onSkip?(-15) }
        answer(commands.skipForwardCommand) { $0.onSkip?(15) }
        enable(false)
    }

    private func answer(_ c: MPRemoteCommand, _ act: @escaping @MainActor (NowPlaying) -> Void) {
        // Apple doesn't say on which thread the handler is called
        _ = c.addTarget { [weak self] _ in
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { if let self { act(self) } } }
            return .success
        }
    }

    private func enable(_ on: Bool) {
        for c in [commands.playCommand, commands.pauseCommand, commands.togglePlayPauseCommand,
                  commands.skipBackwardCommand, commands.skipForwardCommand] { c.isEnabled = on }
    }

    /// The player as it is now; nil when no speech is loaded: the controls go back to whoever played before.
    func show(_ s: NowPlayingState?) {
        guard let s else {
            guard last != nil else { return }
            last = nil
            enable(false)
            info.nowPlayingInfo = nil
            info.playbackState = .stopped
            return
        }
        if last == nil {
            guard s.playing else { return }     // not before the first Play
            enable(true)
        }
        guard s.needsUpdate(after: last) else { return }
        last = s
        info.nowPlayingInfo = [
            MPMediaItemPropertyTitle: "TTS",
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPMediaItemPropertyPlaybackDuration: s.total,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: s.elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: s.running ? 1.0 : 0.0,
        ]
        info.playbackState = s.playing ? .playing : .paused
    }
}
