import Foundation

/// Hand-tuned presets that ship with the app, independent of the AutoEq catalogue.
public enum BuiltInPresets {
    public static let all: [EQProfile] = [
        .flat,
        make(
            id: "builtin.bass-boost",
            name: "Bass Boost",
            category: "Tone",
            notes: "Low shelf lift for headphones that roll off in the sub-bass.",
            bands: [
                band(.lowShelf, 70, 6.0, 0.70),
                band(.peak, 120, 2.5, 1.00),
                band(.peak, 250, -1.0, 1.20),
                band(.peak, 1000, 0, 1.41, enabled: false),
                band(.peak, 3000, 0, 1.41, enabled: false),
            ]
        ),
        make(
            id: "builtin.bass-reduction",
            name: "Bass Reduction",
            category: "Tone",
            notes: "Tightens boomy rooms and bass-heavy speakers.",
            bands: [
                band(.lowShelf, 90, -5.0, 0.70),
                band(.peak, 180, -2.5, 1.20),
                band(.peak, 2500, 1.0, 1.00),
            ]
        ),
        make(
            id: "builtin.loudness",
            name: "Loudness Curve",
            category: "Tone",
            notes: "Equal-loudness smile for quiet listening.",
            bands: [
                band(.lowShelf, 70, 6.0, 0.70),
                band(.peak, 350, -1.5, 1.00),
                band(.peak, 1200, -2.5, 0.90),
                band(.peak, 4000, 1.0, 1.20),
                band(.highShelf, 9000, 4.5, 0.70),
            ]
        ),
        make(
            id: "builtin.vocal-clarity",
            name: "Vocal Clarity",
            category: "Tone",
            notes: "Pulls mud out of the low mids and lifts diction.",
            bands: [
                band(.highPass, 45, 0, 0.70),
                band(.peak, 300, -3.0, 1.10),
                band(.peak, 900, -1.0, 1.40),
                band(.peak, 2600, 3.5, 1.10),
                band(.peak, 5200, 2.0, 1.60),
                band(.highShelf, 11000, 1.5, 0.70),
            ]
        ),
        make(
            id: "builtin.speech",
            name: "Speech / Podcast",
            category: "Utility",
            notes: "Band-limits to the voice range and tames sibilance.",
            bands: [
                band(.highPass, 80, 0, 0.70),
                band(.peak, 220, -2.5, 1.20),
                band(.peak, 1800, 2.0, 1.00),
                band(.peak, 3200, 3.0, 1.20),
                band(.peak, 7000, -3.0, 3.00),
                band(.lowPass, 14000, 0, 0.70),
            ]
        ),
        make(
            id: "builtin.treble-boost",
            name: "Treble Boost",
            category: "Tone",
            notes: "Air and detail lift for dark-sounding gear.",
            bands: [
                band(.peak, 4500, 2.0, 1.20),
                band(.peak, 8000, 3.0, 1.00),
                band(.highShelf, 12000, 4.0, 0.70),
            ]
        ),
        make(
            id: "builtin.warm",
            name: "Warm & Smooth",
            category: "Tone",
            notes: "Adds body, softens upper-mid glare.",
            bands: [
                band(.lowShelf, 130, 3.0, 0.70),
                band(.peak, 400, 1.0, 1.00),
                band(.peak, 3200, -2.5, 1.20),
                band(.highShelf, 9000, -2.0, 0.70),
            ]
        ),
        make(
            id: "builtin.small-speakers",
            name: "Small Speakers",
            category: "Utility",
            notes: "Compensates for laptop and phone drivers with no real bass.",
            bands: [
                band(.highPass, 110, 0, 0.70),
                band(.peak, 200, 3.5, 1.10),
                band(.peak, 420, 2.0, 1.30),
                band(.peak, 1500, -1.5, 1.20),
                band(.peak, 3800, -3.0, 1.60),
                band(.peak, 7000, 2.0, 1.40),
            ]
        ),
        make(
            id: "builtin.footsteps",
            name: "Game Positional",
            category: "Utility",
            notes: "Emphasises the footstep and cue band, trims rumble.",
            bands: [
                band(.lowShelf, 90, -4.0, 0.70),
                band(.peak, 600, -2.0, 1.20),
                band(.peak, 2200, 2.0, 1.20),
                band(.peak, 4800, 5.0, 1.40),
                band(.peak, 7500, 3.0, 1.60),
            ]
        ),
        make(
            id: "builtin.harman-tilt",
            name: "Harman Tilt",
            category: "Target",
            notes: "Generic Harman-like bass lift plus gentle treble tilt.",
            bands: [
                band(.lowShelf, 105, 5.0, 0.70),
                band(.peak, 280, -1.5, 1.00),
                band(.peak, 1100, -1.0, 1.20),
                band(.peak, 2800, 2.5, 1.30),
                band(.peak, 5500, -2.0, 2.00),
                band(.highShelf, 10000, 1.5, 0.70),
            ]
        ),
    ]

    private static func band(
        _ type: FilterType,
        _ frequency: Double,
        _ gainDB: Double,
        _ q: Double,
        enabled: Bool = true
    ) -> EQBand {
        EQBand(isEnabled: enabled, type: type, frequency: frequency, gainDB: gainDB, q: q)
    }

    /// Fills to the engine's band count and derives a preamp that prevents clipping.
    private static func make(
        id: String,
        name: String,
        category: String,
        notes: String,
        bands: [EQBand]
    ) -> EQProfile {
        let padded = EQParameters.normalised(bands)
        return EQProfile(
            id: id,
            name: name,
            category: category,
            origin: .builtIn,
            preampDB: EQEngine.suggestedPreampDB(for: padded),
            bands: padded,
            notes: notes
        )
    }
}
