import Foundation
import SpectraEQCore

/// Drives the two spectrum curves.
///
/// Deliberately *not* an `ObservableObject`: the analyser view redraws from a `TimelineView`, so
/// publishing 60 changes a second would churn SwiftUI's diffing for no benefit.
final class SpectrumViewModel {
    let pre: SpectrumProcessor
    let post: SpectrumProcessor

    private let preFeed: AnalyzerFeed
    private let postFeed: AnalyzerFeed
    private var lastTimestamp: Date?

    init(
        preFeed: AnalyzerFeed,
        postFeed: AnalyzerFeed,
        configuration: SpectrumProcessor.Configuration,
        sampleRate: Double
    ) {
        self.preFeed = preFeed
        self.postFeed = postFeed
        pre = SpectrumProcessor(configuration: configuration, sampleRate: sampleRate)
        post = SpectrumProcessor(configuration: configuration, sampleRate: sampleRate)
    }

    var bandCount: Int { post.bandCount }
    var centerFrequencies: [Double] { post.centerFrequencies }

    func update(configuration: SpectrumProcessor.Configuration) {
        pre.update(configuration: configuration)
        post.update(configuration: configuration)
    }

    func update(sampleRate: Double) {
        pre.update(sampleRate: sampleRate)
        post.update(sampleRate: sampleRate)
    }

    func clear() {
        pre.clear()
        post.clear()
        lastTimestamp = nil
    }

    /// Advances both analysers. Call once per rendered frame.
    func tick(at date: Date) {
        let delta: Double
        if let lastTimestamp {
            // Clamp so a stalled or backgrounded window does not produce a huge decay step.
            delta = min(max(date.timeIntervalSince(lastTimestamp), 1.0 / 240.0), 0.25)
        } else {
            delta = 1.0 / 60.0
        }
        lastTimestamp = date
        pre.process(feed: preFeed, deltaTime: delta)
        post.process(feed: postFeed, deltaTime: delta)
    }
}
