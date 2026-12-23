import SwiftUI
import WavePlayers

/// Play, the position in the song, volume and full screen.
struct ControlsBar: View {
    let model: AppModel
    let window: WindowState

    var body: some View {
        HStack(spacing: 14) {
            position
            Image(systemName: "speaker.wave.2.fill")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Slider(value: Binding(get: { Double(model.volume) }, set: { model.volume = Float($0) }), in: 0...1) {
                Text("Volume")
            }
            .labelsHidden()
            .frame(width: 90)
            .accessibilityValue("\(Int((model.volume * 100).rounded())) per cent")
            .help("Volume (exported videos keep the song’s own level)")
            Button(
                window.isFullScreen ? "Leave full screen" : "Full screen",
                systemImage: window.isFullScreen
                    ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
            ) { window.toggleFullScreen() }
                .labelStyle(.iconOnly)
                .help(window.isFullScreen ? "Leave full screen" : "Full screen")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    /// Play or pause, the scrubber and the time.
    @ViewBuilder private var position: some View {
        let player = model.player
        let isPlaying = player?.isPlaying == true
        let duration = model.song?.duration ?? 0

        Group {
            Button(isPlaying ? "Pause" : "Play", systemImage: isPlaying ? "pause.fill" : "play.fill") {
                model.togglePlay()
            }
            .labelStyle(.iconOnly)
            .frame(width: 34)
            .help(isPlaying ? "Pause (space)" : "Play (space)")

            // The time runs on by itself while playing, which nothing announces.
            TimelineView(.animation(minimumInterval: 0.1, paused: !isPlaying)) { _ in
                let time = min(player?.time ?? 0, duration)
                HStack(spacing: 14) {
                    Slider(value: Binding(get: { time }, set: { model.seek(to: $0) }), in: 0...max(duration, 1)) {
                        Text("Position in the song")
                    }
                    .labelsHidden()
                    .accessibilityValue("\(spoken(time)) of \(spoken(duration))")
                    Text("\(clock(time)) / \(clock(duration))")
                        .monospacedDigit()
                        .accessibilityLabel("Time")
                        .accessibilityValue("\(spoken(time)) of \(spoken(duration))")
                }
            }
        }
        .disabled(model.state != .ready)
    }

    /// 1:12, or 1:02:03.
    private func clock(_ seconds: Double) -> String {
        Duration.seconds(Int(seconds)).formatted(
            seconds < 3600 ? .time(pattern: .minuteSecond) : .time(pattern: .hourMinuteSecond))
    }

    /// 1 minute, 12 seconds.
    private func spoken(_ seconds: Double) -> String {
        Duration.seconds(Int(seconds)).formatted(
            .units(allowed: [.hours, .minutes, .seconds], width: .wide).locale(Locale(identifier: "en_GB")))
    }
}
