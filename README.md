# SpectraEQ

A system-wide parametric equaliser for macOS, with a ten-band PEQ, output boost, pre/post spectrum
analysis, the full AutoEq headphone catalogue, and no kernel extension or virtual audio driver to
install.

![MIT licensed](https://img.shields.io/badge/license-MIT-blue)

---

## What it does

| | |
|---|---|
| **System-wide** | Captures everything your Mac plays with a Core Audio process tap, equalises it, and renders the result to your output device. No driver install, no reboot. |
| **10-band parametric EQ** | Peak, low/high shelf, low/high pass, band pass, notch and all-pass, each with frequency, gain and Q. |
| **20 Hz – 20 kHz** | Every band's centre frequency is constrained to the audible range (and kept below Nyquist). |
| **Output boost** | Independent preamp, and an output level in 1 dB steps from -30 dB to +24 dB, where 0 dB is unchanged. An optional soft-knee limiter stops a boost from clipping. |
| **Balance** | A knob shifts level between the left and right channels: the channel it leans away from is attenuated, the other stays at its own level. Has no effect on a mono output. |
| **AutoEq profiles** | 8,850 headphone and IEM corrections from [AutoEq](https://github.com/jaakkopasanen/AutoEq), bundled and searchable. |
| **Import / export** | Reads and writes Equalizer APO / AutoEq `ParametricEQ.txt`. Also imports `GraphicEQ.txt` and fits it to ten bands. |
| **Spectrum analyser** | Simultaneous pre-EQ and post-EQ curves, six drawing styles, four FFT windows, five resolutions. |
| **Front panel** | Styled as vintage hi-fi hardware: silver, champagne or black brushed faceplate, knobs, faders and needle meters. Drag a knob up or down (Shift for fine steps); double-click to reset. |
| **Themes** | Sixteen colour sets for the analyser display, including Amber Dial: eight single-hue themes, the red **Parola** theme, three multicolour palettes (Prism, Aurora, Sunset), and a red/orange/yellow family (Ember, Wildfire, Citrus). |
| **Audio format** | Pick the hardware sample rate and bit depth; the computed PCM bit rate is shown for each option. |

## Requirements

* macOS 14.2 or later (the process-tap API this is built on was introduced in 14.2)
* Apple silicon or Intel

On first launch macOS asks for permission to record system audio. That permission is what lets
SpectraEQ read the audio stream it equalises. Microphone permission is requested only if you choose
an input source.

## Install

Download `SpectraEQ-1.4.3.dmg` from the
[Releases page](https://github.com/techto1cnet/SpectraEQ/releases), open it and drag **SpectraEQ** to **Applications**.

The build is signed ad-hoc rather than with a Developer ID, so Gatekeeper will not open it on the
first double-click. Right-click the app and choose **Open**, then confirm — or clear the quarantine
flag:

```sh
xattr -dr com.apple.quarantine /Applications/SpectraEQ.app
```

## Using it

1. Press **Start**. The badge turns on and system audio begins flowing through the equaliser.
2. Drag the numbered handles on the curve to set frequency and gain, or type exact values in the
   band inspector. Q is set per band in the inspector.
3. Choose a headphone profile from the browser — type a model name to search all 8,850.
4. **Bypass** (⌘B) compares processed against unprocessed without stopping the engine.

Quitting SpectraEQ removes the tap and returns audio to its normal path. If the app is force-quit
or crashes, the tap dies with the process and audio returns by itself.

### Running in the background

Closing the window leaves the equaliser running behind its menu bar icon, which has start/stop,
bypass, presets, output and input selection, and **Quit**. The yellow button minimises to the Dock as
usual. Settings has options to keep the Dock icon, open at login, and launch without the window.

### Bluetooth

* **Headphones and speakers.** When a Bluetooth device becomes the Mac's output, SpectraEQ moves to
  it, even if you pinned another device, and moves back when it disconnects. Turn this off in
  Settings.
* **Bluetooth sources.** Settings > Input source mixes an input device with the system audio ahead of
  the equaliser. It lists any device macOS presents as an audio input, Bluetooth first. macOS does not
  generally act as a Bluetooth speaker for phones, so a phone normally will not appear there; use
  AirPlay to the Mac instead, which plays as system audio.
* **Exclusive mode.** The checkbox beside the input source takes that device for SpectraEQ alone
  while it equalises, so other apps cannot use it, and releases it when the engine stops. If macOS
  refuses (another app already holds the device), the source is shared instead and the window says so.
* Choosing a headset's own microphone makes macOS drop that headset to call quality.

### Keyboard

| Shortcut | Action |
|---|---|
| ⌘E | Start / stop equalising |
| ⌘B | Bypass |
| ⌘0 | Open the window |
| ⇧⌘R | Reset to flat |

## How it works

```
   all other processes
            │
            ▼
   ┌──────────────────┐   muted-when-tapped
   │  Core Audio tap  │───────────────────────► (dry path silenced)
   └────────┬─────────┘
            │ 32-bit float, stereo
            ▼
   ┌──────────────────┐
   │  private         │   IOProc
   │  aggregate       │──────────► de-interleave ──► 10× biquad ──► preamp
   │  device          │                                            + boost
   └────────┬─────────┘                                            + limiter
            │                                                          │
            ▼                                                          ▼
     output hardware ◄──────────── interleave ◄────────────────────────┘
```

* The tap is **private** and **global**, excluding SpectraEQ's own process so the render path cannot
  feed back into itself.
* `CATapMutedWhenTapped` silences the original audio only while SpectraEQ is reading, so you hear
  the processed copy and nothing else.
* The aggregate device is private too, so it never appears in Sound Settings.
* Filters are Audio EQ Cookbook biquads in transposed direct form II, computed in double precision.
  Frequency, gain and Q are exponentially smoothed and the coefficients are **redesigned** every 32
  samples rather than interpolated, so every intermediate filter is a valid, stable design. Discrete
  changes — switching a filter's shape, for example — are crossfaded over 20 ms on a
  second filter chain.

## Building from source

Requires the Xcode Command Line Tools (no full Xcode needed).

```sh
Scripts/build_app.sh
```

That runs the unit tests, builds release binaries, assembles `SpectraEQ.app`, signs it, runs the
packaged verification tool and produces the `.dmg` — all in `build/`.

By default the build skips the live engine check, because it interrupts whatever is playing. Set
`VERIFY_LIVE=1` to include it.

Useful flags: `--skip-tests`, `--skip-verify`, `--no-dmg`.

### Project layout

```
Sources/SpectraEQCore/    DSP, profile parsing, analyser, themes — no Core Audio, no UI
Sources/SpectraEQAudio/   Core Audio HAL access, shared by the app and the verifier
Sources/SpectraEQ/        SwiftUI application
Sources/SpectraEQVerify/  End-to-end verification CLI
Tests/SpectraEQCoreTests/ 159 unit tests
Resources/AutoEq.speqpack The bundled profile catalogue
```

### Tests and verification

```sh
swift test --disable-xctest          # 159 unit tests
build/SpectraEQ.app/Contents/MacOS/spectraeq-verify   # end-to-end checks
build/SpectraEQ.app/Contents/MacOS/SpectraEQ --self-test /tmp   # window and background checks
build/SpectraEQ.app/Contents/MacOS/SpectraEQ --self-test /tmp --controls   # drag and click the front panel
```

`spectraeq-verify` measures what the shipped build actually does rather than asserting on internals:
it drives an impulse through the engine and compares the FFT of the result against the closed-form
transfer function, checks absolute analyser calibration against known-amplitude tones, validates
every one of the 8,850 bundled profiles for band count, range and filter stability, round-trips a
sample of them through the text exporter, benchmarks real-time cost, creates and destroys a real tap
and aggregate device, and finally starts the whole engine on your default output for about a second
and a half to confirm the render callback is actually moving audio.

That last section briefly routes your system audio through the equaliser. Pass `--no-engine` to skip
it, or `--no-audio` to skip every Core Audio check.

### Refreshing the AutoEq catalogue

```sh
git clone --depth 1 --filter=blob:none --sparse https://github.com/jaakkopasanen/AutoEq.git
cd AutoEq && git sparse-checkout set --no-cone '/results/**/*ParametricEQ.txt' && git checkout
cd .. && Scripts/build_profile_pack.sh AutoEq Resources/AutoEq.speqpack
```

## Profile format

SpectraEQ reads and writes the Equalizer APO dialect AutoEq publishes:

```
Preamp: -6.0 dB
Filter 1: ON LSC Fc 105 Hz Gain 2.4 dB Q 0.70
Filter 2: ON PK Fc 187 Hz Gain -2.9 dB Q 0.18
...
```

Supported tokens: `PK`/`PEQ`, `LSC`/`LS`, `HSC`/`HS`, `LPQ`/`LP`, `HPQ`/`HP`, `BP`, `NO`, `AP`,
plus `OFF None` placeholders, fixed-slope `LS 6dB` spellings, comments and stray metadata lines.
Files with more than ten filters are reduced to the ten most significant.

## Licence

MIT — see [LICENSE](LICENSE).

The bundled headphone corrections come from the [AutoEq](https://github.com/jaakkopasanen/AutoEq)
project, which is MIT licensed. The underlying measurements belong to their respective measurers,
credited in each profile's category (oratory1990, crinacle, Rtings, Innerfidelity and others).
