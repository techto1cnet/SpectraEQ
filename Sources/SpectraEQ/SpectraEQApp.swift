import AppKit
import SwiftUI
import SpectraEQCore

@main
struct SpectraEQApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        // The main window is owned by `AppDelegate`, so it can be closed and rebuilt while the
        // equaliser keeps running behind this menu bar item.
        MenuBarExtra {
            MenuBarContent(state: delegate.state, openWindow: delegate.showMainWindow)
        } label: {
            MenuBarLabel(state: delegate.state)
        }
        .menuBarExtraStyle(.menu)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open SpectraEQ Window") { delegate.showMainWindow() }
                    .keyboardShortcut("0", modifiers: [.command])
            }
            CommandMenu("Equaliser") { EqualiserCommands(state: delegate.state) }
            CommandGroup(replacing: .help) {
                Button("About the AutoEq Profiles") {
                    NSWorkspace.shared.open(URL(string: "https://github.com/jaakkopasanen/AutoEq")!)
                }
            }
        }
    }
}

private struct EqualiserCommands: View {
    @ObservedObject var state: AppState

    var body: some View {
        Button(state.engineState.isRunning ? "Stop Equalising" : "Start Equalising") { state.toggleEngine() }
            .keyboardShortcut("e", modifiers: [.command])
        Toggle("Bypass", isOn: $state.settings.isBypassed)
            .keyboardShortcut("b", modifiers: [.command])
        Divider()
        Button("Reset to Flat") { state.resetBands() }
            .keyboardShortcut("r", modifiers: [.command, .shift])
        Button("Recalculate Preamp") { state.recalculatePreamp() }
        Divider()
        Button("Refresh Audio Devices") { state.refreshDevices() }
    }
}

/// Owns the app state and the main window, and tears the audio path down on quit so system audio
/// returns to its normal route.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let state: AppState
    private(set) var window: NSWindow?
    private let selfTestDirectory: String?

    override init() {
        let arguments = CommandLine.arguments
        if let flag = arguments.firstIndex(of: "--self-test"), flag + 1 < arguments.count {
            selfTestDirectory = arguments[flag + 1]
        } else {
            selfTestDirectory = nil
        }
        state = AppState(isSelfTest: selfTestDirectory != nil)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let selfTestDirectory {
            Task { await SelfTest.run(delegate: self, directory: URL(fileURLWithPath: selfTestDirectory)) }
        } else if state.settings.openWindowOnLaunch {
            showMainWindow()
        } else {
            updateDockIcon()
        }
    }

    func showMainWindow() {
        NSApp.setActivationPolicy(.regular)
        if window == nil {
            let created = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1_080, height: 880),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered, defer: false
            )
            created.title = "SpectraEQ"
            created.isReleasedWhenClosed = false
            created.delegate = self
            created.contentViewController = NSHostingController(
                rootView: ContentView().environmentObject(state).environmentObject(state.meter)
            )
            created.setContentSize(NSSize(width: 1_080, height: 880))
            created.initialFirstResponder = created.contentView
            created.center()
            if selfTestDirectory == nil { created.setFrameAutosaveName("SpectraEQMain") }
            window = created
        }
        state.setWindowVisible(true)
        window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil)
        // Otherwise the first band's frequency field takes focus and its selection hides the
        // value behind a highlight block, and the next click anywhere is spent ending that edit.
        // After the run loop turn, so it also undoes the focus SwiftUI takes once it has laid out.
        DispatchQueue.main.async { [weak window] in
            window?.makeFirstResponder(window?.contentView)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Discards the window so nothing is drawn while the app runs in the background.
    func windowWillClose(_ notification: Notification) {
        state.setWindowVisible(false)
        window?.delegate = nil
        window = nil
        // After AppKit has finished closing, otherwise the Dock tile can linger.
        DispatchQueue.main.async { self.updateDockIcon() }
    }

    func windowDidMiniaturize(_ notification: Notification) { state.setWindowVisible(false) }
    func windowDidDeminiaturize(_ notification: Notification) { state.setWindowVisible(true) }

    private func updateDockIcon() {
        guard window == nil else { return }
        NSApp.setActivationPolicy(state.settings.hideDockIconInBackground ? .accessory : .regular)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Clicking the Dock icon, or opening the app again, brings the window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showMainWindow()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) { state.shutdown() }
}
