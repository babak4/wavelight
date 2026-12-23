import SwiftUI
import WavePlayers
import WaveScene

/// The title, artist name, font and sliders, with the button that exports.
struct SettingsPanel: View {
    @Bindable var model: AppModel
    let window: WindowState

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    field("Song") {
                        TextField("Song title", text: $model.settings.title)
                            .accessibilityLabel("Song title")
                            .disabled(model.song == nil)
                    }
                    field("Artist") {
                        TextField("Artist name", text: $model.settings.artist)
                            .accessibilityLabel("Artist name")
                    }
                    field("Font") { fontPicker }
                    slider("Artist name strength", $model.settings.artistStrength,
                           in: AppModel.artistStrengthRange, step: 0.05,
                           shown: model.settings.artistStrength.formatted(.percent.precision(.fractionLength(0))),
                           spoken: "\(Int((model.settings.artistStrength * 100).rounded())) per cent")
                    slider("How long shapes linger", $model.settings.linger,
                           in: AppModel.lingerRange, step: 0.1,
                           shown: "\(seconds) s", spoken: "\(seconds) seconds")
                    slider("Note detail", $model.settings.noteDetail, in: 0...1, step: 0.05,
                           shown: model.settings.noteDetail.formatted(.percent.precision(.fractionLength(0))),
                           spoken: "\(Int((model.settings.noteDetail * 100).rounded())) per cent")
                        .help("Low shows only clear notes; high shows more")
                }
                .textFieldStyle(.roundedBorder)
                // Return and Escape give the keys back to the player.
                .onSubmit { window.endEditing() }
                .onExitCommand { window.endEditing() }
                .padding(16)
            }
            Button {
                window.startExport(of: model)
            } label: {
                Text("Export video…").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.action)
            .controlSize(.large)
            .disabled(model.state != .ready)
            .help("Export video (⌘E)")
            .padding(16)
        }
    }

    private var seconds: String {
        model.settings.linger.formatted(.number.precision(.fractionLength(1)))
    }

    private var fontPicker: some View {
        let chosen = model.settings.fontName
        return Picker("Font", selection: $model.settings.fontName) {
            ForEach(SceneFonts.bundled, id: \.self) { name in
                Text(SceneFonts.displayName(of: name)).tag(name)
            }
            Divider()
            ForEach(InstalledFont.all) { font in
                Text(font.family).tag(font.name)
            }
            // A remembered font that has since gone, or is not the plain face of its family.
            if !SceneFonts.bundled.contains(chosen), !InstalledFont.all.contains(where: { $0.name == chosen }) {
                Text(chosen).tag(chosen)
            }
        }
        .labelsHidden()
    }

    private func field(_ label: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            content()
        }
    }

    /// A slider that moves in steps, without the row of tick marks that a stepped one has.
    private func slider(
        _ label: String, _ value: Binding<Double>, in range: ClosedRange<Double>, step: Double,
        shown: String, spoken: String
    ) -> some View {
        func set(_ new: Double) {
            let stepped = min(max((new / step).rounded() * step, range.lowerBound), range.upperBound)
            if stepped != value.wrappedValue { value.wrappedValue = stepped }
        }
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                Spacer()
                Text(shown).monospacedDigit()
            }
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
            Slider(value: Binding(get: { value.wrappedValue }, set: set), in: range) { Text(label) }
                .labelsHidden()
                .accessibilityValue(spoken)
        }
    }
}
