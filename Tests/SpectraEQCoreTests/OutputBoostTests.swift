import Foundation
import Testing
@testable import SpectraEQCore

@Suite final class OutputBoostTests {

    @Test func testUnityIsZeroDecibels() {
        XCTAssertEqual(OutputBoost.unityDB, 0)
        XCTAssertEqual(OutputBoost.snapped(0), 0)
    }

    @Test func testValuesSnapToWholeDecibels() {
        XCTAssertEqual(OutputBoost.snapped(2.4), 2)
        XCTAssertEqual(OutputBoost.snapped(2.6), 3)
        XCTAssertEqual(OutputBoost.snapped(-2.6), -3)
        XCTAssertEqual(OutputBoost.snapped(6), 6)
    }

    @Test func testValuesClampToTheSupportedRange() {
        XCTAssertEqual(OutputBoost.snapped(-99), OutputBoost.minimumDB)
        XCTAssertEqual(OutputBoost.snapped(99), OutputBoost.maximumDB)
        XCTAssertEqual(OutputBoost.snapped(.nan), OutputBoost.unityDB)
        XCTAssertEqual(OutputBoost.snapped(.infinity), OutputBoost.unityDB)
    }

    @Test func testEveryStepIsReachableFromUnity() {
        var steps: [Double] = []
        var value = OutputBoost.minimumDB
        while value <= OutputBoost.maximumDB {
            steps.append(value)
            value += OutputBoost.stepDB
        }
        XCTAssertEqual(steps.count, 55)
        XCTAssertTrue(steps.contains(OutputBoost.unityDB))
        for step in steps {
            XCTAssertEqual(OutputBoost.snapped(step), step)
        }
    }

    @Test func testPercentSettingsMigrateToTheNearestDecibel() {
        XCTAssertEqual(OutputBoost.decibels(forLegacyPercent: 100), 0)
        XCTAssertEqual(OutputBoost.decibels(forLegacyPercent: 200), 6)
        XCTAssertEqual(OutputBoost.decibels(forLegacyPercent: 50), -6)
        XCTAssertEqual(OutputBoost.decibels(forLegacyPercent: 150), 4)
        XCTAssertEqual(OutputBoost.decibels(forLegacyPercent: 300), 10)
        XCTAssertEqual(OutputBoost.decibels(forLegacyPercent: 0), 0)
        XCTAssertEqual(OutputBoost.decibels(forLegacyPercent: .nan), 0)
    }
}
