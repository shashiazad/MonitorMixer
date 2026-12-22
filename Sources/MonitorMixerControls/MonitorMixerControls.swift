import AppIntents
import SwiftUI
import WidgetKit

@available(macOS 26.0, *)
@main
struct MonitorMixerControls: WidgetBundle {
    var body: some Widget {
        MonitorMixerVolumeSettingsControl()
        MonitorMixerBrightnessSettingsControl()
    }
}

@available(macOS 26.0, *)
struct MonitorMixerVolumeSettingsControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "org.monitormixer.MonitorMixer.VolumeSettings") {
            ControlWidgetButton(action: OpenURLIntent(URL(string: "monitormixer://settings")!)) {
                Label("Volume Settings", systemImage: "speaker.wave.2")
            }
        }
        .displayName("MonitorMixer Volume Settings")
        .description("Open MonitorMixer volume settings")
    }
}

@available(macOS 26.0, *)
struct MonitorMixerBrightnessSettingsControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "org.monitormixer.MonitorMixer.BrightnessSettings") {
            ControlWidgetButton(action: OpenURLIntent(URL(string: "monitormixer://settings")!)) {
                Label("Brightness Settings", systemImage: "sun.max")
            }
        }
        .displayName("MonitorMixer Brightness Settings")
        .description("Open MonitorMixer brightness settings")
    }
}
