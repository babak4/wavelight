import AppKit
import SwiftUI
import WavePlayers

/// Chooses a size and a place for the video, then shows how the export is going.
struct ExportSheet: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Export video")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if case .exporting(let done) = model.state {
                progress(done)
            } else {
                switch model.exportOutcome {
                case .finished(let video): finished(video)
                case .failed(let message): failed(message)
                case nil: choice
                }
            }
            if let notice = model.notice {
                Text(notice)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
        .frame(width: 420)
        // Or Escape would still put the sheet away, and there is no way back to the progress of an export.
        .interactiveDismissDisabled(model.quitNeedsConfirmation)
        .background(WindowReader {
            // Otherwise the sheet would stop the app from quitting, and so from asking about the export.
            $0.preventsApplicationTerminationWhenModal = false
        })
    }

    @ViewBuilder private var choice: some View {
        Picker("Size", selection: $model.exportSize) {
            Text("1080p").tag(VideoSize.hd)
            Text("4K").tag(VideoSize.uhd)
        }
        .pickerStyle(.segmented)
        Text(model.exportSize == .uhd
            ? "3840 × 2160. Takes longer and makes a much larger file."
            : "1920 × 1080. Suits most uploads.")
            .foregroundStyle(.secondary)
        if let missing = AppModel.missingNames(in: model.settings) {
            Text(missing)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        buttons {
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Export…") { chooseFile() }
                .keyboardShortcut(.defaultAction)
                .disabled(model.state != .ready)
        }
    }

    @ViewBuilder private func progress(_ done: Double) -> some View {
        let percent = Int(done * 100)
        ProgressView(value: done)
            .accessibilityLabel("Export progress")
            .accessibilityValue("\(AppModel.perCent(Double(percent) / 100)). \(model.timeLeft ?? "")")
        Text("\(percent)%. \(model.timeLeft ?? "Working out the time left")")
            .monospacedDigit()
            .foregroundStyle(.secondary)
        buttons {
            // Without the Escape key that a Cancel button usually has: one press of it must not lose an export
            // that may have been running for many minutes.
            Button("Cancel") {
                model.cancelExport()
                dismiss()
            }
        }
    }

    @ViewBuilder private func finished(_ video: URL) -> some View {
        Text("“\(video.lastPathComponent)” is ready.")
            .fixedSize(horizontal: false, vertical: true)
        buttons {
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([video])
                dismiss()
            }
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .onExitCommand { dismiss() }
    }

    @ViewBuilder private func failed(_ message: String) -> some View {
        Text(message)
            .fixedSize(horizontal: false, vertical: true)
        buttons {
            Button("Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Try again") { model.dismissExportOutcome() }
                .keyboardShortcut(.defaultAction)
        }
    }

    private func buttons(@ViewBuilder _ content: () -> some View) -> some View {
        HStack {
            Spacer()
            content()
        }
    }

    private func chooseFile() {
        guard let window = NSApp.keyWindow, let song = model.song else { return }
        // The name offered is this song's, so the video must be too, whatever is opened meanwhile.
        let number = model.songNumber
        let title = model.settings.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = AppModel.videoName(
            for: title.isEmpty ? song.url.deletingPathExtension().lastPathComponent : title)
        panel.prompt = "Export"
        panel.beginSheetModal(for: window) { response in
            if response == .OK, let url = panel.url { model.export(to: url, ofSong: number) }
        }
    }
}
