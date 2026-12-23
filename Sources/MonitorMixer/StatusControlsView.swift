import SwiftUI

@MainActor
struct StatusControlsView: View {
    @ObservedObject var model: AppModel
    let onSettings: () -> Void
    let onRescan: () -> Void
    let onQuit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("MonitorMixer").font(.headline)

            if model.displays.count > 1 {
                Picker("Monitor", selection: Binding(
                    get: { model.selectedID },
                    set: { model.select($0) }
                )) {
                    ForEach(model.displays) { display in
                        Text(display.name).tag(display.id)
                    }
                }
                .labelsHidden()
                .disabled(model.scanning || model.captureOnly)
            } else if let monitor = model.selected {
                Text(monitor.name).font(.subheadline).foregroundStyle(.secondary)
            }

            if let monitor = model.selected {
                statusSlider(
                    title: "Volume",
                    icon: model.isMutedForDisplay ? "speaker.slash.fill" : "speaker.wave.2.fill",
                    value: $model.volumeSliderValue,
                    percent: Int(model.volumeSliderValue.rounded()),
                    disabled: !model.ready || model.scanning || model.captureOnly,
                    onEditingChanged: model.volumeEditingChanged
                )

                if monitor.brightnessPercent != nil {
                    statusSlider(
                        title: "Brightness",
                        icon: "sun.max.fill",
                        value: $model.brightnessSliderValue,
                        percent: Int(model.brightnessSliderValue.rounded()),
                        disabled: !model.ready || model.scanning || model.captureOnly,
                        onEditingChanged: model.brightnessEditingChanged
                    )
                } else {
                    Text("Brightness is not supported by this monitor.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(model.scanning ? "Looking for monitors…" : "No monitor is ready.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()
            statusMenuItem(title: "MonitorMixer Settings…", symbol: "slider.horizontal.3",
                          key: KeyEquivalent(","),
                          shortcut: "⌘,", action: onSettings)
            statusMenuItem(title: "Rescan displays", symbol: "arrow.clockwise",
                          key: KeyEquivalent("r"),
                          shortcut: "⌘R", action: onRescan)
            statusMenuItem(title: "Quit MonitorMixer", symbol: "xmark.circle",
                          key: KeyEquivalent("q"),
                          shortcut: "⌘Q", action: onQuit)
        }
        .padding(16)
        .frame(width: 310)
    }

    private func statusSlider(title: String, icon: String, value: Binding<Double>,
                              percent: Int, disabled: Bool,
                              onEditingChanged: @escaping (Bool) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(title, systemImage: icon)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(percent)%").monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: value, in: 0...100, step: 1,
                   onEditingChanged: onEditingChanged)
                .disabled(disabled)
        }
    }

    private func statusMenuItem(title: String, symbol: String, key: KeyEquivalent, shortcut: String,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).frame(width: 16)
                Text(title)
                Spacer()
                Text(shortcut).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .keyboardShortcut(key, modifiers: .command)
        .padding(.vertical, 2)
    }
}
