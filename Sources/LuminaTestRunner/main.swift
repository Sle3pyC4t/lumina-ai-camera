import Foundation

// Parse optional filter argument: `swift run LuminaTestRunner [filter]` or `--filter <pattern>`
let args = Array(CommandLine.arguments.dropFirst())
let filter: String?
if let idx = args.firstIndex(of: "--filter"), idx + 1 < args.count {
    filter = args[idx + 1]
} else if let first = args.first, !first.hasPrefix("-") {
    filter = first
} else {
    filter = nil
}

var runner = TestRunner(filter: filter)
await CoreTestSuite.runAll(&runner)
await GradingTestSuite.runAll(&runner)
await AITestSuite.runAll(&runner)

let exitCode = runner.printSummary()
exit(exitCode)
