import Foundation
import Testing

// This package is built with the Command Line Tools, which do not ship XCTest. The suites below are
// therefore driven by swift-testing, and this file provides the handful of XCTest-shaped assertion
// helpers they use so the test bodies read the same way they would in Xcode.

private func report(
    _ message: String,
    _ custom: String,
    _ sourceLocation: SourceLocation
) {
    let text = custom.isEmpty ? message : "\(message) — \(custom)"
    Issue.record(Comment(rawValue: text), sourceLocation: sourceLocation)
}

func XCTFail(
    _ message: String = "",
    sourceLocation: SourceLocation = #_sourceLocation
) {
    report("XCTFail", message, sourceLocation)
}

func XCTAssertTrue(
    _ expression: @autoclosure () throws -> Bool,
    _ message: @autoclosure () -> String = "",
    sourceLocation: SourceLocation = #_sourceLocation
) rethrows {
    if try !expression() { report("expected true", message(), sourceLocation) }
}

func XCTAssertFalse(
    _ expression: @autoclosure () throws -> Bool,
    _ message: @autoclosure () -> String = "",
    sourceLocation: SourceLocation = #_sourceLocation
) rethrows {
    if try expression() { report("expected false", message(), sourceLocation) }
}

func XCTAssertEqual<T: Equatable>(
    _ lhs: @autoclosure () throws -> T,
    _ rhs: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    sourceLocation: SourceLocation = #_sourceLocation
) rethrows {
    let a = try lhs(), b = try rhs()
    if a != b { report("\(a) != \(b)", message(), sourceLocation) }
}

func XCTAssertNotEqual<T: Equatable>(
    _ lhs: @autoclosure () throws -> T,
    _ rhs: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    sourceLocation: SourceLocation = #_sourceLocation
) rethrows {
    let a = try lhs(), b = try rhs()
    if a == b { report("\(a) == \(b)", message(), sourceLocation) }
}

func XCTAssertEqual<T: FloatingPoint>(
    _ lhs: @autoclosure () throws -> T,
    _ rhs: @autoclosure () throws -> T,
    accuracy: T,
    _ message: @autoclosure () -> String = "",
    sourceLocation: SourceLocation = #_sourceLocation
) rethrows {
    let a = try lhs(), b = try rhs()
    guard a.isFinite, b.isFinite else {
        report("non-finite comparison \(a) vs \(b)", message(), sourceLocation)
        return
    }
    if abs(a - b) > accuracy {
        report("\(a) differs from \(b) by more than \(accuracy)", message(), sourceLocation)
    }
}

func XCTAssertNotEqual<T: FloatingPoint>(
    _ lhs: @autoclosure () throws -> T,
    _ rhs: @autoclosure () throws -> T,
    accuracy: T,
    _ message: @autoclosure () -> String = "",
    sourceLocation: SourceLocation = #_sourceLocation
) rethrows {
    let a = try lhs(), b = try rhs()
    if abs(a - b) <= accuracy {
        report("\(a) is within \(accuracy) of \(b)", message(), sourceLocation)
    }
}

func XCTAssertNil(
    _ expression: @autoclosure () throws -> Any?,
    _ message: @autoclosure () -> String = "",
    sourceLocation: SourceLocation = #_sourceLocation
) rethrows {
    if let value = try expression() { report("expected nil, got \(value)", message(), sourceLocation) }
}

func XCTAssertNotNil(
    _ expression: @autoclosure () throws -> Any?,
    _ message: @autoclosure () -> String = "",
    sourceLocation: SourceLocation = #_sourceLocation
) rethrows {
    if try expression() == nil { report("expected a value, got nil", message(), sourceLocation) }
}

func XCTAssertGreaterThan<T: Comparable>(
    _ lhs: @autoclosure () throws -> T,
    _ rhs: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    sourceLocation: SourceLocation = #_sourceLocation
) rethrows {
    let a = try lhs(), b = try rhs()
    if !(a > b) { report("\(a) is not greater than \(b)", message(), sourceLocation) }
}

func XCTAssertGreaterThanOrEqual<T: Comparable>(
    _ lhs: @autoclosure () throws -> T,
    _ rhs: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    sourceLocation: SourceLocation = #_sourceLocation
) rethrows {
    let a = try lhs(), b = try rhs()
    if !(a >= b) { report("\(a) is less than \(b)", message(), sourceLocation) }
}

func XCTAssertLessThan<T: Comparable>(
    _ lhs: @autoclosure () throws -> T,
    _ rhs: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    sourceLocation: SourceLocation = #_sourceLocation
) rethrows {
    let a = try lhs(), b = try rhs()
    if !(a < b) { report("\(a) is not less than \(b)", message(), sourceLocation) }
}

func XCTAssertLessThanOrEqual<T: Comparable>(
    _ lhs: @autoclosure () throws -> T,
    _ rhs: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    sourceLocation: SourceLocation = #_sourceLocation
) rethrows {
    let a = try lhs(), b = try rhs()
    if !(a <= b) { report("\(a) is greater than \(b)", message(), sourceLocation) }
}

func XCTAssertThrowsError<T>(
    _ expression: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    sourceLocation: SourceLocation = #_sourceLocation,
    _ errorHandler: (any Error) -> Void = { _ in }
) {
    do {
        _ = try expression()
        report("expected an error to be thrown", message(), sourceLocation)
    } catch {
        errorHandler(error)
    }
}

func XCTAssertNoThrow<T>(
    _ expression: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    sourceLocation: SourceLocation = #_sourceLocation
) {
    do {
        _ = try expression()
    } catch {
        report("unexpected error \(error)", message(), sourceLocation)
    }
}
