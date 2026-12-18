import Foundation
import Testing
@testable import SpectraEQCore

@Suite struct OutputRoutingTests {
    let wired = OutputRouting.Candidate(uid: "dac", isBluetooth: false)
    let speakers = OutputRouting.Candidate(uid: "speakers", isBluetooth: false)
    let buds = OutputRouting.Candidate(uid: "buds", isBluetooth: true)

    func route(follow: Bool = false, pinned: String? = "dac", auto: Bool = true,
               system: String?, _ devices: [OutputRouting.Candidate]) -> String? {
        OutputRouting.target(followDefault: follow, pinnedUID: pinned, autoBluetooth: auto,
                             defaultUID: system, devices: devices)
    }

    @Test func bluetoothTakesOverAPinnedDeviceAndHandsBack() {
        #expect(route(system: "dac", [wired, speakers]) == "dac")
        #expect(route(system: "buds", [wired, speakers, buds]) == "buds")
        #expect(route(system: "speakers", [wired, speakers]) == "dac")
    }
    @Test func takeoverCanBeDisabled() { #expect(route(auto: false, system: "buds", [wired, buds]) == "dac") }
    @Test func connectedButUnselectedBluetoothIsIgnored() { #expect(route(system: "dac", [wired, buds]) == "dac") }
    @Test func missingPinnedDeviceFallsBack() { #expect(route(system: "speakers", [speakers]) == "speakers") }
    @Test func followsTheDefault() { #expect(route(follow: true, system: "speakers", [wired, speakers]) == "speakers") }
    @Test func noDevices() { #expect(route(system: nil, []) == nil) }
}

@Suite struct ResamplingRingTests {
    /// Simulates two free-running devices and returns the rendered left channel.
    func run(inRate: Double, outRate: Double, drift: Double = 1, seconds: Double = 8,
             frequency: Double = 1_000, channels: Int = 2) -> (out: [Float], ring: ResamplingRing) {
        let inBlock = 480, outBlock = 512
        let latency = max(Double(inBlock), Double(outBlock) * inRate / outRate) * 2
        let ring = ResamplingRing(inputRate: inRate, outputRate: outRate,
                                  latencyFrames: Int(max(latency, inRate * 0.02)))
        var out: [Float] = []
        var produced = 0
        var time = 0.0
        while time < seconds {
            while Double(produced) < time * inRate * drift {
                var block = [Float](repeating: 0, count: inBlock * channels)
                for f in 0..<inBlock {
                    let v = Float(0.5 * sin(2 * .pi * frequency * Double(produced + f) / inRate))
                    for c in 0..<channels { block[f * channels + c] = v }
                }
                ring.write(interleaved: block, frames: inBlock, channels: channels)
                produced += inBlock
            }
            var left = [Float](repeating: 0, count: outBlock), right = left
            ring.mix(left: &left, right: &right, frames: outBlock)
            #expect(left == right)
            out += left
            time += Double(outBlock) / outRate
        }
        return (out, ring)
    }

    func rms(_ x: ArraySlice<Float>) -> Double { (x.reduce(0.0) { $0 + Double($1 * $1) } / Double(x.count)).squareRoot() }

    @Test(arguments: [(16_000.0, 48_000.0), (24_000, 48_000), (44_100, 48_000), (48_000, 192_000), (96_000, 48_000)])
    func convertsWithoutGapsOrLevelChange(rates: (Double, Double)) {
        let (out, ring) = run(inRate: rates.0, outRate: rates.1)
        let tail = out.suffix(Int(rates.1))
        #expect(ring.underruns == 0 && ring.overruns == 0)
        #expect(abs(20 * log10(rms(tail) / (0.5 / 2.0.squareRoot()))) < 0.05)
        // The steepest step a clean tone can make; a click would exceed it.
        let limit = 0.5 * 2 * Double.pi * 1_000 / rates.1 * 1.05
        let a = Array(tail)
        #expect(zip(a, a.dropFirst()).allSatisfy { Double(abs($1 - $0)) < limit })
    }

    @Test(arguments: [0.9995, 1.0005]) func survivesClockDrift(drift: Double) {
        let (_, ring) = run(inRate: 48_000, outRate: 48_000, drift: drift, seconds: 120)
        #expect(ring.underruns == 0 && ring.overruns == 0)
    }

    @Test func rejectsAliasesWhenDownsampling() {
        let (out, _) = run(inRate: 96_000, outRate: 48_000, seconds: 2, frequency: 35_000)
        #expect(rms(out.suffix(24_000)) < 0.5 * 0.001)
    }

    @Test func acceptsMono() {
        #expect(rms(run(inRate: 16_000, outRate: 48_000, seconds: 2, channels: 1).out.suffix(24_000)) > 0.3)
    }

    @Test func recoversAfterTheSourceStops() {
        let ring = ResamplingRing(inputRate: 48_000, outputRate: 48_000, latencyFrames: 1_024)
        let block = [Float](repeating: 0.5, count: 2_048 * 2)
        var l = [Float](repeating: 0, count: 512)
        ring.write(interleaved: block, frames: 2_048, channels: 2)
        for _ in 0..<8 { ring.mix(left: &l, right: nil, frames: 512) }
        #expect(ring.underruns == 1)
        ring.write(interleaved: block, frames: 2_048, channels: 2)
        l = .init(repeating: 0, count: 512)
        ring.mix(left: &l, right: nil, frames: 512)
        #expect(abs(l[300] - 0.5) < 0.01)
    }
}

@Suite struct CrossfadeTests {
    /// Changing a neutral band's shape must not alter the level at any point in the fade.
    @Test func shapeChangeDoesNotSwell() {
        let engine = EQEngine()
        engine.prepare(sampleRate: 48_000, channelCount: 1, maxFrames: 4_096)
        var p = EQParameters(limiterEnabled: false)
        engine.applyImmediately(p)
        p.bands[4].type = .lowShelf
        engine.update(p)
        var x = [Float](repeating: 0.5, count: 4_096)
        engine.process(planar: &x, frames: 4_096, channels: 1)
        #expect(x.allSatisfy { abs($0 - 0.5) < 0.001 })
    }
}
