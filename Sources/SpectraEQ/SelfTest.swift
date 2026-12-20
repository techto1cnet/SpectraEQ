import AppKit
import SpectraEQCore
import SwiftUI

/// `SpectraEQ --self-test <dir>`: checks the window and background lifecycle and writes pictures of
/// the interface. It never opens an audio device and never saves settings.
@MainActor
enum SelfTest {
    static func run(delegate: AppDelegate, directory: URL) async {
        var failed = false
        func check(_ condition: Bool, _ name: String) {
            print("\(condition ? "PASS" : "FAIL")  \(name)")
            if !condition { failed = true }
        }
        func wait(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
        func snapshot(_ name: String) {
            guard let view = delegate.window?.contentView,
                  let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: image)
            try? image.representation(using: .png, properties: [:])?
                .write(to: directory.appendingPathComponent(name))
        }

        let state = delegate.state
        delegate.showMainWindow()
        for _ in 0..<50 where state.isLibraryLoading { await wait(0.1) }
        check(state.libraryProfileCount > 8_000, "profile catalogue loads in the app")
        if let profile = state.searchProfiles("HD 600").first { state.apply(profile: profile) }
        // `--theme <id>` lets the screenshots show any theme without changing the user's settings.
        if let flag = CommandLine.arguments.firstIndex(of: "--theme"), flag + 1 < CommandLine.arguments.count {
            state.settings.themeID = CommandLine.arguments[flag + 1]
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--finish"), flag + 1 < CommandLine.arguments.count,
           let finish = Faceplate(rawValue: CommandLine.arguments[flag + 1]) {
            state.settings.faceplate = finish
        }
        state.feedSelfTestAudio()
        await wait(1)
        check(delegate.window?.isVisible == true, "window opens")
        check(state.selectedProfileName.contains("HD 600"), "loaded profile keeps its name")
        check(NSApp.activationPolicy() == .regular, "Dock icon shows while the window is open")
        snapshot("main.png")
        if CommandLine.arguments.contains("--controls"), let window = delegate.window {
            let passed = await ControlTest.run(window: window, state: state)
            snapshot("controls.png")
            fflush(stdout)
            exit(passed && !failed ? 0 : 1)
        }
        state.showsSettings = true
        await wait(0.6)
        snapshot("settings.png")
        state.showsSettings = false

        state.settings.hideDockIconInBackground = true
        delegate.window?.performClose(nil)
        await wait(0.5)
        check(delegate.window == nil, "closing releases the window")
        check(NSApp.isRunning, "app keeps running in the background")
        check(NSApp.activationPolicy() == .accessory, "Dock icon hides in the background")
        check(!state.isMetering, "metering pauses in the background")
        check(NSApp.windows.contains { String(describing: type(of: $0)).contains("StatusBar") },
              "menu bar item is present")

        _ = delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        await wait(0.5)
        check(delegate.window?.isVisible == true, "reopening restores the window")
        check(state.isMetering, "metering resumes")

        delegate.window?.miniaturize(nil)
        await wait(1.5)
        check(delegate.window?.isMiniaturized == true && !state.isMetering, "minimising to the Dock works")

        state.settings.hideDockIconInBackground = false
        delegate.showMainWindow()
        await wait(1)
        delegate.window?.performClose(nil)
        await wait(0.5)
        check(NSApp.activationPolicy() == .regular, "Dock icon can be kept in the background")
        fflush(stdout)
        exit(failed ? 1 : 0)
    }
}
