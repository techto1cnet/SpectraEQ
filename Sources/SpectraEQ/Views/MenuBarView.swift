import SwiftUI
import SpectraEQCore

struct MenuBarLabel: View {
    @ObservedObject var state: AppState

    var body: some View {
        Image(systemName: state.engineState.isRunning && !state.settings.isBypassed
            ? "slider.vertical.3" : "slider.horizontal.below.rectangle")
            .accessibilityLabel(state.engineState.isRunning ? "SpectraEQ, running" : "SpectraEQ, stopped")
    }
}

/// The menu shown from the menu bar; everything needed without opening the window.
struct MenuBarContent: View {
    @ObservedObject var state: AppState
    var openWindow: () -> Void

    var body: some View {
        Text("\(state.engineState.description) · \(state.selectedProfileName)")
        if let device = state.activeDevice {
            Text("Output: \(device.displayName)\(device.isBluetooth ? " (Bluetooth)" : "")")
        }
        if let error = state.errorMessage { Text(error) }
        Divider()

        Button(state.engineState.isRunning ? "Stop Equalising" : "Start Equalising") { state.toggleEngine() }
        Toggle("Bypass", isOn: $state.settings.isBypassed)

        Menu("Presets") {
            ForEach(state.profileGroups.filter { ["Built-in", "My Presets", "Imported"].contains($0.title) }) { group in
                Section(group.title) {
                    ForEach(group.profiles) { profile in
                        Button(profile.name) { state.apply(profile: profile) }
                    }
                }
            }
        }
        Picker("Output", selection: Binding(
            get: { state.settings.followSystemDefaultDevice ? nil : state.settings.outputDeviceUID },
            set: { state.selectDevice(uid: $0) }
        )) { OutputDeviceOptions(state: state) }
        Picker("Input Source", selection: Binding(
            get: { state.settings.inputSourceUID },
            set: { state.selectInputSource(uid: $0) }
        )) { InputSourceOptions(state: state) }

        Divider()
        Button("Open SpectraEQ…", action: openWindow)
        Button("Quit SpectraEQ") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

struct OutputDeviceOptions: View {
    @ObservedObject var state: AppState

    var body: some View {
        Text("System Default").tag(String?.none)
        ForEach(state.devices) { device in
            Text(device.displayName + (device.isBluetooth ? " (Bluetooth)" : "")).tag(String?.some(device.uid))
        }
        if let uid = state.settings.outputDeviceUID, !state.devices.contains(where: { $0.uid == uid }) {
            Text("Selected device (not connected)").tag(String?.some(uid))
        }
    }
}

struct InputSourceOptions: View {
    @ObservedObject var state: AppState

    var body: some View {
        Text("None").tag(String?.none)
        ForEach(state.inputDevices) { device in
            Text(device.displayName + (device.isBluetooth ? " (Bluetooth)" : "")).tag(String?.some(device.uid))
        }
        if let uid = state.settings.inputSourceUID, !state.inputDevices.contains(where: { $0.uid == uid }) {
            Text("Selected source (not connected)").tag(String?.some(uid))
        }
    }
}
