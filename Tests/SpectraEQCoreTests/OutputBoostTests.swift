import Foundation
import Testing
@testable import SpectraEQCore

@Suite final class OutputBoostTests {

    @Test func testUnityIsZeroDecibels() {
        XCTAssertEqual(OutputBoost.decibels(forPercent: 100), 0, accuracy: 1e-9)
    }

    @Test func testEachStepIsAnAmplitudeRatio() {
        XCTAssertEqual(OutputBoost.decibels(forPercent: 110), 0.8279, accuracy: 0.001)
        XCTAssertEqual(OutputBoost.decibels(forPercent: 200), 6.0206, accuracy: 0.001)
        XCTAssertEqual(OutputBoost.decibels(forPercent: 50), -6.0206, accuracy: 0.001)
        XCTAssertEqual(OutputBoost.decibels(forPercent: 10), -20, accuracy: 1e-9)
        XCTAssertEqual(OutputBoost.decibels(forPercent: 300), 9.5424, accuracy: 0.001)
    }

    @Test func testValuesSnapToTheTenPercentGrid() {
        XCTAssertEqual(OutputBoost.snapped(104), 100)
        XCTAssertEqual(OutputBoost.snapped(106), 110)
        XCTAssertEqual(OutputBoost.snapped(115), 120)
        XCTAssertEqual(OutputBoost.snapped(100 + 10), 110)
    }

    @Test func testValuesClampToTheSupportedRange() {
        XCTAssertEqual(OutputBoost.snapped(0), OutputBoost.minimumPercent)
        XCTAssertEqual(OutputBoost.snapped(-40), OutputBoost.minimumPercent)
        XCTAssertEqual(OutputBoost.snapped(999), OutputBoost.maximumPercent)
        XCTAssertEqual(OutputBoost.snapped(.nan), OutputBoost.unityPercent)
    }

    @Test func testEveryStepIsReachableFromUnity() {
        var steps: [Double] = []
        var value = OutputBoost.minimumPercent
        while value <= OutputBoost.maximumPercent {
            steps.append(value)
            value += OutputBoost.stepPercent
        }
        XCTAssertEqual(steps.count, 30)
        XCTAssertTrue(steps.contains(OutputBoost.unityPercent))
        for step in steps {
            XCTAssertEqual(OutputBoost.snapped(step), step)
        }
    }

    @Test func testDecibelSettingsMigrateToTheNearestPercent() {
        XCTAssertEqual(OutputBoost.percent(forDecibels: 0), 100)
        XCTAssertEqual(OutputBoost.percent(forDecibels: 6), 200)
        XCTAssertEqual(OutputBoost.percent(forDecibels: -6), 50)
        // Saved boosts above the new ceiling are kept at its limit rather than dropped.
        XCTAssertEqual(OutputBoost.percent(forDecibels: 24), OutputBoost.maximumPercent)
        XCTAssertEqual(OutputBoost.percent(forDecibels: -.infinity), OutputBoost.unityPercent)
    }
}
