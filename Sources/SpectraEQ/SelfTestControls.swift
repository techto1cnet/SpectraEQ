import AppKit
import SpectraEQCore

/// `--self-test <dir> --controls`: operates the front panel with synthetic mouse events and checks
/// that each control changes the setting it should. Points are measured from the top left of the
/// window at its default 1080 × 880 size, so update them when the layout moves.
@MainActor
enum ControlTest {
    /// Returns `true` when every control responded.
    static func run(window: NSWindow, state: AppState) async -> Bool {
        var passed = true
        func check(_ condition: Bool, _ name: String, _ detail: String) {
            print("\(condition ? "PASS" : "FAIL")  \(name)  [\(detail)]")
            if !condition { passed = false }
        }
        func pause(_ seconds: Double = 0.25) async {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
        }
        func post(_ type: NSEvent.EventType, _ point: CGPoint, clicks: Int = 1) async {
            let height = window.contentView?.bounds.height ?? 0
            guard let event = NSEvent.mouseEvent(
                with: type, location: NSPoint(x: point.x, y: height - point.y), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1
            ) else { return }
            NSApp.postEvent(event, atStart: false)
            await pause(0.03)
        }
        func click(_ x: CGFloat, _ y: CGFloat, clicks: Int = 1) async {
            for count in 1...clicks {
                await post(.leftMouseDown, CGPoint(x: x, y: y), clicks: count)
                await post(.leftMouseUp, CGPoint(x: x, y: y), clicks: count)
            }
            await pause()
        }
        func drag(_ x: CGFloat, _ y: CGFloat, toX: CGFloat? = nil, toY: CGFloat) async {
            let end = CGPoint(x: toX ?? x, y: toY)
            await post(.leftMouseDown, CGPoint(x: x, y: y))
            for step in 1...8 {
                let t = CGFloat(step) / 8
                await post(.leftMouseDragged, CGPoint(x: x + (end.x - x) * t, y: y + (end.y - y) * t))
            }
            await post(.leftMouseUp, end)
            await pause()
        }
        var settings: AppSettings { state.settings }
        func number(_ value: Double) -> String { String(format: "%.2f", value) }

        await pause(0.5)

        // The click points below only hold at this size; a short screen can shrink the window.
        let size = window.contentView?.bounds.size ?? .zero
        guard size == CGSize(width: 1_080, height: 880) else {
            print("SKIP  front panel controls  [window is \(Int(size.width)) × \(Int(size.height)), needs 1080 × 880]")
            return true
        }

        // Drags only register in the active app, and macOS may refuse to bring a test run forward.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        await pause(1)
        guard NSApp.isActive, window.isKeyWindow else {
            print("SKIP  front panel controls  [app active: \(NSApp.isActive), key window: \(window.isKeyWindow)]")
            return true
        }

        // Faders.
        var before = settings.bands[0].gainDB
        await click(66, 405)
        check(settings.bands[0].gainDB == before, "clicking a fader leaves its gain alone", number(settings.bands[0].gainDB))
        await drag(66, 441, toY: 405)
        check(settings.bands[0].gainDB > before + 5, "fader drags up", "\(number(before)) → \(number(settings.bands[0].gainDB))")
        before = settings.bands[1].gainDB
        await drag(172, 456, toY: 495)
        check(settings.bands[1].gainDB < before - 5, "fader drags down", "\(number(before)) → \(number(settings.bands[1].gainDB))")
        check(state.selectedBandIndex == 1, "moving a fader selects its band", "band \(state.selectedBandIndex + 1)")

        // Band inspector knobs, acting on band 2.
        var band = settings.bands[1]
        await drag(253, 626, toY: 586)
        check(settings.bands[1].frequency > band.frequency * 2, "frequency knob", "\(number(band.frequency)) → \(number(settings.bands[1].frequency)) Hz")
        band = settings.bands[1]
        await drag(403, 626, toY: 596)
        check(settings.bands[1].gainDB > band.gainDB + 5, "gain knob", "\(number(band.gainDB)) → \(number(settings.bands[1].gainDB)) dB")
        band = settings.bands[1]
        await drag(553, 626, toY: 596)
        check(settings.bands[1].q > band.q, "Q knob", "\(number(band.q)) → \(number(settings.bands[1].q))")
        await click(1029, 627)
        check(settings.bands[1].gainDB == 0, "Reset Band key", "gain \(number(settings.bands[1].gainDB))")

        // Band enable lamp.
        let enabled = settings.bands[2].isEnabled
        await click(278, 563)
        check(settings.bands[2].isEnabled != enabled, "band lamp key", "\(enabled) → \(settings.bands[2].isEnabled)")

        // Output knobs.
        before = settings.preampDB
        await drag(539, 740, toY: 710)
        check(settings.preampDB > before + 4, "preamp knob", "\(number(before)) → \(number(settings.preampDB))")
        check(!settings.autoPreamp, "preamp knob turns Auto off", "auto \(settings.autoPreamp)")
        await click(539, 740, clicks: 2)
        check(settings.preampDB == 0, "preamp double-click reset", number(settings.preampDB))

        before = settings.outputBoostDB
        await drag(774, 740, toY: 770)
        let boost = settings.outputBoostDB
        check(boost < before && boost == boost.rounded(), "output knob steps in whole dB", "\(number(before)) → \(number(boost))")
        await click(774, 740, clicks: 2)
        check(settings.outputBoostDB == OutputBoost.unityDB, "output double-click reset", number(settings.outputBoostDB))

        await drag(1009, 740, toY: 710)
        check(settings.balance > 0.2, "balance knob", number(settings.balance))
        await click(1009, 808)
        check(settings.balance == 0, "Center key", number(settings.balance))

        // Push keys.
        let limiter = settings.limiterEnabled
        await click(752, 808)
        check(settings.limiterEnabled != limiter, "limiter key", "\(limiter) → \(settings.limiterEnabled)")
        let auto = settings.autoPreamp
        await click(539, 809)
        check(settings.autoPreamp != auto, "auto preamp key", "\(auto) → \(settings.autoPreamp)")
        let bypass = settings.isBypassed
        await click(249, 30)
        check(settings.isBypassed != bypass, "bypass key", "\(bypass) → \(settings.isBypassed)")

        // Analyser handle for band 5.
        band = settings.bands[4]
        await click(502, 165)
        check(
            settings.bands[4].frequency == band.frequency && settings.bands[4].gainDB == band.gainDB
                && state.selectedBandIndex == 4,
            "clicking near a handle only selects", "\(number(settings.bands[4].frequency)) Hz, band \(state.selectedBandIndex + 1)"
        )
        await drag(502, 185, toX: 560, toY: 150)
        check(
            settings.bands[4].frequency > band.frequency && settings.bands[4].gainDB > band.gainDB,
            "analyser handle",
            "\(number(band.frequency)) Hz \(number(band.gainDB)) dB → \(number(settings.bands[4].frequency)) Hz \(number(settings.bands[4].gainDB)) dB"
        )

        await click(1036, 30)
        check(state.showsSettings, "Setup key", "\(state.showsSettings)")
        await click(1036, 30)
        check(!state.showsSettings, "Setup key closes", "\(state.showsSettings)")
        return passed
    }
}
