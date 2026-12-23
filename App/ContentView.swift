import SwiftUI
import WavePlayers

/// The colours around the picture, to suit the night sea.
enum Theme {
    static let night = Color(red: 7 / 255, green: 11 / 255, blue: 24 / 255)
    static let panel = Color(red: 13 / 255, green: 20 / 255, blue: 40 / 255)
    static let accent = Color(red: 143 / 255, green: 166 / 255, blue: 255 / 255)
    static let action = Color(red: 43 / 255, green: 63 / 255, blue: 147 / 255)
}

/// The window: the picture, the controls under it and the settings beside it. In full screen there is only the
/// picture, with the controls over it while they are wanted.
struct ContentView: View {
    let model: AppModel
    @Bindable var window: WindowState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                picture
                if !window.isFullScreen {
                    ControlsBar(model: model, window: window)
                        .background(Theme.panel)
                }
            }
            if !window.isFullScreen {
                Divider()
                SettingsPanel(model: model, window: window)
                    .frame(width: 270)
                    .background(Theme.panel)
            }
        }
        .overlay(alignment: .bottom) {
            if window.isFullScreen {
                // Kept while hidden, so that keyboard focus stays where it was.
                ControlsBar(model: model, window: window)
                    .background(Theme.panel.opacity(0.92), in: RoundedRectangle(cornerRadius: 12))
                    .frame(maxWidth: 760)
                    .padding(24)
                    .opacity(window.showsControls ? 1 : 0)
                    .allowsHitTesting(window.showsControls)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: window.showsControls)
            }
        }
        .frame(minWidth: 920, minHeight: 500)
        .background(Color.black)
        .tint(Theme.accent)
        .preferredColorScheme(.dark)
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            model.open(url)
            return true
        }
        // What the sheet had to say goes with it.
        .sheet(isPresented: $window.showsExport, onDismiss: model.dismissNotice) { ExportSheet(model: model) }
        .background(WindowReader { window.watch($0, model: model) })
    }

    private var picture: some View {
        ZStack {
            Color.black
            PictureView(model: model)
                .aspectRatio(16 / 9, contentMode: .fit)
            cover
        }
        .overlay(alignment: .top) { messages }
    }

    /// What stands in for the picture while there is none.
    @ViewBuilder private var cover: some View {
        switch model.state {
        case .empty:
            panel {
                Text("Drop a song here")
                    .font(.title2)
                Text("MP3, WAV, AIFF or M4A")
                    .foregroundStyle(.secondary)
                Button("Open…") { chooseSong(for: model) }
            }
        case .analysing(let done):
            panel {
                Text("Listening to the song")
                    .font(.title3)
                ProgressView(value: done)
                    .frame(width: 260)
                    .accessibilityLabel("Analysing the song")
                    .accessibilityValue(AppModel.perCent(done))
            }
        case .failed(let message):
            panel {
                Text(message)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 480)
                Button("Open another song…") { chooseSong(for: model) }
            }
        case .ready, .exporting:
            EmptyView()
        }
    }

    private func panel(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(spacing: 14, content: content)
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.night)
    }

    private var messages: some View {
        VStack(spacing: 8) {
            if let problem = model.player?.problem { Message(text: problem) }
            if let problem = model.pictureProblem { Message(text: problem) }
            if let notice = model.notice, !window.showsExport {
                Message(text: notice) { model.dismissNotice() }
            }
        }
        .padding(12)
    }
}

/// A plain message over the picture, read out by VoiceOver when it appears.
private struct Message: View {
    let text: String
    var dismiss: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
            if let dismiss {
                Button("Dismiss", systemImage: "xmark", action: dismiss)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Theme.action, in: RoundedRectangle(cornerRadius: 9))
        .onChange(of: text, initial: true) {
            AccessibilityNotification.Announcement(text).post()
        }
    }
}
