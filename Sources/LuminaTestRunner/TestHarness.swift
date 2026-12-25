import Foundation

// MARK: - Assertion Failure

public struct TestAssertionFailure: Error, CustomStringConvertible, Sendable {
    public let message: String
    public let file: String
    public let line: UInt

    public init(_ message: String, file: StaticString = #filePath, line: UInt = #line) {
        self.message = message
        self.file = "\(file)"
        self.line = line
    }

    public var description: String {
        let filename = (file as NSString).lastPathComponent
        return "\(filename):\(line): \(message)"
    }
}

// MARK: - Lightweight Assertion Helpers

public func fail(
    _ message: String,
    file: StaticString = #filePath,
    line: UInt = #line
) throws -> Never {
    throw TestAssertionFailure(message, file: file, line: line)
}

public func assertTrue(
    _ condition: @autoclosure () throws -> Bool,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    guard try condition() else {
        let detail = message()
        throw TestAssertionFailure(
            detail.isEmpty ? "Expected condition to be true" : "Expected true: \(detail)",
            file: file,
            line: line
        )
    }
}

public func assertFalse(
    _ condition: @autoclosure () throws -> Bool,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    guard !(try condition()) else {
        let detail = message()
        throw TestAssertionFailure(
            detail.isEmpty ? "Expected condition to be false" : "Expected false: \(detail)",
            file: file,
            line: line
        )
    }
}

public func assertNil<T>(
    _ expression: @autoclosure () throws -> T?,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    if let value = try expression() {
        let detail = message()
        throw TestAssertionFailure(
            detail.isEmpty ? "Expected nil, got \(value)" : "Expected nil, got \(value) — \(detail)",
            file: file,
            line: line
        )
    }
}

@discardableResult
public func assertNotNil<T>(
    _ expression: @autoclosure () throws -> T?,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) throws -> T {
    guard let value = try expression() else {
        let detail = message()
        throw TestAssertionFailure(
            detail.isEmpty ? "Expected non-nil value" : "Expected non-nil: \(detail)",
            file: file,
            line: line
        )
    }
    return value
}

public func assertEqual<T: Equatable>(
    _ actual: @autoclosure () throws -> T,
    _ expected: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    let a = try actual()
    let b = try expected()
    guard a == b else {
        let detail = message()
        let suffix = detail.isEmpty ? "" : " — \(detail)"
        throw TestAssertionFailure("Expected (\(a)) == (\(b))\(suffix)", file: file, line: line)
    }
}

public func assertNotEqual<T: Equatable>(
    _ actual: @autoclosure () throws -> T,
    _ unexpected: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    let a = try actual()
    let b = try unexpected()
    guard a != b else {
        let detail = message()
        let suffix = detail.isEmpty ? "" : " — \(detail)"
        throw TestAssertionFailure("Expected (\(a)) != (\(b))\(suffix)", file: file, line: line)
    }
}

public func assertEqual<T: FloatingPoint>(
    _ actual: @autoclosure () throws -> T,
    _ expected: @autoclosure () throws -> T,
    accuracy: T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    let a = try actual()
    let b = try expected()
    guard !a.isNaN, !b.isNaN, abs(a - b) <= accuracy else {
        let detail = message()
        let suffix = detail.isEmpty ? "" : " — \(detail)"
        throw TestAssertionFailure("Expected (\(a)) == (\(b)) ± \(accuracy)\(suffix)", file: file, line: line)
    }
}

public func assertGreaterThan<T: Comparable>(
    _ lhs: @autoclosure () throws -> T,
    _ rhs: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    let a = try lhs()
    let b = try rhs()
    guard a > b else {
        let detail = message()
        let suffix = detail.isEmpty ? "" : " — \(detail)"
        throw TestAssertionFailure("Expected (\(a)) > (\(b))\(suffix)", file: file, line: line)
    }
}

public func assertGreaterThanOrEqual<T: Comparable>(
    _ lhs: @autoclosure () throws -> T,
    _ rhs: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    let a = try lhs()
    let b = try rhs()
    guard a >= b else {
        let detail = message()
        let suffix = detail.isEmpty ? "" : " — \(detail)"
        throw TestAssertionFailure("Expected (\(a)) >= (\(b))\(suffix)", file: file, line: line)
    }
}

