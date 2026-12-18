import Foundation

@testable import SwiftMutationTesting

actor SPMBuildSuccessTestFailureMock: ProcessLaunching {
    private let failureOutput: String
    private let exitCode: Int32
    private let failingFilter: String?

    /// With `failingFilter`, only a test run with that `--filter` fails; any other passes.
    init(failureOutput: String, exitCode: Int32 = 1, failingFilter: String? = nil) {
        self.failureOutput = failureOutput
        self.exitCode = exitCode
        self.failingFilter = failingFilter
    }

    func launch(
        executableURL: URL,
        arguments: [String],
        workingDirectoryURL: URL,
        timeout: Double
    ) async throws -> Int32 { 0 }

    func launchCapturing(
        _ request: ProcessRequest
    ) async throws -> (exitCode: Int32, output: String) {
        request.recordActivation()
        if request.arguments.first == "test" {
            guard let failingFilter else { return (exitCode, failureOutput) }
            let arguments = request.arguments
            let filters = arguments.indices.filter { arguments[$0] == "--filter" }.map { arguments[$0 + 1] }
            return filters.contains(failingFilter) ? (exitCode, failureOutput) : (0, "")
        }
        return (0, "")
    }
}
