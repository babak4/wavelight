import AppKit
import SwiftUI
import WavePlayers
import WaveScene

@main struct WavelightApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    init() {
        SceneFonts.register()
    }

    var body: some Scene {
        Window("Wavelight", id: "main") {
            ContentView(model: delegate.model, window: delegate.window)
        }
        .defaultSize(width: 1280, height: 640)
        .windowResizability(.contentMinSize)
        .restorationBehavior(.disabled)
        .commands { AppCommands(model: delegate.model, window: delegate.window) }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    let window = WindowState()

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    /// A song opened from the Finder, or dropped on the icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        if let url = urls.first { model.open(url) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.quitNeedsConfirmation else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Stop exporting and quit?"
        alert.informativeText = "A video is still being made. If you quit now, the unfinished file is removed."
        // The first is what Return chooses.
        alert.addButton(withTitle: "Keep exporting")
        alert.addButton(withTitle: "Stop and quit")
        guard alert.runModal() == .alertSecondButtonReturn else {
            // Asking to quit closes the sheet first, so bring back the progress and the Cancel button.
            window.showsExport = false
            Task { window.showsExport = true }
            return .terminateCancel
        }
        Task {
            await model.stopExportAndWait()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

// The items are views of their own, as a menu only keeps up with the model that way.
private struct AppCommands: Commands {
    let model: AppModel
    let window: WindowState

    var body: some Commands {
        CommandGroup(replacing: .newItem) { FileItems(model: model, window: window) }
        CommandGroup(after: .toolbar) { FullScreenItem(window: window) }
        // There is no help book to open.
        CommandGroup(replacing: .help) {}
        CommandMenu("Playback") { PlaybackItems(model: model) }
    }
}

private struct FileItems: View {
    let model: AppModel
    let window: WindowState

    var body: some View {
        Button("Open…") { chooseSong(for: model) }
            .keyboardShortcut("o")
        Menu("Open recent") {
            ForEach(model.recentSongs, id: \.self) { url in
                Button(url.lastPathComponent) { model.open(url) }
            }
            Divider()
            Button("Clear menu") { model.clearRecentSongs() }
        }
        .disabled(model.recentSongs.isEmpty)
        Divider()
        // Never disabled: a disabled item is only looked at again once its menu is opened, which would leave
        // the shortcut dead after a song had been opened.
        Button("Export video…") {
            if model.state == .ready { window.startExport(of: model) }
        }
        .keyboardShortcut("e")
    }
}

private struct FullScreenItem: View {
    let window: WindowState

    var body: some View {
        Button(window.isFullScreen ? "Leave full screen" : "Full screen") { window.toggleFullScreen() }
            .keyboardShortcut("f", modifiers: [.command, .control])
    }
}

/// Space and the arrows are not given as shortcuts here, as a menu would take them from a text field.
private struct PlaybackItems: View {
    let model: AppModel

    var body: some View {
        Group {
            Button(model.player?.isPlaying == true ? "Pause" : "Play") { model.togglePlay() }
            Button("Skip forward 5 seconds") { model.skip(by: 5) }
            Button("Skip back 5 seconds") { model.skip(by: -5) }
        }
        .disabled(model.state != .ready)
        Divider()
        Button("Volume up") { model.volume = min(model.volume + 0.1, 1) }
            .keyboardShortcut(.upArrow)
        Button("Volume down") { model.volume = max(model.volume - 0.1, 0) }
            .keyboardShortcut(.downArrow)
    }
}

/// Asks for a song, and opens it.
@MainActor func chooseSong(for model: AppModel) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = AppModel.songTypes
    panel.message = "Choose a finished song."
    if panel.runModal() == .OK, let url = panel.url { model.open(url) }
}