public func assertLessThan<T: Comparable>(
    _ lhs: @autoclosure () throws -> T,
    _ rhs: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    let a = try lhs()
    let b = try rhs()
    guard a < b else {
        let detail = message()
        let suffix = detail.isEmpty ? "" : " — \(detail)"
        throw TestAssertionFailure("Expected (\(a)) < (\(b))\(suffix)", file: file, line: line)
    }
}

public func assertLessThanOrEqual<T: Comparable>(
    _ lhs: @autoclosure () throws -> T,
    _ rhs: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    let a = try lhs()
    let b = try rhs()
    guard a <= b else {
        let detail = message()
        let suffix = detail.isEmpty ? "" : " — \(detail)"
        throw TestAssertionFailure("Expected (\(a)) <= (\(b))\(suffix)", file: file, line: line)
    }
}

public func assertThrows<T>(
    _ expression: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line,
    errorHandler: ((Error) throws -> Void)? = nil
) throws {
    do {
        _ = try expression()
    } catch {
        if let errorHandler {
            try errorHandler(error)
        }
        return
    }
    let detail = message()
    let suffix = detail.isEmpty ? "" : " — \(detail)"
    throw TestAssertionFailure("Expected expression to throw an error\(suffix)", file: file, line: line)
}

public func assertThrowsAsync<T>(
    _ expression: () async throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line,
    errorHandler: ((Error) throws -> Void)? = nil
) async throws {
    do {
        _ = try await expression()
    } catch {
        if let errorHandler {
            try errorHandler(error)
        }
        return
    }
    let detail = message()
    let suffix = detail.isEmpty ? "" : " — \(detail)"
    throw TestAssertionFailure("Expected async expression to throw an error\(suffix)", file: file, line: line)
}

// MARK: - TestRunner

public struct TestRunner {
    public private(set) var passed: Int = 0
    public private(set) var failed: Int = 0
    public private(set) var skipped: Int = 0
    public private(set) var failures: [(name: String, reason: String)] = []
    public let filter: String?
    private let startTime: Date = Date()

    public init(filter: String? = nil) {
        self.filter = filter?.isEmpty == true ? nil : filter
    }

    public mutating func run(_ name: String, _ body: () throws -> Void) {
        guard shouldRun(name) else {
            skipped += 1
            return
        }
        let t0 = Date()
        do {
            try body()
            passed += 1
            let ms = Date().timeIntervalSince(t0) * 1000.0
            print(String(format: "  [PASS] %@ (%.2f ms)", name, ms))
        } catch {
            failed += 1
            let reason = "\(error)"
            failures.append((name: name, reason: reason))
            print("  [FAIL] \(name)\n         \(reason)")
        }
    }

    public mutating func runAsync(_ name: String, _ body: () async throws -> Void) async {
        guard shouldRun(name) else {
            skipped += 1
            return
        }
        let t0 = Date()
        do {
            try await body()
            passed += 1
            let ms = Date().timeIntervalSince(t0) * 1000.0
            print(String(format: "  [PASS] %@ (%.2f ms)", name, ms))
        } catch {
            failed += 1
            let reason = "\(error)"
            failures.append((name: name, reason: reason))
            print("  [FAIL] \(name)\n         \(reason)")
        }
    }

    /// Convenience alias accepting both sync and async throwing test bodies.
    public mutating func test(_ name: String, _ body: () async throws -> Void) async {
        await runAsync(name, body)
    }

    public func printSummary() -> Int32 {
        let elapsed = Date().timeIntervalSince(startTime)
        let total = passed + failed
        print("")
        print("========================================")
        print(String(format: "LuminaTestRunner: %d/%d passed, %d failed, %d skipped (%.3fs)", passed, total, failed, skipped, elapsed))
        if !failures.isEmpty {
            print("Failures:")
            for item in failures {
                print("  - \(item.name): \(item.reason)")
            }
        }
        print("========================================")
        return failed == 0 ? 0 : 1
    }

    private func shouldRun(_ name: String) -> Bool {
        guard let filter else { return true }
        return name.localizedCaseInsensitiveContains(filter)
    }
}
