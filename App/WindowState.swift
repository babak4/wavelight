import AppKit
import Observation
import SwiftUI
import WavePlayers

/// What concerns the window itself: its keys, full screen and the export sheet.
@MainActor @Observable final class WindowState {
    var showsExport = false
    private(set) var isFullScreen = false
    /// In full screen the controls, with the pointer, go away after a while without movement.
    private(set) var showsControls = true

    @ObservationIgnored private weak var window: NSWindow?
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var hiding: Task<Void, Never>?
    @ObservationIgnored private var voiceOver: NSKeyValueObservation?

    /// Opens the export sheet at its first step, if there is a song. How the last export ended is forgotten here,
    /// not when the sheet closes, as a quit request closes it for a moment and the news must still be there
    /// afterwards.
    func startExport(of model: AppModel) {
        if model.askToExport() { showsExport = true }
    }

    func watch(_ window: NSWindow, model: AppModel) {
        guard self.window == nil else { return }
        self.window = window
        self.model = model
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.acceptsMouseMovedEvents = true
        // Or the first text field would take the keys, and space would type in it.
        DispatchQueue.main.async { window.makeFirstResponder(nil) }

        for (name, isFull) in [(NSWindow.willEnterFullScreenNotification, true),
                               (NSWindow.willExitFullScreenNotification, false)] {
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isFullScreen = isFull
                    self?.stir()
                }
            }
        }
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .mouseMoved, .leftMouseDown, .leftMouseDragged]) {
            [weak self] event in
            self?.take(event) == true ? nil : event
        }
        voiceOver = NSWorkspace.shared.observe(\.isVoiceOverEnabled) { [weak self] _, _ in
            Task { @MainActor in self?.stir() }
        }
    }

    func toggleFullScreen() {
        window?.toggleFullScreen(nil)
    }

    func endEditing() {
        window?.makeFirstResponder(nil)
    }

    /// Something has moved or been pressed. Returns whether it was a key that the window has dealt with.
    private func take(_ event: NSEvent) -> Bool {
        guard let window, event.window === window else { return false }
        stir()
        // A control with keyboard focus, and a text field, keep their keys.
        guard event.type == .keyDown, let model, event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
              !hasKeyboardFocus
        else { return false }
        switch event.keyCode {
        case 49: // Space
            if !event.isARepeat { model.togglePlay() }
        case 123: // Left arrow
            model.skip(by: -5)
        case 124: // Right arrow
            model.skip(by: 5)
        default:
            return false
        }
        return true
    }

    /// Whether a text field or a control has the keys. Neither the window itself nor the picture counts.
    private var hasKeyboardFocus: Bool {
        guard let window, let responder = window.firstResponder else { return false }
        return responder !== window && !(responder is PictureNSView)
    }

    /// Shows the controls, and starts the wait before they go again.
    private func stir() {
        if !showsControls { showsControls = true }
        hiding?.cancel()
        guard isFullScreen else { return }
        hiding = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            hide()
        }
    }

    private func hide() {
        // Never while VoiceOver or the keyboard is using them.
        guard isFullScreen, !showsExport, !NSWorkspace.shared.isVoiceOverEnabled, !hasKeyboardFocus else { return }
        showsControls = false
        NSCursor.setHiddenUntilMouseMoves(true)
    }
}

/// Hands over the window that a view is in.
struct WindowReader: NSViewRepresentable {
    let found: (NSWindow) -> Void

    final class Reader: NSView {
        var found: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { found?(window) }
        }
    }

    func makeNSView(context: Context) -> Reader {
        let view = Reader()
        view.found = found
        return view
    }

    func updateNSView(_ view: Reader, context: Context) {}
}
